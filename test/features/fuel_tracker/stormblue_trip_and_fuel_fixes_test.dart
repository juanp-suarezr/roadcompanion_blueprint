import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:road_companion/core/network/sync_service.dart';
import 'package:road_companion/core/services/app_diagnostic_report_service.dart';
import 'package:road_companion/features/entitlements/domain/entities/entitlement_snapshot.dart';
import 'package:road_companion/features/entitlements/domain/entities/user_tier.dart';
import 'package:road_companion/features/entitlements/domain/repositories/entitlement_repository.dart';
import 'package:road_companion/features/entitlements/domain/services/entitlement_service.dart';
import 'package:road_companion/features/fuel_tracker/domain/entities/fuel_log.dart';
import 'package:road_companion/features/fuel_tracker/domain/entities/trip_session.dart';
import 'package:road_companion/features/fuel_tracker/domain/repositories/trip_session_repository.dart';
import 'package:road_companion/features/fuel_tracker/domain/services/fuel_analytics_service.dart';
import 'package:road_companion/features/fuel_tracker/domain/services/fuel_tracker_service.dart';
import 'package:road_companion/features/fuel_tracker/domain/services/trip_distance_tracker.dart';
import 'package:road_companion/features/fuel_tracker/infrastructure/repositories/shared_preferences_fuel_log_repository.dart';
import 'package:road_companion/features/fuel_tracker/infrastructure/repositories/shared_preferences_trip_session_repository.dart';
import 'package:road_companion/features/fuel_tracker/presentation/screens/fuel_tracker_screen.dart';
import 'package:road_companion/features/navigation/domain/entities/tripper_connection_state.dart';
import 'package:road_companion/features/trips/presentation/screens/my_trips_screen.dart';

class _InMemoryEntitlementRepo implements EntitlementRepository {
  EntitlementSnapshot _snapshot;
  _InMemoryEntitlementRepo(this._snapshot);

  @override
  Future<void> clear() async {
    _snapshot = EntitlementSnapshot(tier: UserTier.free);
  }

  @override
  Future<EntitlementSnapshot?> load() async => _snapshot;

  @override
  Future<void> save(EntitlementSnapshot snapshot) async {
    _snapshot = snapshot;
  }
}

class _SnapshotLocationProvider
    implements TripLocationProvider, TripCurrentPositionProvider {
  final StreamController<TripLocationSample> _controller =
      StreamController<TripLocationSample>.broadcast();
  final List<TripLocationSample?> snapshots;
  int _snapshotIndex = 0;

  _SnapshotLocationProvider({this.snapshots = const []});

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
    if (_snapshotIndex >= snapshots.length) return null;
    return snapshots[_snapshotIndex++];
  }

  void emit(TripLocationSample sample) => _controller.add(sample);

  Future<void> dispose() => _controller.close();
}

class _FailingTripSessionRepository implements TripSessionRepository {
  @override
  Future<void> clear() async {}

  @override
  Future<void> delete(String id) async {}

  @override
  Future<List<TripSession>> loadAll() async => const [];

  @override
  Future<void> save(TripSession session) async {
    throw StateError('disk_full_simulated');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('1. Solo Tripper sin Maps + diagnóstico de cierre y descarte', () {
    test(
      'Guarda viaje Solo Tripper al finalizar usando anclaje inicial y lectura GPS de cierre (sin muestras intermedias de stream)',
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

        DateTime clock = DateTime(2026, 12, 27, 9, 0, 0);
        // Punto A y Punto B separados ~1.11 km (~0.01 grados de latitud)
        final pointA = TripLocationSample(
          latitude: 4.8133,
          longitude: -75.6961,
          accuracyMeters: 12.0,
          timestamp: clock,
        );
        final pointB = TripLocationSample(
          latitude: 4.8233,
          longitude: -75.6961,
          accuracyMeters: 18.0,
          timestamp: clock.add(const Duration(minutes: 6)),
        );

        final locationProvider = _SnapshotLocationProvider(
          snapshots: [pointA, pointB],
        );
        final bleController =
            StreamController<TripperConnectionState>.broadcast();

        final tracker = TripDistanceTracker(
          repository: repo,
          entitlementService: entitlement,
          locationProvider: locationProvider,
          bleStateStream: bleController.stream,
          isExternalNavigationActiveProvider: () => false,
          isInternalNavigationActiveProvider: () => false,
          clock: () => clock,
        );

        await tracker.initialize();
        final started = await tracker.startManualTrip();
        expect(started, isTrue);
        expect(tracker.isRecording, isTrue);

        // Permite resolver el anclaje inicial sin recibir muestras del stream
        await Future<void>.delayed(Duration.zero);

        // Avanza el reloj 6 minutos (simula regreso sin Maps ni muestras en stream)
        clock = clock.add(const Duration(minutes: 6));

        final saved = await tracker.stopManualTrip();
        expect(saved, isNotNull);
        expect(saved!.mode, equals(TripRecordingMode.freeRide));
        expect(saved.distanceKm, greaterThan(1.0));
        expect(saved.pointCount, equals(2));
        expect(tracker.sessions.length, equals(1));
        expect(tracker.lastFinalizeOutcome, isNotNull);
        expect(tracker.lastFinalizeOutcome!, contains('[GUARDADO]'));

        final report = await AppDiagnosticReportService.buildFullReport(
          entitlementService: entitlement,
          tripTracker: tracker,
          now: clock,
        );
        expect(report, contains('Último cierre de viaje: [GUARDADO]'));
        expect(report, contains('Eventos recientes del tracker:'));

        tracker.dispose();
        await bleController.close();
        await locationProvider.dispose();
      },
    );

    test(
      'Registra motivo explícito [DESCARTADO] en diagnóstico cuando no hay puntos GPS o la distancia es < 50 m',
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

        DateTime clock = DateTime(2026, 12, 27, 10, 0, 0);
        final emptyProvider = _SnapshotLocationProvider(
          snapshots: [null, null],
        );
        final bleController =
            StreamController<TripperConnectionState>.broadcast();

        final tracker = TripDistanceTracker(
          repository: repo,
          entitlementService: entitlement,
          locationProvider: emptyProvider,
          bleStateStream: bleController.stream,
          isExternalNavigationActiveProvider: () => false,
          isInternalNavigationActiveProvider: () => false,
          clock: () => clock,
        );

        await tracker.initialize();
        expect(await tracker.startManualTrip(), isTrue);
        await Future<void>.delayed(Duration.zero);

        clock = clock.add(const Duration(minutes: 2));
        final discarded = await tracker.stopManualTrip();

        expect(discarded, isNull);
        expect(tracker.sessions, isEmpty);
        expect(tracker.lastFinalizeOutcome, isNotNull);
        expect(tracker.lastFinalizeOutcome!, contains('[DESCARTADO]'));
        expect(tracker.lastFinalizeOutcome!, contains('sin_puntos_gps'));

        final report = await AppDiagnosticReportService.buildFullReport(
          entitlementService: entitlement,
          tripTracker: tracker,
          now: clock,
        );
        expect(report, contains('Último cierre de viaje: [DESCARTADO]'));
        expect(report, contains('sin_puntos_gps'));

        tracker.dispose();
        await bleController.close();
        await emptyProvider.dispose();
      },
    );

    test(
      'Registra error_persistencia si falla el almacenamiento local al guardar',
      () async {
        SharedPreferences.setMockInitialValues({});
        final entitlement = EntitlementService(
          repository: _InMemoryEntitlementRepo(
            EntitlementSnapshot(tier: UserTier.pro),
          ),
        );
        await entitlement.initialize();

        DateTime clock = DateTime(2026, 12, 27, 11, 0, 0);
        final provider = _SnapshotLocationProvider(
          snapshots: [
            TripLocationSample(
              latitude: 4.8133,
              longitude: -75.6961,
              accuracyMeters: 10.0,
              timestamp: clock,
            ),
            TripLocationSample(
              latitude: 4.8233,
              longitude: -75.6961,
              accuracyMeters: 10.0,
              timestamp: clock.add(const Duration(minutes: 5)),
            ),
          ],
        );
        final bleController =
            StreamController<TripperConnectionState>.broadcast();

        final tracker = TripDistanceTracker(
          repository: _FailingTripSessionRepository(),
          entitlementService: entitlement,
          locationProvider: provider,
          bleStateStream: bleController.stream,
          isExternalNavigationActiveProvider: () => false,
          isInternalNavigationActiveProvider: () => false,
          clock: () => clock,
        );

        await tracker.initialize();
        expect(await tracker.startManualTrip(), isTrue);
        await Future<void>.delayed(Duration.zero);
        clock = clock.add(const Duration(minutes: 5));

        final result = await tracker.stopManualTrip();
        expect(result, isNull);
        expect(tracker.lastFinalizeOutcome, contains('[DESCARTADO]'));
        expect(tracker.lastFinalizeOutcome, contains('error_persistencia'));

        tracker.dispose();
        await bleController.close();
        await provider.dispose();
      },
    );

    test(
      'Watchdog dispara getCurrentPositionSnapshot() de rescate ante silencio del stream, ignora caché vieja y acumula distancia real',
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

        DateTime clock = DateTime(2026, 12, 27, 21, 0, 0);
        final pointA = TripLocationSample(
          latitude: 4.8133,
          longitude: -75.6961,
          accuracyMeters: 12.0,
          timestamp: clock,
        );
        // Caché obsoleta (mismo timestamp que pointA): el watchdog debe ignorarla sin marcar salto de velocidad
        final staleCached = TripLocationSample(
          latitude: 4.8150,
          longitude: -75.6961,
          accuracyMeters: 15.0,
          timestamp: clock,
        );
        // Rescate 1 tras silencio de 40s (~1.11 km al norte, ~100 km/h)
        final pointB = TripLocationSample(
          latitude: 4.8233,
          longitude: -75.6961,
          accuracyMeters: 14.0,
          timestamp: clock.add(const Duration(seconds: 40)),
        );
        // Rescate 2 tras otro silencio de 40s (~1.11 km más al norte)
        final pointC = TripLocationSample(
          latitude: 4.8333,
          longitude: -75.6961,
          accuracyMeters: 16.0,
          timestamp: clock.add(const Duration(seconds: 80)),
        );

        final provider = _SnapshotLocationProvider(
          snapshots: [pointA, staleCached, pointB, pointC],
        );
        final bleController =
            StreamController<TripperConnectionState>.broadcast();

        final tracker = TripDistanceTracker(
          repository: repo,
          entitlementService: entitlement,
          locationProvider: provider,
          bleStateStream: bleController.stream,
          isExternalNavigationActiveProvider: () => false,
          isInternalNavigationActiveProvider: () => false,
          watchdogInterval: const Duration(milliseconds: 30),
          streamStallThreshold: const Duration(seconds: 35),
          clock: () => clock,
        );

        await tracker.initialize();
        expect(await tracker.startManualTrip(), isTrue);
        await Future<void>.delayed(const Duration(milliseconds: 10));
        expect(tracker.activePointCount, equals(1));

        // 1) Silencio de 40s: watchdog devuelve caché vieja -> ignorada sin error de velocidad
        clock = clock.add(const Duration(seconds: 40));
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(tracker.streamRecoveryCount, greaterThanOrEqualTo(1));
        expect(tracker.discardedBySpeedCount, equals(0));
        expect(tracker.activePointCount, equals(1));

        // 2) Siguiente disparo de watchdog tras 40s más -> rescata pointB (~1.11 km)
        clock = clock.add(const Duration(seconds: 40));
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(tracker.watchdogSnapshotCount, equals(1));
        expect(tracker.activePointCount, equals(2));
        expect(tracker.activeDistanceKm, greaterThan(1.0));

        // 3) Otro silencio de 40s -> rescata pointC (~2.22 km acumulados)
        clock = clock.add(const Duration(seconds: 40));
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(tracker.watchdogSnapshotCount, equals(2));
        expect(tracker.activePointCount, equals(3));
        expect(tracker.activeDistanceKm, greaterThan(2.1));

        // Al finalizar guarda el tramo completo rescatado por polling GNSS
        final saved = await tracker.stopManualTrip();
        expect(saved, isNotNull);
        expect(saved!.mode, equals(TripRecordingMode.freeRide));
        expect(saved.distanceKm, greaterThan(2.1));
        expect(saved.pointCount, equals(3));
        expect(tracker.lastFinalizeOutcome, contains('[GUARDADO]'));

        tracker.dispose();
        await bleController.close();
        await provider.dispose();
      },
    );
  });

  group('2. Visualización clara y conteo de manualAdjustment en Mis viajes', () {
    testWidgets(
      'Muestra manualAdjustment con etiqueta "Ajuste manual del odómetro" y lo cuenta en los KPIs totales',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        final repo = SharedPreferencesTripSessionRepository(prefs: prefs);
        final now = DateTime(2026, 12, 27, 12, 0);

        await repo.save(
          TripSession(
            id: 'trip_real_1',
            startedAt: DateTime(2026, 12, 27, 8, 21, 51),
            endedAt: DateTime(2026, 12, 27, 8, 29, 28),
            distanceKm: 1.05,
            durationSeconds: 457,
            mode: TripRecordingMode.guidedBridge,
            hadExternalNavigation: true,
            pointCount: 3,
            estimatedAvgSpeedKmh: 8.3,
          ),
        );
        await repo.save(
          TripSession(
            id: 'adj_stormblue',
            startedAt: DateTime(2026, 12, 27, 8, 40, 22),
            endedAt: DateTime(2026, 12, 27, 8, 40, 22),
            distanceKm: 30.15,
            durationSeconds: 0,
            mode: TripRecordingMode.manualAdjustment,
            pointCount: 0,
            estimatedAvgSpeedKmh: 0,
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
          locationProvider: _SnapshotLocationProvider(),
          clock: () => now,
        );
        await tracker.initialize();

        tester.view.physicalSize = const Size(1080, 2400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData.dark(),
            home: MyTripsScreen(tripTracker: tracker, clock: () => now),
          ),
        );
        await tester.pumpAndSettle();

        // El historial visual incluye ambos registros (2)
        expect(find.text('HISTORIAL DE VIAJES · 2'), findsOneWidget);
        // El KPI de km totales SÍ suma los 30.15 km manuales (1.05 + 30.15 = 31.2 km)
        expect(find.text('31.2 km'), findsAtLeastNWidgets(1));

        // El registro manual se muestra con badge distintivo y +30.15 km
        final mainScrollable = find
            .descendant(
              of: find.byKey(const Key('my_trips_list')),
              matching: find.byType(Scrollable),
            )
            .first;
        await tester.scrollUntilVisible(
          find.byKey(const Key('trip_manual_adj_badge_adj_stormblue')),
          200,
          scrollable: mainScrollable,
        );
        expect(
          find.byKey(const Key('trip_manual_adj_badge_adj_stormblue')),
          findsOneWidget,
        );
        expect(find.text('Ajuste manual del odómetro'), findsAtLeastNWidgets(1));
        expect(find.text('+30.15 km'), findsOneWidget);

        tracker.dispose();
      },
    );
  });

  group('3. Edición de tanqueadas existentes en Combustible', () {
    testWidgets(
      'Permite editar una tanqueada existente conservando su ID, recalculando consumo y disparando auto-sync',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        final fuelRepo = SharedPreferencesFuelLogRepository(prefs: prefs);
        final tripRepo = SharedPreferencesTripSessionRepository(prefs: prefs);

        final entitlement = EntitlementService(
          repository: _InMemoryEntitlementRepo(
            EntitlementSnapshot(tier: UserTier.pro),
          ),
        );
        await entitlement.initialize();

        DateTime clock = DateTime(2026, 12, 27, 14, 0);
        final fuelService = FuelTrackerService(
          repository: fuelRepo,
          entitlementService: entitlement,
          clock: () => clock,
        );
        await fuelService.initialize();

        await fuelService.addLog(
          FuelLog(
            id: 'fuel_1',
            timestamp: DateTime(2026, 12, 20, 9, 0),
            odometerKm: 1000,
            volumeAmount: 2.0,
            volumeUnit: FuelLog.unitGallons,
            totalCost: 30000,
            isFullTank: true,
            stationName: 'Terpel Norte',
          ),
        );
        await fuelService.addLog(
          FuelLog(
            id: 'fuel_2',
            timestamp: DateTime(2026, 12, 26, 9, 0),
            odometerKm: 1200,
            volumeAmount: 2.0,
            volumeUnit: FuelLog.unitGallons,
            totalCost: 32000,
            isFullTank: true,
            stationName: 'Primax Centro',
            notes: 'Corriente',
          ),
        );

        // Consumo inicial: (1200 - 1000) / 2.0 = 100.0 km/gal
        expect(fuelService.latestConsumption?.value, closeTo(100.0, 0.01));

        final tripTracker = TripDistanceTracker(
          repository: tripRepo,
          entitlementService: entitlement,
          locationProvider: _SnapshotLocationProvider(),
          clock: () => clock,
        );
        await tripTracker.initialize();

        final analytics = FuelAnalyticsService(
          fuelTrackerService: fuelService,
          tripDistanceTracker: tripTracker,
        );

        tester.view.physicalSize = const Size(1080, 2400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData.dark(),
            home: FuelTrackerScreen(
              fuelTrackerService: fuelService,
              tripDistanceTracker: tripTracker,
              analyticsService: analytics,
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Tocar el botón Editar en la tanqueada fuel_2
        final editButton = find.byKey(const Key('edit_fuel_log_fuel_2'));
        await tester.scrollUntilVisible(
          editButton,
          200,
          scrollable: find.byType(Scrollable).first,
        );
        expect(editButton, findsOneWidget);
        await tester.tap(editButton);
        await tester.pumpAndSettle();

        // Modal abierto en modo edición con valores precargados
        expect(find.text('Editar tanqueada'), findsOneWidget);
        expect(find.text('Guardar cambios'), findsOneWidget);
        expect(
          tester.widget<TextField>(find.byKey(const Key('fuel_cost_field'))).controller?.text,
          equals('32000'),
        );
        expect(
          tester.widget<TextField>(find.byKey(const Key('fuel_station_field'))).controller?.text,
          equals('Primax Centro'),
        );

        // Modificar costo, volumen (2.0 -> 2.5 gal) y estación
        clock = clock.add(const Duration(minutes: 10));
        await tester.enterText(
          find.byKey(const Key('fuel_cost_field')),
          '40000',
        );
        await tester.enterText(
          find.byKey(const Key('fuel_volume_field')),
          '2.5',
        );
        await tester.enterText(
          find.byKey(const Key('fuel_station_field')),
          'Texaco Pereira',
        );

        // Guardar cambios
        final saveBtn = find.text('Guardar cambios');
        await tester.ensureVisible(saveBtn);
        await tester.tap(saveBtn);
        await tester.pumpAndSettle();

        // No duplica registros, conserva exactamente el mismo ID fuel_2
        expect(fuelService.allLogs.length, equals(2));
        final updated = fuelService.allLogs.firstWhere((e) => e.id == 'fuel_2');
        expect(updated.totalCost, equals(40000));
        expect(updated.volumeAmount, closeTo(2.5, 0.001));
        expect(updated.stationName, equals('Texaco Pereira'));
        expect(updated.updatedAt, equals(clock.toUtc()));

        // Consumo recalculado automáticamente: (1200 - 1000) / 2.5 = 80.0 km/gal
        expect(fuelService.latestConsumption?.value, closeTo(80.0, 0.01));
        // Auto-sync marcado como pendiente
        expect(SyncService.instance.hasPendingChanges, isTrue);

        analytics.dispose();
        tripTracker.dispose();
        fuelService.dispose();
      },
    );
  });
}
