import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:road_companion/app/theme/app_colors.dart';
import 'package:road_companion/features/entitlements/domain/entities/entitlement_snapshot.dart';
import 'package:road_companion/features/entitlements/domain/entities/user_tier.dart';
import 'package:road_companion/features/entitlements/domain/repositories/entitlement_repository.dart';
import 'package:road_companion/features/entitlements/domain/services/entitlement_service.dart';
import 'package:road_companion/features/fuel_tracker/domain/entities/trip_session.dart';
import 'package:road_companion/features/fuel_tracker/domain/services/trip_distance_tracker.dart';
import 'package:road_companion/features/fuel_tracker/infrastructure/repositories/shared_preferences_trip_session_repository.dart';
import 'package:road_companion/features/trips/domain/services/trip_stats_calculator.dart';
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

class _FakeLocationProvider implements TripLocationProvider {
  @override
  Future<bool> hasLocationAccess() async => true;

  @override
  Stream<TripLocationSample> getPositionStream({
    int distanceFilterMeters = 25,
  }) {
    return const Stream<TripLocationSample>.empty();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('TripStatsCalculator & TripSession - Estadísticas, niveles e insignias', () {
    test('Serializa título/notas opcionales con retrocompatibilidad JSON', () {
      final legacy = TripSession.fromJson({
        'id': 't_legacy',
        'startedAt': '2026-12-10T08:30:00.000',
        'distanceKm': 22.5,
        'durationSeconds': 1800,
        'mode': 'free_ride',
      });
      expect(legacy.title, isNull);
      expect(legacy.notes, isNull);
      expect(legacy.displayTitle, equals('Rodada de la mañana'));

      final named = legacy.copyWith(
        title: 'Medellín → Santa Elena',
        notes: 'Clima fresco, buena vía',
      );
      final roundTrip = TripSession.fromJson(named.toJson());
      expect(roundTrip.title, equals('Medellín → Santa Elena'));
      expect(roundTrip.notes, equals('Clima fresco, buena vía'));
      expect(roundTrip.displayTitle, equals('Medellín → Santa Elena'));
    });

    test('Calcula totales, récord, nivel e insignias incluyendo manualAdjustment', () {
      final now = DateTime(2026, 12, 23, 18, 0);
      final sessions = [
        TripSession(
          id: 't1',
          startedAt: DateTime(2026, 12, 20, 7, 30),
          endedAt: DateTime(2026, 12, 20, 9, 30),
          distanceKm: 112.4,
          durationSeconds: 7200,
          mode: TripRecordingMode.guidedBridge,
          hadExternalNavigation: true,
          pointCount: 180,
          estimatedAvgSpeedKmh: 56.2,
          title: 'Rodada Guatapé',
        ),
        TripSession(
          id: 't2',
          startedAt: DateTime(2026, 12, 10, 15, 0),
          endedAt: DateTime(2026, 12, 10, 15, 45),
          distanceKm: 35.0,
          durationSeconds: 2700,
          mode: TripRecordingMode.freeRide,
          pointCount: 54,
          estimatedAvgSpeedKmh: 46.7,
        ),
        TripSession(
          id: 't3',
          startedAt: DateTime(2026, 11, 15, 19, 30),
          endedAt: DateTime(2026, 11, 15, 20, 30),
          distanceKm: 120.0,
          durationSeconds: 3600,
          mode: TripRecordingMode.freeRide,
          pointCount: 140,
          estimatedAvgSpeedKmh: 60.0,
        ),
        // Ajuste manual de odómetro SÍ cuenta en viajes y km acumulados
        TripSession(
          id: 'adj1',
          startedAt: DateTime(2026, 12, 21, 10, 0),
          distanceKm: 400.0,
          durationSeconds: 0,
          mode: TripRecordingMode.manualAdjustment,
        ),
      ];

      final stats = TripStatsCalculator.calculate(sessions, now: now);
      expect(stats.totalTrips, equals(4));
      expect(stats.totalDistanceKm, closeTo(667.4, 0.01));
      expect(stats.longestTrip?.id, equals('adj1'));
      expect(stats.longestTripKm, closeTo(400.0, 0.01));
      expect(stats.thisMonthTrips, equals(3));
      expect(stats.thisMonthDistanceKm, closeTo(547.4, 0.01));
      // 667.4 km -> Nivel 3 "Viajero de Carretera" (250 - 1000 km)
      expect(stats.currentLevel.tierIndex, equals(3));
      expect(stats.currentLevel.name, equals('Viajero de Carretera'));
      expect(stats.nextLevel?.name, equals('Rutero REstelar'));
      expect(stats.kmToNextLevel, closeTo(332.6, 0.1));

      final unlockedIds = stats.achievements
          .where((a) => a.unlocked)
          .map((a) => a.id)
          .toSet();
      expect(
        unlockedIds,
        containsAll(['first_ride', 'route_50km', 'route_100km', 'total_500km']),
      );

      // Ordenar por más km coloca adj1 (400 km) primero
      final byDistance = TripStatsCalculator.filterAndSort(
        TripStatsCalculator.completedRealTrips(sessions),
        period: TripHistoryPeriodFilter.all,
        sortOrder: TripHistorySortOrder.longestDistance,
        now: now,
      );
      expect(byDistance.map((e) => e.id).toList(), equals(['adj1', 't3', 't1', 't2']));

      // Filtrar últimos 7 días (now = 23 dic -> adj1 del 21 dic y t1 del 20 dic)
      final last7 = TripStatsCalculator.filterAndSort(
        TripStatsCalculator.completedRealTrips(sessions),
        period: TripHistoryPeriodFilter.last7Days,
        sortOrder: TripHistorySortOrder.recent,
        now: now,
      );
      expect(last7.map((e) => e.id).toList(), equals(['adj1', 't1']));
    });
  });

  group('MyTripsScreen - UI, filtros, edición y bitácora', () {
    testWidgets(
      'Muestra estadísticas, historial, ordena por Más km y permite nombrar un viaje',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        final repo = SharedPreferencesTripSessionRepository(prefs: prefs);

        final now = DateTime(2026, 12, 23, 18, 0);
        await repo.save(
          TripSession(
            id: 'trip_recent',
            startedAt: DateTime(2026, 12, 22, 8, 15),
            endedAt: DateTime(2026, 12, 22, 8, 45),
            distanceKm: 18.5,
            durationSeconds: 1800,
            mode: TripRecordingMode.freeRide,
            pointCount: 30,
            estimatedAvgSpeedKmh: 37.0,
          ),
        );
        await repo.save(
          TripSession(
            id: 'trip_long',
            startedAt: DateTime(2026, 12, 5, 6, 30),
            endedAt: DateTime(2026, 12, 5, 9, 0),
            distanceKm: 124.0,
            durationSeconds: 9000,
            mode: TripRecordingMode.guidedBridge,
            hadExternalNavigation: true,
            pointCount: 51,
            estimatedAvgSpeedKmh: 49.6,
            title: 'Ruta al Peñol',
            receivedPointCount: 54,
            discardedByAccuracyCount: 2,
            discardedBySpeedCount: 0,
            discardedByMinMoveCount: 1,
            streamRecoveryCount: 1,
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
          locationProvider: _FakeLocationProvider(),
          clock: () => now,
        );
        await tracker.initialize();
        addTearDown(() {
          tracker.dispose();
          entitlement.dispose();
        });

        tester.view.physicalSize = const Size(1080, 2400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(
          MaterialApp(
            home: MyTripsScreen(
              tripTracker: tracker,
              clock: () => now,
            ),
          ),
        );
        await tester.pumpAndSettle();

        final mainScrollable = find
            .descendant(
              of: find.byKey(const Key('my_trips_list')),
              matching: find.byType(Scrollable),
            )
            .first;

        expect(find.text('Mis viajes'), findsOneWidget);
        // 142.5 km totales -> Nivel 2 Explorador Urbano
        expect(find.text('Explorador Urbano'), findsOneWidget);
        expect(find.text('142.5 km'), findsOneWidget);
        expect(find.text('HISTORIAL DE VIAJES · 2'), findsOneWidget);

        // Verificar contraste alto (#0B1220) en los chips seleccionados (cian y dorado)
        final selectedPeriodChip = tester.widget<ChoiceChip>(
          find.byKey(const ValueKey('trips_period_all')),
        );
        final scaffold = tester.widget<Scaffold>(find.byType(Scaffold));
        expect(scaffold.backgroundColor, equals(AppColors.lightBackground));
        expect(selectedPeriodChip.selected, isTrue);
        expect(selectedPeriodChip.checkmarkColor, equals(Colors.white));
        expect(selectedPeriodChip.labelStyle?.color, equals(Colors.white));

        final selectedSortChip = tester.widget<ChoiceChip>(
          find.byKey(const ValueKey('trips_sort_recent')),
        );
        expect(selectedSortChip.selected, isTrue);
        expect(selectedSortChip.checkmarkColor, equals(Colors.white));
        expect(selectedSortChip.labelStyle?.color, equals(Colors.white));

        // Desplazar hasta la lista de viajes y verificar badge Récord + diagnóstico GPS discreto
        await tester.scrollUntilVisible(
          find.text('Ruta al Peñol'),
          300,
          scrollable: mainScrollable,
        );
        expect(find.text('Ruta al Peñol'), findsOneWidget);
        expect(find.text('Récord'), findsOneWidget);
        expect(
          find.text(
            'GPS: 54 rec · 51 ok · desc 2 prec / 0 vel / 1 mov · 1 recup.',
          ),
          findsOneWidget,
        );
        expect(find.text('Rodada de la mañana'), findsOneWidget);

        // Filtrar últimos 7 días -> solo trip_recent (22 dic)
        await tester.scrollUntilVisible(
          find.byKey(const ValueKey('trips_period_last7Days')),
          -300,
          scrollable: mainScrollable,
        );
        await tester.tap(find.byKey(const ValueKey('trips_period_last7Days')));
        await tester.pumpAndSettle();
        expect(find.text('HISTORIAL DE VIAJES · 1'), findsOneWidget);
        expect(find.text('Ruta al Peñol'), findsNothing);

        // Editar nombre y notas de trip_recent
        final editBtn = find.byKey(const ValueKey('edit_trip_trip_recent'));
        await tester.scrollUntilVisible(
          editBtn,
          200,
          scrollable: mainScrollable,
        );
        await tester.tap(editBtn);
        await tester.pumpAndSettle();

        await tester.enterText(
          find.byKey(const Key('edit_trip_title_field')),
          'Subida a Las Palmas',
        );
        await tester.enterText(
          find.byKey(const Key('edit_trip_notes_field')),
          'Mañana despejada con buen agarre',
        );
        await tester.tap(find.byKey(const Key('save_trip_details_btn')));
        await tester.pumpAndSettle();

        expect(find.text('Subida a Las Palmas'), findsOneWidget);
        expect(
          find.text('Mañana despejada con buen agarre'),
          findsOneWidget,
        );

        // Verificar persistencia en el repositorio
        final persisted = await repo.loadAll();
        final edited = persisted.firstWhere((e) => e.id == 'trip_recent');
        expect(edited.title, equals('Subida a Las Palmas'));
        expect(edited.notes, equals('Mañana despejada con buen agarre'));
      },
    );
  });
}
