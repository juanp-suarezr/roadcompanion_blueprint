import 'dart:async';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:flutter_blue_plus_platform_interface/flutter_blue_plus_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:road_companion/features/bridge/domain/entities/bridge_source_type.dart';
import 'package:road_companion/features/bridge/infrastructure/services/bridge_native_channel.dart';
import 'package:road_companion/features/bridge/infrastructure/services/bridge_navigation_source.dart';
import 'package:road_companion/features/navigation/domain/entities/tripper_connection_state.dart';
import 'package:road_companion/features/navigation/domain/entities/tripper_device.dart';
import 'package:road_companion/features/navigation/domain/services/auto_navigation_source_arbiter.dart';
import 'package:road_companion/features/navigation/domain/services/navigation_diagnostic_logger.dart';
import 'package:road_companion/features/navigation/domain/services/tripper_protocol.dart';
import 'package:road_companion/features/navigation/infrastructure/services/flutter_blue_plus_tripper_service.dart';
import 'package:road_companion/features/navigation/infrastructure/services/navigation_instruction_bridge.dart';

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

  group('Auditoría de Integración Google Maps → Tripper Pod (11 Etapas)', () {
    late FlutterBluePlusTripperService bleService;
    late BridgeNavigationSource navSource;
    late NavigationInstructionBridge bridge;
    late StreamController<BridgeNotificationEvent> notificationStreamCtrl;
    late AutoNavigationSourceArbiter arbiter;

    final testDevice = const TripperDevice(
      name: 'RE_DISP',
      id: '00:60:37:C8:F3:AD',
      rssi: -45,
      serviceUuids: ['01ff0100-ba5e-f4ee-5ca1-eb1e5e4b1ce0'],
      isTripperCandidate: true,
      confidenceLevel: 'Alta',
      technicalEvidence: 'Dispositivo verificado en prueba',
    );

    setUp(() {
      NavigationDiagnosticLogger.clearPipelineEntries();
      NavigationDiagnosticLogger.isEnabled = true;

      arbiter = AutoNavigationSourceArbiter(
        stalenessTimeout: const Duration(seconds: 45),
      );
      AutoNavigationSourceArbiter.setMockInstance(arbiter);

      notificationStreamCtrl = StreamController<BridgeNotificationEvent>.broadcast();
      final mockNativeChannel = BridgeNativeChannel(
        eventChannel: null,
      );

      bleService = FlutterBluePlusTripperService();
      bleService.clearDiscoveredDevices();
      bleService.clearDiagnosticLogs();

      navSource = BridgeNavigationSource(
        nativeChannel: mockNativeChannel,
        arbiter: arbiter,
      );

      bridge = NavigationInstructionBridge(
        navigationSource: navSource,
        bleService: bleService,
      );
    });

    tearDown(() {
      bridge.dispose();
      navSource.dispose();
      notificationStreamCtrl.close();
      AutoNavigationSourceArbiter.setMockInstance(null);
    });

    test(
      'Etapas 1 a 10: Notificación válida de Google Maps atraviesa las 10 etapas exitosamente hasta el hardware BLE',
      () async {
        final streamController = StreamController<BluetoothConnectionState>.broadcast();
        bleService.testConnectionStateStream = streamController.stream;
        bleService.testDeviceConnector = (bleDevice) async {
          streamController.add(BluetoothConnectionState.connected);
        };
        bleService.testIsConnectedOverride = (bleDevice) => true;

        List<int>? writtenBytes;
        bleService.testCharacteristicWriter = (bytes, {required withoutResponse}) async {
          writtenBytes = bytes;
        };

        final mockService = createMockTripperService(testDevice.id);
        bleService.testServicesDiscoverer = (bleDevice, device) async => [mockService];

        final connected = await bleService.connect(testDevice);
        expect(connected, isTrue);
        expect(bleService.currentState, TripperConnectionState.connected);

        bridge.start();

        // Emitir notificación realista de Google Maps en español
        final now = DateTime.now();
        final event = BridgeNotificationEvent(
          source: BridgeSourceType.googleMaps,
          title: 'Gira a la derecha en 200 m',
          text: 'por Carrera 7',
          timestamp: now,
          notificationKey: '0|com.google.android.apps.maps|100',
        );

        navSource.processNotificationEvent(event);

        // Esperar que la instrucción fluya por el pipeline reactivo y la cola FIFO
        await Future.delayed(const Duration(milliseconds: 100));

        final entries = NavigationDiagnosticLogger.getCorrelatedEntries();

        // 1. EXTERNAL_INSTRUCTION_RECEIVED
        expect(
          entries.any((e) => e.step == CorrelatedBridgeTraceStep.externalInstructionReceived),
          isTrue,
          reason: 'Debe emitir EXTERNAL_INSTRUCTION_RECEIVED',
        );

        // 2. EXTERNAL_INSTRUCTION_PARSED
        expect(
          entries.any((e) => e.step == CorrelatedBridgeTraceStep.externalInstructionParsed),
          isTrue,
          reason: 'Debe emitir EXTERNAL_INSTRUCTION_PARSED',
        );

        // 3. SOURCE_ARBITER_SELECTED
        expect(
          entries.any((e) => e.step == CorrelatedBridgeTraceStep.sourceArbiterSelected),
          isTrue,
          reason: 'Debe emitir SOURCE_ARBITER_SELECTED',
        );

        // 4. NAVIGATION_INSTRUCTION_PUBLISHED
        expect(
          entries.any((e) => e.step == CorrelatedBridgeTraceStep.navigationInstructionPublished),
          isTrue,
          reason: 'Debe emitir NAVIGATION_INSTRUCTION_PUBLISHED',
        );

        // 5. TRIPPER_MAPPING_STARTED
        expect(
          entries.any((e) => e.step == CorrelatedBridgeTraceStep.tripperMappingStarted),
          isTrue,
          reason: 'Debe emitir TRIPPER_MAPPING_STARTED',
        );

        // 6. TRIPPER_PACKET_BUILT
        expect(
          entries.any((e) => e.step == CorrelatedBridgeTraceStep.tripperPacketBuilt),
          isTrue,
          reason: 'Debe emitir TRIPPER_PACKET_BUILT',
        );

        // 7. NAV_PACKET_ENQUEUED
        expect(
          entries.any((e) => e.step == CorrelatedBridgeTraceStep.navPacketEnqueued),
          isTrue,
          reason: 'Debe emitir NAV_PACKET_ENQUEUED',
        );

        // 8. NAV_PACKET_DEQUEUED
        expect(
          entries.any((e) => e.step == CorrelatedBridgeTraceStep.navPacketDequeued),
          isTrue,
          reason: 'Debe emitir NAV_PACKET_DEQUEUED',
        );

        // 9. NAV_WRITE_INVOKED
        expect(
          entries.any((e) => e.step == CorrelatedBridgeTraceStep.navWriteInvoked),
          isTrue,
          reason: 'Debe emitir NAV_WRITE_INVOKED',
        );

        // 10. NAV_WRITE_SUCCESS
        expect(
          entries.any((e) => e.step == CorrelatedBridgeTraceStep.navWriteSuccess),
          isTrue,
          reason: 'Debe emitir NAV_WRITE_SUCCESS',
        );

        // Verificar trama física de 20 bytes transmitida
        expect(writtenBytes, isNotNull);
        expect(writtenBytes!.length, 20);
        expect(writtenBytes![0], 0x10);
        expect(writtenBytes![1], 0x11);
        expect(writtenBytes![2], TripperProtocol.maneuverTurnRight); // 0x15

        // Verificar que el servicio BLE retiene la última trama enviada
        expect(bleService.lastNavPacketSentHex, isNotNull);
        expect(bleService.lastNavPacketSentTime, isNotNull);

        await streamController.close();
      },
    );

    test(
      'Etapa 11: NAV_PACKET_REJECTED emitido con motivo exacto cuando notificación es incompatible',
      () async {
        bridge.start();

        final now = DateTime.now();
        // Notificación genérica sin distancia ni giro
        final event = BridgeNotificationEvent(
          source: BridgeSourceType.googleMaps,
          title: 'Google Maps',
          text: 'En ejecución. Toca para abrir.',
          timestamp: now,
          notificationKey: '0|com.google.android.apps.maps|101',
        );

        navSource.processNotificationEvent(event);
        await Future.delayed(const Duration(milliseconds: 50));

        final entries = NavigationDiagnosticLogger.getCorrelatedEntries();

        // 11. NAV_PACKET_REJECTED
        final rejected = entries.where((e) => e.step == CorrelatedBridgeTraceStep.navPacketRejected);
        expect(
          rejected.isNotEmpty,
          isTrue,
          reason: 'Debe emitir NAV_PACKET_REJECTED para notificación sin maniobra',
        );
        expect(
          rejected.any((e) => e.rejectionReason != null && e.rejectionReason!.isNotEmpty),
          isTrue,
          reason: 'Debe detallar la causa exacta del rechazo',
        );
      },
    );

    test(
      'Recuperación de canal GATT: tras timeout transitorio, canal se descompromete y transmite nuevas tramas',
      () async {
        final streamController = StreamController<BluetoothConnectionState>.broadcast();
        bleService.testConnectionStateStream = streamController.stream;
        bleService.testDeviceConnector = (bleDevice) async {
          streamController.add(BluetoothConnectionState.connected);
        };
        bleService.testIsConnectedOverride = (bleDevice) => true;

        List<int>? written;
        bleService.testCharacteristicWriter = (bytes, {required withoutResponse}) async {
          written = bytes;
        };

        final mockService = createMockTripperService(testDevice.id);
        bleService.testServicesDiscoverer = (bleDevice, device) async => [mockService];

        final connected = await bleService.connect(testDevice);
        expect(connected, isTrue);

        // Simular canal transitoriamente marcado como comprometido pero con operación ya completada (no in flight)
        bleService.setGattCompromisedForTesting(true);
        bleService.setNativeWriteInFlightForTesting(false);

        bridge.start();

        final event = BridgeNotificationEvent(
          source: BridgeSourceType.googleMaps,
          title: 'Gira a la izquierda en 100 m',
          text: 'por Avenida Santander',
          timestamp: DateTime.now(),
          notificationKey: '0|com.google.android.apps.maps|102',
        );

        navSource.processNotificationEvent(event);
        await Future.delayed(const Duration(milliseconds: 100));

        expect(
          bleService.isGattBusyOrCompromised,
          isFalse,
          reason: 'El canal debe recuperarse automáticamente cuando no hay escrituras en vuelo',
        );
        expect(written, isNotNull);
        expect(written![2], TripperProtocol.maneuverTurnLeft); // 0x14

        await streamController.close();
      },
    );

    test(
      'Preservación de servicios GATT: tras desconexión, exportFullDiagnosticReport() conserva servicios descubiertos',
      () async {
        final streamController = StreamController<BluetoothConnectionState>.broadcast();
        bleService.testConnectionStateStream = streamController.stream;
        bleService.testDeviceConnector = (bleDevice) async {
          streamController.add(BluetoothConnectionState.connected);
        };
        bleService.testIsConnectedOverride = (bleDevice) => true;
        bleService.testCharacteristicWriter = (bytes, {required withoutResponse}) async {};

        final mockService = createMockTripperService(testDevice.id);
        bleService.testServicesDiscoverer = (bleDevice, device) async => [mockService];

        final connected = await bleService.connect(testDevice);
        expect(connected, isTrue);
        expect(bleService.discoveredGattServices.isNotEmpty, isTrue);

        // Simular desconexión
        await bleService.disconnect();

        // Verificar que el reporte retiene los servicios descubiertos en la sesión
        final report = bleService.exportFullDiagnosticReport();
        expect(
          report.contains('Servicios GATT descubiertos (0)'),
          isFalse,
          reason: 'El reporte no debe perder los servicios descubiertos tras desconexión',
        );
        expect(
          report.contains(TripperProtocol.serviceUuid),
          isTrue,
        );
        expect(
          bleService.discoveredGattServices.isNotEmpty,
          isTrue,
        );

        await streamController.close();
      },
    );
  });
}
