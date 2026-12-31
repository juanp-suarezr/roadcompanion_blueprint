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
import 'package:road_companion/features/navigation/presentation/widgets/tripper_signage_guide_sheet.dart';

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

    test('buildRadarTestPacket construye trama válida de 20B con 0x43, 911 m (03 8F 01), Byte[6]=0x40 y Byte[7]=0xFF', () {
      final pkt = TripperAlertMappings.buildRadarTestPacket();
      expect(pkt.length, equals(20));
      expect(pkt[0], equals(0x10));
      expect(pkt[1], equals(0x11));
      expect(pkt[2], equals(0x43));
      expect(pkt[3], equals(0x03));
      expect(pkt[4], equals(0x8F));
      expect(pkt[5], equals(0x01));
      expect(
        TripperAlertMappings.decodeDistanceMetersFromNavPacket(pkt),
        equals(911),
      );
      expect(pkt[6], equals(0x40));
      expect(pkt[7], equals(TripperProtocol.nextManeuverNone)); // 0xFF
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

      // Enviar Mensaje / WA (222 m) -> unificado en 0x1C (brújula aguja roja)
      await tester.tap(find.byKey(const Key('admin_signage_btn_message')));
      await tester.pump();
      expect(ble.sentPackets.last[2], equals(TripperProtocol.maneuverReRouting));
      expect(
        TripperAlertMappings.decodeDistanceMetersFromNavPacket(ble.sentPackets.last),
        equals(222),
      );

      // Enviar Lluvia / Clima (777 m · 0x3E ferry rojo sobre olas) y verificar 0x3E, 0x40, 0xFF
      await tester.tap(find.byKey(const Key('admin_signage_btn_weather')));
      await tester.pump();
      expect(ble.sentPackets.last[2], equals(0x3E));
      expect(
        TripperAlertMappings.decodeDistanceMetersFromNavPacket(ble.sentPackets.last),
        equals(777),
      );
      expect(ble.sentPackets.last[6], equals(0x40));
      expect(ble.sentPackets.last[7], equals(TripperProtocol.nextManeuverNone));

      // Enviar Accidente / Peligro (999 m) -> 0x45 (ondas/señal roja)
      await tester.tap(find.byKey(const Key('admin_signage_btn_hazard')));
      await tester.pump();
      expect(
        ble.sentPackets.last[2],
        equals(TripperProtocol.maneuverRouteStarted),
      );
      expect(
        TripperAlertMappings.decodeDistanceMetersFromNavPacket(ble.sentPackets.last),
        equals(999),
      );

      // Enviar Policía / Radar (911 m · 0x43) y verificar solo número sin flecha
      await tester.tap(find.byKey(const Key('admin_signage_btn_radar')));
      await tester.pump();
      expect(ble.sentPackets.last[2], equals(0x43));
      expect(ble.sentPackets.last[3], equals(0x03));
      expect(ble.sentPackets.last[4], equals(0x8F));
      expect(
        TripperAlertMappings.decodeDistanceMetersFromNavPacket(ble.sentPackets.last),
        equals(911),
      );
      expect(ble.sentPackets.last[6], equals(0x40));
      expect(ble.sentPackets.last[7], equals(TripperProtocol.nextManeuverNone));

      // Pulsar Volver a reloj -> envía CMD_SET_TIME (0x50) y stopNavigation()
      await tester.tap(find.byKey(const Key('admin_signage_btn_clock')));
      await tester.pump();
      expect(ble.sentPackets.last[0], equals(0x50));
      expect(ble.stopNavigationCalls, equals(1));
    });

    testWidgets('Explorador de íconos (Buscar Policía/Radar) recorre opcodes no-flecha, envía 555 m y retiene 10 s', (tester) async {
      final ble = _FakeSignageBleService(
        initialState: TripperConnectionState.connected,
      );
      addTearDown(ble.dispose);

      tester.view.physicalSize = const Size(900, 1400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: AdminTripperSignageTestPanel(
                currentUserEmail: 'jpsuarez40@gmail.com',
                bleService: ble,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Abrir panel admin y luego desplegar el Explorador de íconos
      await tester.tap(find.text('Pruebas de Señalética Tripper (Solo Admin)'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Explorador de íconos (Buscar Policía/Radar)'));
      await tester.pumpAndSettle();

      expect(find.text('Byte [2] = 0x3A'), findsOneWidget);
      expect(find.text('unconfirmed_0x3A'), findsOneWidget);

      // Enviar opcode actual (0x3A con 555 m)
      await tester.tap(find.byKey(const Key('admin_opcode_send_btn')));
      await tester.pump();
      expect(ble.sentPackets.length, equals(1));
      expect(ble.sentPackets.last[2], equals(0x3A));
      expect(
        TripperAlertMappings.decodeDistanceMetersFromNavPacket(ble.sentPackets.last),
        equals(555),
      );
      expect(find.text('ACTIVA (10 s)'), findsOneWidget);

      // Avanzar con Siguiente -> 0x3B y transmisión inmediata
      await tester.tap(find.byKey(const Key('admin_opcode_next_btn')));
      await tester.pump();
      expect(find.text('Byte [2] = 0x3B'), findsOneWidget);
      expect(ble.sentPackets.last[2], equals(0x3B));

      // Retroceder con Anterior -> vuelve a 0x3A
      await tester.tap(find.byKey(const Key('admin_opcode_prev_btn')));
      await tester.pump();
      expect(find.text('Byte [2] = 0x3A'), findsOneWidget);
      expect(ble.sentPackets.last[2], equals(0x3A));

      // Verificar que tras 10 s la retención expira sin dejar timers activos
      await tester.pump(const Duration(seconds: 11));
      expect(find.text('ACTIVA (10 s)'), findsNothing);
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

    testWidgets('TripperSignageGuideSheet renderiza las 6 señales con diales circulares y nota explicativa', (tester) async {
      tester.view.physicalSize = const Size(900, 1400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final ble = _FakeSignageBleService(
        initialState: TripperConnectionState.connected,
      );
      addTearDown(ble.dispose);
      final auth = await _buildAuthWithEmail('rider@gmail.com');
      addTearDown(auth.dispose);
      final prefs = await SharedPreferences.getInstance();
      final settings = AppSettingsState(AppSettingsService(prefs));

      await tester.pumpWidget(
        AppSettingsScope(
          settings: settings,
          child: MaterialApp(
            home: TripperDiagnosticScreen(
              bleService: ble,
              authService: auth,
              autoCheckHardware: false,
              developerModeOverride: false,
              pairedDeviceRepository: _InMemoryPairedRepo(),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Abrir guía desde el botón de ayuda (?) en el AppBar
      final helpBtn = find.byKey(const Key('tripper_signage_guide_help_btn'));
      expect(helpBtn, findsOneWidget);
      await tester.tap(helpBtn);
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('tripper_signage_guide_sheet')), findsOneWidget);
      expect(
        find.text('¿Qué significa cada símbolo en mi Tripper?'),
        findsOneWidget,
      );
      expect(find.byType(TripperPodMiniDial), findsNWidgets(6));
      expect(find.text('Inicio de ruta'), findsOneWidget);
      expect(find.text('Accidente / Peligro'), findsOneWidget);
      expect(find.text('Llamada'), findsOneWidget);
      expect(find.text('Mensaje / WhatsApp'), findsOneWidget);
      expect(find.text('Lluvia / Clima'), findsOneWidget);
      expect(
        find.text(
          'Representa lluvia o agua en la vía (ícono de ferry/embarcación del Tripper).',
        ),
        findsOneWidget,
      );
      expect(find.text('Policía / Radar'), findsOneWidget);
      expect(find.text('911'), findsOneWidget);
      expect(find.text('Aviso de policía o radar en vía (código 911)'), findsOneWidget);
      expect(
        find.text(TripperSignageGuideSheet.explanationFootnote),
        findsOneWidget,
      );
    });
  });
}
