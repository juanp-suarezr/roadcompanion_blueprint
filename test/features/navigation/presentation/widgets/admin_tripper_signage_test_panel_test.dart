import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:road_companion/app/state/app_settings_service.dart';
import 'package:road_companion/app/state/app_settings_state.dart';
import 'package:road_companion/core/network/auth_service.dart';
import 'package:road_companion/features/navigation/alerts/tripper_alert_mappings.dart';
import 'package:road_companion/features/navigation/domain/entities/paired_tripper_device.dart';
import 'package:road_companion/features/navigation/domain/entities/tripper_connection_state.dart';
import 'package:road_companion/features/navigation/domain/entities/tripper_device.dart';
import 'package:road_companion/features/navigation/domain/entities/tripper_gatt_info.dart';
import 'package:road_companion/features/navigation/domain/repositories/paired_device_repository.dart';
import 'package:road_companion/features/navigation/domain/services/tripper_ble_service.dart';
import 'package:road_companion/features/navigation/domain/services/tripper_protocol.dart';
import 'package:road_companion/features/navigation/presentation/screens/tripper_diagnostic_screen.dart';
import 'package:road_companion/features/navigation/presentation/widgets/admin_tripper_signage_test_panel.dart';

class _InMemoryPairedRepo implements PairedDeviceRepository {
  @override
  Future<void> clear() async {}
  @override
  Future<List<PairedTripperDevice>> getAll() async => const [];
  @override
  Future<PairedTripperDevice?> getPrimaryDevice() async => null;
  @override
  Future<void> removeDevice(String deviceId) async {}
  @override
  Future<void> saveDevice(PairedTripperDevice device) async {}
}

class _FakeSignageBleService implements TripperBleService {
  final _stateCtrl = StreamController<TripperConnectionState>.broadcast();
  final _errorCtrl = StreamController<String>.broadcast();
  final _devCtrl = StreamController<List<TripperDevice>>.broadcast();
  final _gattCtrl = StreamController<List<TripperGattService>>.broadcast();
  final _logCtrl = StreamController<String>.broadcast();

  final TripperConnectionState _state;
  final List<Uint8List> sentPackets = [];
  int stopNavigationCalls = 0;

  _FakeSignageBleService({
    TripperConnectionState initialState = TripperConnectionState.connected,
  }) : _state = initialState;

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

  @override
  int get disconnectCount => 0;

  @override
  TripperDevice? get connectedDevice => _state.isReadyForNavigation
      ? TripperDevice.evaluate(
          id: '00:60:37:C8:F3:AD',
          name: 'RE_DISP',
          rssi: -52,
        )
      : null;

  @override
  DateTime? get connectedSince =>
      _state.isReadyForNavigation ? DateTime.now() : null;

  @override
  String? get lastPacketSentHex => sentPackets.isEmpty
      ? null
      : TripperProtocol.toHexString(sentPackets.last);

  @override
  DateTime? get lastNavPacketSentTime => null;

  @override
  String? get lastNavPacketSentHex => null;

  @override
  DateTime? get lastKeepAliveSentTime => null;

  @override
  String? get lastTransmissionResult => null;

  @override
  String? get lastErrorStage => null;

  @override
  String? get lastErrorDetail => null;

  @override
  String? get lastScanError => null;

  @override
  List<TripperDevice> get discoveredDevices => const [];

  @override
  List<TripperGattService> get discoveredGattServices => const [];

  @override
  List<String> get diagnosticLogs => const [];

  @override
  Stream<TripperConnectionState> get stateStream => _stateCtrl.stream;

  @override
  Stream<String> get scanErrorStream => _errorCtrl.stream;

  @override
  Stream<List<TripperDevice>> get discoveredDevicesStream => _devCtrl.stream;

  @override
  Stream<List<TripperGattService>> get discoveredGattServicesStream =>
      _gattCtrl.stream;

  @override
  Stream<String> get diagnosticLogStream => _logCtrl.stream;

  @override
  Future<bool> isBluetoothAvailable() async => true;

  @override
  Future<bool> sendRawPacket(List<int> bytes) async {
    sentPackets.add(Uint8List.fromList(bytes));
    return true;
  }

  @override
  Future<bool> stopNavigation() async {
    stopNavigationCalls++;
    return true;
  }

  @override
  void clearActiveNavPacket({String? reason}) {}

  Future<void> dispose() async {
    await _stateCtrl.close();
    await _errorCtrl.close();
    await _devCtrl.close();
    await _gattCtrl.close();
    await _logCtrl.close();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<AuthService> _buildAuthWithEmail(String? email) async {
  if (email == null) {
    SharedPreferences.setMockInitialValues({});
  } else {
    SharedPreferences.setMockInitialValues({
      AuthService.sessionStorageKey:
          '{"email":"$email","displayName":"Tester","bearerToken":"tok_123"}',
    });
  }
  final prefs = await SharedPreferences.getInstance();
  final auth = AuthService(prefs: prefs);
  await auth.initialize();
  return auth;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('AdminTripperSignageTestPanel - Control de acceso estricto y tramas BLE', () {
    test('isAuthorizedAdminEmail solo autoriza jpsuarez40@gmail.com (insensible a mayúsculas/espacios)', () {
      expect(
        AdminTripperSignageTestPanel.isAuthorizedAdminEmail(
          'jpsuarez40@gmail.com',
        ),
        isTrue,
      );
      expect(
        AdminTripperSignageTestPanel.isAuthorizedAdminEmail(
          '  JPSUAREZ40@GMAIL.COM  ',
        ),
        isTrue,
      );
      expect(
        AdminTripperSignageTestPanel.isAuthorizedAdminEmail(
          'otro@gmail.com',
        ),
        isFalse,
      );
      expect(
        AdminTripperSignageTestPanel.isAuthorizedAdminEmail(''),
        isFalse,
      );
      expect(
        AdminTripperSignageTestPanel.isAuthorizedAdminEmail(null),
        isFalse,
      );
    });

    test('buildRadarTestPacket construye trama válida de 20B con Byte[7]=0x3C y distancia radar', () {
      final pkt = TripperAlertMappings.buildRadarTestPacket(
        distanceMeters: 555,
        radarDistanceMeters: 333,
      );
      expect(pkt.length, equals(20));
      expect(pkt[0], equals(0x10));
      expect(pkt[1], equals(0x11));
      expect(pkt[2], equals(TripperProtocol.maneuverStraight));
      expect(
        TripperAlertMappings.decodeDistanceMetersFromNavPacket(pkt),
        equals(555),
      );
      expect(pkt[6], equals(0x40));
      expect(pkt[7], equals(TripperProtocol.nextManeuverRadar));
      expect(((pkt[8] << 8) | pkt[9]), equals(333));
    });

    testWidgets('TripperDiagnosticScreen OCULTA el panel para otros correos y sesiones cerradas', (tester) async {
      final ble = _FakeSignageBleService();
      addTearDown(ble.dispose);

      // 1. Otro correo autenticado (incluso con modo desarrollador activo)
      final otherAuth = await _buildAuthWithEmail('rider.beta@gmail.com');
      addTearDown(otherAuth.dispose);
      final prefs1 = await SharedPreferences.getInstance();
      final settings1 = AppSettingsState(AppSettingsService(prefs1));

      tester.view.physicalSize = const Size(900, 1400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(
        AppSettingsScope(
          settings: settings1,
          child: MaterialApp(
            home: TripperDiagnosticScreen(
              bleService: ble,
              authService: otherAuth,
              autoCheckHardware: false,
              developerModeOverride: true,
              pairedDeviceRepository: _InMemoryPairedRepo(),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const Key('admin_tripper_signage_test_panel')),
        findsNothing,
      );
      expect(
        find.text('Pruebas de Señalética Tripper (Solo Admin)'),
        findsNothing,
      );

      // 2. Sesión cerrada (sin correo)
      final anonAuth = await _buildAuthWithEmail(null);
      addTearDown(anonAuth.dispose);
      final prefs2 = await SharedPreferences.getInstance();
      final settings2 = AppSettingsState(AppSettingsService(prefs2));

      await tester.pumpWidget(
        AppSettingsScope(
          settings: settings2,
          child: MaterialApp(
            home: TripperDiagnosticScreen(
              bleService: ble,
              authService: anonAuth,
              autoCheckHardware: false,
              developerModeOverride: false,
              pairedDeviceRepository: _InMemoryPairedRepo(),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const Key('admin_tripper_signage_test_panel')),
        findsNothing,
      );
    });

    testWidgets('TripperDiagnosticScreen MUESTRA el panel solo a jpsuarez40@gmail.com, envía tramas BLE y vuelve al reloj', (tester) async {
      final ble = _FakeSignageBleService(
        initialState: TripperConnectionState.connected,
      );
      addTearDown(ble.dispose);

      final adminAuth = await _buildAuthWithEmail('  JPSuarez40@gmail.com ');
      addTearDown(adminAuth.dispose);
      final prefs = await SharedPreferences.getInstance();
      final settings = AppSettingsState(AppSettingsService(prefs));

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
              bleService: ble,
              authService: adminAuth,
              autoCheckHardware: false,
              developerModeOverride: false,
              pairedDeviceRepository: _InMemoryPairedRepo(),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const Key('admin_tripper_signage_test_panel')),
        findsOneWidget,
      );

      // Desplegar el panel colapsable
      await tester.ensureVisible(
        find.text('Pruebas de Señalética Tripper (Solo Admin)'),
      );
      await tester.tap(find.text('Pruebas de Señalética Tripper (Solo Admin)'));
      await tester.pumpAndSettle();

      // Enviar Llamada (111 m) y verificar trama HEX exacta
      await tester.ensureVisible(find.byKey(const Key('admin_signage_btn_call')));
      await tester.tap(find.byKey(const Key('admin_signage_btn_call')));
      await tester.pump();

      expect(ble.sentPackets.length, equals(1));
      expect(
        TripperProtocol.toHexString(ble.sentPackets.last),
        equals('10 11 1C 00 6F 01 50 3C FF FF 41 FF FF FF 00 00 00 00 7E 51'),
      );
      expect(
        find.text('10 11 1C 00 6F 01 50 3C FF FF 41 FF FF FF 00 00 00 00 7E 51'),
        findsOneWidget,
      );

      // Verificar refresco automático cada 3 s mientras retiene para foto
      await tester.pump(const Duration(seconds: 3));
      expect(ble.sentPackets.length, equals(2));

      // Enviar Policía / Radar (555 m) y verificar byte[7] == 0x3C
      await tester.tap(find.byKey(const Key('admin_signage_btn_radar')));
      await tester.pump();
      expect(ble.sentPackets.last[7], equals(TripperProtocol.nextManeuverRadar));

      // Pulsar Volver a reloj -> envía CMD_SET_TIME (0x50) y stopNavigation()
      await tester.tap(find.byKey(const Key('admin_signage_btn_clock')));
      await tester.pump();
      expect(ble.sentPackets.last[0], equals(0x50));
      expect(ble.stopNavigationCalls, equals(1));
    });

    testWidgets('Sin Tripper Pod conectado muestra aviso "Conecta el Tripper Pod primero"', (tester) async {
      final ble = _FakeSignageBleService(
        initialState: TripperConnectionState.disconnected,
      );
      addTearDown(ble.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: AdminTripperSignageTestPanel(
              currentUserEmail: 'jpsuarez40@gmail.com',
              bleService: ble,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Pruebas de Señalética Tripper (Solo Admin)'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('admin_signage_btn_weather')));
      await tester.pumpAndSettle();

      expect(find.text('Conecta el Tripper Pod primero'), findsOneWidget);
      expect(ble.sentPackets, isEmpty);
    });
  });
}
