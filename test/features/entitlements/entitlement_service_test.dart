import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:road_companion/app/road_companion_app.dart';
import 'package:road_companion/app/state/app_settings_service.dart';
import 'package:road_companion/app/state/app_settings_state.dart';
import 'package:road_companion/features/entitlements/domain/entities/entitlement_snapshot.dart';
import 'package:road_companion/features/entitlements/domain/entities/feature_key.dart';
import 'package:road_companion/features/entitlements/domain/entities/user_tier.dart';
import 'package:road_companion/features/entitlements/domain/repositories/entitlement_repository.dart';
import 'package:road_companion/features/entitlements/domain/services/entitlement_service.dart';
import 'package:road_companion/features/entitlements/infrastructure/repositories/shared_preferences_entitlement_repository.dart';
import 'package:road_companion/features/navigation/domain/entities/paired_tripper_device.dart';
import 'package:road_companion/features/navigation/domain/entities/tripper_connection_state.dart';
import 'package:road_companion/features/navigation/domain/entities/tripper_device.dart';
import 'package:road_companion/features/navigation/domain/entities/tripper_gatt_info.dart';
import 'package:road_companion/features/navigation/domain/entities/tripper_maneuver_payload.dart';
import 'package:road_companion/features/navigation/domain/repositories/paired_device_repository.dart';
import 'package:road_companion/features/navigation/domain/services/tripper_ble_service.dart';
import 'package:road_companion/features/navigation/infrastructure/services/navigation_instruction_bridge.dart';
import 'package:road_companion/features/navigation/infrastructure/services/tripper_reconnection_coordinator.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _InMemoryEntitlementRepository implements EntitlementRepository {
  EntitlementSnapshot? _stored;

  @override
  Future<EntitlementSnapshot?> load() async => _stored;

  @override
  Future<void> save(EntitlementSnapshot snapshot) async {
    _stored = snapshot;
  }

  @override
  Future<void> clear() async {
    _stored = null;
  }
}

class _InMemoryPairedRepo implements PairedDeviceRepository {
  PairedTripperDevice? _primary;

  @override
  Future<List<PairedTripperDevice>> getAll() async =>
      _primary == null ? const [] : [_primary!];

  @override
  Future<PairedTripperDevice?> getPrimaryDevice() async => _primary;

  @override
  Future<void> saveDevice(PairedTripperDevice device) async {
    _primary = device;
  }

  @override
  Future<void> removeDevice(String deviceId) async {
    if (_primary?.deviceId == deviceId) _primary = null;
  }

  @override
  Future<void> clear() async {
    _primary = null;
  }
}

class _StubBleService implements TripperBleService {
  final _stateCtrl = StreamController<TripperConnectionState>.broadcast();

  @override
  TripperConnectionState get currentState => TripperConnectionState.idle;

  @override
  Stream<TripperConnectionState> get stateStream => _stateCtrl.stream;

  @override
  Future<bool> isBluetoothAvailable() async => false;

  @override
  bool get isLocalDisconnectRequested => false;

  @override
  bool get isConnecting => false;

  @override
  TripperDevice? get connectedDevice => null;

  @override
  Stream<List<TripperDevice>> get discoveredDevicesStream =>
      const Stream.empty();

  @override
  List<TripperDevice> get discoveredDevices => const [];

  @override
  Stream<List<TripperGattService>> get discoveredGattServicesStream =>
      const Stream.empty();

  @override
  List<TripperGattService> get discoveredGattServices => const [];

  @override
  Stream<String> get diagnosticLogStream => const Stream.empty();

  @override
  List<String> get diagnosticLogs => const [];

  @override
  Stream<String?> get scanErrorStream => const Stream.empty();

  @override
  String? get lastScanError => null;

  @override
  Future<void> startScan({
    Duration timeout = const Duration(seconds: 15),
  }) async {}

  @override
  Future<void> stopScan() async {}

  @override
  Future<bool> connect(TripperDevice device) async => false;

  @override
  Future<void> disconnect() async {}

  @override
  Future<bool> sendManeuver(TripperManeuverPayload maneuver) async => false;

  @override
  Future<bool> probeGattOnly(TripperDevice device) async => false;

  @override
  Future<bool> sendRawPacket(List<int> bytes) async => false;

  @override
  Future<bool> sendTestMessage() async => false;

  @override
  Future<bool> sendPin(String pin) async => false;

  @override
  Future<bool> stopNavigation() async => false;

  @override
  void clearActiveNavPacket({String? reason}) {}

  @override
  bool get isNavScreenActive => false;

  @override
  bool get isTestManeuverActive => false;

  @override
  String? get lastPacketSentHex => null;

  @override
  DateTime? get lastNavPacketSentTime => null;

  @override
  String? get lastNavPacketSentHex => null;

  @override
  DateTime? get lastKeepAliveSentTime => null;

  @override
  String? get lastTransmissionResult => null;

  @override
  DateTime? get connectedSince => null;

  @override
  int get disconnectCount => 0;

  @override
  String? get lastErrorStage => null;

  @override
  String? get lastErrorDetail => null;

  @override
  void clearDiagnosticLogs() {}

  @override
  void clearDiscoveredDevices() {}

  @override
  String? get currentConnectionPhase => null;

  @override
  Future<void> cancelPendingConnection() async {}

  @override
  String exportFullDiagnosticReport() => '';

  void dispose() {
    _stateCtrl.close();
  }
}

void main() {
  group('EntitlementService - Tiers, Trial offline y Anti-manipulación', () {
    late _InMemoryEntitlementRepository repo;
    late DateTime fakeNow;
    late EntitlementService service;

    setUp(() {
      repo = _InMemoryEntitlementRepository();
      fakeNow = DateTime(2026, 12, 17, 10, 0, 0);
      service = EntitlementService(repository: repo, clock: () => fakeNow);
    });

    tearDown(() {
      service.dispose();
    });

    test('Estado inicial free no tiene acceso a llaves Pro (salvo override explícito)', () async {
      await service.initialize();

      expect(service.currentTier, equals(UserTier.free));
      expect(service.hasUsedTrial, isFalse);
      expect(service.trialDaysRemaining, equals(0));
      expect(service.trialTripsRemaining, equals(0));

      for (final key in FeatureKey.values) {
        expect(service.hasAccess(key), isFalse);
      }

      // Feature override explícito permite habilitar una llave puntual (ej. Plus/soporte)
      await service.setFeatureOverride(FeatureKey.highContrastThemes, true);
      expect(service.hasAccess(FeatureKey.highContrastThemes), isTrue);
      expect(service.hasAccess(FeatureKey.autoReconnectBle), isFalse);
    });

    test(
      'startTrial() activa trial, habilita todas las llaves Pro y no permite reiniciarse una segunda vez',
      () async {
        await service.initialize();

        final started = await service.startTrial();
        expect(started, isTrue);
        expect(service.currentTier, equals(UserTier.trial));
        expect(service.hasUsedTrial, isTrue);
        expect(service.isTrialActive, isTrue);
        expect(service.trialDaysRemaining, equals(7));
        expect(service.trialTripsRemaining, equals(7));

        for (final key in FeatureKey.values) {
          expect(service.hasAccess(key), isTrue);
        }

        // Intentar iniciar de nuevo mientras está activo debe retornar false
        expect(await service.startTrial(), isFalse);

        // Expirar por tiempo y confirmar que tampoco se puede reiniciar
        fakeNow = fakeNow.add(const Duration(days: 8));
        await service.initialize();
        expect(service.currentTier, equals(UserTier.free));
        expect(await service.startTrial(), isFalse);
      },
    );

    test('Expiración por tiempo (7 días) degrada automáticamente trial -> free', () async {
      await service.initialize();
      await service.startTrial();

      // Día 6: aún activo
      fakeNow = fakeNow.add(const Duration(days: 6));
      await service.initialize();
      expect(service.currentTier, equals(UserTier.trial));
      expect(service.trialDaysRemaining, equals(1));
      expect(service.hasAccess(FeatureKey.autoReconnectBle), isTrue);

      // Día 7 (+1 minuto): expirado -> degrada a free
      fakeNow = fakeNow.add(const Duration(days: 1, minutes: 1));
      await service.initialize();
      expect(service.currentTier, equals(UserTier.free));
      expect(service.trialDaysRemaining, equals(0));
      expect(service.hasAccess(FeatureKey.autoReconnectBle), isFalse);
    });

    test('Expiración por viajes (trialTripsUsed >= 7) degrada trial -> free', () async {
      await service.initialize();
      await service.startTrial();

      for (int i = 1; i <= 6; i++) {
        await service.recordCompletedTrip();
        expect(service.currentTier, equals(UserTier.trial));
        expect(service.snapshot.trialTripsUsed, equals(i));
        expect(service.trialTripsRemaining, equals(7 - i));
        expect(service.hasAccess(FeatureKey.gpsTripTracking), isTrue);
      }

      // 7º viaje completado alcanza el límite y degrada a free
      await service.recordCompletedTrip();
      expect(service.snapshot.trialTripsUsed, equals(7));
      expect(service.currentTier, equals(UserTier.free));
      expect(service.trialTripsRemaining, equals(0));
      expect(service.hasAccess(FeatureKey.gpsTripTracking), isFalse);
    });

    test(
      'Retrasar el reloj (now < maxSeenTimestamp) NO revive ni extiende un Trial expirado',
      () async {
        await service.initialize();
        await service.startTrial();

        // Avanzar a día 5 y actualizar maxSeenTimestamp
        fakeNow = fakeNow.add(const Duration(days: 5));
        await service.initialize();
        expect(service.trialDaysRemaining, equals(2));

        // Usuario retrasa el reloj 4 días: no debe recuperar días perdidos
        fakeNow = fakeNow.subtract(const Duration(days: 4));
        await service.initialize();
        expect(service.currentTier, equals(UserTier.trial));
        expect(service.trialDaysRemaining, equals(2));

        // Avanzar a día 8 (expira)
        fakeNow = DateTime(2026, 12, 25, 10, 0, 0);
        await service.initialize();
        expect(service.currentTier, equals(UserTier.free));
        expect(service.hasAccess(FeatureKey.autoReconnectBle), isFalse);

        // Usuario retrasa el reloj al día 1 del trial: NO debe revivir el trial
        fakeNow = DateTime(2026, 12, 18, 10, 0, 0);
        await service.initialize();
        expect(service.currentTier, equals(UserTier.free));
        expect(service.hasAccess(FeatureKey.autoReconnectBle), isFalse);
      },
    );

    test('grantPro() mantiene acceso aunque el Trial haya expirado y revokeProToFree() revierte a free', () async {
      await service.initialize();
      await service.startTrial();

      // Expirar trial
      fakeNow = fakeNow.add(const Duration(days: 10));
      await service.initialize();
      expect(service.currentTier, equals(UserTier.free));
      expect(service.hasAccess(FeatureKey.autoReconnectBle), isFalse);

      // Activar Pro
      await service.grantPro();
      expect(service.currentTier, equals(UserTier.pro));
      expect(service.snapshot.lastBillingSyncAt, equals(fakeNow));
      for (final key in FeatureKey.values) {
        expect(service.hasAccess(key), isTrue);
      }

      // Recargar manteniendo acceso Pro
      final reloaded = EntitlementService(repository: repo, clock: () => fakeNow);
      addTearDown(reloaded.dispose);
      await reloaded.initialize();
      expect(reloaded.currentTier, equals(UserTier.pro));
      expect(reloaded.hasAccess(FeatureKey.autoReconnectBle), isTrue);

      // Revocar Pro
      await reloaded.revokeProToFree();
      expect(reloaded.currentTier, equals(UserTier.free));
      expect(reloaded.hasAccess(FeatureKey.autoReconnectBle), isFalse);
    });
  });

  group('SharedPreferencesEntitlementRepository - Persistencia offline', () {
    test('Persiste y recarga completamente EntitlementSnapshot en SharedPreferences', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final repo = SharedPreferencesEntitlementRepository(prefs: prefs);

      final start = DateTime(2026, 12, 17, 12, 0);
      final service = EntitlementService(repository: repo, clock: () => start);
      addTearDown(service.dispose);

      await service.initialize();
      await service.startTrial();
      await service.recordCompletedTrip();
      await service.setFeatureOverride(FeatureKey.gpxExport, false);

      // Nueva instancia sobre las mismas SharedPreferences
      final reloadedRepo = SharedPreferencesEntitlementRepository(prefs: prefs);
      final reloadedService = EntitlementService(
        repository: reloadedRepo,
        clock: () => start.add(const Duration(days: 1)),
      );
      addTearDown(reloadedService.dispose);

      await reloadedService.initialize();

      expect(reloadedService.currentTier, equals(UserTier.trial));
      expect(reloadedService.snapshot.trialTripsUsed, equals(1));
      expect(reloadedService.trialTripsRemaining, equals(6));
      expect(reloadedService.trialDaysRemaining, equals(6));
      expect(reloadedService.hasAccess(FeatureKey.autoReconnectBle), isTrue);
      expect(reloadedService.hasAccess(FeatureKey.gpxExport), isFalse);
    });
  });

  group('Sincronización autoReconnectBle -> TripperReconnectionCoordinator', () {
    testWidgets(
      'RoadCompanionApp sincroniza TripperReconnectionCoordinator.autoReconnectEnabled con EntitlementService',
      (tester) async {
        tester.view.physicalSize = const Size(1080, 2400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        final settings = AppSettingsState(AppSettingsService(prefs));

        final entitlementRepo = _InMemoryEntitlementRepository();
        var now = DateTime(2026, 12, 17, 14, 0);
        final entitlementService = EntitlementService(
          repository: entitlementRepo,
          clock: () => now,
        );
        final ble = _StubBleService();
        final coordinator = TripperReconnectionCoordinator(
          bleService: ble,
          repository: _InMemoryPairedRepo(),
        );

        EntitlementService.setMockInstance(entitlementService);
        TripperReconnectionCoordinator.setMockInstance(coordinator);
        addTearDown(() {
          NavigationInstructionBridge.instance.stop();
          EntitlementService.setMockInstance(null);
          TripperReconnectionCoordinator.setMockInstance(null);
          entitlementService.dispose();
          coordinator.dispose();
          ble.dispose();
        });

        await tester.pumpWidget(RoadCompanionApp(settings: settings));
        await tester.pumpAndSettle();

        // En plan free: autoReconnectEnabled debe ser false
        expect(
          entitlementService.hasAccess(FeatureKey.autoReconnectBle),
          isFalse,
        );
        expect(coordinator.autoReconnectEnabled, isFalse);

        // Al iniciar Trial: autoReconnectEnabled se sincroniza automáticamente a true
        await entitlementService.startTrial();
        await tester.pump();
        expect(
          entitlementService.hasAccess(FeatureKey.autoReconnectBle),
          isTrue,
        );
        expect(coordinator.autoReconnectEnabled, isTrue);

        // Al expirar el Trial: vuelve automáticamente a false
        now = now.add(const Duration(days: 8));
        await entitlementService.initialize();
        await tester.pump();
        expect(
          entitlementService.hasAccess(FeatureKey.autoReconnectBle),
          isFalse,
        );
        expect(coordinator.autoReconnectEnabled, isFalse);

        // Al otorgar Pro: vuelve a true
        await entitlementService.grantPro();
        await tester.pump();
        expect(
          entitlementService.hasAccess(FeatureKey.autoReconnectBle),
          isTrue,
        );
        expect(coordinator.autoReconnectEnabled, isTrue);

        // Al revocar Pro: regresa a false
        await entitlementService.revokeProToFree();
        await tester.pump();
        expect(coordinator.autoReconnectEnabled, isFalse);

        await tester.pumpWidget(const SizedBox());
      },
    );
  });
}
