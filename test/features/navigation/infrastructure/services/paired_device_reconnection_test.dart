import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:road_companion/features/navigation/domain/entities/paired_tripper_device.dart';
import 'package:road_companion/features/navigation/domain/entities/tripper_connection_state.dart';
import 'package:road_companion/features/navigation/domain/entities/tripper_device.dart';
import 'package:road_companion/features/navigation/domain/entities/tripper_gatt_info.dart';
import 'package:road_companion/features/navigation/domain/entities/tripper_maneuver_payload.dart';
import 'package:road_companion/features/navigation/domain/repositories/paired_device_repository.dart';
import 'package:road_companion/features/navigation/domain/services/tripper_ble_service.dart';
import 'package:road_companion/features/navigation/infrastructure/repositories/shared_preferences_paired_device_repository.dart';
import 'package:road_companion/features/navigation/infrastructure/services/tripper_reconnection_coordinator.dart';
import 'package:road_companion/features/navigation/presentation/screens/tripper_diagnostic_screen.dart';
import 'package:road_companion/features/navigation/presentation/widgets/tripper_quick_reconnect_card.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _InMemoryPairedDeviceRepository implements PairedDeviceRepository {
  final List<PairedTripperDevice> _items = [];

  @override
  Future<List<PairedTripperDevice>> getAll() async =>
      List<PairedTripperDevice>.unmodifiable(_items);

  @override
  Future<PairedTripperDevice?> getPrimaryDevice() async {
    if (_items.isEmpty) return null;
    for (final d in _items) {
      if (d.isPrimary) return d;
    }
    return _items.first;
  }

  @override
  Future<void> saveDevice(PairedTripperDevice device) async {
    _items.removeWhere(
      (d) => d.deviceId.toUpperCase() == device.deviceId.toUpperCase(),
    );
    if (device.isPrimary) {
      for (int i = 0; i < _items.length; i++) {
        _items[i] = _items[i].copyWith(isPrimary: false);
      }
    }
    _items.insert(0, device);
  }

  @override
  Future<void> removeDevice(String deviceId) async {
    _items.removeWhere(
      (d) => d.deviceId.toUpperCase() == deviceId.toUpperCase(),
    );
  }

  @override
  Future<void> clear() async => _items.clear();
}

class _FakeReconnectBleService implements TripperBleService {
  final _stateCtrl = StreamController<TripperConnectionState>.broadcast();
  final _devicesCtrl = StreamController<List<TripperDevice>>.broadcast();
  final _gattCtrl = StreamController<List<TripperGattService>>.broadcast();
  final _logCtrl = StreamController<String>.broadcast();
  final _errorCtrl = StreamController<String?>.broadcast();

  TripperConnectionState _state = TripperConnectionState.idle;
  TripperDevice? _connectedDevice;
  bool bluetoothOn = true;
  bool connectResult = true;
  bool localDisconnectRequested = false;

  int startScanCalls = 0;
  final List<TripperDevice> connectCalls = [];
  final List<DateTime> connectAttemptTimestamps = [];

  @override
  TripperConnectionState get currentState => _state;

  @override
  Stream<TripperConnectionState> get stateStream => _stateCtrl.stream;

  @override
  TripperDevice? get connectedDevice => _connectedDevice;

  @override
  bool get isLocalDisconnectRequested => localDisconnectRequested;

  @override
  Future<bool> isBluetoothAvailable() async => bluetoothOn;

  @override
  Future<void> startScan({
    Duration timeout = const Duration(seconds: 15),
  }) async {
    startScanCalls++;
    _setState(TripperConnectionState.scanning);
  }

  @override
  Future<void> stopScan() async {
    _setState(TripperConnectionState.idle);
  }

  @override
  Future<bool> connect(TripperDevice device) async {
    localDisconnectRequested = false;
    connectCalls.add(device);
    connectAttemptTimestamps.add(DateTime.now());
    _setState(TripperConnectionState.connecting);

    if (connectResult) {
      _connectedDevice = device;
      _setState(TripperConnectionState.connected);
      return true;
    }

    _connectedDevice = null;
    _setState(TripperConnectionState.disconnected);
    return false;
  }

  @override
  Future<void> disconnect() async {
    localDisconnectRequested = true;
    _connectedDevice = null;
    _setState(TripperConnectionState.disconnected);
  }

  void simulateUnexpectedDisconnect() {
    localDisconnectRequested = false;
    _connectedDevice = null;
    _setState(TripperConnectionState.disconnected);
  }

  void _setState(TripperConnectionState next) {
    _state = next;
    if (!_stateCtrl.isClosed) {
      _stateCtrl.add(next);
    }
  }

  @override
  Stream<List<TripperDevice>> get discoveredDevicesStream =>
      _devicesCtrl.stream;

  @override
  List<TripperDevice> get discoveredDevices => const [];

  @override
  Stream<List<TripperGattService>> get discoveredGattServicesStream =>
      _gattCtrl.stream;

  @override
  List<TripperGattService> get discoveredGattServices => const [];

  @override
  Stream<String> get diagnosticLogStream => _logCtrl.stream;

  @override
  List<String> get diagnosticLogs => const [];

  @override
  Stream<String?> get scanErrorStream => _errorCtrl.stream;

  @override
  String? get lastScanError => null;

  @override
  void clearDiagnosticLogs() {}

  @override
  void clearDiscoveredDevices() {}

  @override
  Future<bool> sendManeuver(TripperManeuverPayload maneuver) async => true;

  @override
  Future<bool> probeGattOnly(TripperDevice device) async => false;

  @override
  Future<bool> sendRawPacket(List<int> bytes) async => true;

  @override
  Future<bool> sendTestMessage() async => true;

  @override
  Future<bool> sendPin(String pin) async => true;

  @override
  Future<bool> stopNavigation() async => true;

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
  String? get currentConnectionPhase => null;

  @override
  bool get isConnecting => _state == TripperConnectionState.connecting;

  @override
  Future<void> cancelPendingConnection() async {}

  @override
  String exportFullDiagnosticReport() => '';

  void dispose() {
    _stateCtrl.close();
    _devicesCtrl.close();
    _gattCtrl.close();
    _logCtrl.close();
    _errorCtrl.close();
  }
}

void main() {
  group('PairedDeviceRepository - Persistencia local de paired_devices', () {
    test(
      'Guarda y recupera correctamente un PairedTripperDevice en SharedPreferences',
      () async {
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        final repo = SharedPreferencesPairedDeviceRepository(prefs: prefs);

        final now = DateTime(2026, 12, 17, 19, 30);
        final device = PairedTripperDevice(
          deviceId: '00:60:37:AA:BB:CC',
          displayName: 'RE_DISP',
          isPrimary: true,
          lastConnectedAt: now,
          autoReconnectEnabled: false,
        );

        await repo.saveDevice(device);

        // Nueva instancia sobre el mismo almacenamiento verifica persistencia real
        final reloadedRepo = SharedPreferencesPairedDeviceRepository(
          prefs: prefs,
        );
        final primary = await reloadedRepo.getPrimaryDevice();

        expect(primary, isNotNull);
        expect(primary!.deviceId, equals('00:60:37:AA:BB:CC'));
        expect(primary.displayName, equals('RE_DISP'));
        expect(primary.isPrimary, isTrue);
        expect(primary.lastConnectedAt.isAtSameMomentAs(now), isTrue);
        expect(primary.autoReconnectEnabled, isFalse);

        // Guardar un segundo Tripper principal reemplaza la marca isPrimary anterior
        final second = PairedTripperDevice(
          deviceId: '00:60:37:11:22:33',
          displayName: 'RE_DISP_2',
          isPrimary: true,
          lastConnectedAt: now.add(const Duration(minutes: 5)),
          autoReconnectEnabled: true,
        );
        await reloadedRepo.saveDevice(second);

        final all = await reloadedRepo.getAll();
        expect(all.length, equals(2));
        expect(all.where((d) => d.isPrimary).length, equals(1));
        expect((await reloadedRepo.getPrimaryDevice())!.deviceId, equals('00:60:37:11:22:33'));
      },
    );
  });

  group('TripperReconnectionCoordinator - Auto-guardado y Backoff Controlado', () {
    late _FakeReconnectBleService ble;
    late _InMemoryPairedDeviceRepository repo;

    setUp(() {
      ble = _FakeReconnectBleService();
      repo = _InMemoryPairedDeviceRepository();
    });

    tearDown(() {
      ble.dispose();
    });

    test(
      'Al completar conexión exitosa con RE_DISP persiste automáticamente en PairedDeviceRepository',
      () async {
        final coordinator = TripperReconnectionCoordinator(
          bleService: ble,
          repository: repo,
        );
        addTearDown(coordinator.dispose);

        await coordinator.initialize();
        expect(coordinator.primaryDevice, isNull);

        final tripper = TripperDevice.evaluate(
          id: '00:60:37:AB:CD:EF',
          name: 'RE_DISP',
          rssi: -55,
        );
        await ble.connect(tripper);
        await Future<void>.delayed(const Duration(milliseconds: 20));

        final saved = await repo.getPrimaryDevice();
        expect(saved, isNotNull);
        expect(saved!.deviceId, equals('00:60:37:AB:CD:EF'));
        expect(saved.displayName, equals('RE_DISP'));
        expect(saved.isPrimary, isTrue);
        expect(coordinator.primaryDevice?.deviceId, equals('00:60:37:AB:CD:EF'));
      },
    );

    test(
      'Backoff de auto-reconexión respeta límite máximo de 3 intentos cuando la moto está fuera de alcance y no entra en bucle infinito',
      () async {
        expect(
          TripperReconnectionCoordinator.defaultBackoffDelays,
          equals(const [
            Duration(seconds: 3),
            Duration(seconds: 8),
            Duration(seconds: 15),
          ]),
        );

        await repo.saveDevice(
          PairedTripperDevice(
            deviceId: '00:60:37:DE:AD:01',
            displayName: 'RE_DISP',
            isPrimary: true,
            lastConnectedAt: DateTime.now(),
            autoReconnectEnabled: true,
          ),
        );

        ble.connectResult = false;
        final coordinator = TripperReconnectionCoordinator(
          bleService: ble,
          repository: repo,
          autoReconnectEnabled: true,
          backoffDelays: const [
            Duration(milliseconds: 20),
            Duration(milliseconds: 30),
            Duration(milliseconds: 40),
          ],
        );
        addTearDown(coordinator.dispose);

        await coordinator.initialize();

        // Esperar lo suficiente para que se agoten los 3 intentos (90ms) + margen extra
        await Future<void>.delayed(const Duration(milliseconds: 260));

        expect(ble.connectCalls.length, equals(3));
        expect(ble.startScanCalls, equals(0));
        expect(coordinator.autoReconnectAttempts, equals(3));
        expect(coordinator.isAutoReconnecting, isFalse);
        expect(
          coordinator.lastReconnectMessage,
          contains('fuera de alcance tras 3 intentos'),
        );

        // Confirmar que no dispara más intentos adicionales después de detenerse
        await Future<void>.delayed(const Duration(milliseconds: 120));
        expect(ble.connectCalls.length, equals(3));
      },
    );

    test(
      'Si el usuario solicita desconexión manual (disconnect), NO dispara reconexión automática',
      () async {
        final coordinator = TripperReconnectionCoordinator(
          bleService: ble,
          repository: repo,
          autoReconnectEnabled: true,
          backoffDelays: const [
            Duration(milliseconds: 15),
            Duration(milliseconds: 20),
            Duration(milliseconds: 25),
          ],
        );
        addTearDown(coordinator.dispose);

        await coordinator.initialize();

        // 1. Conectar primero con éxito para guardar el Tripper
        final tripper = TripperDevice.evaluate(
          id: '00:60:37:44:55:66',
          name: 'RE_DISP',
          rssi: -60,
        );
        await ble.connect(tripper);
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(ble.connectCalls.length, equals(1));

        // 2. Desconexión manual del usuario -> localDisconnectRequested == true
        await ble.disconnect();
        await Future<void>.delayed(const Duration(milliseconds: 120));

        // No debe haberse disparado ningún intento automático adicional
        expect(ble.connectCalls.length, equals(1));
        expect(coordinator.isAutoReconnecting, isFalse);
        expect(coordinator.autoReconnectAttempts, equals(0));

        // 3. Tras reconectar, una desconexión inesperada (pérdida de señal) SÍ habilita el backoff
        await ble.connect(tripper);
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(ble.connectCalls.length, equals(2));

        ble.connectResult = false;
        ble.simulateUnexpectedDisconnect();
        await Future<void>.delayed(const Duration(milliseconds: 220));

        expect(ble.connectCalls.length, equals(5)); // 2 manuales + 3 backoff
        expect(coordinator.isAutoReconnecting, isFalse);
        expect(coordinator.autoReconnectAttempts, equals(3));
      },
    );
  });

  group('UI Reconexión Rápida - Reconectar a mi Tripper (1 toque)', () {
    late _FakeReconnectBleService ble;
    late _InMemoryPairedDeviceRepository repo;

    setUp(() {
      ble = _FakeReconnectBleService();
      repo = _InMemoryPairedDeviceRepository();
    });

    tearDown(() {
      ble.dispose();
    });

    testWidgets(
      'Muestra "Reconectar a mi Tripper" solo cuando hay dispositivo guardado, Bluetooth ON y desconectado; al tocar conecta directo sin escanear',
      (tester) async {
        tester.view.physicalSize = const Size(1080, 2400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        // Caso 1: Sin dispositivo guardado -> NO se muestra botón de reconexión rápida
        await tester.pumpWidget(
          MaterialApp(
            home: TripperDiagnosticScreen(
              bleService: ble,
              pairedDeviceRepository: repo,
              autoCheckHardware: false,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Reconectar a mi Tripper'), findsNothing);

        // Caso 2: Con dispositivo guardado, Bluetooth ON y desconectado -> SÍ se muestra
        await repo.saveDevice(
          PairedTripperDevice(
            deviceId: '00:60:37:99:88:77',
            displayName: 'RE_DISP',
            isPrimary: true,
            lastConnectedAt: DateTime.now(),
          ),
        );

        await tester.pumpWidget(const SizedBox());
        await tester.pumpWidget(
          MaterialApp(
            home: TripperDiagnosticScreen(
              bleService: ble,
              pairedDeviceRepository: repo,
              autoCheckHardware: false,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Reconectar a mi Tripper'), findsOneWidget);
        expect(find.text('RE_DISP'), findsOneWidget);
        expect(find.textContaining('00:60:37:99:88:77'), findsOneWidget);

        // Al tocar el botón, conecta directamente por deviceId sin ejecutar startScan()
        await tester.ensureVisible(find.text('Reconectar a mi Tripper'));
        await tester.tap(find.text('Reconectar a mi Tripper'));
        await tester.pumpAndSettle();

        expect(ble.startScanCalls, equals(0));
        expect(ble.connectCalls.length, equals(1));
        expect(ble.connectCalls.first.id, equals('00:60:37:99:88:77'));

        // Una vez conectado, el botón de reconexión desaparece
        expect(find.text('Reconectar a mi Tripper'), findsNothing);
      },
    );

    testWidgets(
      'HomeTripperQuickReconnectSection oculta la acción si Bluetooth está apagado',
      (tester) async {
        await repo.saveDevice(
          PairedTripperDevice(
            deviceId: '00:60:37:77:66:55',
            displayName: 'RE_DISP',
            isPrimary: true,
            lastConnectedAt: DateTime.now(),
          ),
        );
        ble.bluetoothOn = false;

        final coordinator = TripperReconnectionCoordinator(
          bleService: ble,
          repository: repo,
        );
        addTearDown(coordinator.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: HomeTripperQuickReconnectSection(coordinator: coordinator),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Reconectar a mi Tripper'), findsNothing);
      },
    );
  });
}
