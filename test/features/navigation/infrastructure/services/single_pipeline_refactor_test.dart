import 'dart:async';
import 'package:flutter/services.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:flutter_blue_plus_platform_interface/flutter_blue_plus_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:road_companion/features/bridge/domain/entities/bridge_source_type.dart';
import 'package:road_companion/features/bridge/infrastructure/services/bridge_native_channel.dart';
import 'package:road_companion/features/bridge/infrastructure/services/bridge_navigation_source.dart';
import 'package:road_companion/features/bridge/presentation/state/bridge_diagnostic_controller.dart';
import 'package:road_companion/features/navigation/domain/entities/tripper_connection_state.dart';
import 'package:road_companion/features/navigation/domain/entities/tripper_device.dart';
import 'package:road_companion/features/navigation/domain/services/auto_navigation_source_arbiter.dart';
import 'package:road_companion/features/navigation/domain/services/navigation_diagnostic_logger.dart';
import 'package:road_companion/features/navigation/domain/services/tripper_protocol.dart';
import 'package:road_companion/features/navigation/infrastructure/services/flutter_blue_plus_tripper_service.dart';
import 'package:road_companion/features/navigation/infrastructure/services/navigation_instruction_bridge.dart';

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

class _MockEventChannel extends EventChannel {
  final Stream<dynamic> _stream;
  const _MockEventChannel(this._stream) : super('test_event_channel');

  @override
  Stream<dynamic> receiveBroadcastStream([dynamic arguments]) => _stream;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late FlutterBluePlusTripperService bleService;
  late AutoNavigationSourceArbiter arbiter;
  late StreamController<BluetoothConnectionState> bleStateController;
  final testDevice = TripperDevice.evaluate(
    id: '00:60:37:C8:F3:AD',
    name: 'RE_DISP',
    rssi: -45,
    serviceUuids: ['01ff0100-ba5e-f4ee-5ca1-eb1e5e4b1ce0'],
  );

  setUp(() {
    AutoNavigationSourceArbiter.instance.reset();
    NavigationDiagnosticLogger.clearPipelineEntries();
    FlutterBluePlusTripperService.resetInstance();
    NavigationInstructionBridge.setMockInstance(null);
    BridgeNavigationSource.setMockInstance(null);

    arbiter = AutoNavigationSourceArbiter();
    bleService = FlutterBluePlusTripperService();
    bleStateController = StreamController<BluetoothConnectionState>.broadcast();
    bleService.testConnectionStateStream = bleStateController.stream;
    bleService.testDeviceConnector = (bleDevice) async {
      bleStateController.add(BluetoothConnectionState.connected);
    };
    bleService.testIsConnectedOverride = (bleDevice) => true;
  });

  tearDown(() async {
    await bleStateController.close();
    FlutterBluePlusTripperService.resetInstance();
    AutoNavigationSourceArbiter.instance.reset();
    NavigationDiagnosticLogger.clearPipelineEntries();
  });

  Future<void> connectAndAuthenticateBle(List<List<int>> writtenPackets) async {
    bleService.testCharacteristicWriter = (bytes, {required withoutResponse}) async {
      writtenPackets.add(bytes);
    };
    final mockService = _createMockTripperService(testDevice.id);
    bleService.testServicesDiscoverer = (bleDevice, device) async => [mockService];
    final connected = await bleService.connect(testDevice);
    expect(connected, isTrue);
    expect(bleService.currentState.isReadyForNavigation, isTrue);
  }

  group('Pipeline Unificado Google Maps/Waze → Tripper (Auditoría Sección 6)', () {
    test('1. Una notificación genera como máximo una transmisión GATT (sin duplicados)', () async {
      final writtenPackets = <List<int>>[];
      await connectAndAuthenticateBle(writtenPackets);

      final eventController = StreamController<Map<dynamic, dynamic>>.broadcast();
      final nativeChannel = BridgeNativeChannel(eventChannel: _MockEventChannel(eventController.stream));
      final navSource = BridgeNavigationSource(nativeChannel: nativeChannel, arbiter: arbiter);
      final bridge = NavigationInstructionBridge(navigationSource: navSource, bleService: bleService);
      final controller = BridgeDiagnosticController(
        nativeChannel: nativeChannel,
        bleService: bleService,
        arbiter: arbiter,
        bridge: bridge,
      );

      controller.startListening();

      final now = DateTime.now();
      eventController.add({
        'packageName': 'com.google.android.apps.maps',
        'title': '400 m · Turn left',
        'text': 'hacia Calle 26',
        'timestamp': now.millisecondsSinceEpoch,
        'notificationKey': '0|com.google.android.apps.maps|single_tx',
      });

      await Future.delayed(const Duration(milliseconds: 100));

      // Exactamente una transmisión de maniobra en BLE, no dos
      final navPackets = writtenPackets
          .where((p) => p.length >= 3 && p[0] == 0x10 && p[1] == 0x11)
          .toList();
      expect(navPackets.length, equals(1));
      expect(navPackets.first[0], equals(0x10));
      expect(navPackets.first[1], equals(0x11));
      expect(navPackets.first[2], equals(TripperProtocol.maneuverTurnLeft)); // 0x14

      controller.dispose();
      await eventController.close();
    });

    test('2. BridgeDiagnosticController NO invoca sendRawPacket() directamente', () async {
      var directBleCalls = 0;
      bleService.testCharacteristicWriter = (bytes, {required withoutResponse}) async {
        directBleCalls++;
      };

      final eventController = StreamController<Map<dynamic, dynamic>>.broadcast();
      final nativeChannel = BridgeNativeChannel(eventChannel: _MockEventChannel(eventController.stream));

      // Controlador observador instanciado con un puente desacoplado o sin puente de transmisión activo
      final navSource = BridgeNavigationSource(nativeChannel: nativeChannel, arbiter: arbiter);
      final bridge = NavigationInstructionBridge(navigationSource: navSource, bleService: bleService);
      final controller = BridgeDiagnosticController(
        nativeChannel: nativeChannel,
        bleService: bleService,
        arbiter: arbiter,
        bridge: bridge,
      );

      // Verificamos que el controlador mismo es un observador puro:
      // no expone método sendRawPacket y no adapta ni llama a BLE de forma autónoma
      controller.startListening();

      // Desconectamos el bridge explícitamente para verificar si el controller por sí mismo intentaría enviar
      bridge.stop();

      final now = DateTime.now();
      eventController.add({
        'packageName': 'com.google.android.apps.maps',
        'title': '300 m · Turn right',
        'text': 'hacia Carrera 7',
        'timestamp': now.millisecondsSinceEpoch,
      });

      await Future.delayed(const Duration(milliseconds: 100));

      // Al estar el puente detenido, el controlador observador NO envía a BLE por su cuenta
      expect(directBleCalls, equals(0));

      controller.dispose();
      await eventController.close();
    });

    test('3. Cambio entre pantallas / instancias múltiples no duplica suscripciones ni filtra streams', () async {
      final writtenPackets = <List<int>>[];
      await connectAndAuthenticateBle(writtenPackets);

      final eventController = StreamController<Map<dynamic, dynamic>>.broadcast();
      final nativeChannel = BridgeNativeChannel(eventChannel: _MockEventChannel(eventController.stream));
      final navSource = BridgeNavigationSource(nativeChannel: nativeChannel, arbiter: arbiter);
      final bridge = NavigationInstructionBridge(navigationSource: navSource, bleService: bleService);

      // Simular apertura y cierre de la primera pantalla (ej. BridgeDiagnosticScreen)
      final controller1 = BridgeDiagnosticController(
        nativeChannel: nativeChannel,
        bleService: bleService,
        arbiter: arbiter,
        bridge: bridge,
      );
      controller1.startListening();
      controller1.dispose();

      // Simular apertura de la segunda pantalla (ej. TripperDiagnosticScreen o regreso)
      final controller2 = BridgeDiagnosticController(
        nativeChannel: nativeChannel,
        bleService: bleService,
        arbiter: arbiter,
        bridge: bridge,
      );
      controller2.startListening();

      final now = DateTime.now();
      eventController.add({
        'packageName': 'com.google.android.apps.maps',
        'title': '500 m · Continue straight',
        'text': 'por Autopista Norte',
        'timestamp': now.millisecondsSinceEpoch,
        'notificationKey': '0|com.google.android.apps.maps|screen_switch',
      });

      await Future.delayed(const Duration(milliseconds: 100));

      // Solo se emitió un único paquete de navegación, sin fugas ni transmisiones huérfanas de controller1
      final navPackets = writtenPackets
          .where((p) => p.length >= 3 && p[0] == 0x10 && p[1] == 0x11)
          .toList();
      expect(navPackets.length, equals(1));
      expect(navPackets.first[2], equals(TripperProtocol.maneuverStraight)); // 0x11

      controller2.dispose();
      await eventController.close();
    });

    test('4. Una maniobra válida llega a la cola BLE con correlación completa', () async {
      final writtenPackets = <List<int>>[];
      await connectAndAuthenticateBle(writtenPackets);

      final eventController = StreamController<Map<dynamic, dynamic>>.broadcast();
      final nativeChannel = BridgeNativeChannel(eventChannel: _MockEventChannel(eventController.stream));
      final navSource = BridgeNavigationSource(nativeChannel: nativeChannel, arbiter: arbiter);
      final bridge = NavigationInstructionBridge(navigationSource: navSource, bleService: bleService);
      bridge.start();

      final now = DateTime.now();
      final eventId = '0|com.google.android.apps.maps|valid_maneuver@${now.millisecondsSinceEpoch}';

      eventController.add({
        'packageName': 'com.google.android.apps.maps',
        'title': 'Gira a la derecha en 500 m',
        'text': 'hacia Avenida 68',
        'timestamp': now.millisecondsSinceEpoch,
        'notificationKey': '0|com.google.android.apps.maps|valid_maneuver',
      });

      await Future.delayed(const Duration(milliseconds: 100));

      final entries = NavigationDiagnosticLogger.getCorrelatedEntries();
      final enqueuedMatch = entries.firstWhere(
        (e) => e.step == CorrelatedBridgeTraceStep.navPacketEnqueued,
        orElse: () => throw Exception('Paso NAV_PACKET_ENQUEUED no encontrado'),
      );
      expect(enqueuedMatch.eventId, equals(eventId));

      final successMatch = entries.firstWhere(
        (e) => e.step == CorrelatedBridgeTraceStep.navWriteSuccess,
        orElse: () => throw Exception('Paso NAV_WRITE_SUCCESS no encontrado'),
      );
      expect(successMatch.eventId, equals(eventId));

      final navPackets = writtenPackets
          .where((p) => p.length >= 3 && p[0] == 0x10 && p[1] == 0x11)
          .toList();
      expect(navPackets.length, equals(1));
      expect(navPackets.first[2], equals(TripperProtocol.maneuverTurnRight));

      bridge.stop();
      await eventController.close();
    });

    test('5. Notificación auxiliar / de destino no elimina una maniobra activa', () async {
      final writtenPackets = <List<int>>[];
      await connectAndAuthenticateBle(writtenPackets);

      final eventController = StreamController<Map<dynamic, dynamic>>.broadcast();
      final nativeChannel = BridgeNativeChannel(eventChannel: _MockEventChannel(eventController.stream));
      final navSource = BridgeNavigationSource(nativeChannel: nativeChannel, arbiter: arbiter);
      final bridge = NavigationInstructionBridge(navigationSource: navSource, bleService: bleService);
      bridge.start();

      final now = DateTime.now();

      // 1. Maniobra activa principal
      eventController.add({
        'packageName': 'com.google.android.apps.maps',
        'title': 'Turn left in 300 m',
        'text': 'hacia Carrera 15',
        'timestamp': now.millisecondsSinceEpoch,
        'notificationKey': '0|com.google.android.apps.maps|main_nav',
      });
      await Future.delayed(const Duration(milliseconds: 50));

      expect(arbiter.currentActiveInstruction, isNotNull);
      expect(arbiter.currentActiveInstruction!.distanceMeters, equals(300));

      // 2. Notificación auxiliar de resumen o ETA
      eventController.add({
        'packageName': 'com.google.android.apps.maps',
        'title': 'Llegada estimada 12:45 PM',
        'text': 'Tráfico habitual',
        'timestamp': now.millisecondsSinceEpoch + 100,
        'notificationKey': '0|com.google.android.apps.maps|eta_aux',
      });
      await Future.delayed(const Duration(milliseconds: 50));

      // La maniobra activa principal no debe ser cancelada ni eliminada por la auxiliar
      expect(arbiter.currentActiveInstruction, isNotNull);
      expect(arbiter.currentActiveInstruction!.distanceMeters, equals(300));
      expect(arbiter.currentActiveInstruction!.isStale, isFalse);

      bridge.stop();
      await eventController.close();
    });

    test('6. Instrucción retirada (isRemoved=true / stale) no se retransmite al reconectar BLE', () async {
      final writtenPackets = <List<int>>[];
      bleService.testCharacteristicWriter = (bytes, {required withoutResponse}) async {
        writtenPackets.add(bytes);
      };

      // BLE inicialmente desconectado
      expect(bleService.currentState.isReadyForNavigation, isFalse);

      final eventController = StreamController<Map<dynamic, dynamic>>.broadcast();
      final nativeChannel = BridgeNativeChannel(eventChannel: _MockEventChannel(eventController.stream));
      final navSource = BridgeNavigationSource(
        nativeChannel: nativeChannel,
        arbiter: arbiter,
        staleDuration: const Duration(milliseconds: 50),
      );
      final bridge = NavigationInstructionBridge(navigationSource: navSource, bleService: bleService);
      bridge.start();

      // Evento emitido cuando BLE no está listo
      final eventTime = DateTime.now();
      eventController.add({
        'packageName': 'com.google.android.apps.maps',
        'title': '300 m · Turn left',
        'text': 'hacia Carrera 10',
        'notificationKey': '0|com.google.android.apps.maps|offline_removed',
        'timestamp': eventTime.millisecondsSinceEpoch,
      });
      await Future.delayed(const Duration(milliseconds: 80));

      // Sin isRemoved=true, la instrucción sigue vigente más allá de staleDuration
      expect(navSource.lastInstruction?.isStale, isFalse);

      // Ahora la notificación se elimina explícitamente antes de reconectar BLE
      eventController.add({
        'packageName': 'com.google.android.apps.maps',
        'notificationKey': '0|com.google.android.apps.maps|offline_removed',
        'timestamp': eventTime.add(const Duration(milliseconds: 100)).millisecondsSinceEpoch,
        'isRemoved': true,
      });
      await Future.delayed(const Duration(milliseconds: 50));

      // Al recibirse isRemoved=true, pasa a stale
      expect(navSource.lastInstruction?.isStale, isTrue);

      // Ahora BLE se conecta y pasa a listo
      await connectAndAuthenticateBle(writtenPackets);
      await Future.delayed(const Duration(milliseconds: 50));

      // No debe retransmitirse porque fue retirada (stale)
      final navPackets = writtenPackets
          .where((p) => p.length >= 3 && p[0] == 0x10 && p[1] == 0x11)
          .toList();
      expect(navPackets.isEmpty, isTrue);

      bridge.stop();
      await eventController.close();
    });

    test('7. Desconexión BLE produce evento explícito NAV_PACKET_REJECTED (ble_not_ready)', () async {
      // BLE desconectado
      expect(bleService.currentState.isReadyForNavigation, isFalse);

      final eventController = StreamController<Map<dynamic, dynamic>>.broadcast();
      final nativeChannel = BridgeNativeChannel(eventChannel: _MockEventChannel(eventController.stream));
      final navSource = BridgeNavigationSource(nativeChannel: nativeChannel, arbiter: arbiter);
      final bridge = NavigationInstructionBridge(navigationSource: navSource, bleService: bleService);
      bridge.start();

      final now = DateTime.now();
      final eventId = '0|com.google.android.apps.maps|ble_offline@${now.millisecondsSinceEpoch}';

      eventController.add({
        'packageName': 'com.google.android.apps.maps',
        'title': '400 m · Turn right',
        'text': 'hacia Calle 80',
        'timestamp': now.millisecondsSinceEpoch,
        'notificationKey': '0|com.google.android.apps.maps|ble_offline',
      });

      await Future.delayed(const Duration(milliseconds: 100));

      final entries = NavigationDiagnosticLogger.getCorrelatedEntries();
      final rejectedMatch = entries.firstWhere(
        (e) => e.step == CorrelatedBridgeTraceStep.navPacketRejected,
        orElse: () => throw Exception('Paso NAV_PACKET_REJECTED no encontrado'),
      );

      expect(rejectedMatch.eventId, equals(eventId));
      expect(rejectedMatch.result, equals('ble_not_ready'));
      expect(rejectedMatch.rejectionReason, contains('Tripper Pod no está en estado autenticado/listo'));

      // Comprobación de recuperabilidad: BLE se conecta después y la instrucción pendiente se transmite
      final writtenPackets = <List<int>>[];
      await connectAndAuthenticateBle(writtenPackets);
      await Future.delayed(const Duration(milliseconds: 50));

      final navPackets = writtenPackets
          .where((p) => p.length >= 3 && p[0] == 0x10 && p[1] == 0x11)
          .toList();
      expect(navPackets.length, equals(1));
      expect(navPackets.first[2], equals(TripperProtocol.maneuverTurnRight));

      bridge.stop();
      await eventController.close();
    });

    test('8. BridgeDiagnosticController.dispose() y stopListening() NO detienen el singleton global NavigationInstructionBridge.instance', () async {
      final writtenPackets = <List<int>>[];
      await connectAndAuthenticateBle(writtenPackets);

      final eventController = StreamController<Map<dynamic, dynamic>>.broadcast();
      final nativeChannel = BridgeNativeChannel(eventChannel: _MockEventChannel(eventController.stream));
      final navSource = BridgeNavigationSource(nativeChannel: nativeChannel, arbiter: arbiter);
      final globalBridge = NavigationInstructionBridge(navigationSource: navSource, bleService: bleService);
      NavigationInstructionBridge.setMockInstance(globalBridge);

      // Arrancar el puente global
      NavigationInstructionBridge.instance.start();
      expect(NavigationInstructionBridge.instance.isActive, isTrue);

      // Abrir y cerrar BridgeDiagnosticController observando el singleton global
      final controller = BridgeDiagnosticController(
        bridge: NavigationInstructionBridge.instance,
        bleService: bleService,
        strictSourceFilter: true,
        ownsBridge: false,
      );
      controller.startListening();
      controller.stopListening();
      controller.dispose();

      // El singleton global debe seguir activo tras cerrar la pantalla de diagnóstico
      expect(NavigationInstructionBridge.instance.isActive, isTrue);

      // Una notificación de Google Maps recibida después debe seguir llegando al Tripper BLE
      final now = DateTime.now();
      eventController.add({
        'packageName': 'com.google.android.apps.maps',
        'title': '250 m · Turn right',
        'text': 'hacia Avenida Boyacá',
        'timestamp': now.millisecondsSinceEpoch,
        'notificationKey': '0|com.google.android.apps.maps|after_dispose',
      });

      await Future.delayed(const Duration(milliseconds: 100));

      final navPackets = writtenPackets
          .where((p) => p.length >= 3 && p[0] == 0x10 && p[1] == 0x11)
          .toList();
      expect(navPackets.length, equals(1));
      expect(navPackets.first[2], equals(TripperProtocol.maneuverTurnRight));

      globalBridge.stop();
      NavigationInstructionBridge.setMockInstance(null);
      await eventController.close();
    });

    test('9. Maniobra real 0x10 0x11 vía sendRawPacket() limpia isTestManeuverActive y actualiza estado a connected', () async {
      final writtenPackets = <List<int>>[];
      await connectAndAuthenticateBle(writtenPackets);

      // Activar primero la maniobra de prueba manual de 500 m
      final testSent = await bleService.sendTestMessage();
      expect(testSent, isTrue);
      expect(bleService.isTestManeuverActive, isTrue);
      expect(bleService.currentState, equals(TripperConnectionState.testMessageSent));

      // Recibir una maniobra real de Google Maps a través del puente
      final eventController = StreamController<Map<dynamic, dynamic>>.broadcast();
      final nativeChannel = BridgeNativeChannel(eventChannel: _MockEventChannel(eventController.stream));
      final navSource = BridgeNavigationSource(nativeChannel: nativeChannel, arbiter: arbiter);
      final bridge = NavigationInstructionBridge(navigationSource: navSource, bleService: bleService);
      bridge.start();

      final now = DateTime.now();
      eventController.add({
        'packageName': 'com.google.android.apps.maps',
        'title': '350 m · Turn left',
        'text': 'hacia Calle 100',
        'timestamp': now.millisecondsSinceEpoch,
        'notificationKey': '0|com.google.android.apps.maps|replace_test',
      });

      await Future.delayed(const Duration(milliseconds: 100));

      expect(bleService.isTestManeuverActive, isFalse);
      expect(bleService.currentState, equals(TripperConnectionState.connected));
      expect(bleService.isNavScreenActive, isTrue);

      final navPackets = writtenPackets
          .where((p) => p.length >= 3 && p[0] == 0x10 && p[1] == 0x11)
          .toList();
      expect(navPackets.length, equals(2)); // 1 prueba + 1 maniobra real
      expect(navPackets.last[2], equals(TripperProtocol.maneuverTurnLeft));

      bridge.stop();
      await eventController.close();
    });

    test('10. Notificación activa persiste más allá de staleDuration (>45s) sin disparar CLEAR_NAV ni stopNavigation hasta isRemoved=true', () async {
      final writtenPackets = <List<int>>[];
      await connectAndAuthenticateBle(writtenPackets);
      writtenPackets.clear();

      final eventController = StreamController<Map<dynamic, dynamic>>.broadcast();
      final nativeChannel = BridgeNativeChannel(eventChannel: _MockEventChannel(eventController.stream));
      final navSource = BridgeNavigationSource(
        nativeChannel: nativeChannel,
        arbiter: arbiter,
        staleDuration: const Duration(milliseconds: 50),
      );
      final bridge = NavigationInstructionBridge(navigationSource: navSource, bleService: bleService);
      bridge.start();

      final now = DateTime.now();
      eventController.add({
        'packageName': 'com.google.android.apps.maps',
        'title': '550 m · Turn right',
        'text': 'hacia Autopista Sur',
        'notificationKey': '0|com.google.android.apps.maps|straight_segment',
        'timestamp': now.millisecondsSinceEpoch,
      });

      // Esperar más allá de staleDuration simulando un tramo recto > 45 s sin cambio de texto
      await Future.delayed(const Duration(milliseconds: 160));

      // La maniobra sigue activa: NO se marcó stale, NO hubo CLEAR_NAV ni stopNavigation (CMD_SET_TIME 0x50)
      expect(navSource.lastInstruction, isNotNull);
      expect(navSource.lastInstruction!.isStale, isFalse);
      expect(navSource.hasNoRecentUpdates, isTrue);
      expect(arbiter.activeSource, equals(BridgeSourceType.googleMaps));
      expect(bleService.isNavScreenActive, isTrue);
      expect(
        writtenPackets.any((p) => p.length == 20 && p[0] == 0x50),
        isFalse,
        reason: 'No debe regresar a modo reloj mientras la notificación de Google Maps siga activa',
      );
      expect(
        bleService.diagnosticLogs.any((l) => l.contains('[CLEAR_NAV]')),
        isFalse,
      );

      // Solo al recibir isRemoved=true se limpia la navegación y se ejecuta stopNavigation()
      eventController.add({
        'packageName': 'com.google.android.apps.maps',
        'notificationKey': '0|com.google.android.apps.maps|straight_segment',
        'timestamp': now.add(const Duration(seconds: 60)).millisecondsSinceEpoch,
        'isRemoved': true,
      });

      await Future.delayed(const Duration(milliseconds: 80));

      expect(navSource.lastInstruction!.isStale, isTrue);
      expect(arbiter.activeSource, isNull);
      expect(bleService.isNavScreenActive, isFalse);
      expect(
        writtenPackets.any((p) => p.length == 20 && p[0] == 0x50),
        isTrue,
        reason: 'Al eliminarse la notificación (isRemoved=true) debe ejecutarse stopNavigation()',
      );
      expect(
        bleService.diagnosticLogs.any((l) => l.contains('[CLEAR_NAV]')),
        isTrue,
      );

      bridge.stop();
      await eventController.close();
    });
  });
}
