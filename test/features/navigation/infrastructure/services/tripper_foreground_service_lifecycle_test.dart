import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:flutter_blue_plus_platform_interface/flutter_blue_plus_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:road_companion/features/navigation/domain/entities/tripper_connection_state.dart';
import 'package:road_companion/features/navigation/domain/entities/tripper_device.dart';
import 'package:road_companion/features/navigation/domain/services/tripper_protocol.dart';
import 'package:road_companion/features/navigation/infrastructure/services/flutter_blue_plus_tripper_service.dart';

BluetoothService _createMockTripperService(String deviceId) {
  final bmChar = BmBluetoothCharacteristic(
    remoteId: DeviceIdentifier(deviceId),
    primaryServiceUuid: null,
    serviceUuid: Guid(TripperProtocol.serviceUuid),
    characteristicUuid: Guid(TripperProtocol.characteristicUuid),
    instanceId: 1,
    descriptors: [],
    properties: BmCharacteristicProperties(
      broadcast: false,
      read: false,
      writeWithoutResponse: true,
      write: true,
      notify: true,
      indicate: false,
      authenticatedSignedWrites: false,
      extendedProperties: false,
      notifyEncryptionRequired: false,
      indicateEncryptionRequired: false,
    ),
  );

  final bmService = BmBluetoothService(
    remoteId: DeviceIdentifier(deviceId),
    primaryServiceUuid: null,
    serviceUuid: Guid(TripperProtocol.serviceUuid),
    characteristics: [bmChar],
  );

  return BluetoothService.fromProto(bmService);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const foregroundChannel = MethodChannel('es.estela/tripper_foreground_service');

  group('TripperForegroundService — Ciclo de vida BLE en segundo plano', () {
    late FlutterBluePlusTripperService service;
    late StreamController<BluetoothConnectionState> connectionStream;
    late List<String> invokedMethods;
    bool throwOnStart = false;
    bool rejectOnStart = false;

    final testDevice = TripperDevice.evaluate(
      id: '00:60:37:C8:F3:AD',
      name: 'RE_DISP',
      rssi: -42,
      serviceUuids: [TripperProtocol.serviceUuid],
    );

    setUp(() {
      FlutterBluePlusTripperService.resetInstance();
      service = FlutterBluePlusTripperService();
      service.enableForegroundServiceChannelInTests = true;
      connectionStream = StreamController<BluetoothConnectionState>.broadcast();
      invokedMethods = <String>[];
      throwOnStart = false;
      rejectOnStart = false;

      service.testConnectionStateStream = connectionStream.stream;
      service.testDeviceConnector = (bleDevice) async {
        connectionStream.add(BluetoothConnectionState.connected);
      };
      service.testDeviceDisconnector = (bleDevice) async {};
      service.testIsConnectedOverride = (bleDevice) => true;
      service.testServicesDiscoverer = (bleDevice, device) async => [
        _createMockTripperService(testDevice.id),
      ];
      service.testCharacteristicWriter = (bytes, {required withoutResponse}) async {};

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(foregroundChannel, (MethodCall call) async {
        invokedMethods.add(call.method);
        if (call.method == 'startForegroundSession') {
          if (throwOnStart) {
            throw PlatformException(
              code: 'SECURITY_ERROR',
              message: 'ForegroundServiceStartNotAllowedException',
            );
          }
          if (rejectOnStart) {
            return {'success': false, 'message': 'Sin permiso POST_NOTIFICATIONS'};
          }
          return {'success': true, 'message': 'TripperForegroundService iniciado.'};
        }
        if (call.method == 'stopForegroundSession') {
          return {'success': true, 'message': 'TripperForegroundService detenido.'};
        }
        return null;
      });
    });

    tearDown(() async {
      try {
        await service.disconnect();
      } catch (_) {}
      FlutterBluePlusTripperService.resetInstance();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(foregroundChannel, null);
      await connectionStream.close();
    });

    test(
      '1. Invoca startForegroundSession al pasar a connected y stopForegroundSession al desconectarse manualmente (idle)',
      () async {
        final connected = await service.connect(testDevice);
        await Future<void>.delayed(Duration.zero);

        expect(connected, isTrue);
        expect(service.currentState, equals(TripperConnectionState.connected));
        expect(invokedMethods, equals(['startForegroundSession']));

        // Transiciones activas (testMessageSent / stopNavigation -> authenticated)
        // no deben duplicar startForegroundSession ni detener el servicio prematuramente
        final testOk = await service.sendTestMessage();
        expect(testOk, isTrue);
        await Future<void>.delayed(Duration.zero);
        expect(invokedMethods, equals(['startForegroundSession']));

        await service.stopNavigation();
        await Future<void>.delayed(Duration.zero);
        expect(service.currentState, equals(TripperConnectionState.authenticated));
        expect(invokedMethods, equals(['startForegroundSession']));

        // Al desconectar manualmente (transición a idle), debe detener el servicio
        await service.disconnect();
        await Future<void>.delayed(Duration.zero);
        expect(service.currentState, equals(TripperConnectionState.idle));
        expect(
          invokedMethods,
          equals(['startForegroundSession', 'stopForegroundSession']),
        );
      },
    );

    test(
      '2. Invoca stopForegroundSession automáticamente ante desconexión remota (disconnected)',
      () async {
        final connected = await service.connect(testDevice);
        await Future<void>.delayed(Duration.zero);
        expect(connected, isTrue);
        expect(invokedMethods, equals(['startForegroundSession']));

        // Simular desconexión remota del Tripper Pod
        connectionStream.add(BluetoothConnectionState.disconnected);
        await Future<void>.delayed(const Duration(milliseconds: 50));

        expect(service.currentState, equals(TripperConnectionState.disconnected));
        expect(
          invokedMethods,
          equals(['startForegroundSession', 'stopForegroundSession']),
        );
      },
    );

    test(
      '3. Invoca stopForegroundSession al ejecutar dispose() con sesión activa',
      () async {
        final connected = await service.connect(testDevice);
        await Future<void>.delayed(Duration.zero);
        expect(connected, isTrue);
        expect(invokedMethods, equals(['startForegroundSession']));

        FlutterBluePlusTripperService.resetInstance();
        await Future<void>.delayed(Duration.zero);

        expect(
          invokedMethods,
          equals(['startForegroundSession', 'stopForegroundSession']),
        );
      },
    );

    test(
      '4. Excepción o rechazo al iniciar ForegroundService se captura sin afectar la conexión BLE',
      () async {
        throwOnStart = true;

        final connected = await service.connect(testDevice);
        await Future<void>.delayed(Duration.zero);

        expect(connected, isTrue);
        expect(service.currentState, equals(TripperConnectionState.connected));
        expect(service.currentState.isReadyForNavigation, isTrue);
        expect(invokedMethods, equals(['startForegroundSession']));
        expect(
          service.diagnosticLogs.any(
            (l) => l.contains('[FOREGROUND-SERVICE]') && l.contains('No se pudo iniciar'),
          ),
          isTrue,
        );
      },
    );
  });
}
