import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:road_companion/app/state/app_settings_service.dart';
import 'package:road_companion/app/state/app_settings_state.dart';
import 'package:road_companion/features/home/presentation/home_screen.dart';
import 'package:road_companion/features/home/presentation/widgets/external_display_banner.dart';
import 'package:road_companion/features/navigation/domain/entities/paired_tripper_device.dart';
import 'package:road_companion/features/navigation/domain/entities/tripper_connection_state.dart';
import 'package:road_companion/features/navigation/domain/entities/tripper_device.dart';
import 'package:road_companion/features/navigation/domain/entities/tripper_gatt_info.dart';
import 'package:road_companion/features/navigation/domain/repositories/paired_device_repository.dart';
import 'package:road_companion/features/navigation/domain/services/tripper_ble_service.dart';
import 'package:road_companion/features/navigation/infrastructure/services/tripper_reconnection_coordinator.dart';
import 'package:road_companion/features/navigation/presentation/screens/tripper_diagnostic_screen.dart';
import 'package:road_companion/features/navigation/presentation/widgets/tripper_connected_badge.dart';

class _InMemoryPairedRepo implements PairedDeviceRepository {
  PairedTripperDevice? _device;

  _InMemoryPairedRepo();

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

class _ControllableFakeBleService implements TripperBleService {
  final _stateCtrl = StreamController<TripperConnectionState>.broadcast();
  final _errorCtrl = StreamController<String>.broadcast();
  final _devicesCtrl = StreamController<List<TripperDevice>>.broadcast();
  final _gattCtrl = StreamController<List<TripperGattService>>.broadcast();
  final _logCtrl = StreamController<String>.broadcast();

  TripperConnectionState _state;
  String? _lastErrorStage;
  String? _lastErrorDetail;
  String? _lastScanError;
  final List<String> _logs;
  TripperDevice? _connectedDevice;

  _ControllableFakeBleService({
    TripperConnectionState initialState = TripperConnectionState.disconnected,
    String? lastErrorStage,
    String? lastErrorDetail,
    String? lastScanError,
    List<String>? initialLogs,
  }) : _state = initialState,
       _lastErrorStage = lastErrorStage,
       _lastErrorDetail = lastErrorDetail,
       _lastScanError = lastScanError,
       _logs = List<String>.from(initialLogs ?? const []);

  void emitState(TripperConnectionState next, {TripperDevice? device}) {
    _state = next;
    if (next.isReadyForNavigation) {
      _connectedDevice = device ?? _connectedDevice;
      _lastErrorStage = null;
      _lastErrorDetail = null;
      _lastScanError = null;
    }
    _stateCtrl.add(next);
  }

  @override
  TripperConnectionState get currentState => _state;

  @override
  bool get isConnecting => false;

  @override
  bool get isLocalDisconnectRequested => false;

  @override
  bool get isNavScreenActive => false;

  @override
  bool get isTestManeuverActive => false;

  bool get isLocalGattServerEnabled => true;

  @override
  int get disconnectCount => 0;

  @override
  TripperDevice? get connectedDevice => _connectedDevice;

  @override
  DateTime? get connectedSince =>
      _state.isReadyForNavigation ? DateTime.now() : null;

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
  String? get lastErrorStage => _lastErrorStage;

  @override
  String? get lastErrorDetail => _lastErrorDetail;

  @override
  String? get lastScanError => _lastScanError;

  @override
  List<TripperDevice> get discoveredDevices => const [];

  @override
  List<TripperGattService> get discoveredGattServices => const [];

  @override
  List<String> get diagnosticLogs => List.unmodifiable(_logs);

  @override
  Stream<TripperConnectionState> get stateStream => _stateCtrl.stream;

  @override
  Stream<String> get scanErrorStream => _errorCtrl.stream;

  @override
  Stream<List<TripperDevice>> get discoveredDevicesStream =>
      _devicesCtrl.stream;

  @override
  Stream<List<TripperGattService>> get discoveredGattServicesStream =>
      _gattCtrl.stream;

  @override
  Stream<String> get diagnosticLogStream => _logCtrl.stream;

  @override
  Future<bool> isBluetoothAvailable() async => true;

  Future<void> dispose() async {
    await _stateCtrl.close();
    await _errorCtrl.close();
    await _devicesCtrl.close();
    await _gattCtrl.close();
    await _logCtrl.close();
  }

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

  testWidgets(
    'HomeScreen muestra pill sutil "Tripper conectado" en el encabezado y oculta banner de no conectado cuando BLE conecta',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final fakeBle = _ControllableFakeBleService(
        initialState: TripperConnectionState.disconnected,
      );
      final coordinator = TripperReconnectionCoordinator(
        bleService: fakeBle,
        repository: _InMemoryPairedRepo(),
      );
      await coordinator.initialize();
      addTearDown(() async {
        coordinator.dispose();
        await fakeBle.dispose();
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

      // Desconectado: no muestra badge verde, muestra ExternalDisplayBanner
      expect(find.byType(TripperConnectedBadge), findsNothing);
      expect(find.byType(ExternalDisplayBanner), findsOneWidget);

      // Al conectar: aparece pill "Tripper conectado" y desaparece banner de "No conectada"
      fakeBle.emitState(
        TripperConnectionState.connected,
        device: TripperDevice.evaluate(
          id: '00:60:37:C8:F3:AD',
          name: 'RE_DISP',
          rssi: -58,
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(TripperConnectedBadge), findsOneWidget);
      expect(find.text('Tripper conectado'), findsOneWidget);
      expect(find.byType(ExternalDisplayBanner), findsNothing);
    },
  );

  testWidgets(
    'TripperDiagnosticScreen limpia errores visibles en UI al conectar manteniendo logs internos intactos',
    (tester) async {
      tester.view.physicalSize = const Size(900, 1400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final fakeBle = _ControllableFakeBleService(
        initialState: TripperConnectionState.error,
        lastErrorStage: 'autenticacion_codigo_19',
        lastErrorDetail: 'Error previo GATT 147 / timeout',
        lastScanError: 'Error temporal de escaneo previo',
        initialLogs: [
          '[BLE-LOG] Fallo previo con GATT_CONNECTION_TIMEOUT (147)',
        ],
      );
      addTearDown(fakeBle.dispose);

      await tester.pumpWidget(
        AppSettingsScope(
          settings: settings,
          child: MaterialApp(
            home: TripperDiagnosticScreen(
              bleService: fakeBle,
              autoCheckHardware: false,
              developerModeOverride: true,
              pairedDeviceRepository: _InMemoryPairedRepo(),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Antes de conectar, los errores previos están visibles en la UI
      expect(
        find.textContaining('Error previo GATT 147 / timeout'),
        findsOneWidget,
      );
      expect(
        find.text('Error temporal de escaneo previo'),
        findsOneWidget,
      );
      expect(
        find.text('DIAGNÓSTICO TÉCNICO: Timeout de Conexión GATT (Código 147)'),
        findsOneWidget,
      );
      expect(find.byType(TripperConnectedBadge), findsNothing);

      // Al pasar a estado conectado: se limpian errores visibles y aparece el badge verde
      fakeBle.emitState(
        TripperConnectionState.connected,
        device: TripperDevice.evaluate(
          id: '00:60:37:C8:F3:AD',
          name: 'RE_DISP',
          rssi: -52,
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(TripperConnectedBadge), findsOneWidget);
      expect(find.text('Tripper conectado'), findsOneWidget);
      expect(
        find.textContaining('Error previo GATT 147 / timeout'),
        findsNothing,
      );
      expect(find.text('Error temporal de escaneo previo'), findsNothing);
      expect(
        find.text('DIAGNÓSTICO TÉCNICO: Timeout de Conexión GATT (Código 147)'),
        findsNothing,
      );
      // Los logs internos para el reporte de diagnóstico permanecen preservados
      expect(
        fakeBle.diagnosticLogs.any((l) => l.contains('GATT_CONNECTION_TIMEOUT')),
        isTrue,
      );
    },
  );
}
