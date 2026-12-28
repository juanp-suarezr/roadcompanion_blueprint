import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:road_companion/core/network/sync_service.dart';
import 'package:road_companion/domain/entities/coordinates.dart';
import 'package:road_companion/domain/entities/route_plan.dart';
import 'package:road_companion/features/entitlements/domain/entities/entitlement_snapshot.dart';
import 'package:road_companion/features/entitlements/domain/entities/user_tier.dart';
import 'package:road_companion/features/entitlements/domain/repositories/entitlement_repository.dart';
import 'package:road_companion/features/entitlements/domain/services/entitlement_service.dart';
import 'package:road_companion/features/fuel_tracker/domain/entities/trip_session.dart';
import 'package:road_companion/features/fuel_tracker/domain/services/trip_distance_tracker.dart';
import 'package:road_companion/features/fuel_tracker/infrastructure/repositories/shared_preferences_trip_session_repository.dart';
import 'package:road_companion/features/navigation/domain/entities/calculated_route.dart';
import 'package:road_companion/features/navigation/domain/entities/destination.dart';
import 'package:road_companion/features/navigation/domain/entities/tripper_connection_state.dart';
import 'package:road_companion/features/navigation/domain/services/geocoding_service.dart';
import 'package:road_companion/features/navigation/domain/services/routing_service.dart';
import 'package:road_companion/features/trips/domain/services/trip_route_estimator_service.dart';
import 'package:road_companion/features/trips/presentation/screens/my_trips_screen.dart';

class _InMemoryEntitlementRepo implements EntitlementRepository {
  EntitlementSnapshot _snapshot;
  _InMemoryEntitlementRepo(this._snapshot);

  @override
  Future<void> clear() async =>
      _snapshot = EntitlementSnapshot(tier: UserTier.free);

  @override
  Future<EntitlementSnapshot?> load() async => _snapshot;

  @override
  Future<void> save(EntitlementSnapshot snapshot) async => _snapshot = snapshot;
}

class _ControlledLocationProvider
    implements TripLocationProvider, TripCurrentPositionProvider {
  final StreamController<TripLocationSample> _controller =
      StreamController<TripLocationSample>.broadcast();
  final List<TripLocationSample?> snapshots;
  int _idx = 0;

  _ControlledLocationProvider({this.snapshots = const []});

  @override
  Future<bool> hasLocationAccess() async => true;

  @override
  Stream<TripLocationSample> getPositionStream({
    int distanceFilterMeters = 15,
  }) => _controller.stream;

  @override
  Future<TripLocationSample?> getCurrentPositionSnapshot({
    Duration timeLimit = const Duration(seconds: 4),
  }) async {
    if (_idx >= snapshots.length) return null;
    return snapshots[_idx++];
  }

  void emit(TripLocationSample sample) => _controller.add(sample);

  Future<void> dispose() => _controller.close();
}

class _FakeGeocodingService implements GeocodingService {
  final Map<String, Coordinates> catalog;
  _FakeGeocodingService(this.catalog);

  @override
  Future<List<Destination>> search(
    String query, {
    Coordinates? proximityHint,
    int limit = 10,
  }) async {
    final key = query.trim().toLowerCase();
    final coord = catalog[key];
    if (coord == null) return const [];
    return [
      Destination(
        id: 'fake_$key',
        title: query.trim(),
        subtitle: 'Risaralda, Colombia',
        coordinates: coord,
        category: 'place',
      ),
    ];
  }

  @override
  Future<List<Destination>> searchNearbyCategory({
    required String category,
    required Coordinates center,
    int limit = 15,
  }) async => const [];

  @override
  Future<Destination?> reverseGeocode(Coordinates coordinates) async => null;
}

class _FakeRoutingService implements RoutingService {
  final double distanceMeters;
  int multistopCalls = 0;
  int directCalls = 0;

  _FakeRoutingService({required this.distanceMeters});

  CalculatedRoute _buildRoute(Coordinates origin, Coordinates destination) {
    final plan = RoutePlan(
      origin: origin,
      destination: destination,
      totalDistanceMeters: distanceMeters,
      estimatedDuration: const Duration(minutes: 25),
      geometry: [origin, destination],
      maneuvers: const [],
    );
    return CalculatedRoute(
      routePlan: plan,
      summary: 'Estimada por OSRM',
    );
  }

  @override
  Future<CalculatedRoute> calculateRoute({
    required Coordinates origin,
    required Coordinates destination,
  }) async {
    directCalls += 1;
    return _buildRoute(origin, destination);
  }

  @override
  Future<CalculatedRoute> calculateMultistopRoute({
    required Coordinates origin,
    required List<Coordinates> waypoints,
    required Coordinates destination,
  }) async {
    multistopCalls += 1;
    return _buildRoute(origin, destination);
  }

  @override
  Future<List<CalculatedRoute>> calculateRoutesWithAlternatives({
    required Coordinates origin,
    required Coordinates destination,
  }) async => [_buildRoute(origin, destination)];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('1. GPS incompleto (>= 5 min) y conservación de fuente (Google Maps / Waze)', () {
    test(
      'Guarda viajes >= 5 min con sin_segmento_valido (distanceKm=0, incompleteGps=true) y conserva navigationApp aunque se cancele la guía',
      () async {
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        final repo = SharedPreferencesTripSessionRepository(prefs: prefs);
        final entitlement = EntitlementService(
          repository: _InMemoryEntitlementRepo(
            EntitlementSnapshot(tier: UserTier.pro),
          ),
        );
        await entitlement.initialize();

        DateTime clock = DateTime(2026, 12, 28, 7, 0, 0);
        final onlyPointA = TripLocationSample(
          latitude: 4.8133,
          longitude: -75.6961,
          accuracyMeters: 12.0,
          timestamp: clock,
        );
        final provider = _ControlledLocationProvider(
          snapshots: [onlyPointA, null],
        );
        final bleCtrl = StreamController<TripperConnectionState>.broadcast();
        final navAppCtrl = StreamController<String>.broadcast();

        final tracker = TripDistanceTracker(
          repository: repo,
          entitlementService: entitlement,
          locationProvider: provider,
          bleStateStream: bleCtrl.stream,
          navigationAppStream: navAppCtrl.stream,
          clock: () => clock,
        );
        await tracker.initialize();

        expect(await tracker.startManualTrip(), isTrue);
        await Future<void>.delayed(Duration.zero);

        // Llega instrucción de Google Maps y luego se cancela (emite 'none') antes de llegar
        navAppCtrl.add(TripSession.navAppGoogleMaps);
        await Future<void>.delayed(Duration.zero);
        expect(tracker.activeNavigationApp, equals(TripSession.navAppGoogleMaps));

        navAppCtrl.add(TripSession.navAppNone);
        await Future<void>.delayed(Duration.zero);
        expect(tracker.activeNavigationApp, equals(TripSession.navAppGoogleMaps));

        // Transcurren 6 minutos (360s >= 300s) con solo 1 punto GPS válido
        clock = clock.add(const Duration(minutes: 6));
        final saved = await tracker.stopManualTrip();

        expect(saved, isNotNull);
        expect(saved!.incompleteGps, isTrue);
        expect(saved.distanceKm, equals(0.0));
        expect(saved.durationSeconds, equals(360));
        expect(saved.navigationApp, equals(TripSession.navAppGoogleMaps));
        expect(saved.navigationAppDisplayLabel, equals('Google Maps'));
        expect(tracker.lastFinalizeOutcome, contains('[GUARDADO][GPS_INCOMPLETO]'));

        // Verificar retrocompatibilidad JSON round-trip
        final roundTrip = TripSession.fromJson(saved.toJson());
        expect(roundTrip.incompleteGps, isTrue);
        expect(roundTrip.navigationApp, equals('google_maps'));

        tracker.dispose();
        await bleCtrl.close();
        await navAppCtrl.close();
        await provider.dispose();
      },
    );

    test(
      'Enriquece paradas A -> B automáticamente en segundo plano sin bloquear el guardado offline',
      () async {
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        final repo = SharedPreferencesTripSessionRepository(prefs: prefs);
        final entitlement = EntitlementService(
          repository: _InMemoryEntitlementRepo(
            EntitlementSnapshot(tier: UserTier.pro),
          ),
        );
        await entitlement.initialize();

        DateTime clock = DateTime(2026, 12, 28, 8, 0, 0);
        final pointA = TripLocationSample(
          latitude: 4.8133,
          longitude: -75.6961,
          accuracyMeters: 10.0,
          timestamp: clock,
        );
        final pointB = TripLocationSample(
          latitude: 4.8680,
          longitude: -75.6214,
          accuracyMeters: 10.0,
          timestamp: clock.add(const Duration(minutes: 15)),
        );
        final provider = _ControlledLocationProvider(
          snapshots: [pointA, pointB],
        );
        final bleCtrl = StreamController<TripperConnectionState>.broadcast();

        final tracker = TripDistanceTracker(
          repository: repo,
          entitlementService: entitlement,
          locationProvider: provider,
          bleStateStream: bleCtrl.stream,
          reverseGeocodeStopProvider: (lat, lng) async {
            if ((lat - 4.8133).abs() < 0.01) return 'Pereira';
            return 'Santa Rosa de Cabal';
          },
          clock: () => clock,
        );
        await tracker.initialize();
        expect(await tracker.startManualTrip(), isTrue);
        await Future<void>.delayed(Duration.zero);

        tracker.notifyNavigationApp('waze');
        clock = clock.add(const Duration(minutes: 15));
        final saved = await tracker.stopManualTrip();
        expect(saved, isNotNull);
        expect(saved!.navigationApp, equals(TripSession.navAppWaze));

        // Permitir que complete la tarea no bloqueante de geocodificación inversa
        await Future<void>.delayed(const Duration(milliseconds: 30));

        final enriched = tracker.sessions.firstWhere((s) => s.id == saved.id);
        expect(enriched.routeStops, equals(['Pereira', 'Santa Rosa de Cabal']));
        expect(
          enriched.routeStopsSummary,
          equals('Pereira → Santa Rosa de Cabal'),
        );

        tracker.dispose();
        await bleCtrl.close();
        await provider.dispose();
      },
    );
  });

  group('2. UI Mis viajes: badges, edición manual de paradas/km y cálculo OSRM', () {
    testWidgets(
      'Muestra badges Google Maps y GPS incompleto, permite añadir parada C, calcular km con OSRM y guardar recalculando KPIs y auto-sync',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        final repo = SharedPreferencesTripSessionRepository(prefs: prefs);
        final now = DateTime(2026, 12, 28, 10, 0);

        await repo.save(
          TripSession(
            id: 'trip_night_1',
            startedAt: DateTime(2026, 12, 27, 21, 0),
            endedAt: DateTime(2026, 12, 27, 21, 45, 52),
            distanceKm: 0.0,
            durationSeconds: 2752,
            mode: TripRecordingMode.guidedBridge,
            hadExternalNavigation: true,
            navigationApp: TripSession.navAppGoogleMaps,
            incompleteGps: true,
            pointCount: 1,
          ),
        );

        final entitlement = EntitlementService(
          repository: _InMemoryEntitlementRepo(
            EntitlementSnapshot(tier: UserTier.pro),
          ),
        );
        await entitlement.initialize();

        final tracker = TripDistanceTracker(
          repository: repo,
          entitlementService: entitlement,
          locationProvider: _ControlledLocationProvider(),
          clock: () => now,
        );
        await tracker.initialize();

        final fakeGeocoding = _FakeGeocodingService({
          'pereira': Coordinates(4.8133, -75.6961),
          'dosquebradas': Coordinates(4.8365, -75.6725),
          'santa rosa de cabal': Coordinates(4.8680, -75.6214),
        });
        final fakeRouting = _FakeRoutingService(distanceMeters: 18450.0);
        final estimator = TripRouteEstimatorService(
          geocodingService: fakeGeocoding,
          routingService: fakeRouting,
        );

        tester.view.physicalSize = const Size(1080, 2400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
          tracker.dispose();
        });

        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData.dark(),
            home: MyTripsScreen(
              tripTracker: tracker,
              routeEstimator: estimator,
              clock: () => now,
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Verifica badges discretos iniciales: Google Maps + GPS incompleto
        final mainScrollable = find
            .descendant(
              of: find.byKey(const Key('my_trips_list')),
              matching: find.byType(Scrollable),
            )
            .first;
        await tester.scrollUntilVisible(
          find.byKey(const ValueKey('edit_trip_trip_night_1')),
          200,
          scrollable: mainScrollable,
        );
        expect(
          find.byKey(const ValueKey('trip_nav_app_badge_trip_night_1')),
          findsOneWidget,
        );
        expect(find.text('Google Maps'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('trip_incomplete_gps_badge_trip_night_1')),
          findsOneWidget,
        );
        expect(find.text('GPS incompleto'), findsOneWidget);

        // Abrir modal de edición
        await tester.tap(find.byKey(const ValueKey('edit_trip_trip_night_1')));
        await tester.pumpAndSettle();

        // Editar título y rellenar paradas A, B y añadir parada C
        await tester.enterText(
          find.byKey(const Key('edit_trip_title_field')),
          'Regreso nocturno',
        );
        await tester.enterText(
          find.byKey(const ValueKey('edit_trip_stop_field_0')),
          'Pereira',
        );
        await tester.enterText(
          find.byKey(const ValueKey('edit_trip_stop_field_1')),
          'Dosquebradas',
        );
        await tester.tap(find.byKey(const Key('add_trip_stop_btn')));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const ValueKey('edit_trip_stop_field_2')),
          'Santa Rosa de Cabal',
        );

        // Pulsar "Calcular km estimado" (OSRM)
        final estimateBtn = find.byKey(const Key('estimate_trip_km_btn'));
        await tester.ensureVisible(estimateBtn);
        await tester.tap(estimateBtn);
        await tester.pumpAndSettle();

        expect(fakeRouting.multistopCalls, equals(1));
        expect(
          tester
              .widget<TextField>(
                find.byKey(const Key('edit_trip_distance_field')),
              )
              .controller
              ?.text,
          equals('18.45'),
        );

        // Guardar cambios
        final saveBtn = find.byKey(const Key('save_trip_details_btn'));
        await tester.ensureVisible(saveBtn);
        await tester.tap(saveBtn);
        await tester.pumpAndSettle();

        // Verifica persistencia conservando mismo id y duración real (2752s)
        expect(tracker.sessions.length, equals(1));
        final updated = tracker.sessions.first;
        expect(updated.id, equals('trip_night_1'));
        expect(updated.title, equals('Regreso nocturno'));
        expect(updated.distanceKm, closeTo(18.45, 0.001));
        expect(updated.durationSeconds, equals(2752));
        expect(updated.incompleteGps, isFalse);
        expect(updated.navigationApp, equals('google_maps'));
        expect(
          updated.routeStops,
          equals(['Pereira', 'Dosquebradas', 'Santa Rosa de Cabal']),
        );
        expect(SyncService.instance.hasPendingChanges, isTrue);

        // Verifica UI actualizada: muestra paradas A -> B -> C y quita badge GPS incompleto
        expect(
          find.text('Pereira → Dosquebradas → Santa Rosa de Cabal'),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('trip_incomplete_gps_badge_trip_night_1')),
          findsNothing,
        );
        // Verifica distancia en tarjeta y recálculo de KPIs en pantalla
        expect(find.text('18.45 km'), findsOneWidget);
        expect(find.text('18.4 km'), findsAtLeastNWidgets(1));

        // 2) Al volver a abrir Editar viaje sobre este viaje ya completo (incompleteGps=false, distanceKm=18.45),
        // NO debe mostrarse "Calcular km estimado" ni el campo de distancia, solo título, paradas y notas.
        await tester.tap(find.byKey(const ValueKey('edit_trip_trip_night_1')));
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('estimate_trip_km_btn')), findsNothing);
        expect(find.byKey(const Key('edit_trip_distance_field')), findsNothing);
        expect(find.byKey(const Key('edit_trip_title_field')), findsOneWidget);
        expect(find.byKey(const Key('edit_trip_notes_field')), findsOneWidget);
        expect(find.byKey(const Key('add_trip_stop_btn')), findsOneWidget);

        await tester.enterText(
          find.byKey(const Key('edit_trip_notes_field')),
          'Viaje completo sin alterar km GPS',
        );
        final saveBtn2 = find.byKey(const Key('save_trip_details_btn'));
        await tester.ensureVisible(saveBtn2);
        await tester.tap(saveBtn2);
        await tester.pumpAndSettle();

        final afterSecondEdit = tracker.sessions.first;
        expect(afterSecondEdit.distanceKm, closeTo(18.45, 0.001));
        expect(afterSecondEdit.notes, equals('Viaje completo sin alterar km GPS'));
      },
    );
  });
}
