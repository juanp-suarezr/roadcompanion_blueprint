import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:road_companion/app/state/app_settings_service.dart';
import 'package:road_companion/app/state/app_settings_state.dart';
import 'package:road_companion/domain/entities/coordinates.dart';
import 'package:road_companion/domain/entities/maneuver.dart';
import 'package:road_companion/domain/entities/maneuver_type.dart';
import 'package:road_companion/domain/entities/route_plan.dart';
import 'package:road_companion/features/navigation/domain/entities/calculated_route.dart';
import 'package:road_companion/features/navigation/domain/entities/destination.dart';
import 'package:road_companion/features/navigation/domain/entities/gps_position.dart';
import 'package:road_companion/features/navigation/domain/entities/tripper_connection_state.dart';
import 'package:road_companion/features/navigation/domain/entities/tripper_maneuver_payload.dart';
import 'package:road_companion/features/navigation/domain/services/auto_navigation_source_arbiter.dart';
import 'package:road_companion/features/navigation/domain/services/geocoding_service.dart';
import 'package:road_companion/features/navigation/domain/services/location_service.dart';
import 'package:road_companion/features/navigation/domain/services/navigation_source.dart';
import 'package:road_companion/features/navigation/domain/services/routing_service.dart';
import 'package:road_companion/features/navigation/domain/services/tripper_ble_service.dart';
import 'package:road_companion/features/navigation/domain/services/voice_navigation_service.dart';
import 'package:road_companion/features/navigation/infrastructure/services/internal_navigation_session_manager.dart';
import 'package:road_companion/features/navigation/presentation/navigation_screen.dart';
import 'package:road_companion/features/navigation/presentation/widgets/route_overview_card.dart';

class _LifecycleFakeLocationService implements LocationService {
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

  void emit(GpsPosition pos) => _gpsCtrl.add(pos);

  void dispose() {
    _gpsCtrl.close();
  }
}

class _LifecycleFakeBleService implements TripperBleService {
  final _stateCtrl = StreamController<TripperConnectionState>.broadcast();
  final TripperConnectionState _currentState = TripperConnectionState.connected;
  final List<TripperManeuverPayload> dispatchedManeuvers = [];
  bool stopNavigationCalled = false;
  bool clearPacketCalled = false;

  @override
  TripperConnectionState get currentState => _currentState;

  @override
  Stream<TripperConnectionState> get stateStream => _stateCtrl.stream;

  @override
  Future<bool> sendManeuver(TripperManeuverPayload payload) async {
    dispatchedManeuvers.add(payload);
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

class _LifecycleFakeVoiceService implements VoiceNavigationService {
  bool _muted = false;
  int guidanceCallCount = 0;
  bool disposeCalled = false;

  @override
  bool get isMuted => _muted;

  @override
  set isMuted(bool value) => _muted = value;

  @override
  void toggleMute() => _muted = !_muted;

  @override
  bool get isAvailable => true;

  @override
  VoiceServiceStatus get status => VoiceServiceStatus.ready;

  @override
  String? get statusMessage => null;

  @override
  String? get lastSpokenText => null;

  @override
  Stream<VoiceServiceStatus> get statusStream => const Stream.empty();

  @override
  Future<void> init() async {}
  @override
  Future<bool> testVoice({String? sampleText}) async => true;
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
  }) async {
    guidanceCallCount++;
  }
  @override
  Future<void> announceOffRoute() async {}
  @override
  Future<void> announceDestinationReached() async {}
  @override
  void resetGuidance() {}
  @override
  void dispose() {
    disposeCalled = true;
  }
}

class _InMemorySettingsService extends AppSettingsService {
  SelectedNavigationSourceType source = SelectedNavigationSourceType.auto;

  _InMemorySettingsService() : super(null);

  @override
  SelectedNavigationSourceType loadSelectedNavigationSource() => source;

  @override
  Future<bool> saveSelectedNavigationSource(
    SelectedNavigationSourceType s,
  ) async {
    source = s;
    return true;
  }
}

class _LifecycleFakeGeocodingService implements GeocodingService {
  final List<Destination> results;
  _LifecycleFakeGeocodingService(this.results);

  @override
  Future<List<Destination>> search(
    String query, {
    Coordinates? proximityHint,
    int limit = 10,
  }) async => results;

  @override
  Future<List<Destination>> searchNearbyCategory({
    required String category,
    required Coordinates center,
    int limit = 15,
  }) async => results;

  @override
  Future<Destination?> reverseGeocode(Coordinates coordinates) async => null;
}

class _LifecycleFakeRoutingService implements RoutingService {
  final CalculatedRoute route;
  _LifecycleFakeRoutingService(this.route);

  @override
  Future<CalculatedRoute> calculateRoute({
    required Coordinates origin,
    required Coordinates destination,
  }) async => route;

  @override
  Future<List<CalculatedRoute>> calculateRoutesWithAlternatives({
    required Coordinates origin,
    required Coordinates destination,
  }) async => [route];

  @override
  Future<CalculatedRoute> calculateMultistopRoute({
    required Coordinates origin,
    required List<Coordinates> waypoints,
    required Coordinates destination,
  }) async => route;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _LifecycleFakeLocationService fakeLocation;
  late _LifecycleFakeBleService fakeBle;
  late _LifecycleFakeVoiceService fakeVoice;
  late AutoNavigationSourceArbiter arbiter;
  late AppSettingsState settingsState;

  final sampleRoute = CalculatedRoute(
    routePlan: RoutePlan(
      origin: Coordinates(5.0680, -75.5170),
      destination: Coordinates(5.0750, -75.5100),
      estimatedDuration: const Duration(minutes: 15),
      geometry: [
        Coordinates(5.0680, -75.5170),
        Coordinates(5.0700, -75.5150),
        Coordinates(5.0720, -75.5130),
        Coordinates(5.0750, -75.5100),
      ],
      totalDistanceMeters: 1200.0,
      maneuvers: [
        Maneuver(
          instructionText: 'Sal por Avenida Central',
          type: ManeuverType.depart,
          location: Coordinates(5.0680, -75.5170),
          distanceMeters: 300.0,
          roadName: 'Avenida Central',
        ),
        Maneuver(
          instructionText: 'Gira a la derecha por Calle 50',
          type: ManeuverType.right,
          location: Coordinates(5.0700, -75.5150),
          distanceMeters: 500.0,
          roadName: 'Calle 50',
        ),
        Maneuver(
          instructionText: 'Llegada a destino',
          type: ManeuverType.arrive,
          location: Coordinates(5.0750, -75.5100),
          distanceMeters: 0.0,
          roadName: 'Destino Final',
        ),
      ],
    ),
    summary: 'Avenida Central a Calle 50',
  );

  setUp(() {
    InternalNavigationSessionManager.resetForTesting();
    fakeLocation = _LifecycleFakeLocationService();
    fakeBle = _LifecycleFakeBleService();
    fakeVoice = _LifecycleFakeVoiceService();
    arbiter = AutoNavigationSourceArbiter();
    AutoNavigationSourceArbiter.setMockInstance(arbiter);
    settingsState = AppSettingsState(_InMemorySettingsService());
  });

  tearDown(() {
    InternalNavigationSessionManager.resetForTesting();
    AutoNavigationSourceArbiter.setMockInstance(null);
    fakeLocation.dispose();
  });

  Widget buildTestHost(Widget child) {
    return MaterialApp(
      home: AppSettingsScope(settings: settingsState, child: child),
    );
  }

  group('InternalNavigationSessionManager - Validación de Ciclo de Vida Desacoplado', () {
    testWidgets(
      'Demuestra que el tracker y el despacho BLE sobreviven a la destrucción de NavigationScreen',
      (tester) async {
        final manager = InternalNavigationSessionManager.instance;

        // 1. Montar pantalla de navegación inicial
        await tester.pumpWidget(
          buildTestHost(
            NavigationScreen(
              locationService: fakeLocation,
              tripperBleService: fakeBle,
              voiceService: fakeVoice,
            ),
          ),
        );
        await tester.pump();

        // Iniciar sesión activa de navegación interna
        final started = await manager.startSession(
          route: sampleRoute,
          destination: Destination(
            id: 'dest_test_1',
            title: 'Calle 50',
            coordinates: Coordinates(5.0750, -75.5100),
          ),
          locationService: fakeLocation,
          bleService: fakeBle,
          voiceService: fakeVoice,
          arbiter: arbiter,
          selectedSourceProvider: () => SelectedNavigationSourceType.auto,
        );

        expect(started, isTrue);
        expect(manager.isNavigating, isTrue);
        expect(arbiter.isInternalNavigationActive, isTrue);
        final initialTracker = manager.activeTracker;
        expect(initialTracker, isNotNull);

        // 2. Recibir primera posición GPS simulada
        fakeLocation.emit(
          GpsPosition(
            coordinates: Coordinates(5.0680, -75.5170),
            accuracyMeters: 4.0,
            speedMps: 8.0,
            timestamp: DateTime.now(),
          ),
        );
        await tester.pump(const Duration(milliseconds: 100));

        // 3. Comprobar primera maniobra generada y despachada a BLE
        expect(fakeBle.dispatchedManeuvers, isNotEmpty);
        final firstBleCount = fakeBle.dispatchedManeuvers.length;
        final firstManeuver = fakeBle.dispatchedManeuvers.first;
        expect(firstManeuver.isSupported, isTrue);

        // 4. DESTRUIR / REEMPLAZAR NavigationScreen (simulando cambio a Settings o Home)
        await tester.pumpWidget(
          buildTestHost(
            const Scaffold(
              body: Center(child: Text('Pantalla Home o Ajustes')),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // 5. Verificar que la sesión permanece activa en el manager tras destruir el widget
        expect(manager.isNavigating, isTrue);
        expect(manager.activeTracker, equals(initialTracker));
        expect(manager.activeTracker!.isDisposed, isFalse);

        // 6. Recibir nueva posición GPS mientras NavigationScreen NO existe en el árbol
        // Se avanza sobre la geometría hacia Coordinates(5.0700, -75.5150)
        // Se emite la posición confirmada
        final newPos = GpsPosition(
          coordinates: Coordinates(5.0690, -75.5160),
          accuracyMeters: 3.5,
          speedMps: 11.0,
          timestamp: DateTime.now().add(const Duration(seconds: 3)),
        );
        fakeLocation.emit(newPos);
        fakeLocation.emit(newPos);
        await tester.pump(const Duration(milliseconds: 100));

        // 7. Generar segunda actualización de maniobra
        // 8. Comprobar que la segunda instrucción llegó al pipeline BLE sin depender de la pantalla
        expect(fakeBle.dispatchedManeuvers.length, greaterThan(firstBleCount));
        final secondManeuver = fakeBle.dispatchedManeuvers.last;
        expect(secondManeuver.isSupported, isTrue);

        // 9. Reabrir NavigationScreen y comprobar que se enlaza sin duplicar trackers ni suscripciones
        await tester.pumpWidget(
          buildTestHost(
            NavigationScreen(
              locationService: fakeLocation,
              tripperBleService: fakeBle,
              voiceService: fakeVoice,
            ),
          ),
        );
        await tester.pump();

        expect(manager.activeTracker, equals(initialTracker));
        expect(manager.isNavigating, isTrue);

        // 10. Finalización explícita cancela recursos limpia y completamente
        await manager.stopSession();
        expect(manager.isNavigating, isFalse);
        expect(arbiter.isInternalNavigationActive, isFalse);
        expect(fakeBle.stopNavigationCalled, isTrue);
        expect(fakeBle.clearPacketCalled, isTrue);

        await tester.pumpWidget(const SizedBox());
      },
    );

    testWidgets(
      'Cancelar vista previa de ruta sin navegación interna activa NO invoca clearActiveNavPacket ni stopNavigation en BLE',
      (tester) async {
        tester.view.physicalSize = const Size(1080, 2400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final dest = Destination(
          id: 'dest_preview_1',
          title: 'Destino Vista Previa',
          subtitle: 'Manizales, Caldas',
          coordinates: Coordinates(5.0750, -75.5100),
        );
        final fakeGeocoding = _LifecycleFakeGeocodingService([dest]);
        final fakeRouting = _LifecycleFakeRoutingService(sampleRoute);

        await tester.pumpWidget(
          buildTestHost(
            NavigationScreen(
              locationService: fakeLocation,
              geocodingService: fakeGeocoding,
              routingService: fakeRouting,
              tripperBleService: fakeBle,
              voiceService: fakeVoice,
            ),
          ),
        );
        await tester.pump();

        // Abrir búsqueda, seleccionar destino y cargar vista previa sin iniciar navegación interna
        await tester.tap(find.text('Buscar destino o municipio...'));
        await tester.pumpAndSettle();

        await tester.enterText(find.byType(TextField), 'Destino');
        await tester.pump(const Duration(milliseconds: 1100));
        await tester.pumpAndSettle();

        await tester.tap(find.text('Destino Vista Previa'));
        await tester.pumpAndSettle();

        expect(find.byType(RouteOverviewCard), findsOneWidget);
        expect(InternalNavigationSessionManager.instance.isNavigating, isFalse);

        // Cancelar la vista previa (invoca _cancelCalculatedRoute sin sesión interna activa)
        await tester.tap(find.byTooltip('Cancelar ruta'));
        await tester.pumpAndSettle();

        // La vista previa desaparece, pero BLE NO fue tocado (protege Google Maps/Waze en curso)
        expect(find.byType(RouteOverviewCard), findsNothing);
        expect(fakeBle.clearPacketCalled, isFalse);
        expect(fakeBle.stopNavigationCalled, isFalse);

        // Desmontar pantalla sin navegación interna activa
        await tester.pumpWidget(const SizedBox());
      },
    );

    testWidgets(
      'Navegación interna activa emite una sola vez a BLE y TTS (sin doble despacho) y dispose() no cierra _voiceService mientras la sesión sigue activa',
      (tester) async {
        tester.view.physicalSize = const Size(1080, 2400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final manager = InternalNavigationSessionManager.instance;

        // 1. Iniciar sesión interna activa antes de montar NavigationScreen para que la pantalla
        //    se enlace también a _activeTracker (_onActiveTrackerProgress) como en ruta real
        final started = await manager.startSession(
          route: sampleRoute,
          destination: Destination(
            id: 'dest_single_dispatch',
            title: 'Calle 50',
            coordinates: Coordinates(5.0750, -75.5100),
          ),
          locationService: fakeLocation,
          bleService: fakeBle,
          voiceService: fakeVoice,
          arbiter: arbiter,
          selectedSourceProvider: () => SelectedNavigationSourceType.auto,
        );
        expect(started, isTrue);

        await tester.pumpWidget(
          buildTestHost(
            NavigationScreen(
              locationService: fakeLocation,
              tripperBleService: fakeBle,
              voiceService: fakeVoice,
            ),
          ),
        );
        await tester.pump();

        // 2. Emitir una sola posición GPS y verificar despacho único a BLE y TTS
        fakeLocation.emit(
          GpsPosition(
            coordinates: Coordinates(5.0680, -75.5170),
            accuracyMeters: 4.0,
            speedMps: 8.0,
            timestamp: DateTime.now(),
          ),
        );
        await tester.pump(const Duration(milliseconds: 100));

        expect(
          fakeBle.dispatchedManeuvers.length,
          equals(1),
          reason: 'Solo InternalNavigationSessionManager debe despachar a BLE',
        );
        expect(
          fakeVoice.guidanceCallCount,
          equals(1),
          reason: 'Solo InternalNavigationSessionManager debe despachar a TTS',
        );

        // 3. Desmontar NavigationScreen mientras la sesión interna sigue activa:
        //    _voiceService.dispose() NO debe invocarse
        await tester.pumpWidget(const SizedBox());
        await tester.pumpAndSettle();

        expect(manager.isNavigating, isTrue);
        expect(fakeVoice.disposeCalled, isFalse);

        // 4. Al finalizar la sesión interna y desmontar una nueva instancia en reposo, sí se libera _voiceService
        await manager.stopSession();
        expect(manager.isNavigating, isFalse);

        await tester.pumpWidget(
          buildTestHost(
            NavigationScreen(
              locationService: fakeLocation,
              tripperBleService: fakeBle,
              voiceService: fakeVoice,
            ),
          ),
        );
        await tester.pump();
        await tester.pumpWidget(const SizedBox());
        await tester.pumpAndSettle();

        expect(fakeVoice.disposeCalled, isTrue);
      },
    );
  });
}
