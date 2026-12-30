import 'package:flutter/material.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:road_companion/app/state/app_settings_service.dart';
import 'package:road_companion/app/state/app_settings_state.dart';
import 'package:road_companion/core/network/api_config.dart';
import 'package:road_companion/core/network/estela_api_client.dart';
import 'package:road_companion/features/navigation/domain/entities/paired_tripper_device.dart';
import 'package:road_companion/features/navigation/domain/entities/tripper_connection_state.dart';
import 'package:road_companion/features/navigation/domain/repositories/paired_device_repository.dart';
import 'package:road_companion/features/navigation/infrastructure/services/flutter_blue_plus_tripper_service.dart';
import 'package:road_companion/features/navigation/infrastructure/services/tripper_reconnection_coordinator.dart';
import 'package:road_companion/features/navigation/presentation/screens/tripper_diagnostic_screen.dart';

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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('1. Nombre por defecto de motocicleta/garaje sin StormBlue', () {
    test('Un nuevo garaje/moto nace llamado "Mi moto" y nunca "StormBlue"', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final service = AppSettingsService(prefs);
      final state = AppSettingsState(service);

      expect(service.loadMotorcycleCustomName(), equals('Mi moto'));
      expect(state.motorcycleCustomName, equals('Mi moto'));
      expect(state.activeMotorcycle.displayName, equals('Mi moto'));
      expect(
        state.motorcycleCustomName.toLowerCase().contains('stormblue'),
        isFalse,
      );
      expect(
        state.garage.any(
          (m) => (m.nickname ?? '').toLowerCase().contains('stormblue'),
        ),
        isFalse,
      );
    });
  });

  group('2. Timeout HTTP en /api/sync/push ampliado a 18s', () {
    test('ApiConfig.syncPushTimeout y EstelaApiClient().syncPushTimeout son 18 segundos', () {
      expect(ApiConfig.defaultTimeout, equals(const Duration(seconds: 9)));
      expect(ApiConfig.syncPushTimeout, equals(const Duration(seconds: 18)));

      final client = EstelaApiClient();
      expect(client.timeout, equals(const Duration(seconds: 9)));
      expect(client.syncPushTimeout, equals(const Duration(seconds: 18)));
      client.dispose();
    });
  });

  group('3. Desconexión BLE código 8 + 147 sin error rojo y logs afinados 147 / 19', () {
    late FlutterBluePlusTripperService bleService;

    setUp(() {
      FlutterBluePlusTripperService.resetInstance();
      bleService = FlutterBluePlusTripperService();
      bleService.resetDisconnectSessionFlagsForTesting();
    });

    tearDown(() {
      FlutterBluePlusTripperService.resetInstance();
    });

    test('Tras LINK_SUPERVISION_TIMEOUT (8) + GATT_CONNECTION_TIMEOUT (147) con RSSI=0 pasa a disconnected neutro y usa mensaje RSSI correcto', () async {
      // 1. Sesión previamente conectada que cae por código 8 (moto apagada / fuera de rango)
      bleService.simulateAuthenticatedForTesting();
      bleService.simulateDisconnectionWithReasonForTesting(
        code: 8,
        description: 'LINK_SUPERVISION_TIMEOUT',
        hadAppTraffic: true,
      );
      expect(bleService.currentState, equals(TripperConnectionState.disconnected));

      // 2. Reconexión directa por MAC (RSSI == 0) que expira con código 147
      bleService.testDeviceConnector = (dev) async {
        throw FlutterBluePlusException(
          ErrorPlatform.android,
          'connect',
          147,
          'GATT_CONNECTION_TIMEOUT',
        );
      };

      final ok = await bleService.connectByDeviceId(
        '00:60:37:C8:F3:AD',
        displayName: 'RE_DISP',
      );
      expect(ok, isFalse);

      // Estado neutro disconnected (NO error rojo) y sin lastErrorStage/lastErrorDetail pegados
      expect(bleService.currentState, equals(TripperConnectionState.disconnected));
      expect(bleService.lastErrorStage, isNull);
      expect(bleService.lastErrorDetail, isNull);
      expect(bleService.lastScanError, isNull);

      // Log de código 147 con RSSI == 0 usa el texto nuevo (sin "atenuación severa")
      final logs = bleService.diagnosticLogs;
      expect(
        logs.any(
          (l) => l.contains(
            'Sin lectura RSSI (reconexión directa por MAC, dispositivo posiblemente apagado o fuera de rango)',
          ),
        ),
        isTrue,
      );
      expect(logs.any((l) => l.contains('atenuación severa')), isFalse);
      expect(logs.any((l) => l.contains('A -85 dBm')), isFalse);
    });

    test('Arranque en frío con moto apagada (sin sesión previa, RSSI == 0, código 147) pasa a disconnected neutro sin error rojo', () async {
      bleService.resetDisconnectSessionFlagsForTesting();
      bleService.testDeviceConnector = (dev) async {
        throw FlutterBluePlusException(
          ErrorPlatform.android,
          'connect',
          147,
          'GATT_CONNECTION_TIMEOUT',
        );
      };

      final ok = await bleService.connectByDeviceId(
        '00:60:37:C8:F3:AD',
        displayName: 'RE_DISP',
      );
      expect(ok, isFalse);
      expect(bleService.currentState, equals(TripperConnectionState.disconnected));
      expect(bleService.lastErrorStage, isNull);
      expect(bleService.lastErrorDetail, isNull);
      expect(bleService.diagnosticLogs.any((l) => l.contains('A -85 dBm')), isFalse);
    });

    test('Código 19 solo afirma "antes de emitir tramas de aplicación" cuando no hubo tráfico previo', () {
      // Caso A: Sin tráfico previo de aplicación
      bleService.simulateDisconnectionWithReasonForTesting(
        code: 19,
        description: 'REMOTE_USER_TERMINATED_CONNECTION',
        hadAppTraffic: false,
      );
      expect(
        bleService.diagnosticLogs.any(
          (l) => l.contains(
            'La desconexión ocurrió antes de emitir tramas de aplicación',
          ),
        ),
        isTrue,
      );

      // Caso B: Con tráfico previo de aplicación (CMD_SET_TIME / PING_FW / alertas)
      FlutterBluePlusTripperService.resetInstance();
      final freshService = FlutterBluePlusTripperService();
      freshService.simulateDisconnectionWithReasonForTesting(
        code: 19,
        description: 'REMOTE_USER_TERMINATED_CONNECTION',
        hadAppTraffic: true,
      );
      expect(
        freshService.diagnosticLogs.any(
          (l) => l.contains(
            'La desconexión ocurrió antes de emitir tramas de aplicación',
          ),
        ),
        isFalse,
      );
      expect(
        freshService.diagnosticLogs.any(
          (l) => l.contains(
            'La desconexión ocurrió después de haber emitido tramas de aplicación',
          ),
        ),
        isTrue,
      );
    });

    testWidgets('TripperDiagnosticScreen muestra estado neutro y oculta tarjeta de error 147 tras apagado de moto (8 + 147)', (tester) async {
      SharedPreferences.setMockInitialValues({'rc_theme_mode': 'dark'});
      final prefs = await SharedPreferences.getInstance();
      final settings = AppSettingsState(AppSettingsService(prefs));

      bleService.simulateAuthenticatedForTesting();
      bleService.simulateDisconnectionWithReasonForTesting(
        code: 8,
        description: 'LINK_SUPERVISION_TIMEOUT',
        hadAppTraffic: true,
      );

      bleService.testDeviceConnector = (dev) async {
        throw FlutterBluePlusException(
          ErrorPlatform.android,
          'connect',
          147,
          'GATT_CONNECTION_TIMEOUT',
        );
      };

      final repo = _InMemoryPairedRepo(
        PairedTripperDevice(
          deviceId: '00:60:37:C8:F3:AD',
          displayName: 'RE_DISP',
          isPrimary: true,
          lastConnectedAt: DateTime(2026, 12, 28, 18, 0),
        ),
      );
      final coordinator = TripperReconnectionCoordinator(
        bleService: bleService,
        repository: repo,
        bluetoothChecker: () async => true,
      );
      await coordinator.initialize();
      addTearDown(coordinator.dispose);

      // Intento de reconexión falla por 147 tras código 8 -> estado neutro disconnected
      final ok = await tester.runAsync(
        () => coordinator.reconnectPrimaryDevice(),
      );
      expect(ok, isFalse);
      expect(bleService.currentState, equals(TripperConnectionState.disconnected));
      expect(
        coordinator.lastReconnectMessage,
        contains('Tripper apagado o fuera de alcance'),
      );

      tester.view.physicalSize = const Size(900, 1400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(
        AppSettingsScope(
          settings: settings,
          child: MaterialApp(
            home: TripperDiagnosticScreen(
              bleService: bleService,
              autoCheckHardware: false,
              developerModeOverride: true,
              pairedDeviceRepository: repo,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // No muestra tarjeta roja/naranja de error 147 ni "Error de conexión"
      expect(
        find.text('DIAGNÓSTICO TÉCNICO: Timeout de Conexión GATT (Código 147)'),
        findsNothing,
      );
      expect(find.text('ERROR DE CONEXIÓN'), findsNothing);
      expect(find.text('DESCONECTADO'), findsOneWidget);
    });
  });
}
