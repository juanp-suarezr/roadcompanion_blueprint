import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:road_companion/app/road_companion_app.dart';
import 'package:road_companion/app/state/app_settings_service.dart';
import 'package:road_companion/app/state/app_settings_state.dart';
import 'package:road_companion/features/home/presentation/home_screen.dart';
import 'package:road_companion/features/home/presentation/widgets/external_display_banner.dart';
import 'package:road_companion/features/home/presentation/widgets/home_grid_card.dart';
import 'package:road_companion/features/navigation/domain/entities/paired_tripper_device.dart';
import 'package:road_companion/features/navigation/domain/entities/tripper_connection_state.dart';
import 'package:road_companion/features/navigation/domain/repositories/paired_device_repository.dart';
import 'package:road_companion/features/navigation/domain/services/tripper_ble_service.dart';
import 'package:road_companion/features/navigation/infrastructure/services/navigation_instruction_bridge.dart';
import 'package:road_companion/features/navigation/infrastructure/services/tripper_reconnection_coordinator.dart';
import 'package:road_companion/features/navigation/presentation/widgets/tripper_quick_reconnect_card.dart';

class _InMemoryPairedRepo implements PairedDeviceRepository {
  PairedTripperDevice? _device;

  _InMemoryPairedRepo([this._device]);

  @override
  Future<void> clear() async => _device = null;

  @override
  Future<List<PairedTripperDevice>> getAll() async =>
      _device != null ? [_device!] : const [];

  @override
  Future<PairedTripperDevice?> getPrimaryDevice() async => _device;

  @override
  Future<void> removeDevice(String deviceId) async {
    if (_device?.deviceId == deviceId) _device = null;
  }

  @override
  Future<void> saveDevice(PairedTripperDevice device) async {
    _device = device;
  }
}

class _FakeBleService implements TripperBleService {
  final StreamController<TripperConnectionState> _ctrl =
      StreamController<TripperConnectionState>.broadcast();
  final bool btAvailable;

  _FakeBleService({this.btAvailable = true});

  @override
  TripperConnectionState get currentState =>
      TripperConnectionState.disconnected;

  @override
  bool get isConnecting => false;

  @override
  Stream<TripperConnectionState> get stateStream => _ctrl.stream;

  @override
  Future<bool> isBluetoothAvailable() async => btAvailable;

  Future<void> close() => _ctrl.close();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late AppSettingsState settings;

  setUp(() async {
    SharedPreferences.setMockInitialValues({
      'rc_theme_mode': 'dark',
      'rc_moto_brand': 'Royal Enfield',
      'rc_moto_model': 'Meteor 350',
      'rc_moto_custom_name': 'StormBlue',
    });
    final prefs = await SharedPreferences.getInstance();
    settings = AppSettingsState(AppSettingsService(prefs));
  });

  tearDown(() {
    NavigationInstructionBridge.instance.stop();
  });

  testWidgets(
    'HomeScreen simplificada renderiza las 4 secciones unificadas sin duplicados ni overflow en 390x844',
    (tester) async {
      final errors = <FlutterErrorDetails>[];
      final previousOnError = FlutterError.onError;
      FlutterError.onError = (details) {
        errors.add(details);
        previousOnError?.call(details);
      };
      addTearDown(() => FlutterError.onError = previousOnError);

      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(RoadCompanionApp(settings: settings));
      await tester.pumpAndSettle();

      // Hero abre "Ir ahora" una sola vez (sin duplicarse en el grid)
      expect(find.text('Ir ahora'), findsOneWidget);

      // Banner BLE actualizado (solo 1 tarjeta Bluetooth cuando no hay pod guardado)
      expect(find.byType(ExternalDisplayBanner), findsOneWidget);
      expect(find.byType(TripperQuickReconnectCard), findsNothing);
      expect(
        find.text(
          'Opcional: conecta tu Tripper Pod de Royal Enfield para navegación giro a giro.',
        ),
        findsOneWidget,
      );

      // Sin tarjeta duplicada de Ajustes en el cuerpo
      expect(find.byTooltip('Ajustes de la aplicación'), findsOneWidget);
      expect(find.text('Ajustes'), findsNothing);

      // Sección 1: NAVEGACIÓN Y RUTA (unificada: Cockpit, Planificador y mapa, Mis viajes)
      expect(find.text('NAVEGACIÓN Y RUTA'), findsOneWidget);
      expect(find.text('Cockpit'), findsOneWidget);
      expect(find.text('Planificador y mapa'), findsOneWidget);
      expect(find.text('Mis viajes'), findsOneWidget);
      expect(find.text('Navegación interna'), findsNothing);

      // Selector de "Planificador y mapa" ofrece ambas opciones claras
      await tester.tap(find.text('Planificador y mapa'));
      await tester.pumpAndSettle();
      expect(find.text('Planificador de viaje'), findsOneWidget);
      expect(find.text('Navegación interna'), findsOneWidget);
      Navigator.of(tester.element(find.text('Planificador de viaje'))).pop();
      await tester.pumpAndSettle();

      // Sección 2: MI MOTO
      await tester.scrollUntilVisible(
        find.text('MI MOTO'),
        250,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('MI MOTO'), findsOneWidget);
      expect(find.text('StormBlue'), findsWidgets);
      expect(find.text('Combustible'), findsOneWidget);
      expect(find.text('Tanqueadas y consumo'), findsOneWidget);
      expect(find.text('Mantenimiento'), findsOneWidget);
      expect(find.text('Motocicleta'), findsOneWidget);
      expect(
        find.text('Odómetro, perfil e intervalos de revisión'),
        findsOneWidget,
      );
      expect(find.text('Directorio Motero'), findsOneWidget);

      // La tarjeta Combustible no lleva badge PRO
      final combustibleCard = tester.widget<HomeGridCard>(
        find.ancestor(
          of: find.text('Combustible'),
          matching: find.byType(HomeGridCard),
        ),
      );
      expect(combustibleCard.badge, isNull);

      // Sección 3: SOLO ROYAL ENFIELD unificada en una sola tarjeta "Tripper Pod"
      await tester.scrollUntilVisible(
        find.text('SOLO ROYAL ENFIELD'),
        250,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('SOLO ROYAL ENFIELD'), findsOneWidget);
      expect(find.text('RE'), findsOneWidget);
      expect(find.text('Tripper Pod'), findsOneWidget);
      expect(find.text('RE · TRIPPER'), findsOneWidget);
      expect(find.text('Laboratorio Tripper'), findsNothing);
      expect(find.text('Modo Compañero'), findsNothing);

      // En modo normal (sin Modo desarrollador), "Tripper Pod" abre directamente la vista limpia sin mostrar "Modo Compañero"
      await tester.ensureVisible(find.text('Tripper Pod'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Tripper Pod'));
      await tester.pumpAndSettle();
      expect(find.text('Conectar mi Tripper'), findsWidgets);
      expect(find.text('Exportar reporte de diagnóstico'), findsOneWidget);
      expect(find.text('Telemetría de Conexión BLE'), findsNothing);
      Navigator.of(tester.element(find.text('Conectar mi Tripper').first)).pop();
      await tester.pumpAndSettle();

      // Sección 4: PLAN RESTELLAR
      await tester.scrollUntilVisible(
        find.text('PLAN RESTELLAR'),
        250,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('PLAN RESTELLAR'), findsOneWidget);
      expect(find.text('REstellar Pro'), findsOneWidget);
      expect(find.text('PRO'), findsWidgets);

      // Sin errores de RenderFlex overflow
      expect(
        errors.where(
          (e) => e.exceptionAsString().contains('RenderFlex overflowed'),
        ),
        isEmpty,
      );
    },
  );

  testWidgets(
    'Con Tripper guardado y BT encendido oculta ExternalDisplayBanner para evitar dos tarjetas BLE seguidas',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final fakeBle = _FakeBleService(btAvailable: true);
      final coordinator = TripperReconnectionCoordinator(
        bleService: fakeBle,
        repository: _InMemoryPairedRepo(
          PairedTripperDevice(
            deviceId: 'AA:BB:CC:DD:EE:FF',
            displayName: 'RE_DISP',
            isPrimary: true,
            lastConnectedAt: DateTime(2026, 12, 20, 10, 0),
          ),
        ),
      );
      await coordinator.initialize();
      addTearDown(() async {
        coordinator.dispose();
        await fakeBle.close();
      });

      await tester.pumpWidget(
        AppSettingsScope(
          settings: settings,
          child: MaterialApp(
            home: HomeScreen(reconnectionCoordinator: coordinator),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Solo se muestra TripperQuickReconnectCard; ExternalDisplayBanner queda oculto
      expect(find.byType(TripperQuickReconnectCard), findsOneWidget);
      expect(find.text('Reconectar a mi Tripper'), findsOneWidget);
      expect(find.byType(ExternalDisplayBanner), findsNothing);
    },
  );
}
