import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

import 'package:road_companion/domain/entities/maneuver_type.dart';
import 'package:road_companion/features/bridge/domain/entities/bridge_source_type.dart';
import 'package:road_companion/features/bridge/infrastructure/services/bridge_native_channel.dart';
import 'package:road_companion/features/bridge/infrastructure/services/bridge_navigation_source.dart';
import 'package:road_companion/features/navigation/alerts/tripper_alert_mappings.dart';
import 'package:road_companion/features/navigation/domain/entities/tripper_connection_state.dart';
import 'package:road_companion/features/navigation/domain/services/auto_navigation_source_arbiter.dart';
import 'package:road_companion/features/navigation/domain/services/navigation_diagnostic_logger.dart';
import 'package:road_companion/features/navigation/domain/services/tripper_ble_service.dart';
import 'package:road_companion/features/navigation/domain/services/tripper_protocol.dart';
import 'package:road_companion/features/navigation/infrastructure/services/navigation_instruction_bridge.dart';

class _FakeHandshakeBle implements TripperBleService {
  final _stateCtrl = StreamController<TripperConnectionState>.broadcast();
  final List<Uint8List> sentRawPackets = [];
  int stopNavigationCalls = 0;
  TripperConnectionState _state = TripperConnectionState.connected;

  void setState(TripperConnectionState next) {
    _state = next;
    _stateCtrl.add(next);
  }

  @override
  TripperConnectionState get currentState => _state;

  @override
  bool get isNavScreenActive => false;

  @override
  Stream<TripperConnectionState> get stateStream => _stateCtrl.stream;

  @override
  Future<bool> sendRawPacket(List<int> bytes) async {
    sentRawPackets.add(Uint8List.fromList(bytes));
    return true;
  }

  @override
  Future<bool> stopNavigation() async {
    stopNavigationCalls++;
    return true;
  }

  @override
  void clearActiveNavPacket({String? reason}) {}

  Future<void> dispose() => _stateCtrl.close();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('1. Handshake visual único (0x45) al detectar Maps o Waze activo', () {
    test('Envía una única trama 0x45 (0 m, barras bajas sólidas) antes del primer giro y se resetea al recibir isRemoved=true', () async {
      final ble = _FakeHandshakeBle();
      final source = BridgeNavigationSource(
        arbiter: AutoNavigationSourceArbiter(),
      );
      final bridge = NavigationInstructionBridge(
        navigationSource: source,
        bleService: ble,
        sessionHandshakeDuration: const Duration(milliseconds: 60),
      );
      bridge.start();
      addTearDown(() async {
        bridge.dispose();
        source.dispose();
        await ble.dispose();
      });

      final t0 = DateTime(2026, 12, 30, 10, 0, 0);

      // 1. Waze activo sin giro aún -> dispara 1 sola trama de handshake 0x41 (brújula completa)
      source.processNotificationEvent(
        BridgeNotificationEvent(
          source: BridgeSourceType.waze,
          title: 'Waze',
          text: 'Waze',
          notificationKey: '0|com.waze|1|null|100',
          isOngoing: true,
          timestamp: t0,
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(ble.sentRawPackets.length, equals(1));
      final pkt = ble.sentRawPackets.first;
      expect(pkt[2], equals(0x41));
      expect(
        TripperProtocol.toHexString(pkt),
        equals('10 11 41 00 00 00 00 FF 00 00 00 FF FF FF 10 00 00 00 94 76'),
      );
      expect(
        TripperAlertMappings.decodeDistanceMetersFromNavPacket(pkt),
        isNull, // Modo brújula (sin distancia ni códigos de alerta 111/222/777/999)
      );
      expect(pkt[6], equals(0x00));
      expect(pkt[7], equals(TripperProtocol.nextManeuverNone)); // 0xFF

      // 2. Segunda notificación sin giro -> NO repite handshake
      source.processNotificationEvent(
        BridgeNotificationEvent(
          source: BridgeSourceType.waze,
          title: 'Waze',
          text: 'En ejecución. Toca para abrir.',
          notificationKey: '0|com.waze|1|null|100',
          isOngoing: true,
          timestamp: t0.add(const Duration(seconds: 1)),
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(ble.sentRawPackets.length, equals(1));

      // 3. Al expirar duración breve (60 ms en test) vuelve al reloj si no hubo giro
      await Future<void>.delayed(const Duration(milliseconds: 70));
      expect(ble.stopNavigationCalls, equals(1));

      // 4. Al eliminar notificación (isRemoved=true), resetea bandera para nueva sesión
      source.processNotificationEvent(
        BridgeNotificationEvent(
          source: BridgeSourceType.waze,
          notificationKey: '0|com.waze|1|null|100',
          timestamp: t0.add(const Duration(seconds: 5)),
          isRemoved: true,
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(bridge.handshakeSentForCurrentSession, isFalse);

      // 5. Nueva sesión -> vuelve a emitir 1 única confirmación 0x41 (brújula)
      source.processNotificationEvent(
        BridgeNotificationEvent(
          source: BridgeSourceType.googleMaps,
          title: 'Starting navigation',
          notificationKey: '0|com.google.android.apps.maps|2|null|100',
          timestamp: t0.add(const Duration(seconds: 10)),
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(ble.sentRawPackets.length, equals(2));
      expect(ble.sentRawPackets.last[2], equals(0x41));
      expect(
        TripperProtocol.toHexString(ble.sentRawPackets.last),
        equals('10 11 41 00 00 00 00 FF 00 00 00 FF FF FF 10 00 00 00 94 76'),
      );
    });

    test('Si ya llega una maniobra real con giro y distancia primero, NO envía handshake 0x45', () async {
      final ble = _FakeHandshakeBle();
      final source = BridgeNavigationSource(
        arbiter: AutoNavigationSourceArbiter(),
      );
      final bridge = NavigationInstructionBridge(
        navigationSource: source,
        bleService: ble,
      );
      bridge.start();
      addTearDown(() async {
        bridge.dispose();
        source.dispose();
        await ble.dispose();
      });

      source.processNotificationEvent(
        BridgeNotificationEvent(
          source: BridgeSourceType.googleMaps,
          title: 'Gira a la izquierda en 350 m',
          text: 'hacia Calle 72',
          timestamp: DateTime(2026, 12, 30, 11, 0, 0),
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(ble.sentRawPackets.length, equals(1));
      expect(
        ble.sentRawPackets.first[2],
        equals(TripperProtocol.maneuverTurnLeft), // 0x14, NO 0x45
      );
      expect(bridge.handshakeSentForCurrentSession, isFalse);
    });
  });

  group('2. Extracción de extras en Waze cuando title="Waze" | text="Waze" y logs de extras', () {
    test('Rescata maniobra de Waze desde bigText, titleBig y tickerText cuando title/text dicen "Waze"', () async {
      final source = BridgeNavigationSource(
        allowedSource: BridgeSourceType.waze,
      );
      addTearDown(source.dispose);

      final received = <dynamic>[];
      final sub = source.instructions.listen(received.add);
      addTearDown(sub.cancel);

      final t0 = DateTime(2026, 12, 30, 12, 0, 0);

      // Caso A: maniobra viene en android.bigText
      source.processNotificationEvent(
        BridgeNotificationEvent(
          source: BridgeSourceType.waze,
          title: 'Waze',
          text: 'Waze',
          bigText: 'Gira a la derecha en 450 m hacia Av. Boyacá',
          availableExtras: const [
            'android.title',
            'android.text',
            'android.bigText',
          ],
          timestamp: t0,
        ),
      );

      // Caso B: maniobra viene en android.title.big
      source.processNotificationEvent(
        BridgeNotificationEvent(
          source: BridgeSourceType.waze,
          title: 'Waze',
          text: 'Waze',
          titleBig: 'Gira a la izquierda en 250 m',
          availableExtras: const ['android.title', 'android.title.big'],
          timestamp: t0.add(const Duration(seconds: 5)),
        ),
      );

      // Caso C: maniobra viene en tickerText
      source.processNotificationEvent(
        BridgeNotificationEvent(
          source: BridgeSourceType.waze,
          title: 'Waze',
          text: 'Waze',
          tickerText: 'Continúa recto en 800 m',
          availableExtras: const ['android.title', 'tickerText'],
          timestamp: t0.add(const Duration(seconds: 10)),
        ),
      );

      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(received.length, equals(3));
      expect(received[0].maneuverType, equals(ManeuverType.right));
      expect(received[0].distanceMeters, equals(450));
      expect(received[1].maneuverType, equals(ManeuverType.left));
      expect(received[1].distanceMeters, equals(250));
      expect(received[2].maneuverType, equals(ManeuverType.straight));
      expect(received[2].distanceMeters, equals(800));
    });

    test('Log de diagnóstico incluye lista de extras no vacías cuando Waze o Maps se descarta sin maniobra', () {
      NavigationDiagnosticLogger.clearPipelineEntries();
      final source = BridgeNavigationSource(
        arbiter: AutoNavigationSourceArbiter(),
      );
      addTearDown(source.dispose);

      source.processNotificationEvent(
        BridgeNotificationEvent(
          source: BridgeSourceType.waze,
          title: 'Waze',
          text: 'Waze',
          availableExtras: const [
            'android.title',
            'android.text',
            'extra:waze.nav.state(Bundle)',
            'contentView',
          ],
          timestamp: DateTime(2026, 12, 30, 12, 30, 0),
        ),
      );

      final pipelineLogs = NavigationDiagnosticLogger.getPipelineEntries()
          .map((e) => e.format())
          .join('\n');
      final correlatedLogs = NavigationDiagnosticLogger.getCorrelatedEntries()
          .map((e) => e.format())
          .join('\n');

      expect(pipelineLogs, contains('DESCARTADO [AUTO_SIN_MANIOBRA]'));
      expect(pipelineLogs, contains('android.title'));
      expect(pipelineLogs, contains('extra:waze.nav.state(Bundle)'));
      expect(pipelineLogs, contains('contentView'));
      expect(correlatedLogs, contains('extra:waze.nav.state(Bundle)'));
    });

    test('Eliminar una notificación secundaria con otra key NO resetea ni re-dispara el handshake 0x45', () async {
      final ble = _FakeHandshakeBle();
      final source = BridgeNavigationSource(
        arbiter: AutoNavigationSourceArbiter(),
      );
      final bridge = NavigationInstructionBridge(
        navigationSource: source,
        bleService: ble,
        sessionHandshakeDuration: const Duration(milliseconds: 80),
      );
      bridge.start();
      addTearDown(() async {
        bridge.dispose();
        source.dispose();
        await ble.dispose();
      });

      final t0 = DateTime(2026, 12, 30, 13, 0, 0);

      // 1. Notificación principal dispara handshake 0x45
      source.processNotificationEvent(
        BridgeNotificationEvent(
          source: BridgeSourceType.waze,
          title: 'Waze',
          text: 'Waze',
          notificationKey: '0|com.waze|100|nav',
          isOngoing: true,
          timestamp: t0,
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(ble.sentRawPackets.length, equals(1));

      // 2. Se elimina una notificación auxiliar con OTRA clave -> NO debe resetear
      source.processNotificationEvent(
        BridgeNotificationEvent(
          source: BridgeSourceType.waze,
          notificationKey: '0|com.waze|999|promo',
          isRemoved: true,
          timestamp: t0.add(const Duration(seconds: 1)),
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(bridge.handshakeSentForCurrentSession, isTrue);

      // 3. Nueva actualización de Waze sin giro -> NO dispara un segundo 0x45
      source.processNotificationEvent(
        BridgeNotificationEvent(
          source: BridgeSourceType.waze,
          title: 'Waze',
          text: 'Waze',
          notificationKey: '0|com.waze|100|nav',
          isOngoing: true,
          timestamp: t0.add(const Duration(seconds: 2)),
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(ble.sentRawPackets.length, equals(1));
    });

    test('Desconectar BLE durante la ventana del handshake cancela el timer y evita stopNavigation tardío al reconectar', () async {
      final ble = _FakeHandshakeBle();
      final source = BridgeNavigationSource(
        arbiter: AutoNavigationSourceArbiter(),
      );
      final bridge = NavigationInstructionBridge(
        navigationSource: source,
        bleService: ble,
        sessionHandshakeDuration: const Duration(milliseconds: 90),
      );
      bridge.start();
      addTearDown(() async {
        bridge.dispose();
        source.dispose();
        await ble.dispose();
      });

      source.processNotificationEvent(
        BridgeNotificationEvent(
          source: BridgeSourceType.waze,
          title: 'Waze',
          text: 'Waze',
          notificationKey: '0|com.waze|100|nav',
          isOngoing: true,
          timestamp: DateTime(2026, 12, 30, 14, 0, 0),
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(ble.sentRawPackets.length, equals(1));

      // Usuario desconecta el Tripper y vuelve a conectar antes de los 90 ms
      ble.setState(TripperConnectionState.disconnected);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      ble.setState(TripperConnectionState.connected);

      // Esperar más allá de los 90 ms originales -> el timer cancelado NO debe disparar stopNavigation
      await Future<void>.delayed(const Duration(milliseconds: 110));
      expect(ble.stopNavigationCalls, equals(0));
    });

    test('Parser Waze Colombia reconoce "mantén la derecha/izquierda", "sigue por la derecha/izquierda" y "gira/dobla en U"', () async {
      final source = BridgeNavigationSource(
        arbiter: AutoNavigationSourceArbiter(),
      );
      addTearDown(source.dispose);

      final received = <ManeuverType>[];
      source.instructions.listen((i) => received.add(i.maneuverType));

      final t0 = DateTime(2026, 12, 30, 15, 0, 0);
      final phrases = [
        'En 300 m, mantén la derecha',
        'En 250 m, mantén la izquierda',
        'En 400 m, sigue por la derecha',
        'En 180 m, sigue por la izquierda',
        'En 100 m, gira en U',
        'En 120 m, dobla en U',
      ];
      for (int idx = 0; idx < phrases.length; idx++) {
        source.processNotificationEvent(
          BridgeNotificationEvent(
            source: BridgeSourceType.waze,
            title: 'Waze',
            text: phrases[idx],
            timestamp: t0.add(Duration(seconds: idx * 5)),
          ),
        );
      }

      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(
        received,
        equals([
          ManeuverType.slightRight,
          ManeuverType.slightLeft,
          ManeuverType.slightRight,
          ManeuverType.slightLeft,
          ManeuverType.uTurn,
          ManeuverType.uTurn,
        ]),
      );
    });
  });
}
