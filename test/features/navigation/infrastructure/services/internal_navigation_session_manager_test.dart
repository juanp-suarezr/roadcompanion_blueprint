import 'dart:async';
import 'package:flutter_test/flutter_test.dart';

import 'package:road_companion/domain/entities/coordinates.dart';
import 'package:road_companion/domain/entities/maneuver.dart';
import 'package:road_companion/domain/entities/maneuver_type.dart';
import 'package:road_companion/domain/entities/route_plan.dart';
import 'package:road_companion/features/bridge/domain/entities/bridge_instruction_status.dart';
import 'package:road_companion/features/bridge/domain/entities/bridge_navigation_instruction.dart';
import 'package:road_companion/features/bridge/domain/entities/bridge_source_type.dart';
import 'package:road_companion/features/navigation/domain/entities/calculated_route.dart';
import 'package:road_companion/features/navigation/domain/entities/destination.dart';
import 'package:road_companion/features/navigation/domain/entities/gps_position.dart';
import 'package:road_companion/features/navigation/domain/entities/gpx_tracking_status.dart';
import 'package:road_companion/features/navigation/domain/entities/tripper_connection_state.dart';
import 'package:road_companion/features/navigation/domain/entities/tripper_maneuver_payload.dart';
import 'package:road_companion/features/navigation/domain/services/auto_navigation_source_arbiter.dart';
import 'package:road_companion/features/navigation/domain/services/location_service.dart';
import 'package:road_companion/features/navigation/domain/services/navigation_source.dart';
import 'package:road_companion/features/navigation/domain/services/tripper_ble_service.dart';
import 'package:road_companion/features/navigation/domain/services/voice_navigation_service.dart';
import 'package:road_companion/features/navigation/infrastructure/services/internal_navigation_session_manager.dart';

class FakeLocationService implements LocationService {
  final StreamController<GpsPosition> _gpsCtrl =
      StreamController<GpsPosition>.broadcast();

  bool get isGpsAvailable => true;

  Stream<GpsPosition> get positionStream => _gpsCtrl.stream;

  @override
  Future<bool> isLocationServiceEnabled() async => true;

  @override
  Future<LocationPermissionResult> checkPermission() async =>
      LocationPermissionResult.granted;

  @override
  Future<LocationPermissionResult> requestPermission() async =>
      LocationPermissionResult.granted;

  @override
  Future<bool> checkBackgroundPermission() async => true;

  @override
  Future<LocationPermissionResult> requestBackgroundPermission() async =>
      LocationPermissionResult.granted;

  @override
  Stream<GpsPosition> getPositionStream({
    int distanceFilterMeters = 2,
    int intervalDurationMs = 1000,
    bool enableBackgroundNotification = false,
    String? notificationTitle,
    String? notificationText,
  }) => _gpsCtrl.stream;

  @override
  Future<GpsPosition?> getCurrentPosition({
    Duration timeLimit = const Duration(seconds: 8),
  }) async => null;

  void dispose() {
    _gpsCtrl.close();
  }

  void emit(GpsPosition pos) => _gpsCtrl.add(pos);
}

class FakeTripperBleService implements TripperBleService {
  final _stateCtrl = StreamController<TripperConnectionState>.broadcast();
  final TripperConnectionState _currentState = TripperConnectionState.connected;
  final List<TripperManeuverPayload> sentManeuvers = [];
  bool stopNavigationCalled = false;
  bool clearPacketCalled = false;

  @override
  TripperConnectionState get currentState => _currentState;

  @override
  Stream<TripperConnectionState> get stateStream => _stateCtrl.stream;

  @override
  Future<bool> sendManeuver(TripperManeuverPayload payload) async {
    sentManeuvers.add(payload);
    return true;
  }

  @override
  Future<bool> stopNavigation() async {
    stopNavigationCalled = true;
    return true;
  }

  @override
  void clearActiveNavPacket({String? reason}) {
    clearPacketCalled = true;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class FakeVoiceService implements VoiceNavigationService {
  @override
  Future<void> init() async {}
  @override
  Future<void> speak(String text, {bool interrupt = false}) async {}
  @override
  Future<void> stop() async {}
  @override
  Future<void> processManeuverGuidance({
    required int maneuverIndex,
    required Maneuver maneuver,
    required double distanceToManeuverMeters,
    required double currentSpeedKmh,
  }) async {}
  @override
  Future<void> announceOffRoute() async {}
  @override
  Future<void> announceDestinationReached() async {}
  @override
  void resetGuidance() {}
  @override
  void dispose() {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late FakeLocationService fakeLocation;
  late FakeTripperBleService fakeBle;
  late FakeVoiceService fakeVoice;
  late AutoNavigationSourceArbiter arbiter;

  final sampleRoute = CalculatedRoute(
    routePlan: RoutePlan(
      origin: Coordinates(5.068, -75.517),
      destination: Coordinates(4.895, -75.322),
      estimatedDuration: const Duration(hours: 1),
      geometry: [
        Coordinates(5.068, -75.517),
        Coordinates(4.980, -75.410),
        Coordinates(4.895, -75.322),
      ],
      totalDistanceMeters: 20000.0,
      maneuvers: [
        Maneuver(
          instructionText: 'Inicia por Vía Principal',
          type: ManeuverType.depart,
          location: Coordinates(5.068, -75.517),
          distanceMeters: 5000.0,
          roadName: 'Vía Principal',
        ),
        Maneuver(
          instructionText: 'Gira a la derecha hacia Nevada',
          type: ManeuverType.right,
          location: Coordinates(4.980, -75.410),
          distanceMeters: 15000.0,
          roadName: 'Carretera Nevada',
        ),
        Maneuver(
          instructionText: 'Llegada al destino',
          type: ManeuverType.arrive,
          location: Coordinates(4.895, -75.322),
          distanceMeters: 0.0,
          roadName: 'Destino',
        ),
      ],
    ),
    summary: 'Vía Principal a Nevada',
  );

  setUp(() {
    InternalNavigationSessionManager.resetForTesting();
    fakeLocation = FakeLocationService();
    fakeBle = FakeTripperBleService();
    fakeVoice = FakeVoiceService();
    arbiter = AutoNavigationSourceArbiter();
    AutoNavigationSourceArbiter.setMockInstance(arbiter);
  });

  tearDown(() {
    InternalNavigationSessionManager.resetForTesting();
    AutoNavigationSourceArbiter.setMockInstance(null);
    fakeLocation.dispose();
  });

  group(
    'InternalNavigationSessionManager - Ciclo de vida desacoplado y Arbitraje',
    () {
      test(
        'Inicia sesión correctamente y otorga prioridad exclusiva sobre árbitro externo',
        () async {
          final manager = InternalNavigationSessionManager.instance;
          expect(manager.isNavigating, isFalse);
          expect(arbiter.isInternalNavigationActive, isFalse);

          final started = await manager.startSession(
            route: sampleRoute,
            destination: Destination(
              id: 'test_1',
              title: 'Nevada',
              coordinates: Coordinates(4.895, -75.322),
            ),
            locationService: fakeLocation,
            bleService: fakeBle,
            voiceService: fakeVoice,
            arbiter: arbiter,
            selectedSourceProvider: () => SelectedNavigationSourceType.auto,
          );

          expect(started, isTrue);
          expect(manager.isNavigating, isTrue);
          expect(manager.activeRoute, equals(sampleRoute));
          expect(arbiter.isInternalNavigationActive, isTrue);

          // Una notificación externa entrante de Waze debe ser ignorada por precedencia interna
          final wazeInstruction = BridgeNavigationInstruction(
            rawTitle: 'En 300 m',
            rawText: 'Gira a la izquierda',
            source: BridgeSourceType.waze,
            status: BridgeInstructionStatus.recognized,
            maneuverType: ManeuverType.left,
            distanceMeters: 300,
            receivedAt: DateTime.now(),
          );

          final arbitration = arbiter.processInstruction(
            wazeInstruction,
            correlationId: 'test_ext_1',
          );

          expect(arbitration.action, equals(AutoArbitrationAction.ignored));
          expect(arbitration.reason, contains('Navegación interna'));
        },
      );

      test(
        'Transmite maniobra al Tripper Pod en modo AUTO y respeta cadencia',
        () async {
          final manager = InternalNavigationSessionManager.instance;
          await manager.startSession(
            route: sampleRoute,
            destination: Destination(
              id: 'test_1',
              title: 'Nevada',
              coordinates: Coordinates(4.895, -75.322),
            ),
            locationService: fakeLocation,
            bleService: fakeBle,
            voiceService: fakeVoice,
            arbiter: arbiter,
            selectedSourceProvider: () => SelectedNavigationSourceType.auto,
          );

          // Emitir primera posición GPS
          fakeLocation.emit(
            GpsPosition(
              coordinates: Coordinates(5.068, -75.517),
              accuracyMeters: 5.0,
              speedMps: 10.0,
              timestamp: DateTime.now(),
            ),
          );

          // Pequeño ciclo de bombeo asíncrono
          await Future<void>.delayed(const Duration(milliseconds: 50));

          expect(fakeBle.sentManeuvers.isNotEmpty, isTrue);
          final firstTx = fakeBle.sentManeuvers.first;
          expect(firstTx.maneuverType, isNotNull);
          expect(manager.lastGpsPosition, isNotNull);
        },
      );

      test(
        'Detiene sesión limpiamente y restaura capacidad del árbitro externo',
        () async {
          final manager = InternalNavigationSessionManager.instance;
          await manager.startSession(
            route: sampleRoute,
            locationService: fakeLocation,
            bleService: fakeBle,
            voiceService: fakeVoice,
            arbiter: arbiter,
            selectedSourceProvider: () => SelectedNavigationSourceType.auto,
          );

          expect(manager.isNavigating, isTrue);
          expect(arbiter.isInternalNavigationActive, isTrue);

          await manager.stopSession();

          expect(manager.isNavigating, isFalse);
          expect(arbiter.isInternalNavigationActive, isFalse);
          expect(fakeBle.stopNavigationCalled, isTrue);
          expect(fakeBle.clearPacketCalled, isTrue);

          // Tras detener la sesión, las notificaciones externas vuelven a ser procesadas
          final wazeInstruction = BridgeNavigationInstruction(
            rawTitle: 'En 300 m',
            rawText: 'Gira a la izquierda',
            source: BridgeSourceType.waze,
            status: BridgeInstructionStatus.recognized,
            maneuverType: ManeuverType.left,
            distanceMeters: 300,
            receivedAt: DateTime.now(),
          );

          final arbitration = arbiter.processInstruction(
            wazeInstruction,
            correlationId: 'test_ext_2',
          );

          expect(arbitration.action, equals(AutoArbitrationAction.activated));
          expect(arbitration.shouldTransmitToBle, isTrue);
        },
      );

      test(
        'updateRouteAfterRecalculation resuelve la primera maniobra útil y evita atasco en depart/0m (0x3C)',
        () async {
          final manager = InternalNavigationSessionManager.instance;
          await manager.startSession(
            route: sampleRoute,
            destination: Destination(
              id: 'test_recalc',
              title: 'Nevada',
              coordinates: Coordinates(4.895, -75.322),
            ),
            locationService: fakeLocation,
            bleService: fakeBle,
            voiceService: fakeVoice,
            arbiter: arbiter,
            selectedSourceProvider: () => SelectedNavigationSourceType.auto,
          );

          final recalculatedOrigin = Coordinates(5.0500, -75.5000);
          final recalculatedTurn = Coordinates(5.0545, -75.5000); // ~500m al norte
          final recalculatedDest = Coordinates(5.0545, -75.5050); // ~555m al oeste

          final recalculatedRoute = CalculatedRoute(
            summary: 'Ruta recalculada',
            routePlan: RoutePlan(
              origin: recalculatedOrigin,
              destination: recalculatedDest,
              estimatedDuration: const Duration(minutes: 4),
              geometry: [recalculatedOrigin, recalculatedTurn, recalculatedDest],
              totalDistanceMeters: 1055.0,
              maneuvers: [
                Maneuver(
                  instructionText: 'Sal hacia el norte',
                  type: ManeuverType.depart,
                  location: recalculatedOrigin,
                  distanceMeters: 500.0,
                  roadName: 'Calle 10',
                ),
                Maneuver(
                  instructionText: 'Gira a la izquierda por Carrera 23',
                  type: ManeuverType.left,
                  location: recalculatedTurn,
                  distanceMeters: 555.0,
                  roadName: 'Carrera 23',
                ),
                Maneuver(
                  instructionText: 'Llegada a destino',
                  type: ManeuverType.arrive,
                  location: recalculatedDest,
                  distanceMeters: 0.0,
                  roadName: 'Destino',
                ),
              ],
            ),
          );

          fakeBle.sentManeuvers.clear();
          await manager.updateRouteAfterRecalculation(recalculatedRoute);

          // Debe resolver y enviar la primera maniobra real (index 1, left) sin quedar en depart/0m (0x3C)
          expect(manager.lastResolvedStep, isNotNull);
          expect(manager.lastResolvedStep!.maneuverIndex, equals(1));
          expect(
            manager.lastResolvedStep!.activeManeuver.type,
            equals(ManeuverType.left),
          );
          expect(fakeBle.sentManeuvers, isNotEmpty);
          expect(
            fakeBle.sentManeuvers.every(
              (p) =>
                  p.maneuverType != TripperManeuverType.depart &&
                  p.toProtocolPacket()[2] != 0x3C,
            ),
            isTrue,
          );
          expect(
            fakeBle.sentManeuvers.last.maneuverType,
            equals(TripperManeuverType.turnLeft),
          );
          expect(fakeBle.sentManeuvers.last.toProtocolPacket()[2], equals(0x14));
          expect(fakeBle.sentManeuvers.last.distanceMeters, greaterThan(400));

          // Al recibir un fix GPS en el origen exacto (distancia recorrida 0m), tampoco regresa a depart/0m
          fakeLocation.emit(
            GpsPosition(
              coordinates: recalculatedOrigin,
              accuracyMeters: 5.0,
              speedMps: 0.0,
              timestamp: DateTime.now(),
            ),
          );
          await Future<void>.delayed(const Duration(milliseconds: 50));

          expect(
            fakeBle.sentManeuvers.any(
              (p) =>
                  p.maneuverType == TripperManeuverType.depart ||
                  p.toProtocolPacket()[2] == 0x3C,
            ),
            isFalse,
          );
        },
      );

      test(
        'Con curveGuidanceEnabled == true en tramo recto prolongado (isHighwayStraightContinuation == true) despacha opcode de curva y distancia',
        () async {
          // Construir ruta de carretera > 2.2 km con una curva cerrada a la derecha (~60°, radio compacto)
          // comenzando a ~40 m del origen y sin maniobras discretas intermedias.
          final p0 = Coordinates(5.0000, -75.5000);
          final p1 = p0.project(0.0, 40.0); // 40 m recto hacia el norte
          final p2 = p1.project(15.0, 20.0);
          final p3 = p2.project(35.0, 20.0);
          final p4 = p3.project(60.0, 20.0);
          final p5 = p4.project(60.0, 2200.0); // > 2 km hasta destino

          final curvedHighwayRoute = CalculatedRoute(
            summary: 'Autopista del Café',
            routePlan: RoutePlan(
              origin: p0,
              destination: p5,
              estimatedDuration: const Duration(minutes: 4),
              geometry: [p0, p1, p2, p3, p4, p5],
              totalDistanceMeters: 2300.0,
              maneuvers: [
                Maneuver(
                  instructionText: 'Inicia por Autopista del Café',
                  type: ManeuverType.depart,
                  location: p0,
                  distanceMeters: 2300.0,
                  roadName: 'Autopista del Café',
                ),
                Maneuver(
                  instructionText: 'Llegada a destino',
                  type: ManeuverType.arrive,
                  location: p5,
                  distanceMeters: 0.0,
                  roadName: 'Destino',
                ),
              ],
            ),
          );

          final manager = InternalNavigationSessionManager.instance;
          await manager.startSession(
            route: curvedHighwayRoute,
            destination: Destination(
              id: 'dest_curve_1',
              title: 'Destino Carretera',
              coordinates: p5,
            ),
            locationService: fakeLocation,
            bleService: fakeBle,
            voiceService: fakeVoice,
            arbiter: arbiter,
            selectedSourceProvider: () => SelectedNavigationSourceType.auto,
            curveGuidanceEnabled: true,
          );

          fakeLocation.emit(
            GpsPosition(
              coordinates: p0,
              accuracyMeters: 4.0,
              speedMps: 15.0,
              headingDegrees: 0.0,
              timestamp: DateTime.now(),
            ),
          );
          await Future<void>.delayed(const Duration(milliseconds: 50));

          expect(manager.lastResolvedStep?.isHighwayStraightContinuation, isTrue);
          expect(manager.currentCurvatureInfo?.hasActiveCurve, isTrue);
          expect(fakeBle.sentManeuvers, isNotEmpty);

          final curvePayload = fakeBle.sentManeuvers.last;
          expect(
            curvePayload.maneuverType,
            equals(TripperManeuverType.sharpRight),
          );
          expect(curvePayload.toProtocolPacket()[2], equals(0x17));
          expect(curvePayload.distanceMeters, lessThanOrEqualTo(120));

          // Al desactivar curveGuidanceEnabled, prevalece estrictamente la continuación recta (0x09)
          fakeBle.sentManeuvers.clear();
          manager.curveGuidanceEnabled = false;
          fakeLocation.emit(
            GpsPosition(
              coordinates: p0.project(0.0, 5.0),
              accuracyMeters: 4.0,
              speedMps: 15.0,
              headingDegrees: 0.0,
              timestamp: DateTime.now().add(const Duration(seconds: 2)),
            ),
          );
          await Future<void>.delayed(const Duration(milliseconds: 50));

          expect(fakeBle.sentManeuvers, isNotEmpty);
          expect(
            fakeBle.sentManeuvers.last.maneuverType,
            equals(TripperManeuverType.straight),
          );
          expect(fakeBle.sentManeuvers.last.toProtocolPacket()[2], equals(0x09));
          expect(fakeBle.sentManeuvers.last.distanceMeters, greaterThan(1500));
        },
      );

      test(
        'Con maniobra discreta próxima (isHighwayStraightContinuation == false) prevalece la maniobra principal sobre cualquier curva',
        () async {
          final p0 = Coordinates(5.0000, -75.5000);
          final p1 = p0.project(0.0, 35.0);
          final p2 = p1.project(15.0, 20.0);
          final p3 = p2.project(35.0, 20.0);
          final p4 = p3.project(55.0, 20.0);
          final pTurn = p4.project(55.0, 300.0); // Giro discreto a ~395 m (< 1500 m)
          final pDest = pTurn.project(325.0, 400.0);

          final routeWithUpcomingTurn = CalculatedRoute(
            summary: 'Vía con giro próximo',
            routePlan: RoutePlan(
              origin: p0,
              destination: pDest,
              estimatedDuration: const Duration(minutes: 2),
              geometry: [p0, p1, p2, p3, p4, pTurn, pDest],
              totalDistanceMeters: 800.0,
              maneuvers: [
                Maneuver(
                  instructionText: 'Salida',
                  type: ManeuverType.depart,
                  location: p0,
                  distanceMeters: 395.0,
                  roadName: 'Vía Local',
                ),
                Maneuver(
                  instructionText: 'Gira a la izquierda en Calle 20',
                  type: ManeuverType.left,
                  location: pTurn,
                  distanceMeters: 400.0,
                  roadName: 'Calle 20',
                ),
                Maneuver(
                  instructionText: 'Llegada',
                  type: ManeuverType.arrive,
                  location: pDest,
                  distanceMeters: 0.0,
                  roadName: 'Destino',
                ),
              ],
            ),
          );

          final manager = InternalNavigationSessionManager.instance;
          await manager.startSession(
            route: routeWithUpcomingTurn,
            destination: Destination(
              id: 'dest_discrete_priority',
              title: 'Calle 20',
              coordinates: pDest,
            ),
            locationService: fakeLocation,
            bleService: fakeBle,
            voiceService: fakeVoice,
            arbiter: arbiter,
            selectedSourceProvider: () => SelectedNavigationSourceType.auto,
            curveGuidanceEnabled: true,
          );

          fakeLocation.emit(
            GpsPosition(
              coordinates: p0,
              accuracyMeters: 4.0,
              speedMps: 12.0,
              headingDegrees: 0.0,
              timestamp: DateTime.now(),
            ),
          );
          await Future<void>.delayed(const Duration(milliseconds: 50));

          expect(
            manager.lastResolvedStep?.isHighwayStraightContinuation,
            isFalse,
          );
          expect(manager.currentCurvatureInfo?.hasActiveCurve, isTrue);
          expect(fakeBle.sentManeuvers, isNotEmpty);
          expect(
            fakeBle.sentManeuvers.last.maneuverType,
            equals(TripperManeuverType.turnLeft),
          );
          expect(fakeBle.sentManeuvers.last.toProtocolPacket()[2], equals(0x14));
          expect(fakeBle.sentManeuvers.last.distanceMeters, greaterThan(300));
        },
      );

      test(
        'Cuando GpxTrackingStatus pasa a lowAccuracy u offRoute limpia _currentCurvatureInfo y deja de emitir la flecha de curva congelada',
        () async {
          final p0 = Coordinates(5.0000, -75.5000);
          final p1 = p0.project(0.0, 40.0);
          final p2 = p1.project(15.0, 20.0);
          final p3 = p2.project(35.0, 20.0);
          final p4 = p3.project(60.0, 20.0);
          final p5 = p4.project(60.0, 2200.0);

          final curvedHighwayRoute = CalculatedRoute(
            summary: 'Autopista del Café',
            routePlan: RoutePlan(
              origin: p0,
              destination: p5,
              estimatedDuration: const Duration(minutes: 4),
              geometry: [p0, p1, p2, p3, p4, p5],
              totalDistanceMeters: 2300.0,
              maneuvers: [
                Maneuver(
                  instructionText: 'Inicia por Autopista del Café',
                  type: ManeuverType.depart,
                  location: p0,
                  distanceMeters: 2300.0,
                  roadName: 'Autopista del Café',
                ),
                Maneuver(
                  instructionText: 'Llegada a destino',
                  type: ManeuverType.arrive,
                  location: p5,
                  distanceMeters: 0.0,
                  roadName: 'Destino',
                ),
              ],
            ),
          );

          final manager = InternalNavigationSessionManager.instance;
          await manager.startSession(
            route: curvedHighwayRoute,
            destination: Destination(
              id: 'dest_curve_tracking_guard',
              title: 'Destino Carretera',
              coordinates: p5,
            ),
            locationService: fakeLocation,
            bleService: fakeBle,
            voiceService: fakeVoice,
            arbiter: arbiter,
            selectedSourceProvider: () => SelectedNavigationSourceType.auto,
            curveGuidanceEnabled: true,
          );

          // 1. Tracking GPS válido: se detecta y despacha la curva derecha (0x17)
          final t0 = DateTime.now();
          fakeLocation.emit(
            GpsPosition(
              coordinates: p0,
              accuracyMeters: 4.0,
              speedMps: 15.0,
              headingDegrees: 0.0,
              timestamp: t0,
            ),
          );
          await Future<void>.delayed(const Duration(milliseconds: 50));

          expect(
            manager.activeTracker?.status,
            equals(GpxTrackingStatus.tracking),
          );
          expect(manager.currentCurvatureInfo?.hasActiveCurve, isTrue);
          expect(fakeBle.sentManeuvers.last.toProtocolPacket()[2], equals(0x17));

          // 2. Transición a lowAccuracy (> 65 m): limpia curvatura y vuelve a recta (0x09)
          fakeBle.sentManeuvers.clear();
          fakeLocation.emit(
            GpsPosition(
              coordinates: p0,
              accuracyMeters: 90.0,
              speedMps: 15.0,
              headingDegrees: 0.0,
              timestamp: t0.add(const Duration(seconds: 2)),
            ),
          );
          await Future<void>.delayed(const Duration(milliseconds: 50));

          expect(
            manager.activeTracker?.status,
            equals(GpxTrackingStatus.lowAccuracy),
          );
          expect(manager.currentCurvatureInfo, isNull);
          expect(fakeBle.sentManeuvers, isNotEmpty);
          expect(
            fakeBle.sentManeuvers.last.maneuverType,
            equals(TripperManeuverType.straight),
          );
          expect(fakeBle.sentManeuvers.last.toProtocolPacket()[2], equals(0x09));

          // 3. Recuperar tracking válido (desplazamiento plausible < 140 km/h) y luego salir a offRoute
          fakeLocation.emit(
            GpsPosition(
              coordinates: p0.project(0.0, 0.5),
              accuracyMeters: 4.0,
              speedMps: 15.0,
              headingDegrees: 0.0,
              timestamp: t0.add(const Duration(seconds: 4)),
            ),
          );
          await Future<void>.delayed(const Duration(milliseconds: 60));
          expect(
            manager.activeTracker?.status,
            equals(GpxTrackingStatus.tracking),
          );
          expect(manager.currentCurvatureInfo?.hasActiveCurve, isTrue);

          fakeBle.sentManeuvers.clear();
          // Emitir 4 muestras consistentes 120 m fuera del trazado:
          // la 1ra se aísla por salto cinemático, la 2da confirma la nueva posición física
          // y con 3 muestras confirmadas > 45 m el tracker pasa a offRoute.
          final offRouteBase = p0.project(90.0, 120.0);
          for (int i = 0; i < 4; i++) {
            fakeLocation.emit(
              GpsPosition(
                coordinates: offRouteBase,
                accuracyMeters: 5.0,
                speedMps: 10.0,
                headingDegrees: 0.0,
                timestamp: t0.add(Duration(seconds: 10 + i * 2)),
              ),
            );
            await Future<void>.delayed(const Duration(milliseconds: 60));
          }

          expect(
            manager.activeTracker?.status,
            equals(GpxTrackingStatus.offRoute),
          );
          expect(manager.currentCurvatureInfo, isNull);
          expect(fakeBle.sentManeuvers, isNotEmpty);
          expect(
            fakeBle.sentManeuvers.last.maneuverType,
            equals(TripperManeuverType.straight),
          );
          expect(fakeBle.sentManeuvers.last.toProtocolPacket()[2], equals(0x09));
        },
      );
    },
  );
}
