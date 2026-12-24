import 'dart:async';

import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:flutter_blue_plus_platform_interface/flutter_blue_plus_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:road_companion/features/navigation/domain/entities/paired_tripper_device.dart';
import 'package:road_companion/features/navigation/domain/entities/tripper_connection_state.dart';
import 'package:road_companion/features/navigation/domain/entities/tripper_device.dart';
import 'package:road_companion/features/navigation/domain/repositories/paired_device_repository.dart';
import 'package:road_companion/features/navigation/infrastructure/services/flutter_blue_plus_tripper_service.dart';
import 'package:road_companion/features/navigation/infrastructure/services/tripper_reconnection_coordinator.dart';

BluetoothService _createMockTripperService(String remoteId) {
  final devId = DeviceIdentifier(remoteId);
  return BluetoothService.fromProto(
    BmBluetoothService(
      remoteId: devId,
      serviceUuid: Guid('01ff0100-ba5e-f4ee-5ca1-eb1e5e4b1ce0'),
      primaryServiceUuid: null,
      characteristics: [
        BmBluetoothCharacteristic(
          remoteId: devId,
          primaryServiceUuid: null,
          serviceUuid: Guid('01ff0100-ba5e-f4ee-5ca1-eb1e5e4b1ce0'),
          characteristicUuid: Guid('01ff0101-ba5e-f4ee-5ca1-eb1e5e4b1ce0'),
          instanceId: 1,
          descriptors: [],
          properties: BmCharacteristicProperties(
            broadcast: false,
            read: false,
            writeWithoutResponse: true,
            write: true,
            notify: false,
            indicate: false,
            authenticatedSignedWrites: false,
            extendedProperties: false,
            notifyEncryptionRequired: false,
            indicateEncryptionRequired: false,
          ),
        ),
      ],
    ),
  );
}

class _InMemoryPairedDeviceRepo implements PairedDeviceRepository {
  PairedTripperDevice? _primary;

  _InMemoryPairedDeviceRepo(this._primary);

  @override
  Future<void> clear() async => _primary = null;

  @override
  Future<PairedTripperDevice?> getPrimaryDevice() async => _primary;

  @override
  Future<List<PairedTripperDevice>> getAll() async =>
      _primary != null ? [_primary!] : const [];

  @override
  Future<void> removeDevice(String deviceId) async {
    if (_primary?.deviceId == deviceId) _primary = null;
  }

  @override
  Future<void> saveDevice(PairedTripperDevice device) async => _primary = device;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final testTripper = TripperDevice.evaluate(
    id: '00:60:37:C8:F3:AD',
    name: 'RE_DISP',
    rssi: -62,
  );

  late FlutterBluePlusTripperService service;

  setUp(() {
    FlutterBluePlusTripperService.resetInstance();
    service = FlutterBluePlusTripperService();
    service.isLocalGattServerEnabled = false;
    service.code19AuthRetryDelay = const Duration(milliseconds: 60);
  });

  tearDown(() {
    FlutterBluePlusTripperService.resetInstance();
  });

  group('Código 19 (REMOTE_USER_TERMINATED_CONNECTION) en fase autenticacion', () {
    test(
      '1. Reintenta automáticamente 1 sola vez tras enfriamiento y completa conexión exitosa en el segundo intento',
      () async {
        final streamController =
            StreamController<BluetoothConnectionState>.broadcast();
        int connectCalls = 0;
        int disconnectCalls = 0;
        bool isNativeConnected = false;
        DisconnectReason? currentReason;
        final writtenPackets = <List<int>>[];

        service.testConnectionStateStream = streamController.stream;
        service.testDisconnectReasonOverride = (_) => currentReason;
        service.testIsConnectedOverride = (_) => isNativeConnected;
        service.testDeviceConnector = (_) async {
          connectCalls++;
          isNativeConnected = true;
          currentReason = null;
          streamController.add(BluetoothConnectionState.connected);
        };
        service.testDeviceDisconnector = (_) async {
          disconnectCalls++;
          isNativeConnected = false;
        };
        service.testServicesDiscoverer = (_, device) async => [
          _createMockTripperService(device.id),
        ];
        service.testCharacteristicWriter =
            (bytes, {required withoutResponse}) async {
          writtenPackets.add(bytes);
          // En el intento 1, 30 ms después de HANDSHAKE_RESUME (antes de CMD_SET_TIME),
          // el Tripper Pod cierra con código nativo 19.
          if (connectCalls == 1 &&
              bytes.length == 20 &&
              bytes[0] == 0x21 &&
              bytes[1] == 0x00) {
            Future.delayed(const Duration(milliseconds: 30), () {
              isNativeConnected = false;
              currentReason = DisconnectReason(
                ErrorPlatform.android,
                19,
                'REMOTE_USER_TERMINATED_CONNECTION',
              );
              if (!streamController.isClosed) {
                streamController.add(BluetoothConnectionState.disconnected);
              }
            });
          }
        };

        final sw = Stopwatch()..start();
        final ok = await service.connect(testTripper);
        sw.stop();

        expect(ok, isTrue);
        expect(connectCalls, equals(2), reason: 'Debe realizar 1 reintento automático');
        expect(disconnectCalls, greaterThanOrEqualTo(1), reason: 'Debe liberar el handle GATT antes del reintento');
        expect(sw.elapsedMilliseconds, greaterThanOrEqualTo(55));
        expect(service.currentState, equals(TripperConnectionState.connected));
        expect(service.connectedDevice?.id, equals(testTripper.id));
        expect(service.lastErrorStage, isNull);
        expect(service.lastErrorDetail, isNull);

        // Intento 1: HANDSHAKE_RESUME; Intento 2: HANDSHAKE_RESUME + CMD_SET_TIME
        expect(writtenPackets.length, greaterThanOrEqualTo(3));
        expect(
          service.diagnosticLogs.any(
            (l) => l.contains('[BLE-RETRY-CODE19]') && l.contains('intento 2 de 2'),
          ),
          isTrue,
        );
        expect(
          service.diagnosticLogs.any(
            (l) => l.contains('[BLE-RETRY-CODE19]') && l.contains('EXITOSO'),
          ),
          isTrue,
        );

        await streamController.close();
      },
    );

    test(
      '2. Si ambos intentos caen con Código 19, NO entra en bucle infinito y expone aviso accionable (~15s switch)',
      () async {
        final streamController =
            StreamController<BluetoothConnectionState>.broadcast();
        int connectCalls = 0;
        int disconnectCalls = 0;
        bool isNativeConnected = false;
        DisconnectReason? currentReason;
        final emittedErrors = <String?>[];
        final errSub = service.scanErrorStream.listen(emittedErrors.add);

        service.testConnectionStateStream = streamController.stream;
        service.testDisconnectReasonOverride = (_) => currentReason;
        service.testIsConnectedOverride = (_) => isNativeConnected;
        service.testDeviceConnector = (_) async {
          connectCalls++;
          isNativeConnected = true;
          currentReason = null;
          streamController.add(BluetoothConnectionState.connected);
        };
        service.testDeviceDisconnector = (_) async {
          disconnectCalls++;
          isNativeConnected = false;
        };
        service.testServicesDiscoverer = (_, device) async => [
          _createMockTripperService(device.id),
        ];
        service.testCharacteristicWriter =
            (bytes, {required withoutResponse}) async {
          // Tanto el intento 1 como el intento 2 caen con Código 19 tras HANDSHAKE_RESUME
          if (bytes.length == 20 && bytes[0] == 0x21 && bytes[1] == 0x00) {
            Future.delayed(const Duration(milliseconds: 25), () {
              isNativeConnected = false;
              currentReason = DisconnectReason(
                ErrorPlatform.android,
                19,
                'REMOTE_USER_TERMINATED_CONNECTION',
              );
              if (!streamController.isClosed) {
                streamController.add(BluetoothConnectionState.disconnected);
              }
            });
          }
        };

        final ok = await service.connect(testTripper);
        await Future<void>.delayed(const Duration(milliseconds: 20));

        expect(ok, isFalse);
        expect(
          connectCalls,
          equals(2),
          reason: 'Máximo 1 reintento automático (2 intentos totales, sin bucle infinito)',
        );
        expect(disconnectCalls, greaterThanOrEqualTo(2));
        expect(service.currentState, equals(TripperConnectionState.disconnected));
        expect(service.isConnecting, isFalse);
        expect(
          service.lastErrorStage,
          equals(FlutterBluePlusTripperService.code19AuthErrorStage),
        );
        expect(
          service.lastErrorDetail,
          contains('15 segundos'),
        );
        expect(
          emittedErrors.any((e) => e != null && e.contains('15 segundos')),
          isTrue,
        );
        expect(
          service.diagnosticLogs.any(
            (l) => l.contains('[BLE-RETRY-CODE19]') && l.contains('FALLIDO'),
          ),
          isTrue,
        );

        await errSub.cancel();
        await streamController.close();
      },
    );

    test(
      '3. TripperReconnectionCoordinator propaga el aviso accionable de Código 19 al usuario sin sobrescribirlo',
      () async {
        final streamController =
            StreamController<BluetoothConnectionState>.broadcast();
        bool isNativeConnected = false;
        DisconnectReason? currentReason;

        service.testConnectionStateStream = streamController.stream;
        service.testDisconnectReasonOverride = (_) => currentReason;
        service.testIsConnectedOverride = (_) => isNativeConnected;
        service.testDeviceConnector = (_) async {
          isNativeConnected = true;
          currentReason = null;
          streamController.add(BluetoothConnectionState.connected);
        };
        service.testDeviceDisconnector = (_) async {
          isNativeConnected = false;
        };
        service.testServicesDiscoverer = (_, device) async => [
          _createMockTripperService(device.id),
        ];
        service.testCharacteristicWriter =
            (bytes, {required withoutResponse}) async {
          if (bytes.length == 20 && bytes[0] == 0x21 && bytes[1] == 0x00) {
            Future.delayed(const Duration(milliseconds: 20), () {
              isNativeConnected = false;
              currentReason = DisconnectReason(
                ErrorPlatform.android,
                19,
                'REMOTE_USER_TERMINATED_CONNECTION',
              );
              if (!streamController.isClosed) {
                streamController.add(BluetoothConnectionState.disconnected);
              }
            });
          }
        };

        final repo = _InMemoryPairedDeviceRepo(
          PairedTripperDevice(
            deviceId: testTripper.id,
            displayName: 'RE_DISP',
            isPrimary: true,
            lastConnectedAt: DateTime(2026, 12, 23),
            autoReconnectEnabled: false,
          ),
        );
        final coordinator = TripperReconnectionCoordinator(
          bleService: service,
          repository: repo,
          bluetoothChecker: () async => true,
        );
        await coordinator.initialize();
        addTearDown(coordinator.dispose);

        final ok = await coordinator.reconnectPrimaryDevice();

        expect(ok, isFalse);
        expect(
          coordinator.lastReconnectMessage,
          equals(FlutterBluePlusTripperService.code19CycleSwitchGuidance),
        );
        expect(coordinator.lastReconnectMessage, contains('15 segundos'));

        await streamController.close();
      },
    );
  });
}
