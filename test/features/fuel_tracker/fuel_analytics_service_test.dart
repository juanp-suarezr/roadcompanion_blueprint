import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:road_companion/domain/entities/coordinates.dart';
import 'package:road_companion/features/entitlements/domain/entities/entitlement_snapshot.dart';
import 'package:road_companion/features/entitlements/domain/repositories/entitlement_repository.dart';
import 'package:road_companion/features/entitlements/domain/services/entitlement_service.dart';
import 'package:road_companion/features/fuel_tracker/domain/entities/fuel_log.dart';
import 'package:road_companion/features/fuel_tracker/domain/entities/odometer_anchor.dart';
import 'package:road_companion/features/fuel_tracker/domain/entities/trip_session.dart';
import 'package:road_companion/features/fuel_tracker/domain/repositories/fuel_log_repository.dart';
import 'package:road_companion/features/fuel_tracker/domain/repositories/trip_session_repository.dart';
import 'package:road_companion/features/fuel_tracker/domain/services/fuel_analytics_service.dart';
import 'package:road_companion/features/fuel_tracker/domain/services/fuel_tracker_service.dart';
import 'package:road_companion/features/fuel_tracker/domain/services/trip_distance_tracker.dart';
import 'package:road_companion/features/fuel_tracker/presentation/screens/fuel_tracker_screen.dart';
import 'package:road_companion/features/navigation/domain/entities/tripper_connection_state.dart';

class _InMemoryEntitlementRepo implements EntitlementRepository {
  EntitlementSnapshot? _snapshot;
  @override
  Future<void> clear() async => _snapshot = null;
  @override
  Future<EntitlementSnapshot?> load() async => _snapshot;
  @override
  Future<void> save(EntitlementSnapshot snapshot) async => _snapshot = snapshot;
}

class _InMemoryFuelRepo implements FuelLogRepository {
  final List<FuelLog> _items = [];
  @override
  Future<void> add(FuelLog log) async {
    _items.removeWhere((e) => e.id == log.id);
    _items.add(log);
  }

  @override
  Future<void> clear() async => _items.clear();
  @override
  Future<void> delete(String id) async => _items.removeWhere((e) => e.id == id);
  @override
  Future<List<FuelLog>> loadAll() async => List<FuelLog>.unmodifiable(_items);
}

class _InMemoryTripRepo implements TripSessionRepository {
  final List<TripSession> _items = [];
  @override
  Future<void> clear() async => _items.clear();
  @override
  Future<void> delete(String id) async => _items.removeWhere((e) => e.id == id);
  @override
  Future<List<TripSession>> loadAll() async {
    final sorted = List<TripSession>.from(_items)
      ..sort((a, b) => b.startedAt.compareTo(a.startedAt));
    return List<TripSession>.unmodifiable(sorted);
  }

  @override
  Future<void> save(TripSession session) async {
    _items.removeWhere((e) => e.id == session.id);
    _items.add(session);
  }
}

class _FakeTripLocationProvider implements TripLocationProvider {
  final StreamController<TripLocationSample> _controller =
      StreamController<TripLocationSample>.broadcast();

  @override
  Future<bool> hasLocationAccess() async => true;

  @override
  Stream<TripLocationSample> getPositionStream({
    int distanceFilterMeters = 35,
  }) => _controller.stream;

  void emit(TripLocationSample sample) => _controller.add(sample);

  Future<void> dispose() async => _controller.close();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('FuelAnalyticsService - Odómetro estimado, Autonomía y Alertas', () {
    late DateTime now;
    late EntitlementService entitlementService;
    late _InMemoryFuelRepo fuelRepo;
    late _InMemoryTripRepo tripRepo;
    late _FakeTripLocationProvider locationProvider;
    late StreamController<TripperConnectionState> bleCtrl;
    late FuelTrackerService fuelService;
    late TripDistanceTracker tripTracker;
    late FuelAnalyticsService analytics;

    setUp(() async {
      now = DateTime(2026, 12, 19, 10, 0);
      entitlementService = EntitlementService(
        repository: _InMemoryEntitlementRepo(),
        clock: () => now,
      );
      await entitlementService.initialize();

      fuelRepo = _InMemoryFuelRepo();
      tripRepo = _InMemoryTripRepo();
      locationProvider = _FakeTripLocationProvider();
      bleCtrl = StreamController<TripperConnectionState>.broadcast();

      fuelService = FuelTrackerService(
        repository: fuelRepo,
        entitlementService: entitlementService,
        clock: () => now,
      );
      await fuelService.initialize();

      tripTracker = TripDistanceTracker(
        repository: tripRepo,
        entitlementService: entitlementService,
        locationProvider: locationProvider,
        bleStateStream: bleCtrl.stream,
        graceDuration: const Duration(milliseconds: 100),
        clock: () => now,
      );
      await tripTracker.initialize();

      analytics = FuelAnalyticsService(
        fuelTrackerService: fuelService,
        tripDistanceTracker: tripTracker,
        entitlementService: entitlementService,
        tankCapacityLiters: 15.0,
        clock: () => now,
      );
    });

    tearDown(() async {
      analytics.dispose();
      tripTracker.dispose();
      fuelService.dispose();
      entitlementService.dispose();
      await locationProvider.dispose();
      await bleCtrl.close();
    });

    test(
      '1. estimatedOdometerKm suma únicamente tramos posteriores al último tanqueo (+ tramo en curso)',
      () async {
        await entitlementService.grantPro();

        // Sin tanqueos: suma tramos desde 0
        await tripRepo.save(
          TripSession(
            id: 'trip_before',
            startedAt: now.subtract(const Duration(days: 2)),
            endedAt: now.subtract(const Duration(days: 2)).add(const Duration(minutes: 30)),
            distanceKm: 20.0,
            durationSeconds: 1800,
          ),
        );
        await tripTracker.refresh();
        expect(analytics.estimatedOdometerKm, closeTo(20.0, 0.01));

        // Registrar tanqueo manual ayer en 1000 km -> el tramo anterior ya queda absorbido
        await fuelService.addLog(
          FuelLog(
            id: 'fuel_1',
            timestamp: now.subtract(const Duration(days: 1)),
            odometerKm: 1000.0,
            volumeAmount: 10.0,
            volumeUnit: FuelLog.unitLiters,
            totalCost: 42000,
            isFullTank: true,
          ),
        );
        expect(analytics.estimatedOdometerKm, closeTo(1000.0, 0.01));

        // Tramo posterior al tanqueo (+35.5 km) -> se suma
        await tripRepo.save(
          TripSession(
            id: 'trip_after',
            startedAt: now.subtract(const Duration(hours: 3)),
            endedAt: now.subtract(const Duration(hours: 2)),
            distanceKm: 35.5,
            durationSeconds: 3600,
          ),
        );
        await tripTracker.refresh();
        expect(analytics.estimatedOdometerKm, closeTo(1035.5, 0.01));

        // Tramo activo en curso (+1.0 km) -> también se incluye en el estimado
        bleCtrl.add(TripperConnectionState.connected);
        await Future<void>.delayed(const Duration(milliseconds: 30));
        final p0 = Coordinates(5.0689, -75.5174);
        final p1 = p0.project(0.0, 1000.0);
        locationProvider.emit(
          TripLocationSample(
            latitude: p0.latitude,
            longitude: p0.longitude,
            accuracyMeters: 10.0,
            timestamp: now,
          ),
        );
        now = now.add(const Duration(seconds: 60));
        locationProvider.emit(
          TripLocationSample(
            latitude: p1.latitude,
            longitude: p1.longitude,
            accuracyMeters: 10.0,
            timestamp: now,
          ),
        );
        await Future<void>.delayed(const Duration(milliseconds: 30));

        expect(analytics.estimatedOdometerKm, closeTo(1036.5, 0.05));
      },
    );

    test(
      '2. Calcula averageConsumption (últimos 3 pares), costPerKm, monthlySpend y estimatedRangeKm',
      () async {
        // 4 tanqueos completos en Litros:
        // Par 1 (antiguo, fuera del mes): 1000 -> 1300 (+300 km, 10 L => 30 km/L, $40.000)
        // Par 2 (en mes actual):          1300 -> 1600 (+300 km, 10 L => 30 km/L, $45.000)
        // Par 3 (en mes actual):          1600 -> 1900 (+300 km, 10 L => 30 km/L, $45.000)
        await fuelService.addLog(
          FuelLog(
            id: 'f1',
            timestamp: DateTime(2026, 11, 10, 8, 0),
            odometerKm: 1000.0,
            volumeAmount: 10.0,
            volumeUnit: FuelLog.unitLiters,
            totalCost: 40000,
            isFullTank: true,
          ),
        );
        await fuelService.addLog(
          FuelLog(
            id: 'f2',
            timestamp: DateTime(2026, 11, 25, 8, 0),
            odometerKm: 1300.0,
            volumeAmount: 10.0,
            volumeUnit: FuelLog.unitLiters,
            totalCost: 40000,
            isFullTank: true,
          ),
        );
        await fuelService.addLog(
          FuelLog(
            id: 'f3',
            timestamp: DateTime(2026, 12, 5, 8, 0),
            odometerKm: 1600.0,
            volumeAmount: 10.0,
            volumeUnit: FuelLog.unitLiters,
            totalCost: 45000,
            isFullTank: true,
          ),
        );
        await fuelService.addLog(
          FuelLog(
            id: 'f4',
            timestamp: DateTime(2026, 12, 15, 8, 0),
            odometerKm: 1900.0,
            volumeAmount: 10.0,
            volumeUnit: FuelLog.unitLiters,
            totalCost: 45000,
            isFullTank: true,
          ),
        );

        // Promedio móvil: 900 km / 30 L = 30 km/L
        expect(analytics.averageConsumption, isNotNull);
        expect(analytics.averageConsumption!.value, closeTo(30.0, 0.01));
        expect(analytics.averageConsumption!.unitLabel, equals('km/L'));

        // Costo por km: (40000 + 45000 + 45000) / 900 = 144.44 COP/km
        expect(analytics.costPerKm, closeTo(130000 / 900, 0.1));

        // Gasto mensual (diciembre 2026): f3 + f4 = 90.000
        expect(analytics.monthlySpend, closeTo(90000, 0.01));

        // Con tanque de 15 L a 30 km/L y 0 km rodados tras f4 -> autonomía 450 km
        expect(analytics.estimatedRangeKm, closeTo(450.0, 0.1));

        // Tras rodar 120 km en un tramo posterior -> autonomía restante ~330 km
        await tripRepo.save(
          TripSession(
            id: 'trip_post_f4',
            startedAt: DateTime(2026, 12, 18, 9, 0),
            endedAt: DateTime(2026, 12, 18, 11, 0),
            distanceKm: 120.0,
            durationSeconds: 7200,
          ),
        );
        await tripTracker.refresh();
        expect(analytics.estimatedRangeKm, closeTo(330.0, 0.1));
        expect(analytics.hasEfficiencyDropAlert, isFalse);
      },
    );

    test(
      '3. hasEfficiencyDropAlert se activa cuando el último consumo cae > 15 % frente a los 3 pares anteriores',
      () async {
        // 3 pares previos estables a 30 km/L (f1->f2, f2->f3, f3->f4)
        final baseDate = DateTime(2026, 11, 1);
        final logs = [
          FuelLog(
            id: 'p0',
            timestamp: baseDate,
            odometerKm: 1000,
            volumeAmount: 10,
            volumeUnit: FuelLog.unitLiters,
            totalCost: 40000,
            isFullTank: true,
          ),
          FuelLog(
            id: 'p1',
            timestamp: baseDate.add(const Duration(days: 7)),
            odometerKm: 1300,
            volumeAmount: 10,
            volumeUnit: FuelLog.unitLiters,
            totalCost: 40000,
            isFullTank: true,
          ),
          FuelLog(
            id: 'p2',
            timestamp: baseDate.add(const Duration(days: 14)),
            odometerKm: 1600,
            volumeAmount: 10,
            volumeUnit: FuelLog.unitLiters,
            totalCost: 40000,
            isFullTank: true,
          ),
          FuelLog(
            id: 'p3',
            timestamp: baseDate.add(const Duration(days: 21)),
            odometerKm: 1900,
            volumeAmount: 10,
            volumeUnit: FuelLog.unitLiters,
            totalCost: 40000,
            isFullTank: true,
          ),
        ];
        for (final l in logs) {
          await fuelService.addLog(l);
        }
        expect(analytics.hasEfficiencyDropAlert, isFalse);

        // Nuevo tanqueo con caída de 20 % (24 km/L vs 30 km/L previos => 240 km con 10 L)
        await fuelService.addLog(
          FuelLog(
            id: 'p4_drop',
            timestamp: baseDate.add(const Duration(days: 28)),
            odometerKm: 2140,
            volumeAmount: 10,
            volumeUnit: FuelLog.unitLiters,
            totalCost: 42000,
            isFullTank: true,
          ),
        );

        expect(analytics.hasEfficiencyDropAlert, isTrue);
      },
    );

    testWidgets(
      '4. FuelTrackerScreen bloquea analítica en Gratis y muestra métricas + alerta en Pro',
      (tester) async {
        tester.view.physicalSize = const Size(1080, 2400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        await fuelService.addLog(
          FuelLog(
            id: 'w1',
            timestamp: DateTime(2026, 12, 1),
            odometerKm: 1000,
            volumeAmount: 10,
            volumeUnit: FuelLog.unitLiters,
            totalCost: 40000,
            isFullTank: true,
          ),
        );
        await fuelService.addLog(
          FuelLog(
            id: 'w2',
            timestamp: DateTime(2026, 12, 10),
            odometerKm: 1300,
            volumeAmount: 10,
            volumeUnit: FuelLog.unitLiters,
            totalCost: 40000,
            isFullTank: true,
          ),
        );

        await tester.pumpWidget(
          MaterialApp(
            home: FuelTrackerScreen(
              fuelTrackerService: fuelService,
              tripDistanceTracker: tripTracker,
              analyticsService: analytics,
            ),
          ),
        );
        await tester.pumpAndSettle();

        // En Gratis: consumo básico y gasto del mes son visibles; solo autonomía/alerta quedan bajo Pro
        expect(find.text('Consumo promedio'), findsOneWidget);
        expect(find.text('30.0 km/L'), findsWidgets);
        expect(find.text('Gasto del mes'), findsOneWidget);
        expect(find.text('80000 COP'), findsOneWidget);
        expect(
          find.text('Analítica y Autonomía · REstellar Pro'),
          findsOneWidget,
        );
        expect(find.text('~450 km'), findsNothing);

        // Activar Pro -> muestra tarjeta completa de Analítica y Autonomía
        await entitlementService.grantPro();
        await tester.pumpAndSettle();

        expect(find.text('ANALÍTICA Y AUTONOMÍA'), findsOneWidget);
        expect(find.text('~450 km'), findsOneWidget);
      },
    );

    test(
      '5. adjustOdometer actualiza estimatedOdometerKm, guarda deltaKm, pide confirmación al bajar, descuenta autonomía y NO altera averageConsumption',
      () async {
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        final persistedAnalytics = FuelAnalyticsService(
          fuelTrackerService: fuelService,
          tripDistanceTracker: tripTracker,
          entitlementService: entitlementService,
          tankCapacityLiters: 15.0,
          prefs: prefs,
          clock: () => now,
        );
        await persistedAnalytics.initialize();
        addTearDown(persistedAnalytics.dispose);

        // Dos tanqueos completos: 1000 -> 1300 km con 10 L = 30 km/L, autonomía inicial 450 km
        await fuelService.addLog(
          FuelLog(
            id: 'a1',
            timestamp: now.subtract(const Duration(days: 5)),
            odometerKm: 1000.0,
            volumeAmount: 10.0,
            volumeUnit: FuelLog.unitLiters,
            totalCost: 40000,
            isFullTank: true,
          ),
        );
        await fuelService.addLog(
          FuelLog(
            id: 'a2',
            timestamp: now.subtract(const Duration(days: 2)),
            odometerKm: 1300.0,
            volumeAmount: 10.0,
            volumeUnit: FuelLog.unitLiters,
            totalCost: 40000,
            isFullTank: true,
          ),
        );

        final avgBefore = persistedAnalytics.averageConsumption!.value;
        expect(avgBefore, closeTo(30.0, 0.01));
        expect(persistedAnalytics.estimatedRangeKm, closeTo(450.0, 0.1));

        // Ajuste manual +150 km (trayectos sin la app)
        final anchor = await persistedAnalytics.adjustOdometer(1450.0);
        expect(anchor.source, equals(OdometerAnchorSource.manualAdjust));
        expect(anchor.previousEstimatedKm, closeTo(1300.0, 0.01));
        expect(anchor.deltaKm, closeTo(150.0, 0.01));
        expect(persistedAnalytics.estimatedOdometerKm, closeTo(1450.0, 0.01));

        // No crea tanqueadas falsas ni altera el promedio real de consumo
        expect(fuelService.totalLogsCount, equals(2));
        expect(
          persistedAnalytics.averageConsumption!.value,
          closeTo(avgBefore, 0.01),
        );

        // La autonomía restante descuenta los 150 km ajustados (450 - 150 = 300 km)
        expect(persistedAnalytics.estimatedRangeKm, closeTo(300.0, 0.5));

        // Intentar bajar el odómetro sin confirmación explícita lanza excepción
        await expectLater(
          persistedAnalytics.adjustOdometer(1400.0),
          throwsA(isA<OdometerDecreaseConfirmationRequiredException>()),
        );
        expect(persistedAnalytics.estimatedOdometerKm, closeTo(1450.0, 0.01));

        // Con confirmación explícita sí actualiza el ancla
        final lowered = await persistedAnalytics.adjustOdometer(
          1400.0,
          allowDecrease: true,
        );
        expect(lowered.deltaKm, closeTo(-50.0, 0.01));
        expect(persistedAnalytics.estimatedOdometerKm, closeTo(1400.0, 0.01));

        // Verificar persistencia en rc_odometer_anchor_v1
        final reloaded = FuelAnalyticsService(
          fuelTrackerService: fuelService,
          tripDistanceTracker: tripTracker,
          entitlementService: entitlementService,
          prefs: prefs,
          clock: () => now,
        );
        await reloaded.initialize();
        addTearDown(reloaded.dispose);
        expect(reloaded.odometerAnchor?.odometerKm, closeTo(1400.0, 0.01));
      },
    );

    test(
      '6. Tramos GPS posteriores al ajuste manual se suman sobre el nuevo ancla sin doble conteo del ajuste',
      () async {
        // Ancla inicial manual en 250 km
        final initAnchor = await analytics.adjustOdometer(250.0);
        expect(initAnchor.source, equals(OdometerAnchorSource.initial));
        expect(analytics.estimatedOdometerKm, closeTo(250.0, 0.01));

        // Ajuste manual posterior a 350 km (+100 km, registra TripSession manualAdjustment)
        now = now.add(const Duration(hours: 1));
        await analytics.adjustOdometer(350.0);
        expect(analytics.estimatedOdometerKm, closeTo(350.0, 0.01));
        expect(
          tripTracker.sessions.any(
            (s) => s.mode == TripRecordingMode.manualAdjustment,
          ),
          isTrue,
        );

        // Tramo GPS real posterior (+27.5 km) -> se suma sobre 350.0 sin sumar doble los 100 km
        await tripRepo.save(
          TripSession(
            id: 'gps_after_adjust',
            startedAt: now.add(const Duration(minutes: 30)),
            endedAt: now.add(const Duration(hours: 1)),
            distanceKm: 27.5,
            durationSeconds: 1800,
            mode: TripRecordingMode.freeRide,
          ),
        );
        await tripTracker.refresh();

        expect(analytics.estimatedOdometerKm, closeTo(377.5, 0.01));
      },
    );
  });
}
