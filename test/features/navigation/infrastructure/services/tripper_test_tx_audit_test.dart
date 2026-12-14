import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:flutter_blue_plus_platform_interface/flutter_blue_plus_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:road_companion/features/navigation/domain/entities/tripper_connection_state.dart';
import 'package:road_companion/features/navigation/domain/entities/tripper_device.dart';
import 'package:road_companion/features/navigation/domain/services/tripper_protocol.dart';
import 'package:road_companion/features/navigation/infrastructure/services/flutter_blue_plus_tripper_service.dart';
import 'package:road_companion/features/navigation/presentation/screens/tripper_diagnostic_screen.dart';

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

  group('Auditoría de envío de señal de prueba al Tripper Pod (TEST_TX)', () {
    late FlutterBluePlusTripperService service;
    final testTripper = TripperDevice.evaluate(
      id: '00:60:37:C8:F3:AD',
      name: 'RE_DISP',
      rssi: -45,
      serviceUuids: [TripperProtocol.serviceUuid],
    );

    setUp(() {
      FlutterBluePlusTripperService.resetInstance();
      service = FlutterBluePlusTripperService();
    });

    tearDown(() async {
      try {
        await service.disconnect();
      } catch (_) {}
      FlutterBluePlusTripperService.resetInstance();
    });

    test(
      '1. Instancia singleton única: distintas llamadas a FlutterBluePlusTripperService() devuelven la misma instancia',
      () {
        final instanceA = FlutterBluePlusTripperService();
        final instanceB = FlutterBluePlusTripperService();

        expect(identical(service, instanceA), isTrue);
        expect(identical(instanceA, instanceB), isTrue);
      },
    );

    test(
      '2. Regresión causa raíz: desconexión durante pausa post-handshake (150ms) NO promueve a connected ni deja keepalive zombi',
      () async {
        final streamController =
            StreamController<BluetoothConnectionState>.broadcast();
        bool isNativeConnected = true;
        final writtenPackets = <List<int>>[];

        service.testConnectionStateStream = streamController.stream;
        service.testDeviceConnector = (bleDevice) async {
          streamController.add(BluetoothConnectionState.connected);
        };
        service.testDeviceDisconnector = (bleDevice) async {};
        service.testIsConnectedOverride = (bleDevice) => isNativeConnected;
        service.testServicesDiscoverer = (bleDevice, device) async => [
          _createMockTripperService(testTripper.id),
        ];
        service.testCharacteristicWriter =
            (bytes, {required withoutResponse}) async {
          writtenPackets.add(bytes);
          // Simular exactamente el escenario del 30/11/2026:
          // HANDSHAKE_RESUME completa WRITE_CHAR_SUCCESS, y durante la pausa de 150 ms
          // llega desconexión nativa antes de CMD_SET_TIME.
          if (bytes.length == 20 && bytes[0] == 0x21 && bytes[1] == 0x00) {
            Future.delayed(const Duration(milliseconds: 30), () {
              isNativeConnected = false;
              if (!streamController.isClosed) {
                streamController.add(BluetoothConnectionState.disconnected);
              }
            });
          }
        };

        final ok = await service.connect(testTripper);

        expect(ok, isFalse, reason: 'connect() debe abortar si la sesión cae post-handshake');
        expect(service.currentState, TripperConnectionState.disconnected);
        expect(service.currentState.isReadyForNavigation, isFalse);
        expect(service.connectedDevice, isNull);
        expect(service.isConnecting, isFalse);

        // Solo HANDSHAKE_RESUME fue escrito; CMD_SET_TIME NO debe haberse escrito
        expect(writtenPackets.length, equals(1));
        expect(writtenPackets.first[0], equals(0x21));

        // No debe haber arrancado el temporizador keepalive ni el estado falso "connected"
        expect(
          service.diagnosticLogs.any(
            (l) => l.contains('[BLE-CONNECT-POST-HANDSHAKE-ABORT]'),
          ),
          isTrue,
        );
        expect(
          service.diagnosticLogs.any(
            (l) => l.contains('[KEEPALIVE_TIMER_STARTED]'),
          ),
          isFalse,
        );

        await streamController.close();
      },
    );

    test(
      '3. Regresión: desconexión inmediata al escribir HANDSHAKE_RESUME aborta sin pasar a authenticated ni connected',
      () async {
        final streamController =
            StreamController<BluetoothConnectionState>.broadcast();
        bool isNativeConnected = true;

        service.testConnectionStateStream = streamController.stream;
        service.testDeviceConnector = (bleDevice) async {
          streamController.add(BluetoothConnectionState.connected);
        };
        service.testDeviceDisconnector = (bleDevice) async {};
        service.testIsConnectedOverride = (bleDevice) => isNativeConnected;
        service.testServicesDiscoverer = (bleDevice, device) async => [
          _createMockTripperService(testTripper.id),
        ];
        service.testCharacteristicWriter =
            (bytes, {required withoutResponse}) async {
          isNativeConnected = false;
          streamController.add(BluetoothConnectionState.disconnected);
        };

        final ok = await service.connect(testTripper);

        expect(ok, isFalse);
        expect(service.currentState, TripperConnectionState.disconnected);
        expect(service.connectedDevice, isNull);
        expect(
          service.diagnosticLogs.any(
            (l) => l.contains('¡Sesión autenticada mediante protocolo Tripper Pod!'),
          ),
          isFalse,
        );

        await streamController.close();
      },
    );

    test(
      '4. sendTestMessage() exitoso emite la secuencia completa TEST_TX_* correlacionada y escribe trama 500m recto',
      () async {
        final streamController =
            StreamController<BluetoothConnectionState>.broadcast();
        final writtenPackets = <List<int>>[];

        service.testConnectionStateStream = streamController.stream;
        service.testDeviceConnector = (bleDevice) async {
          streamController.add(BluetoothConnectionState.connected);
        };
        service.testDeviceDisconnector = (bleDevice) async {};
        service.testIsConnectedOverride = (bleDevice) => true;
        service.testServicesDiscoverer = (bleDevice, device) async => [
          _createMockTripperService(testTripper.id),
        ];
        service.testCharacteristicWriter =
            (bytes, {required withoutResponse}) async {
          writtenPackets.add(bytes);
        };

        final connected = await service.connect(testTripper);
        expect(connected, isTrue);
        expect(service.currentState, TripperConnectionState.connected);

        final sent = await service.sendTestMessage();
        expect(sent, isTrue);
        expect(service.currentState, TripperConnectionState.testMessageSent);
        expect(service.isTestManeuverActive, isTrue);

        // Verificar paquete de prueba 500m recto (0x10 0x11 0x11 0x01 0xF4 ...)
        final navPackets = writtenPackets
            .where((p) => p.length == 20 && p[0] == 0x10 && p[1] == 0x11)
            .toList();
        expect(navPackets.length, equals(1));
        expect(navPackets.first[2], equals(TripperProtocol.maneuverStraight));
        expect(navPackets.first[3], equals(0x01)); // 500 >> 8
        expect(navPackets.first[4], equals(0xF4)); // 500 & 0xFF

        // Verificar instrumentación obligatoria completa
        final logs = service.diagnosticLogs;
        final reqIdx = logs.indexWhere((l) => l.contains('[TEST_TX_REQUESTED]'));
        final valIdx = logs.indexWhere((l) => l.contains('[TEST_TX_VALIDATION]'));
        final builtIdx = logs.indexWhere((l) => l.contains('[TEST_TX_PACKET_BUILT]'));
        final enqIdx = logs.indexWhere((l) => l.contains('[TEST_TX_ENQUEUED]'));
        final invIdx = logs.indexWhere((l) => l.contains('[TEST_TX_WRITE_INVOKED]'));
        final okIdx = logs.indexWhere((l) => l.contains('[TEST_TX_WRITE_SUCCESS]'));

        expect(reqIdx, greaterThanOrEqualTo(0));
        expect(valIdx, greaterThan(reqIdx));
        expect(builtIdx, greaterThan(valIdx));
        expect(enqIdx, greaterThan(builtIdx));
        expect(invIdx, greaterThan(enqIdx));
        expect(okIdx, greaterThan(invIdx));

        // Verificar valores reales en TEST_TX_VALIDATION (sin datos sensibles)
        final valLog = logs[valIdx];
        expect(valLog, contains('internalState=connected'));
        expect(valLog, contains('isReadyForNavigation=true'));
        expect(valLog, contains('hasActiveBleDevice=true'));
        expect(valLog, contains('nativeGattConnected=true'));
        expect(valLog, contains('hasWriteCharacteristic=true'));
        expect(valLog, contains('writeCharUuid=${TripperProtocol.characteristicUuid}'));
        expect(valLog, contains('gattSessionEpoch='));
        expect(valLog, contains('serviceInstanceId=${identityHashCode(service)}'));

        // Verificar bytes en TEST_TX_PACKET_BUILT (0x10 0x11 0x09 0x01 0xF4 ...)
        final straightHex =
            TripperProtocol.maneuverStraight.toRadixString(16).toUpperCase().padLeft(2, '0');
        expect(logs[builtIdx], contains('10 11 $straightHex 01 F4'));

        await streamController.close();
      },
    );

    test(
      '5. sendTestMessage() y sendRawPacket() rechazados emiten TEST_TX_VALIDATION y TEST_TX_REJECTED con motivo exacto',
      () async {
        // Estado inconsistente simulado (estado authenticated pero sin característica ni dispositivo BLE)
        service.simulateAuthenticatedForTesting();
        expect(service.currentState.isReadyForNavigation, isTrue);

        final testOk = await service.sendTestMessage();
        expect(testOk, isFalse);

        final logs = service.diagnosticLogs;
        expect(logs.any((l) => l.contains('[TEST_TX_REQUESTED]') && l.contains('sendTestMessage')), isTrue);
        expect(
          logs.any(
            (l) =>
                l.contains('[TEST_TX_VALIDATION]') &&
                l.contains('internalState=authenticated') &&
                l.contains('isReadyForNavigation=true') &&
                l.contains('hasWriteCharacteristic=false') &&
                l.contains('hasActiveBleDevice=false') &&
                l.contains('nativeGattConnected=false'),
          ),
          isTrue,
        );
        expect(
          logs.any(
            (l) =>
                l.contains('[TEST_TX_REJECTED]') &&
                l.contains('write_characteristic_null') &&
                l.contains('active_ble_device_null'),
          ),
          isTrue,
        );
        expect(
          logs.any(
            (l) => l.contains(
              'No se puede enviar indicación de prueba: periférico no enlazado o no autenticado.',
            ),
          ),
          isTrue,
        );

        // Ahora probar sendRawPacket (ruta de CMD 0x50 y Simulador)
        final rawOk = await service.sendRawPacket(
          TripperProtocol.buildSetTimeNowPacket(),
        );
        expect(rawOk, isFalse);
        final updatedLogs = service.diagnosticLogs;
        expect(
          updatedLogs.any(
            (l) => l.contains('[TEST_TX_REQUESTED]') && l.contains('sendRawPacket'),
          ),
          isTrue,
        );
        expect(
          updatedLogs.any(
            (l) => l.contains('No se puede enviar trama: periférico no enlazado.'),
          ),
          isTrue,
        );
      },
    );

    test(
      '6. Fallo de escritura GATT durante sendTestMessage() emite TEST_TX_WRITE_FAILED y revierte isTestManeuverActive',
      () async {
        final streamController =
            StreamController<BluetoothConnectionState>.broadcast();
        bool failNextWrite = false;

        service.testConnectionStateStream = streamController.stream;
        service.testDeviceConnector = (bleDevice) async {
          streamController.add(BluetoothConnectionState.connected);
        };
        service.testDeviceDisconnector = (bleDevice) async {};
        service.testIsConnectedOverride = (bleDevice) => true;
        service.testServicesDiscoverer = (bleDevice, device) async => [
          _createMockTripperService(testTripper.id),
        ];
        service.testCharacteristicWriter =
            (bytes, {required withoutResponse}) async {
          if (failNextWrite) {
            throw Exception('GATT_WRITE_ERROR_SIMULATED');
          }
        };

        final connected = await service.connect(testTripper);
        expect(connected, isTrue);

        failNextWrite = true;
        final sent = await service.sendTestMessage();

        expect(sent, isFalse);
        expect(service.isTestManeuverActive, isFalse);
        expect(
          service.diagnosticLogs.any((l) => l.contains('[TEST_TX_WRITE_INVOKED]')),
          isTrue,
        );
        expect(
          service.diagnosticLogs.any(
            (l) =>
                l.contains('[TEST_TX_WRITE_FAILED]') &&
                l.contains('GATT_WRITE_ERROR_SIMULATED'),
          ),
          isTrue,
        );

        await streamController.close();
      },
    );

    test(
      '7. Keepalive transmite realmente PING_FW tras >= 2200 ms en sesión conectada válida',
      () async {
        final streamController =
            StreamController<BluetoothConnectionState>.broadcast();
        final writtenPackets = <List<int>>[];

        service.testConnectionStateStream = streamController.stream;
        service.testDeviceConnector = (bleDevice) async {
          streamController.add(BluetoothConnectionState.connected);
        };
        service.testDeviceDisconnector = (bleDevice) async {};
        service.testIsConnectedOverride = (bleDevice) => true;
        service.testServicesDiscoverer = (bleDevice, device) async => [
          _createMockTripperService(testTripper.id),
        ];
        service.testCharacteristicWriter =
            (bytes, {required withoutResponse}) async {
          writtenPackets.add(bytes);
        };

        final connected = await service.connect(testTripper);
        expect(connected, isTrue);

        // Esperar > 3.2 segundos para garantizar al menos un tick con delta >= 2200 ms
        await Future.delayed(const Duration(milliseconds: 3400));

        final pingPackets = writtenPackets
            .where((p) => p.length == 20 && p[0] == 0x03 && p[1] == 0x00)
            .toList();
        expect(
          pingPackets.isNotEmpty,
          isTrue,
          reason: 'Con sesión válida y característica activa, el keepalive debe emitir PING_FW',
        );
        expect(
          service.diagnosticLogs.any(
            (l) => l.contains('[KEEPALIVE_TX_START] Motivo: PING_FW reposo'),
          ),
          isTrue,
        );
        expect(
          service.diagnosticLogs.any(
            (l) => l.contains('[KEEPALIVE_TX_COMPLETE] PING_FW'),
          ),
          isTrue,
        );
        expect(service.lastKeepAliveSentTime, isNotNull);

        await streamController.close();
      },
    );

    test(
      '8. Envío manual de prueba NO se bloquea por isReadyForNavigation=false si GATT y _writeCharacteristic están activos (ej. tras Sonda GATT)',
      () async {
        final streamController =
            StreamController<BluetoothConnectionState>.broadcast();
        final writtenPackets = <List<int>>[];

        service.testConnectionStateStream = streamController.stream;
        service.testDeviceConnector = (bleDevice) async {
          streamController.add(BluetoothConnectionState.connected);
        };
        service.testDeviceDisconnector = (bleDevice) async {};
        service.testIsConnectedOverride = (bleDevice) => true;
        service.testServicesDiscoverer = (bleDevice, device) async => [
          _createMockTripperService(testTripper.id),
        ];
        service.testCharacteristicWriter =
            (bytes, {required withoutResponse}) async {
          writtenPackets.add(bytes);
        };

        // Sonda GATT deja enlace GATT y _writeCharacteristic activos, pero estado en characteristicIdentified (isReadyForNavigation == false)
        final probed = await service.probeGattOnly(testTripper);
        expect(probed, isTrue);
        expect(
          service.currentState,
          TripperConnectionState.characteristicIdentified,
        );
        expect(service.currentState.isReadyForNavigation, isFalse);

        final sent = await service.sendTestMessage();
        expect(sent, isTrue);
        expect(
          writtenPackets.any(
            (p) => p.length == 20 && p[0] == 0x10 && p[1] == 0x11,
          ),
          isTrue,
        );

        final logs = service.diagnosticLogs;
        expect(
          logs.any(
            (l) =>
                l.contains('[TEST_TX_VALIDATION]') &&
                l.contains('gattAndCharActive=true') &&
                l.contains('isReadyForNavigation=false'),
          ),
          isTrue,
        );
        expect(
          logs.any((l) => l.contains('[TEST_TX_WRITE_SUCCESS]')),
          isTrue,
        );
        expect(
          logs.any((l) => l.contains('[TEST_TX_REJECTED]')),
          isFalse,
        );

        // También sincronización de reloj (CMD 0x50)
        final clockOk = await service.sendRawPacket(
          TripperProtocol.buildSetTimeNowPacket(),
          isTestTx: true,
        );
        expect(clockOk, isTrue);
        expect(
          writtenPackets.any((p) => p.length == 20 && p[0] == 0x50),
          isTrue,
        );

        await service.disconnect();
        await streamController.close();
      },
    );

    testWidgets(
      '9. UI TripperDiagnosticScreen: botones de prueba 500m y Sincronizar reloj siempre responden y registran TEST_TX_REJECTED visibles en consola cuando BLE está inactivo',
      (tester) async {
        tester.view.physicalSize = const Size(1080, 2400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        await tester.pumpWidget(
          MaterialApp(
            home: TripperDiagnosticScreen(
              bleService: service,
              autoCheckHardware: false,
            ),
          ),
        );
        await tester.pumpAndSettle();

        final maneuverBtn = find.text(
          'Enviar maniobra prueba (500m recto con refresco 2s)',
        );
        final clockBtn = find.text('Sincronizar reloj (CMD 0x50)');

        await tester.ensureVisible(maneuverBtn);
        await tester.pumpAndSettle();
        await tester.tap(maneuverBtn);
        await tester.pumpAndSettle();

        expect(
          service.diagnosticLogs.any(
            (l) =>
                l.contains('[TEST_TX_REQUESTED]') &&
                l.contains('origin=sendTestMessage'),
          ),
          isTrue,
        );
        expect(
          service.diagnosticLogs.any(
            (l) =>
                l.contains('[TEST_TX_REJECTED]') &&
                l.contains('write_characteristic_null'),
          ),
          isTrue,
        );

        await tester.ensureVisible(clockBtn);
        await tester.pumpAndSettle();
        await tester.tap(clockBtn);
        await tester.pumpAndSettle();

        expect(
          service.diagnosticLogs.any(
            (l) =>
                l.contains('[TEST_TX_REQUESTED]') &&
                l.contains('origin=sendRawPacket'),
          ),
          isTrue,
        );

        // Desplazar hasta la consola de diagnóstico y comprobar que TEST_TX_* es visible en pantalla
        final consoleTitle = find.text('Consola de Diagnóstico en Vivo');
        await tester.ensureVisible(consoleTitle);
        await tester.pumpAndSettle();

        expect(find.textContaining('[TEST_TX_REJECTED]'), findsWidgets);
      },
    );

    testWidgets(
      '10. UI TripperDiagnosticScreen: con GATT y característica activos en characteristicIdentified, pulsar 500m y Sincronizar reloj transmite y muestra TEST_TX_WRITE_SUCCESS',
      (tester) async {
        tester.view.physicalSize = const Size(1080, 2400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final streamController =
            StreamController<BluetoothConnectionState>.broadcast();
        final writtenPackets = <List<int>>[];

        service.testConnectionStateStream = streamController.stream;
        service.testDeviceConnector = (bleDevice) async {
          streamController.add(BluetoothConnectionState.connected);
        };
        service.testDeviceDisconnector = (bleDevice) async {};
        service.testIsConnectedOverride = (bleDevice) => true;
        service.testServicesDiscoverer = (bleDevice, device) async => [
          _createMockTripperService(testTripper.id),
        ];
        service.testCharacteristicWriter =
            (bytes, {required withoutResponse}) async {
          writtenPackets.add(bytes);
        };

        await tester.runAsync(() async {
          final probed = await service.probeGattOnly(testTripper);
          expect(probed, isTrue);
        });
        expect(
          service.currentState,
          TripperConnectionState.characteristicIdentified,
        );

        await tester.pumpWidget(
          MaterialApp(
            home: TripperDiagnosticScreen(
              bleService: service,
              autoCheckHardware: false,
            ),
          ),
        );
        await tester.pumpAndSettle();

        final maneuverBtn = find.text(
          'Enviar maniobra prueba (500m recto con refresco 2s)',
        );
        await tester.ensureVisible(maneuverBtn);
        await tester.pumpAndSettle();
        await tester.tap(maneuverBtn);
        await tester.pumpAndSettle();

        final clockBtn = find.text('Sincronizar reloj (CMD 0x50)');
        await tester.ensureVisible(clockBtn);
        await tester.pumpAndSettle();
        await tester.tap(clockBtn);
        await tester.pumpAndSettle();

        expect(
          writtenPackets.any(
            (p) => p.length == 20 && p[0] == 0x10 && p[1] == 0x11,
          ),
          isTrue,
        );
        expect(
          writtenPackets.any((p) => p.length == 20 && p[0] == 0x50),
          isTrue,
        );
        expect(
          service.diagnosticLogs
              .where((l) => l.contains('[TEST_TX_WRITE_SUCCESS]'))
              .length,
          greaterThanOrEqualTo(2),
        );

        await tester.runAsync(() async {
          await service.disconnect();
          await streamController.close();
        });
        await tester.pumpAndSettle();
      },
    );
  });
}
