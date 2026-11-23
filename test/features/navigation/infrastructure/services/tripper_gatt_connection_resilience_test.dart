import 'dart:async';

import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:flutter_blue_plus_platform_interface/flutter_blue_plus_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:road_companion/domain/entities/maneuver_type.dart';
import 'package:road_companion/features/navigation/domain/entities/tripper_connection_state.dart';
import 'package:road_companion/features/navigation/domain/entities/tripper_device.dart';
import 'package:road_companion/features/navigation/domain/entities/tripper_maneuver_payload.dart';
import 'package:road_companion/features/navigation/domain/services/tripper_protocol.dart';
import 'package:road_companion/features/navigation/infrastructure/services/flutter_blue_plus_tripper_service.dart';

BluetoothService createMockTripperService(String deviceId) {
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

  group('Tripper GATT Connection Resilience & Intercom Coexistence Tests', () {
    late FlutterBluePlusTripperService service;
    final testTripper = TripperDevice.evaluate(
      id: '00:60:37:C8:F3:AD',
      name: 'RE_DISP',
      rssi: -37,
    );

    setUp(() {
      FlutterBluePlusTripperService.resetInstance();
      service = FlutterBluePlusTripperService();
      service.testCharacteristicWriter = (bytes, {required withoutResponse}) async {};
    });

    tearDown(() async {
      try {
        await service.disconnect();
      } catch (_) {}
      service.dispose();
      FlutterBluePlusTripperService.resetInstance();
    });

    // 1. Conexión limpia y descubrimiento exitoso
    test('1. Conexión limpia y descubrimiento exitoso de servicios', () async {
      bool connectorCalled = false;
      bool discovererCalled = false;

      service.testDeviceConnector = (bleDevice) async {
        connectorCalled = true;
      };

      service.testIsConnectedOverride = (bleDevice) => true;

      final mockService = createMockTripperService(testTripper.id);
      service.testServicesDiscoverer = (bleDevice, device) async {
        discovererCalled = true;
        return [mockService];
      };

      final result = await service.connect(testTripper);
      if (!result) {
        // ignore: avoid_print
        print('DIAGNOSTIC LOGS:\n${service.diagnosticLogs.join('\n')}');
      }

      expect(connectorCalled, isTrue);
      expect(discovererCalled, isTrue);
      expect(result, isTrue);
      expect(service.currentState, TripperConnectionState.connected);
      expect(service.connectedDevice?.id, testTripper.id);
      expect(service.isLocalGattServerEnabled, isFalse);
      expect(
        service.diagnosticLogs.any((l) => l.contains('CONEXIÓN Y SESIÓN TRIPPER POD EXITOSA')),
        isTrue,
      );
    });

    // 2. Desconexión inmediata tras conectar (verificar que discoverServices() NO se ejecuta)
    test(
      '2. Desconexión inmediata tras conectar aborta sin invocar discoverServices ni crashear con FbpErrorCode 6',
      () async {
        bool discovererInvoked = false;
        bool isConnectedState = true;

        service.testDeviceConnector = (bleDevice) async {
          isConnectedState = true;
          // Simula desconexión nativa temprana (como en el diagnóstico de Android 16)
          Future.delayed(const Duration(milliseconds: 50), () {
            isConnectedState = false;
            service.simulateDisconnectForTesting();
          });
        };

        service.testIsConnectedOverride = (bleDevice) => isConnectedState;

        service.testServicesDiscoverer = (bleDevice, device) async {
          discovererInvoked = true;
          return [];
        };

        final result = await service.connect(testTripper);

        expect(result, isFalse);
        expect(discovererInvoked, isFalse, reason: 'discoverServices() NUNCA debe ser llamado si el enlace cayó');
        expect(service.currentState, TripperConnectionState.disconnected);
        expect(
          service.diagnosticLogs.any((l) => l.contains('[BLE-CONNECT-EARLY-DISCONNECT]')),
          isTrue,
        );
      },
    );

    // 3. Desconexión tardía de sesión previa no afecta a nueva sesión (epoch tracking)
    test(
      '3. Desconexión tardía de sesión previa no afecta a nueva sesión activa (Session Guard por Epoch)',
      () {
        final initialEpoch = service.gattSessionEpoch;

        // Simula sesión A conectada
        service.simulateGattConnectedForTesting(device: testTripper);
        expect(service.currentState, TripperConnectionState.gattConnected);

        // Desconexión de sesión A y avance de epoch
        service.simulateDisconnectForTesting();
        final epochAfterDisconnect = service.gattSessionEpoch;
        expect(epochAfterDisconnect, greaterThan(initialEpoch));

        // Inicio de sesión B
        service.simulateGattConnectedForTesting(device: testTripper);
        expect(service.currentState, TripperConnectionState.gattConnected);

        // Llega callback nativo de desconexión tardío con el epoch de la sesión A
        service.simulateLateNativeCallbackForTesting(initialEpoch);

        // Verificación estricta: sesión B permanece en gattConnected
        expect(service.currentState, TripperConnectionState.gattConnected);
        expect(
          service.diagnosticLogs.any((l) => l.contains('[SESSION-GUARD]')),
          isTrue,
        );
      },
    );

    // 4. Solicitud de conexión concurrente rechazada/no duplicada
    test('4. Solicitud de conexión concurrente es rechazada de inmediato', () async {
      service.testDeviceConnector = (bleDevice) async {
        await Future.delayed(const Duration(milliseconds: 400));
      };
      service.testIsConnectedOverride = (bleDevice) => true;

      final future1 = service.connect(testTripper);
      expect(service.isConnecting, isTrue);

      final result2 = await service.connect(testTripper);
      expect(result2, isFalse, reason: 'Segunda llamada concurrente debe ser rechazada');
      expect(
        service.diagnosticLogs.any((l) => l.contains('ya existe una conexión en curso')),
        isTrue,
      );

      await service.cancelPendingConnection();
      await future1;
    });

    // 5. Detener escaneo antes de conectar no destruye conexión existente
    test('5. Detener escaneo antes de conectar no afecta conexiones existentes', () async {
      service.simulateGattConnectedForTesting(device: testTripper);
      expect(service.currentState, TripperConnectionState.gattConnected);

      await service.stopScan();

      expect(service.currentState, TripperConnectionState.gattConnected);
      expect(service.isConnecting, isFalse);
    });

    // 6. Manejo de fallo en descubrimiento de servicios
    test(
      '6. Fallo de discoverServices se captura limpiamente sin excepciones no controladas',
      () async {
        service.testDeviceConnector = (bleDevice) async {};
        service.testIsConnectedOverride = (bleDevice) => true;

        service.testServicesDiscoverer = (bleDevice, device) async {
          throw FlutterBluePlusException(
            ErrorPlatform.fbp,
            "discoverServices",
            FbpErrorCode.timeout.index,
            "GATT discovery timeout",
          );
        };

        final result = await service.connect(testTripper);

        expect(result, isFalse);
        expect(service.currentState, TripperConnectionState.error);
        expect(
          service.diagnosticLogs.any((l) => l.contains('[GATT-DISCOVERY-ERROR]')),
          isTrue,
        );
      },
    );

    // 7. Reconexión controlada tras desconexión no deseada (retry con backoff controlado)
    test(
      '7. Reconexión automática controlada tras desconexión prematura (máximo 1 reintento)',
      () async {
        int attempt = 0;

        service.testDeviceConnector = (bleDevice) async {
          attempt++;
          if (attempt == 1) {
            Future.delayed(const Duration(milliseconds: 50), () {
              service.simulateDisconnectForTesting();
            });
          }
        };

        service.testIsConnectedOverride = (bleDevice) => attempt >= 2;

        final mockService = createMockTripperService(testTripper.id);
        service.testServicesDiscoverer = (bleDevice, device) async => [mockService];

        final result = await service.connect(testTripper);

        expect(attempt, 2, reason: 'Debe haber realizado exactamente 2 intentos (1 reintento)');
        expect(result, isTrue);
        expect(service.currentState, TripperConnectionState.connected);
        expect(
          service.diagnosticLogs.any((l) => l.contains('[BLE-RETRY]')),
          isTrue,
        );
      },
    );

    // 8. Servidor GATT local y cliente GATT independientes
    test(
      '8. Servidor GATT local y cliente GATT están completamente desacoplados',
      () async {
        expect(service.isLocalGattServerEnabled, isFalse);

        service.isLocalGattServerEnabled = true;
        expect(service.isLocalGattServerEnabled, isTrue);

        expect(service.currentState, TripperConnectionState.idle);
        await service.stopLocalGattServer();
        expect(service.currentState, TripperConnectionState.idle);

        service.isLocalGattServerEnabled = false;
        service.testDeviceConnector = (bleDevice) async {};
        service.testIsConnectedOverride = (bleDevice) => true;

        final mockService = createMockTripperService(testTripper.id);
        service.testServicesDiscoverer = (bleDevice, device) async => [mockService];

        final ok = await service.connect(testTripper);
        expect(ok, isTrue);
        expect(
          service.diagnosticLogs.any((l) => l.contains('Servidor GATT local desactivado (aislamiento estricto')),
          isTrue,
        );
      },
    );

    // 9. Conexión BLE no depende del estado de audio Bluetooth clásico (LEXIN G2P)
    test(
      '9. Conexión BLE del Tripper es completamente independiente del audio Bluetooth clásico',
      () async {
        service.testDeviceConnector = (bleDevice) async {};
        service.testIsConnectedOverride = (bleDevice) => true;

        final mockService = createMockTripperService(testTripper.id);
        service.testServicesDiscoverer = (bleDevice, device) async => [mockService];

        final connected = await service.connect(testTripper);
        expect(connected, isTrue);

        expect(
          service.diagnosticLogs.any((l) => l.contains('MTU estándar fijo (sin negociación 512)')),
          isTrue,
        );
      },
    );

    // 10. Ninguna trama de navegación enviada antes de autenticación completa
    test(
      '10. Ninguna trama de navegación es enviada antes de autenticación completa',
      () async {
        final dummyPayload = TripperManeuverPayload.fromManeuver(
          type: ManeuverType.right,
          distanceMeters: 250,
          nextStreet: 'Carrera 7',
        );

        // 1. En idle
        expect(service.currentState, TripperConnectionState.idle);
        expect(service.currentState.isReadyForNavigation, isFalse);
        var sent = await service.sendManeuver(dummyPayload);
        expect(sent, isFalse);

        // 2. En connecting
        service.simulateDisconnectForTesting();
        expect(service.currentState.isReadyForNavigation, isFalse);
        sent = await service.sendManeuver(dummyPayload);
        expect(sent, isFalse);

        // 3. En gattConnected
        service.simulateGattConnectedForTesting(device: testTripper);
        expect(service.currentState, TripperConnectionState.gattConnected);
        expect(service.currentState.isReadyForNavigation, isFalse);
        sent = await service.sendManeuver(dummyPayload);
        expect(sent, isFalse);

        // 4. En servicesDiscovered
        service.simulateServicesDiscoveredForTesting(services: []);
        expect(service.currentState, TripperConnectionState.servicesDiscovered);
        expect(service.currentState.isReadyForNavigation, isFalse);
        sent = await service.sendManeuver(dummyPayload);
        expect(sent, isFalse);

        // 5. En authenticated
        service.simulateAuthenticatedForTesting();
        expect(service.currentState, TripperConnectionState.authenticated);
        expect(service.currentState.isReadyForNavigation, isTrue);
        sent = await service.sendManeuver(dummyPayload);
        expect(sent, isFalse); // False porque no hay writeCharacteristic asignada

        expect(
          service.diagnosticLogs.any((l) => l.contains('sesión Tripper Pod no autenticada')),
          isTrue,
        );
      },
    );

    // 11. Manejo de error nativo 147 (GATT_CONNECTION_TIMEOUT) con liberación de recursos y diagnóstico
    test(
      '11. Error nativo 147 (GATT_CONNECTION_TIMEOUT) registra diagnóstico objetivo sin suposiciones especulativas',
      () async {
        final weakSignalTripper = TripperDevice.evaluate(
          id: '00:60:37:C8:F3:AD',
          name: 'RE_DISP',
          rssi: -85,
        );

        int connectCalls = 0;
        service.testDeviceConnector = (bleDevice) async {
          connectCalls++;
          throw FlutterBluePlusException(
            ErrorPlatform.fbp,
            'connect',
            147,
            'GATT_CONNECTION_TIMEOUT',
          );
        };

        final ok = await service.connect(weakSignalTripper);

        expect(ok, isFalse);
        expect(connectCalls, 2, reason: 'Debe reintentar 1 vez tras timeout 147');
        expect(service.currentState, TripperConnectionState.error);
        expect(service.isConnecting, isFalse);
        expect(
          service.diagnosticLogs.any((l) => l.contains('GATT_CONNECTION_TIMEOUT')),
          isTrue,
        );
        expect(
          service.diagnosticLogs.any((l) => l.contains('HECHO OBSERVADO')),
          isTrue,
        );
        expect(
          service.diagnosticLogs.any((l) => l.contains('HIPÓTESIS 1')),
          isTrue,
        );
        // Verificar que NO contiene afirmaciones especulativas no verificadas
        expect(
          service.diagnosticLogs.any((l) => l.contains('VENTANA DE ANUNCIO CERRADA')),
          isFalse,
        );
      },
    );

    // 12. Reintento automático tras timeout 147 tiene éxito en el segundo intento
    test(
      '12. Reintento automático tras timeout 147 tiene éxito en el segundo intento',
      () async {
        int attempt = 0;
        service.testDeviceConnector = (bleDevice) async {
          attempt++;
          if (attempt == 1) {
            throw FlutterBluePlusException(
              ErrorPlatform.fbp,
              'connect',
              147,
              'GATT_CONNECTION_TIMEOUT',
            );
          }
        };

        service.testIsConnectedOverride = (bleDevice) => attempt >= 2;

        final mockService = createMockTripperService(testTripper.id);
        service.testServicesDiscoverer = (bleDevice, device) async => [mockService];

        final result = await service.connect(testTripper);

        expect(attempt, 2);
        expect(result, isTrue);
        expect(service.currentState, TripperConnectionState.connected);
        expect(
          service.diagnosticLogs.any((l) => l.contains('[BLE-RETRY] Reintentando conexión tras timeout nativo 147')),
          isTrue,
        );
      },
    );

    // 13. Cancelación voluntaria del usuario aborta la conexión inmediatamente
    test(
      '13. Cancelación voluntaria del usuario (cancelPendingConnection) aborta el enlace y regresa a idle',
      () async {
        service.testDeviceConnector = (bleDevice) async {
          await Future.delayed(const Duration(milliseconds: 300));
        };

        final futureConnect = service.connect(testTripper);
        expect(service.isConnecting, isTrue);

        await service.cancelPendingConnection();

        final result = await futureConnect;
        expect(result, isFalse);
        expect(service.currentState, TripperConnectionState.idle);
        expect(service.isConnecting, isFalse);
        expect(
          service.diagnosticLogs.any((l) => l.contains('Cancelación de conexión solicitada expresamente')),
          isTrue,
        );
      },
    );

    // =========================================================================
    // PRUEBAS OBLIGATORIAS DEL CICLO DE VIDA DE SESIONES Y SESSION-GUARD
    // =========================================================================

    // Caso A: connecting -> disconnected inicial -> connected -> discoverServices -> connected estable
    test(
      'Caso A: connecting -> disconnected inicial -> connected -> discoverServices -> connected estable',
      () async {
        final streamController = StreamController<BluetoothConnectionState>.broadcast();
        service.testConnectionStateStream = streamController.stream;

        bool discovererInvoked = false;
        service.testDeviceConnector = (bleDevice) async {
          // 1. Emite disconnected inicial (semilla de la suscripción al stream nativo de FlutterBluePlus)
          streamController.add(BluetoothConnectionState.disconnected);
          await Future.delayed(const Duration(milliseconds: 50));
          // 2. Emite connected (enlace físico establecido por Android)
          streamController.add(BluetoothConnectionState.connected);
        };

        service.testIsConnectedOverride = (bleDevice) => true;

        final mockService = createMockTripperService(testTripper.id);
        service.testServicesDiscoverer = (bleDevice, device) async {
          discovererInvoked = true;
          return [mockService];
        };

        final result = await service.connect(testTripper);

        expect(result, isTrue, reason: 'El disconnected inicial NO debe invalidar la sesión');
        expect(discovererInvoked, isTrue, reason: 'discoverServices debe ejecutarse tras el connected');
        expect(service.currentState, TripperConnectionState.connected);
        expect(
          service.diagnosticLogs.any((l) => l.contains('Estado inicial/transitorio "disconnected" recibido durante fase de enlace')),
          isTrue,
        );
        expect(
          service.diagnosticLogs.any((l) => l.contains('Enlace físico establecido para intento')),
          isTrue,
        );
        expect(
          service.diagnosticLogs.any((l) => l.contains('Conexión cancelada tras enlace')),
          isFalse,
        );

        await streamController.close();
      },
    );

    // Caso B: connecting -> disconnected terminal -> connected tardío de sesión anterior
    test(
      'Caso B: connecting -> disconnected terminal -> connected tardío de sesión anterior',
      () async {
        service.testDeviceConnector = (bleDevice) async {
          throw FlutterBluePlusException(
            ErrorPlatform.fbp,
            'connect',
            133,
            'GATT_ERROR',
          );
        };

        final initialEpoch = service.gattSessionEpoch;
        final result = await service.connect(testTripper);
        expect(result, isFalse);
        expect(service.currentState, TripperConnectionState.error);

        final failedEpoch = service.gattSessionEpoch;
        expect(failedEpoch, greaterThan(initialEpoch));

        // Llega un connected tardío con el epoch previo de la sesión fallida
        service.simulateLateNativeCallbackForTesting(initialEpoch);

        // Permanece en error y SESSION-GUARD descarta el evento tardío
        expect(service.currentState, TripperConnectionState.error);
        expect(
          service.diagnosticLogs.any((l) => l.contains('[SESSION-GUARD] Callback nativo tardío de sesión previa')),
          isTrue,
        );
      },
    );

    // Caso C: connecting sesión 1 -> cancelación explícita -> connecting sesión 2 -> callback tardío de sesión 1 -> connected sesión 2
    test(
      'Caso C: connecting sesión 1 -> cancelación explícita -> connecting sesión 2 -> callback tardío de sesión 1 -> connected sesión 2',
      () async {
        final streamController1 = StreamController<BluetoothConnectionState>.broadcast();
        final streamController2 = StreamController<BluetoothConnectionState>.broadcast();

        service.testConnectionStateStream = streamController1.stream;
        service.testDeviceConnector = (bleDevice) async {
          await Future.delayed(const Duration(milliseconds: 300));
        };

        // Inicia sesión 1
        final future1 = service.connect(testTripper);
        expect(service.isConnecting, isTrue);
        final epochSession1 = service.gattSessionEpoch;

        // Cancelación explícita de sesión 1
        await service.cancelPendingConnection();
        final result1 = await future1;
        expect(result1, isFalse);
        expect(service.currentState, TripperConnectionState.idle);

        // Inicia sesión 2
        service.testConnectionStateStream = streamController2.stream;
        service.testDeviceConnector = (bleDevice) async {
          // Llega callback tardío de sesión 1 con su epoch anterior
          service.simulateLateNativeCallbackForTesting(epochSession1);
          await Future.delayed(const Duration(milliseconds: 50));
          // Luego llega connected legítimo de sesión 2
          streamController2.add(BluetoothConnectionState.connected);
        };

        service.testIsConnectedOverride = (bleDevice) => true;
        final mockService = createMockTripperService(testTripper.id);
        service.testServicesDiscoverer = (bleDevice, device) async => [mockService];

        final result2 = await service.connect(testTripper);
        expect(result2, isTrue);
        expect(service.currentState, TripperConnectionState.connected);
        expect(
          service.diagnosticLogs.any((l) => l.contains('[SESSION-GUARD] Callback nativo tardío de sesión previa')),
          isTrue,
        );

        await streamController1.close();
        await streamController2.close();
      },
    );

    // Caso D: connecting -> timeout -> reintento -> connected del nuevo intento
    test(
      'Caso D: connecting -> timeout -> reintento -> connected del nuevo intento',
      () async {
        int attempt = 0;
        service.testDeviceConnector = (bleDevice) async {
          attempt++;
          if (attempt == 1) {
            throw FlutterBluePlusException(
              ErrorPlatform.fbp,
              'connect',
              147,
              'GATT_CONNECTION_TIMEOUT',
            );
          }
        };

        service.testIsConnectedOverride = (bleDevice) => attempt >= 2;
        final mockService = createMockTripperService(testTripper.id);
        service.testServicesDiscoverer = (bleDevice, device) async => [mockService];

        final result = await service.connect(testTripper);

        expect(attempt, 2, reason: 'Debe haber reintentado tras timeout 147');
        expect(result, isTrue);
        expect(service.currentState, TripperConnectionState.connected);
        expect(
          service.diagnosticLogs.any((l) => l.contains('[BLE-RETRY] Reintentando conexión tras timeout nativo 147')),
          isTrue,
        );
      },
    );

    // Caso E: connecting -> connected -> disconnect real -> reconexión
    test(
      'Caso E: connecting -> connected -> disconnect real -> reconexión',
      () async {
        final streamController = StreamController<BluetoothConnectionState>.broadcast();
        service.testConnectionStateStream = streamController.stream;

        bool isPhysicallyConnected = true;
        service.testDeviceConnector = (bleDevice) async {
          streamController.add(BluetoothConnectionState.connected);
        };
        service.testIsConnectedOverride = (bleDevice) => isPhysicallyConnected;
        final mockService = createMockTripperService(testTripper.id);
        service.testServicesDiscoverer = (bleDevice, device) async => [mockService];

        // 1. Conexión inicial exitosa
        final ok1 = await service.connect(testTripper);
        expect(ok1, isTrue);
        expect(service.currentState, TripperConnectionState.connected);
        final epoch1 = service.gattSessionEpoch;

        // 2. Disconnect real
        isPhysicallyConnected = false;
        streamController.add(BluetoothConnectionState.disconnected);
        await Future.delayed(const Duration(milliseconds: 50));

        expect(service.currentState, TripperConnectionState.disconnected);
        expect(service.gattSessionEpoch, greaterThan(epoch1));
        expect(
          service.diagnosticLogs.any((l) => l.contains('[BLE-DISCONNECT-EVENT: REMOTE_PEER_OR_STACK]')),
          isTrue,
        );

        // 3. Reconexión exitosa
        isPhysicallyConnected = true;
        final ok2 = await service.connect(testTripper);
        expect(ok2, isTrue);
        expect(service.currentState, TripperConnectionState.connected);

        await streamController.close();
      },
    );

    // =========================================================================
    // PRUEBAS DE TRANSICIÓN POST-DISCOVERY Y CÓDIGO 19 (REMOTE_USER_TERMINATED)
    // =========================================================================

    // 14. Transición post-discovery captura desconexión remota código 19 sin crasheos
    test(
      '14. Transición post-discovery captura desconexión remota con código 19 (REMOTE_USER_TERMINATED_CONNECTION)',
      () async {
        final streamController = StreamController<BluetoothConnectionState>.broadcast();
        service.testConnectionStateStream = streamController.stream;

        bool isConnected = true;
        service.testDeviceConnector = (bleDevice) async {
          streamController.add(BluetoothConnectionState.connected);
        };
        service.testIsConnectedOverride = (bleDevice) => isConnected;

        final mockService = createMockTripperService(testTripper.id);
        service.testServicesDiscoverer = (bleDevice, device) async {
          // Inmediatamente después del descubrimiento de servicios, el periférico termina la conexión (código 19)
          isConnected = false;
          streamController.add(BluetoothConnectionState.disconnected);
          return [mockService];
        };

        final ok = await service.connect(testTripper);

        expect(ok, isFalse, reason: 'La desconexión antes del handshake debe reportar false');
        expect(service.currentState, TripperConnectionState.disconnected);
        expect(service.isConnecting, isFalse);
        expect(
          service.diagnosticLogs.any((l) => l.contains('descubriendo_servicios') || l.contains('identificando_caracteristica') || l.contains('autenticacion')),
          isTrue,
        );
      },
    );

    // 15. Flujo de prueba mínima aislada (probeGattOnly) descubre e identifica característica sin emitir tráfico
    test(
      '15. Prueba mínima aislada (probeGattOnly) identifica característica NXP sin emitir tramas de protocolo',
      () async {
        service.testDeviceConnector = (bleDevice) async {};
        service.testIsConnectedOverride = (bleDevice) => true;

        final mockService = createMockTripperService(testTripper.id);
        service.testServicesDiscoverer = (bleDevice, device) async => [mockService];

        final ok = await service.probeGattOnly(testTripper);

        expect(ok, isTrue);
        expect(service.currentState, TripperConnectionState.characteristicIdentified);
        expect(service.discoveredGattServices.isNotEmpty, isTrue);
        expect(
          service.diagnosticLogs.any((l) => l.contains('SONDA GATT AISLADA EXITOSA (SIN TRÁFICO NI HANDSHAKE)')),
          isTrue,
        );
        expect(
          service.diagnosticLogs.any((l) => l.contains('HANDSHAKE_RESUME')),
          isFalse,
          reason: 'En modo sonda aislada NO debe enviarse ninguna trama de handshake',
        );
      },
    );

    // 16. Desconexión temprana durante pausa de estabilización (350ms) libera el handle GATT nativo antes del reintento
    test(
      '16. Desconexión temprana durante pausa de estabilización (350ms) libera el handle GATT nativo antes del reintento',
      () async {
        int attempt = 0;
        final streamController = StreamController<BluetoothConnectionState>.broadcast();
        service.testConnectionStateStream = streamController.stream;

        service.testDeviceConnector = (bleDevice) async {
          attempt++;
          streamController.add(BluetoothConnectionState.connected);
        };

        // En el intento 1:
        // - Primer chequeo (inmediato tras connect): true (enlace físico establecido)
        // - Segundo chequeo (tras pausa de 350ms): false (desconexión temprana código 19)
        // En el intento 2: permanece conectado
        int isConnectedCheckCount = 0;
        service.testIsConnectedOverride = (bleDevice) {
          isConnectedCheckCount++;
          if (attempt == 1) {
            if (isConnectedCheckCount == 1) return true;
            return false;
          }
          return true;
        };

        final mockService = createMockTripperService(testTripper.id);
        service.testServicesDiscoverer = (bleDevice, device) async => [mockService];

        final ok = await service.connect(testTripper);

        expect(attempt, 2, reason: 'Debe haber ejecutado un reintento limpio tras la desconexión temprana');
        expect(ok, isTrue);
        expect(service.currentState, TripperConnectionState.connected);
        expect(
          service.diagnosticLogs.any((l) => l.contains('[BLE-CLEANUP] Handle GATT nativo liberado formalmente tras desconexión temprana')),
          isTrue,
          reason: 'Debe liberar explícitamente el handle GATT nativo de Fluoride antes de reintentar para prevenir código 147',
        );
        expect(
          service.diagnosticLogs.any((l) => l.contains('[BLE-RETRY] Intentando reconexión limpia en 600ms')),
          isTrue,
        );

        await streamController.close();
      },
    );

    // 17. Telemetría de conexión y observación de estado de bonding/seguridad
    test(
      '17. Telemetría de conexión BLE y observación de eventos de bonding sin forzar emparejamiento',
      () async {
        final streamController = StreamController<BluetoothConnectionState>.broadcast();
        final bondStreamController = StreamController<BluetoothBondState>.broadcast();
        service.testConnectionStateStream = streamController.stream;
        service.testBondStateStream = bondStreamController.stream;
        service.testBondStateOverride = (bleDevice) => BluetoothBondState.none;

        service.testDeviceConnector = (bleDevice) async {
          streamController.add(BluetoothConnectionState.connected);
          bondStreamController.add(BluetoothBondState.bonding);
        };
        service.testIsConnectedOverride = (bleDevice) => true;

        final mockService = createMockTripperService(testTripper.id);
        service.testServicesDiscoverer = (bleDevice, device) async => [mockService];

        final ok = await service.connect(testTripper);

        expect(ok, isTrue);
        expect(service.currentState, TripperConnectionState.connected);

        // Verificar telemetría requerida durante el ciclo de vida de conexión:
        // 1. Conexión GATT establecida y tiempos de espera de estabilización
        expect(
          service.diagnosticLogs.any((l) => l.contains('[BLE-TELEMETRY: GATT_CONNECTED]')),
          isTrue,
          reason: 'Debe emitir marcador de telemetría GATT_CONNECTED',
        );
        expect(
          service.diagnosticLogs.any((l) => l.contains('[BLE-TELEMETRY: STABILIZATION_WAIT_START]')),
          isTrue,
          reason: 'Debe emitir marcador de inicio de espera de estabilización',
        );
        expect(
          service.diagnosticLogs.any((l) => l.contains('[BLE-TELEMETRY: STABILIZATION_WAIT_END]')),
          isTrue,
          reason: 'Debe emitir marcador de fin de espera de estabilización',
        );
        // 2. Descubrimiento de servicios (inicio y fin)
        expect(
          service.diagnosticLogs.any((l) => l.contains('[BLE-TELEMETRY: DISCOVERY_START]')),
          isTrue,
          reason: 'Debe emitir marcador de inicio de descubrimiento',
        );
        expect(
          service.diagnosticLogs.any((l) => l.contains('[BLE-TELEMETRY: DISCOVERY_END]')),
          isTrue,
          reason: 'Debe emitir marcador de fin de descubrimiento',
        );
        expect(
          service.diagnosticLogs.any((l) => l.contains('[BLE-TELEMETRY: SERVICES_DISCOVERED]')),
          isTrue,
          reason: 'Debe emitir marcador de telemetría SERVICES_DISCOVERED',
        );
        // 3. Identificación de característica
        expect(
          service.diagnosticLogs.any((l) => l.contains('[BLE-TELEMETRY: CHAR_IDENTIFIED]')),
          isTrue,
          reason: 'Debe emitir marcador de telemetría CHAR_IDENTIFIED',
        );
        // 4. Estado de bonding pre y post-discovery
        expect(
          service.diagnosticLogs.any((l) => l.contains('[BLE-TELEMETRY: BOND_STATE]')),
          isTrue,
          reason: 'Debe emitir marcador de telemetría BOND_STATE',
        );
        expect(
          service.diagnosticLogs.any((l) => l.contains('[BLE-TELEMETRY: BOND_STATE_POST_DISCOVERY]')),
          isTrue,
          reason: 'Debe emitir marcador de telemetría BOND_STATE_POST_DISCOVERY',
        );
        // 5. Solicitudes de seguridad / eventos
        expect(
          service.diagnosticLogs.any((l) => l.contains('[BLE-TELEMETRY: SECURITY_EVENT]')),
          isTrue,
          reason: 'Debe emitir marcador de telemetría SECURITY_EVENT',
        );
        // 6. Primer paquete transmitido de inmediato tras identificar característica (Prueba BLE B)
        expect(
          service.diagnosticLogs.any((l) => l.contains('[BLE-TELEMETRY: FIRST_PACKET_TX]')),
          isTrue,
          reason: 'Debe emitir marcador de telemetría FIRST_PACKET_TX',
        );
        expect(
          service.diagnosticLogs.any((l) => l.contains('[BLE-TELEMETRY: WRITE_CHAR_INVOKED]')),
          isTrue,
          reason: 'Debe emitir marcador de invocación de escritura en la característica',
        );
        expect(
          service.diagnosticLogs.any((l) => l.contains('[BLE-TELEMETRY: WRITE_CHAR_SUCCESS]')),
          isTrue,
          reason: 'Debe emitir marcador de éxito en la escritura de la característica',
        );

        // Desconexión para verificar telemetría de desconexión nativa
        streamController.add(BluetoothConnectionState.disconnected);
        await Future.delayed(const Duration(milliseconds: 50));

        // 7. Desconexión nativa y código de estado
        expect(
          service.diagnosticLogs.any((l) => l.contains('[BLE-TELEMETRY: DISCONNECTED]')),
          isTrue,
          reason: 'Debe emitir marcador de telemetría DISCONNECTED',
        );

        await streamController.close();
        await bondStreamController.close();
      },
    );

    // 18. Prueba BLE B: Desconexión posterior a la identificación de característica aborta handshake sin escrituras huérfanas
    test(
      '18. Prueba BLE B: Desconexión tras identificar característica aborta transmisión del handshake de forma segura',
      () async {
        final streamController = StreamController<BluetoothConnectionState>.broadcast();
        service.testConnectionStateStream = streamController.stream;

        bool isConnected = true;
        service.testDeviceConnector = (bleDevice) async {
          streamController.add(BluetoothConnectionState.connected);
        };
        service.testIsConnectedOverride = (bleDevice) => isConnected;

        List<int>? capturedBytes;
        bool? capturedWithoutResponse;
        service.testCharacteristicWriter = (bytes, {required withoutResponse}) async {
          capturedBytes = bytes;
          capturedWithoutResponse = withoutResponse;
        };

        final mockService = createMockTripperService(testTripper.id);
        service.testServicesDiscoverer = (bleDevice, device) async {
          // Desconectar inmediatamente después del descubrimiento
          isConnected = false;
          streamController.add(BluetoothConnectionState.disconnected);
          return [mockService];
        };

        final ok = await service.connect(testTripper);

        expect(ok, isFalse);
        expect(service.currentState, TripperConnectionState.disconnected);
        expect(
          capturedBytes,
          isNull,
          reason: 'No debe transmitirse ninguna trama si el enlace se pierde tras identificar servicios',
        );
        expect(capturedWithoutResponse, isNull);
        expect(
          service.diagnosticLogs.any((l) => l.contains('fallo previo al handshake') || l.contains('abort en descubrimiento')),
          isTrue,
        );

        await streamController.close();
      },
    );
  });
}
