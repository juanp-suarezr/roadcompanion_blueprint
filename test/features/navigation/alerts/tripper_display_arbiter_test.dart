import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'package:road_companion/app/state/app_settings_service.dart';
import 'package:road_companion/app/state/app_settings_state.dart';
import 'package:road_companion/features/navigation/alerts/tripper_alert_event.dart';
import 'package:road_companion/features/navigation/alerts/tripper_alert_mappings.dart';
import 'package:road_companion/features/navigation/alerts/tripper_display_arbiter.dart';
import 'package:road_companion/features/navigation/alerts/tripper_weather_alert_monitor.dart';
import 'package:road_companion/features/navigation/domain/entities/tripper_connection_state.dart';
import 'package:road_companion/features/navigation/domain/services/tripper_ble_service.dart';
import 'package:road_companion/features/navigation/domain/services/tripper_protocol.dart';

class _FakeTripperBleService implements TripperBleService {
  TripperConnectionState _state;
  final _stateController = StreamController<TripperConnectionState>.broadcast();

  _FakeTripperBleService({
    TripperConnectionState initialState = TripperConnectionState.authenticated,
  }) : _state = initialState;

  void setState(TripperConnectionState next) {
    _state = next;
    _stateController.add(next);
  }

  @override
  TripperConnectionState get currentState => _state;

  @override
  Stream<TripperConnectionState> get stateStream => _stateController.stream;

  void close() => _stateController.close();

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _FakeHttpClient extends http.BaseClient {
  final http.Response Function(http.BaseRequest req) handler;
  _FakeHttpClient(this.handler);

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final res = handler(request);
    return http.StreamedResponse(
      Stream<List<int>>.fromIterable([utf8.encode(res.body)]),
      res.statusCode,
      headers: res.headers,
      request: request,
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('TripperAlertMappings — protocolo binario seguro y decodificación', () {
    test('construye tramas válidas 0x10 0x11 de 20 bytes con CRC-16 correcto', () {
      final callPkt = TripperAlertMappings.buildAlertPacket(
        TripperAlertType.incomingCall,
      );
      final msgPkt = TripperAlertMappings.buildAlertPacket(
        TripperAlertType.priorityMessage,
      );
      final weatherPkt = TripperAlertMappings.buildAlertPacket(
        TripperAlertType.severeWeather,
      );
      final hazardPkt = TripperAlertMappings.buildAlertPacket(
        TripperAlertType.roadHazard,
      );

      for (final pkt in [callPkt, msgPkt, weatherPkt, hazardPkt]) {
        expect(pkt.length, equals(20));
        expect(pkt[0], equals(0x10));
        expect(pkt[1], equals(0x11));
        final expectedCrc = TripperProtocol.crc16CcittFalse(pkt.sublist(0, 18));
        final actualCrc = ((pkt[18] & 0xFF) << 8) | (pkt[19] & 0xFF);
        expect(actualCrc, equals(expectedCrc));
      }

      expect(callPkt[2], equals(TripperProtocol.maneuverReRouting)); // 0x1C
      expect(
        TripperAlertMappings.decodeDistanceMetersFromNavPacket(callPkt),
        equals(111),
      );
      expect(msgPkt[2], equals(TripperProtocol.maneuverReRouting)); // 0x1C unificado
      expect(
        TripperAlertMappings.decodeDistanceMetersFromNavPacket(msgPkt),
        equals(222),
      );
      expect(weatherPkt[2], equals(TripperAlertMappings.severeWeatherOpcode)); // 0x3E
      expect(weatherPkt[2], equals(0x3E));
      expect(
        TripperAlertMappings.decodeDistanceMetersFromNavPacket(weatherPkt),
        equals(777),
      );
      expect(weatherPkt[6], equals(0x40));
      expect(weatherPkt[7], equals(TripperProtocol.nextManeuverNone)); // 0xFF
      expect(hazardPkt[2], equals(TripperProtocol.maneuverRouteStarted)); // 0x45
      expect(
        TripperAlertMappings.decodeDistanceMetersFromNavPacket(hazardPkt),
        equals(999),
      );
    });

    test('decodifica distancias en metros y hectómetros, e ignora brújula/reloj', () {
      final nav180 = TripperProtocol.buildNavPacket(
        maneuver: TripperProtocol.maneuverTurnRight,
        distanceMeters: 180,
      );
      final nav1500 = TripperProtocol.buildNavPacket(
        maneuver: TripperProtocol.maneuverStraight,
        distanceMeters: 1500,
      );
      final compass = TripperProtocol.buildCompassPacket(0, false);
      final timePkt = TripperProtocol.buildSetTimePacket(14, 30, false);

      expect(
        TripperAlertMappings.decodeDistanceMetersFromNavPacket(nav180),
        equals(180),
      );
      expect(
        TripperAlertMappings.decodeDistanceMetersFromNavPacket(nav1500),
        equals(1500),
      );
      expect(
        TripperAlertMappings.decodeDistanceMetersFromNavPacket(compass),
        isNull,
      );
      expect(
        TripperAlertMappings.decodeDistanceMetersFromNavPacket(timePkt),
        isNull,
      );
    });
  });

  group('TripperDisplayArbiter — máquina de estados, prioridades y regresión', () {
    test('Feature Flag APAGADO: bypass transparente, nunca bloquea nav ni envía alertas', () async {
      final ble = _FakeTripperBleService();
      final sentOverlays = <Uint8List>[];
      int standbyStops = 0;

      final arbiter = TripperDisplayArbiter(
        bleService: ble,
        overlaySender: (pkt, {required description}) async {
          sentOverlays.add(pkt);
          return true;
        },
        standbyStopper: () async {
          standbyStops++;
          return true;
        },
      );
      addTearDown(() {
        arbiter.dispose();
        ble.close();
      });

      // Por defecto está apagado
      expect(arbiter.isEnabled, isFalse);

      final nav800 = TripperProtocol.buildNavPacket(
        maneuver: TripperProtocol.maneuverStraight,
        distanceMeters: 800,
      );
      expect(arbiter.onOutgoingNavigationPacket(nav800), isTrue);

      final accepted = await arbiter.handleAlert(
        TripperAlertEvent(type: TripperAlertType.incomingCall, id: 'call_1'),
      );
      expect(accepted, isFalse);
      expect(sentOverlays, isEmpty);
      expect(standbyStops, equals(0));
    });

    test('Prioridad 1 (< 300 m): bloquea alertas y cancela overlay activo si entra giro crítico', () async {
      final ble = _FakeTripperBleService();
      final sentOverlays = <Uint8List>[];
      var fakeNow = DateTime(2026, 12, 25, 10, 0, 0);

      final arbiter = TripperDisplayArbiter(
        bleService: ble,
        clock: () => fakeNow,
        overlaySender: (pkt, {required description}) async {
          sentOverlays.add(pkt);
          return true;
        },
      );
      addTearDown(() {
        arbiter.dispose();
        ble.close();
      });
      await arbiter.setEnabled(true);

      // 1. Maniobra crítica a 180 m bloquea llamada y mensaje
      final nav180 = TripperProtocol.buildNavPacket(
        maneuver: TripperProtocol.maneuverTurnRight,
        distanceMeters: 180,
      );
      expect(arbiter.onOutgoingNavigationPacket(nav180), isTrue);

      final msgBlocked = await arbiter.handleAlert(
        TripperAlertEvent(
          type: TripperAlertType.priorityMessage,
          id: 'msg_1',
          createdAt: fakeNow,
        ),
      );
      expect(msgBlocked, isFalse);
      expect(sentOverlays, isEmpty);

      final callBlocked = await arbiter.handleAlert(
        TripperAlertEvent(
          type: TripperAlertType.incomingCall,
          id: 'call_1',
          createdAt: fakeNow,
        ),
      );
      expect(callBlocked, isFalse);
      expect(sentOverlays, isEmpty);

      // 2. Si el piloto supera el giro en 2 s (900 m), la llamada retenida (TTL 6 s) se dispara
      fakeNow = fakeNow.add(const Duration(seconds: 2));
      final nav900 = TripperProtocol.buildNavPacket(
        maneuver: TripperProtocol.maneuverStraight,
        distanceMeters: 900,
      );
      expect(arbiter.onOutgoingNavigationPacket(nav900), isTrue);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(arbiter.isAlertOverlayActive, isTrue);
      expect(sentOverlays.length, equals(1));
      expect(
        TripperAlertMappings.decodeDistanceMetersFromNavPacket(sentOverlays.first),
        equals(111),
      );

      // 3. Si mientras suena la alerta entra otro giro crítico (250 m), cancela la alerta al instante
      final nav250 = TripperProtocol.buildNavPacket(
        maneuver: TripperProtocol.maneuverTurnLeft,
        distanceMeters: 250,
      );
      expect(arbiter.onOutgoingNavigationPacket(nav250), isTrue);
      expect(arbiter.isAlertOverlayActive, isFalse);
      expect(arbiter.currentMode, equals(TripperDisplayMode.activeNavigation));
    });

    test('Prioridad 2 (>= 300 m): muestra alerta y restaura instantáneamente el último lastNavPacket', () async {
      final ble = _FakeTripperBleService();
      final sentDescriptions = <String>[];
      final sentPackets = <Uint8List>[];

      final arbiter = TripperDisplayArbiter(
        bleService: ble,
        overlaySender: (pkt, {required description}) async {
          sentPackets.add(pkt);
          sentDescriptions.add(description);
          return true;
        },
      );
      addTearDown(() {
        arbiter.dispose();
        ble.close();
      });
      await arbiter.setEnabled(true);

      // Navegación segura a 800 m
      final nav800 = TripperProtocol.buildNavPacket(
        maneuver: TripperProtocol.maneuverStraight,
        distanceMeters: 800,
      );
      expect(arbiter.onOutgoingNavigationPacket(nav800), isTrue);

      // Entra llamada entrante
      final accepted = await arbiter.handleAlert(
        TripperAlertEvent(type: TripperAlertType.incomingCall, id: 'call_42'),
      );
      expect(accepted, isTrue);
      expect(
        arbiter.currentMode,
        equals(TripperDisplayMode.alertOverlayDuringNavigation),
      );
      expect(sentPackets.length, equals(1));
      expect(
        TripperAlertMappings.decodeDistanceMetersFromNavPacket(sentPackets.last),
        equals(111),
      );

      // Mientras se muestra la llamada llega una actualización segura a 650 m -> se cachea sin pisar la alerta
      final nav650 = TripperProtocol.buildNavPacket(
        maneuver: TripperProtocol.maneuverStraight,
        distanceMeters: 650,
      );
      expect(arbiter.onOutgoingNavigationPacket(nav650), isFalse);
      expect(arbiter.lastNavDistanceMeters, equals(650));

      // Al colgar la llamada (isCleared=true), restaura inmediatamente 650 m
      await arbiter.handleAlert(
        TripperAlertEvent(
          type: TripperAlertType.incomingCall,
          id: 'call_42',
          isCleared: true,
        ),
      );
      expect(arbiter.isAlertOverlayActive, isFalse);
      expect(sentPackets.length, equals(2));
      expect(sentPackets.last, equals(nav650));
      expect(sentDescriptions.last, contains('RESTORE_NAV_POST_ALERT'));
    });

    test('Prioridad 3 (Standby sin mapa): muestra alerta y vuelve al reloj vía stopNavigation', () async {
      final ble = _FakeTripperBleService();
      final sentPackets = <Uint8List>[];
      int standbyStops = 0;

      final arbiter = TripperDisplayArbiter(
        bleService: ble,
        overlaySender: (pkt, {required description}) async {
          sentPackets.add(pkt);
          return true;
        },
        standbyStopper: () async {
          standbyStops++;
          return true;
        },
      );
      addTearDown(() {
        arbiter.dispose();
        ble.close();
      });
      await arbiter.setEnabled(true);

      expect(arbiter.currentMode, equals(TripperDisplayMode.idleStandby));

      final accepted = await arbiter.handleAlert(
        TripperAlertEvent(type: TripperAlertType.incomingCall, id: 'standby_call'),
      );
      expect(accepted, isTrue);
      expect(
        arbiter.currentMode,
        equals(TripperDisplayMode.alertOverlayDuringStandby),
      );
      expect(sentPackets.length, equals(1));

      // Finaliza llamada (o desactivación) -> sale a reloj nativo
      await arbiter.handleAlert(
        TripperAlertEvent(
          type: TripperAlertType.incomingCall,
          id: 'standby_call',
          isCleared: true,
        ),
      );
      expect(standbyStops, equals(1));
      expect(arbiter.currentMode, equals(TripperDisplayMode.idleStandby));
    });

    test('Anti-spam: cooldown de 2 min en mensajes y deduplicación por zona en clima', () async {
      final ble = _FakeTripperBleService();
      final sentPackets = <Uint8List>[];
      var fakeNow = DateTime(2026, 12, 25, 11, 0, 0);

      final arbiter = TripperDisplayArbiter(
        bleService: ble,
        clock: () => fakeNow,
        overlaySender: (pkt, {required description}) async {
          sentPackets.add(pkt);
          return true;
        },
        standbyStopper: () async => true,
      );
      addTearDown(() {
        arbiter.dispose();
        ble.close();
      });
      await arbiter.setEnabled(true);

      // Mensaje 1 aceptado
      expect(
        await arbiter.handleAlert(
          TripperAlertEvent(
            type: TripperAlertType.priorityMessage,
            id: 'm1',
            createdAt: fakeNow,
          ),
        ),
        isTrue,
      );
      // Limpiar alerta activa para probar solo cooldown
      await arbiter.handleAlert(
        TripperAlertEvent(
          type: TripperAlertType.priorityMessage,
          id: 'm1',
          isCleared: true,
        ),
      );

      // Mensaje 2 a los 45 s -> descartado por cooldown de 2 min
      fakeNow = fakeNow.add(const Duration(seconds: 45));
      expect(
        await arbiter.handleAlert(
          TripperAlertEvent(
            type: TripperAlertType.priorityMessage,
            id: 'm2',
            createdAt: fakeNow,
          ),
        ),
        isFalse,
      );

      // Mensaje 3 tras 2 min 5 s -> permitido
      fakeNow = fakeNow.add(const Duration(minutes: 1, seconds: 20));
      expect(
        await arbiter.handleAlert(
          TripperAlertEvent(
            type: TripperAlertType.priorityMessage,
            id: 'm3',
            createdAt: fakeNow,
          ),
        ),
        isTrue,
      );
      await arbiter.handleAlert(
        TripperAlertEvent(
          type: TripperAlertType.priorityMessage,
          id: 'm3',
          isCleared: true,
        ),
      );

      // Clima en zona A -> se muestra una sola vez
      expect(
        await arbiter.handleAlert(
          TripperAlertEvent(
            type: TripperAlertType.severeWeather,
            id: 'w1',
            zoneKey: 'zona_medellin_1',
          ),
        ),
        isTrue,
      );
      await arbiter.handleAlert(
        TripperAlertEvent(
          type: TripperAlertType.severeWeather,
          id: 'w1',
          isCleared: true,
        ),
      );
      expect(
        await arbiter.handleAlert(
          TripperAlertEvent(
            type: TripperAlertType.severeWeather,
            id: 'w2',
            zoneKey: 'zona_medellin_1',
          ),
        ),
        isFalse,
      );
      // Nueva zona B -> se permite
      expect(
        await arbiter.handleAlert(
          TripperAlertEvent(
            type: TripperAlertType.severeWeather,
            id: 'w3',
            zoneKey: 'zona_guarne_2',
          ),
        ),
        isTrue,
      );
    });

    test('Desactivar toggle en medio de alerta restaura navegación inmediatamente', () async {
      final ble = _FakeTripperBleService();
      final sentPackets = <Uint8List>[];

      final arbiter = TripperDisplayArbiter(
        bleService: ble,
        overlaySender: (pkt, {required description}) async {
          sentPackets.add(pkt);
          return true;
        },
      );
      addTearDown(() {
        arbiter.dispose();
        ble.close();
      });
      await arbiter.setEnabled(true);

      final nav1200 = TripperProtocol.buildNavPacket(
        maneuver: TripperProtocol.maneuverStraight,
        distanceMeters: 1200,
      );
      arbiter.onOutgoingNavigationPacket(nav1200);
      await arbiter.handleAlert(
        TripperAlertEvent(type: TripperAlertType.severeWeather, id: 'w_off'),
      );
      expect(arbiter.isAlertOverlayActive, isTrue);

      await arbiter.setEnabled(false);
      expect(arbiter.isAlertOverlayActive, isFalse);
      expect(sentPackets.last, equals(nav1200));
    });
  });

  group('TripperWeatherAlertMonitor — resiliencia y detección WMO', () {
    test('dispara alerta 777 m ante tormenta (WMO 95) y deduplica la misma zona', () async {
      final ble = _FakeTripperBleService();
      final sentPackets = <Uint8List>[];
      final arbiter = TripperDisplayArbiter(
        bleService: ble,
        overlaySender: (pkt, {required description}) async {
          sentPackets.add(pkt);
          return true;
        },
        standbyStopper: () async => true,
      );
      await arbiter.setEnabled(true);

      final monitor = TripperWeatherAlertMonitor(
        arbiter: arbiter,
        bleService: ble,
        locationResolver: () async =>
            const WeatherLocationFix(latitude: 6.2442, longitude: -75.5812),
        httpClient: _FakeHttpClient(
          (_) => http.Response(
            jsonEncode({
              'current': {'weather_code': 95, 'precipitation_probability': 90},
            }),
            200,
          ),
        ),
      );
      addTearDown(() {
        monitor.dispose();
        arbiter.dispose();
        ble.close();
      });

      monitor.setEnabled(true);
      expect(await monitor.checkWeatherNow(), isTrue);
      expect(
        TripperAlertMappings.decodeDistanceMetersFromNavPacket(sentPackets.first),
        equals(777),
      );

      // Limpiar alerta activa y reconsultar en la misma zona -> deduplicada
      await arbiter.handleAlert(
        TripperAlertEvent(
          type: TripperAlertType.severeWeather,
          id: 'any',
          isCleared: true,
        ),
      );
      expect(await monitor.checkWeatherNow(), isFalse);
    });

    test('falla en silencio si no hay permiso de ubicación (locationResolver retorna null)', () async {
      final ble = _FakeTripperBleService();
      final arbiter = TripperDisplayArbiter(bleService: ble);
      await arbiter.setEnabled(true);

      final monitor = TripperWeatherAlertMonitor(
        arbiter: arbiter,
        bleService: ble,
        locationResolver: () async => null,
        httpClient: _FakeHttpClient((_) => http.Response('error', 500)),
      );
      addTearDown(() {
        monitor.dispose();
        arbiter.dispose();
        ble.close();
      });

      monitor.setEnabled(true);
      expect(await monitor.checkWeatherNow(), isFalse);
    });
  });

  group('Persistencia del Feature Flag enableTripperAlerts en AppSettings', () {
    test('por defecto inicia en false y persiste cambios en SharedPreferences', () async {
      SharedPreferences.setMockInitialValues({});
      final svc1 = await AppSettingsService.create();
      final state1 = AppSettingsState(svc1);
      addTearDown(() async {
        state1.setEnableTripperAlerts(false);
        await Future<void>.delayed(const Duration(milliseconds: 10));
      });
      expect(state1.enableTripperAlerts, isFalse);

      state1.setEnableTripperAlerts(true);
      expect(state1.enableTripperAlerts, isTrue);
      await Future<void>.delayed(const Duration(milliseconds: 20));

      final svc2 = await AppSettingsService.create();
      final state2 = AppSettingsState(svc2);
      expect(state2.enableTripperAlerts, isTrue);
    });
  });
}
