import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:road_companion/app/state/app_settings_service.dart';
import 'package:road_companion/app/state/app_settings_state.dart';
import 'package:road_companion/features/bridge/domain/entities/bridge_navigation_instruction.dart';
import 'package:road_companion/features/bridge/domain/entities/bridge_source_type.dart';
import 'package:road_companion/features/bridge/domain/services/navigation_instruction_parser.dart';
import 'package:road_companion/features/bridge/infrastructure/services/bridge_native_channel.dart';
import 'package:road_companion/features/bridge/infrastructure/services/bridge_navigation_source.dart';
import 'package:road_companion/features/entitlements/domain/entities/entitlement_snapshot.dart';
import 'package:road_companion/features/entitlements/domain/entities/feature_key.dart';
import 'package:road_companion/features/entitlements/domain/entities/user_tier.dart';
import 'package:road_companion/features/entitlements/domain/repositories/entitlement_repository.dart';
import 'package:road_companion/features/entitlements/domain/services/cockpit_usage_quota_service.dart';
import 'package:road_companion/features/entitlements/domain/services/entitlement_service.dart';
import 'package:road_companion/features/entitlements/presentation/screens/estela_pro_paywall_screen.dart';
import 'package:road_companion/features/home/presentation/home_screen.dart';
import 'package:road_companion/features/navigation/alerts/tripper_alert_event.dart';
import 'package:road_companion/features/navigation/alerts/tripper_alert_mappings.dart';
import 'package:road_companion/features/navigation/alerts/tripper_display_arbiter.dart';
import 'package:road_companion/features/navigation/domain/entities/tripper_connection_state.dart';
import 'package:road_companion/features/navigation/domain/services/tripper_ble_service.dart';
import 'package:road_companion/features/navigation/domain/services/tripper_protocol.dart';
import 'package:road_companion/features/navigation/infrastructure/services/navigation_instruction_bridge.dart';

class _InMemoryEntitlementRepo implements EntitlementRepository {
  EntitlementSnapshot? _snapshot;

  @override
  Future<void> clear() async => _snapshot = null;

  @override
  Future<EntitlementSnapshot?> load() async => _snapshot;

  @override
  Future<void> save(EntitlementSnapshot snapshot) async => _snapshot = snapshot;
}

class _FakeReadyBleService implements TripperBleService {
  final _stateCtrl = StreamController<TripperConnectionState>.broadcast();
  final List<Uint8List> rawPacketsSent = [];

  @override
  TripperConnectionState get currentState => TripperConnectionState.connected;

  @override
  Stream<TripperConnectionState> get stateStream => _stateCtrl.stream;

  @override
  Future<bool> sendRawPacket(List<int> bytes) async {
    rawPacketsSent.add(Uint8List.fromList(bytes));
    return true;
  }

  @override
  Future<bool> stopNavigation() async => true;

  @override
  void clearActiveNavPacket({String? reason}) {}

  Future<void> close() => _stateCtrl.close();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('1. Alertas de radar, accidente/peligro (999 m) y protección < 150 m', () {
    const parser = NavigationInstructionParser();

    test('Parser clasifica radar, accidente/peligro y tráfico intenso desde Waze/Maps', () {
      final radar = parser.parseWaze(
        rawTitle: 'Radar fijo a 300 m',
        rawText: 'Cámara de velocidad reportada',
      );
      expect(radar.roadAlertKind, equals(BridgeRoadAlertKind.radar));
      expect(radar.distanceMeters, equals(300));

      final accident = parser.parseWaze(
        rawTitle: 'Accidente más adelante',
        rawText: 'Peligro: objeto en la vía a 400 m',
      );
      expect(
        accident.roadAlertKind,
        equals(BridgeRoadAlertKind.hazardOrAccident),
      );
      expect(accident.distanceMeters, equals(400));

      final traffic = parser.parseGoogleMaps(
        rawTitle: 'Tráfico intenso en Autopista Sur',
        rawText: 'Demora de 15 min',
      );
      expect(traffic.roadAlertKind, equals(BridgeRoadAlertKind.heavyTraffic));
    });

    test('Tabla de códigos TripperAlertMappings verifica 111 / 222 / 777 / 999 m', () {
      expect(TripperAlertMappings.incomingCall.distanceCodeMeters, equals(111));
      expect(
        TripperAlertMappings.incomingCall.maneuverOpcode,
        equals(TripperProtocol.maneuverReRouting), // 0x1C
      );
      expect(TripperAlertMappings.priorityMessage.distanceCodeMeters, equals(222));
      expect(
        TripperAlertMappings.priorityMessage.maneuverOpcode,
        equals(TripperProtocol.maneuverReRouting), // 0x1C unificado
      );
      expect(TripperAlertMappings.severeWeather.distanceCodeMeters, equals(777));
      expect(
        TripperAlertMappings.severeWeather.maneuverOpcode,
        equals(TripperAlertMappings.severeWeatherOpcode), // 0x42
      );
      expect(
        TripperAlertMappings.severeWeather.byte6Intensity,
        equals(0x40),
      );
      expect(
        TripperAlertMappings.severeWeather.nextManeuverOpcode,
        equals(TripperProtocol.nextManeuverNone), // 0xFF
      );

      final hazard = TripperAlertMappings.roadHazard;
      expect(hazard.distanceCodeMeters, equals(999));
      expect(
        hazard.maneuverOpcode,
        equals(TripperProtocol.maneuverRouteStarted), // 0x45 ondas/señal roja
      );
      expect(hazard.byte6Intensity, equals(0x50)); // 4 barras + destello
      expect(hazard.nextManeuverOpcode, equals(TripperProtocol.nextManeuverRadar)); // 0x3C

      final pkt = TripperAlertMappings.buildAlertPacket(TripperAlertType.roadHazard);
      expect(pkt.length, equals(20));
      expect(pkt[0], equals(0x10));
      expect(pkt[1], equals(0x11));
      expect(pkt[2], equals(0x45));
      expect(
        TripperAlertMappings.decodeDistanceMetersFromNavPacket(pkt),
        equals(999),
      );
      expect(pkt[6], equals(0x50));
      expect(pkt[7], equals(0x3C));
    });

    test('Accidente/peligro NO pisa giros < 150 m, sí entra a >= 150 m y aplica cooldown de 3 min', () async {
      var now = DateTime(2026, 12, 28, 10, 0, 0);
      final ble = _FakeReadyBleService();
      final overlays = <Uint8List>[];
      final arbiter = TripperDisplayArbiter(
        bleService: ble,
        overlaySender: (pkt, {required description}) async {
          overlays.add(pkt);
          return true;
        },
        clock: () => now,
      );
      addTearDown(() async {
        arbiter.dispose();
        await ble.close();
      });

      await arbiter.setEnabled(true);

      // Navegación activa con giro inminente a 120 m (< 150 m)
      final turn120m = TripperProtocol.buildNavPacket(
        maneuver: TripperProtocol.maneuverTurnRight,
        distanceMeters: 120,
      );
      expect(arbiter.onOutgoingNavigationPacket(turn120m), isTrue);

      final blocked = await arbiter.handleAlert(
        TripperAlertEvent(
          type: TripperAlertType.roadHazard,
          id: 'haz_1',
          createdAt: now,
        ),
      );
      expect(blocked, isFalse);
      expect(overlays, isEmpty);

      // Ahora giro lejano a 220 m (>= 150 m): la alerta 999 m sí se muestra
      final turn220m = TripperProtocol.buildNavPacket(
        maneuver: TripperProtocol.maneuverTurnRight,
        distanceMeters: 220,
      );
      expect(arbiter.onOutgoingNavigationPacket(turn220m), isTrue);

      final shown = await arbiter.handleAlert(
        TripperAlertEvent(
          type: TripperAlertType.roadHazard,
          id: 'haz_2',
          createdAt: now,
        ),
      );
      expect(shown, isTrue);
      expect(overlays.length, equals(1));
      expect(
        TripperAlertMappings.decodeDistanceMetersFromNavPacket(overlays.first),
        equals(999),
      );

      // Segundo incidente a los 60 s (< 3 min) -> bloqueado por cooldown
      now = now.add(const Duration(seconds: 60));
      final cooled = await arbiter.handleAlert(
        TripperAlertEvent(
          type: TripperAlertType.roadHazard,
          id: 'haz_3',
          createdAt: now,
        ),
      );
      expect(cooled, isFalse);

      // Después de 3 min -> permitido nuevamente
      now = now.add(const Duration(minutes: 3));
      // Limpiar overlay activo simulando que llegó giro normal o cierre previo
      await arbiter.handleAlert(
        TripperAlertEvent(
          type: TripperAlertType.roadHazard,
          id: 'haz_2',
          isCleared: true,
          createdAt: now,
        ),
      );
      final shownAgain = await arbiter.handleAlert(
        TripperAlertEvent(
          type: TripperAlertType.roadHazard,
          id: 'haz_4',
          createdAt: now,
        ),
      );
      expect(shownAgain, isTrue);
    });

    test('Radar enciende seta superior 0x3C en byte [7] sin borrar la navegación activa', () async {
      final now = DateTime(2026, 12, 28, 10, 0, 0);
      final ble = _FakeReadyBleService();
      final sentOverlays = <Uint8List>[];
      final arbiter = TripperDisplayArbiter(
        bleService: ble,
        overlaySender: (pkt, {required description}) async {
          sentOverlays.add(pkt);
          return true;
        },
        clock: () => now,
      );
      addTearDown(() async {
        arbiter.dispose();
        await ble.close();
      });

      await arbiter.setEnabled(true);
      final activeTurn = TripperProtocol.buildNavPacket(
        maneuver: TripperProtocol.maneuverTurnLeft,
        distanceMeters: 450,
      );
      arbiter.onOutgoingNavigationPacket(activeTurn);

      final ok = await arbiter.activateRadarIndicator(radarDistanceMeters: 300);
      expect(ok, isTrue);
      expect(sentOverlays.length, equals(1));
      final pkt = sentOverlays.first;
      expect(pkt[2], equals(TripperProtocol.maneuverTurnLeft)); // flecha intacta
      expect(
        TripperAlertMappings.decodeDistanceMetersFromNavPacket(pkt),
        equals(450),
      );
      expect(pkt[7], equals(TripperProtocol.nextManeuverRadar)); // 0x3C encendido
      expect(((pkt[8] << 8) | pkt[9]), equals(300));

      // También verificado de extremo a extremo vía NavigationInstructionBridge
      final source = BridgeNavigationSource();
      final bridge = NavigationInstructionBridge(
        navigationSource: source,
        bleService: ble,
        alertArbiter: arbiter,
      );
      bridge.start();
      addTearDown(bridge.dispose);

      source.processNotificationEvent(
        BridgeNotificationEvent(
          source: BridgeSourceType.waze,
          timestamp: now,
          title: 'Gira a la derecha en 400 m',
          text: 'Radar fijo en la vía',
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(ble.rawPacketsSent, isNotEmpty);
      expect(
        ble.rawPacketsSent.last[7],
        equals(TripperProtocol.nextManeuverRadar),
      );
    });
  });

  group('2. CockpitUsageQuotaService (1/día · máx. 15/mes · reinicios · bypass Pro/Trial)', () {
    test('Free permite 1/día y máx. 15/mes con mensajes de renovación y reinicios', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      var now = DateTime(2026, 12, 1, 8, 0);

      final ent = EntitlementService(
        repository: _InMemoryEntitlementRepo(),
        clock: () => now,
      );
      await ent.initialize();

      final quota = CockpitUsageQuotaService(
        entitlementService: ent,
        prefs: prefs,
        clock: () => now,
      );
      await quota.initialize();
      addTearDown(() {
        quota.dispose();
        ent.dispose();
      });

      expect(quota.isUnlimited, isFalse);
      expect(quota.hasRemainingQuota, isTrue);
      expect(quota.homeBadgeLabel, equals('1/día'));

      // Primer uso del día 1 -> permitido
      expect(await quota.consumeSessionIfAllowed(), isTrue);
      expect(quota.dailyUsed, equals(1));
      expect(quota.monthlyUsed, equals(1));
      quota.endActiveFreeSession();

      // Segundo uso mismo día -> bloqueado con aviso de renovación mañana
      expect(quota.hasRemainingQuota, isFalse);
      expect(quota.homeBadgeLabel, equals('0/día'));
      expect(quota.renewalMessage, contains('mañana'));
      expect(await quota.consumeSessionIfAllowed(), isFalse);

      // Día 2..15 -> 14 usos adicionales (1 por día) hasta completar los 15 mensuales
      for (int day = 2; day <= 15; day++) {
        now = DateTime(2026, 12, day, 9, 0);
        expect(quota.hasRemainingQuota, isTrue);
        expect(await quota.consumeSessionIfAllowed(), isTrue);
        quota.endActiveFreeSession();
      }
      expect(quota.monthlyUsed, equals(15));

      // Día 16 del mismo mes -> bloqueado por tope mensual (15/mes), renueva el 1.° de enero
      now = DateTime(2026, 12, 16, 9, 0);
      expect(quota.isMonthlyLimitReached, isTrue);
      expect(quota.hasRemainingQuota, isFalse);
      expect(quota.renewalMessage, contains('1.° de enero'));
      expect(await quota.consumeSessionIfAllowed(), isFalse);

      // 1.° de enero -> reinicio mensual y diario automático
      now = DateTime(2027, 1, 1, 9, 0);
      expect(quota.monthlyUsed, equals(0));
      expect(quota.dailyUsed, equals(0));
      expect(quota.hasRemainingQuota, isTrue);
      expect(await quota.consumeSessionIfAllowed(), isTrue);
    });

    test('Pro y Trial tienen bypass ilimitado sin consumir cuota', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final now = DateTime(2026, 12, 5, 10, 0);

      final ent = EntitlementService(
        repository: _InMemoryEntitlementRepo(),
        clock: () => now,
      );
      await ent.initialize();
      await ent.startTrial();

      final quota = CockpitUsageQuotaService(
        entitlementService: ent,
        prefs: prefs,
        clock: () => now,
      );
      await quota.initialize();
      addTearDown(() {
        quota.dispose();
        ent.dispose();
      });

      expect(quota.isUnlimited, isTrue);
      expect(await quota.consumeSessionIfAllowed(), isTrue);
      quota.endActiveFreeSession();
      expect(await quota.consumeSessionIfAllowed(), isTrue);
      expect(quota.dailyUsed, equals(0));
      expect(quota.monthlyUsed, equals(0));

      await ent.grantPro();
      expect(quota.isUnlimited, isTrue);
      expect(quota.homeBadgeLabel, equals('PRO'));
    });
  });

  group('3. focusGroupAllProAccess (true vs false) + UI de beneficios y HomeScreen', () {
    test('La constante global focusGroupAllProAccess está activa (true) para el Focus Group', () {
      expect(EntitlementService.focusGroupAllProAccess, isTrue);
    });

    test('focusGroupAllProAccess=true otorga Pro completo; false restaura reglas normales Free', () async {
      final repo = _InMemoryEntitlementRepo();
      final now = DateTime(2026, 12, 28, 12, 0);

      // Con flag ON (Focus Group): acceso Pro completo sobre repositorio inicialmente Free
      final entOn = EntitlementService(
        repository: repo,
        clock: () => now,
        focusGroupAllProAccess: true,
      );
      await entOn.initialize();
      expect(entOn.isFocusGroupProActive, isTrue);
      expect(entOn.currentTier, equals(UserTier.pro));
      expect(entOn.persistedTier, equals(UserTier.free));
      for (final key in FeatureKey.values) {
        expect(entOn.hasAccess(key), isTrue);
      }
      entOn.dispose();

      // Con flag OFF: vuelve automáticamente a reglas normales de Free sin tocar la BD
      final entOff = EntitlementService(
        repository: repo,
        clock: () => now,
        focusGroupAllProAccess: false,
      );
      await entOff.initialize();
      expect(entOff.isFocusGroupProActive, isFalse);
      expect(entOff.currentTier, equals(UserTier.free));
      expect(entOff.hasAccess(FeatureKey.gpsTripTracking), isFalse);
      expect(entOff.hasAccess(FeatureKey.fuelAnalytics), isFalse);
      entOff.dispose();
    });

    testWidgets('HomeScreen muestra badge 1/día en Cockpit en Free y EstelaProPaywallScreen muestra beneficios actualizados y aviso Focus Group', (tester) async {
      SharedPreferences.setMockInitialValues({
        'rc_theme_mode': 'dark',
        'rc_moto_brand': 'Royal Enfield',
        'rc_moto_model': 'Meteor 350',
        'rc_moto_custom_name': 'StormBlue',
      });
      final prefs = await SharedPreferences.getInstance();
      final settings = AppSettingsState(AppSettingsService(prefs));

      final freeEnt = EntitlementService(
        repository: _InMemoryEntitlementRepo(),
        focusGroupAllProAccess: false,
      );
      await freeEnt.initialize();
      final freeQuota = CockpitUsageQuotaService(
        entitlementService: freeEnt,
        prefs: prefs,
      );
      await freeQuota.initialize();

      final focusEnt = EntitlementService(
        repository: _InMemoryEntitlementRepo(),
        focusGroupAllProAccess: true,
      );
      await focusEnt.initialize();
      addTearDown(() {
        freeQuota.dispose();
        freeEnt.dispose();
        focusEnt.dispose();
      });

      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      // HomeScreen en Free muestra 1/día en la tarjeta Cockpit
      await tester.pumpWidget(
        AppSettingsScope(
          settings: settings,
          child: MaterialApp(
            home: HomeScreen(cockpitQuotaService: freeQuota),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('1/día'), findsOneWidget);

      // EstelaProPaywallScreen con Focus Group activo muestra badge y tabla actualizada
      await tester.pumpWidget(
        MaterialApp(
          home: EstelaProPaywallScreen(entitlementService: focusEnt),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('ACCESO PRO ACTIVO · BETA FOCUS GROUP'), findsOneWidget);
      expect(find.text('Tanqueadas e historial básico'), findsOneWidget);
      expect(find.text('Cockpit en vivo (velocímetro / GPS)'), findsOneWidget);
      expect(find.text('1/día · 15/mes'), findsOneWidget);
      expect(find.text('Autonomía estimada y analítica'), findsOneWidget);
      expect(find.text('Exclusivo Pro'), findsOneWidget);
    });
  });
}
