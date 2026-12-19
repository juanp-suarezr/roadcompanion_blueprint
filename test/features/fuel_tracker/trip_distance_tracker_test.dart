import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:road_companion/domain/entities/coordinates.dart';
import 'package:road_companion/features/entitlements/domain/entities/entitlement_snapshot.dart';
import 'package:road_companion/features/entitlements/domain/repositories/entitlement_repository.dart';
import 'package:road_companion/features/entitlements/domain/services/entitlement_service.dart';
import 'package:road_companion/features/fuel_tracker/domain/entities/fuel_log.dart';
import 'package:road_companion/features/fuel_tracker/domain/entities/trip_session.dart';
import 'package:road_companion/features/fuel_tracker/domain/repositories/fuel_log_repository.dart';
import 'package:road_companion/features/fuel_tracker/domain/repositories/trip_session_repository.dart';
import 'package:road_companion/features/fuel_tracker/domain/services/fuel_tracker_service.dart';
import 'package:road_companion/features/fuel_tracker/domain/services/trip_distance_tracker.dart';
import 'package:road_companion/features/fuel_tracker/infrastructure/repositories/shared_preferences_trip_session_repository.dart';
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

class _InMemoryTripSessionRepo implements TripSessionRepository {
  final List<TripSession> _items = [];

  @override
  Future<void> clear() async => _items.clear();

  @override
  Future<void> delete(String id) async =>
      _items.removeWhere((item) => item.id == id);

  @override
  Future<List<TripSession>> loadAll() async {
    final sorted = List<TripSession>.from(_items)
      ..sort((a, b) => b.startedAt.compareTo(a.startedAt));
    return List<TripSession>.unmodifiable(sorted);
  }

  @override
  Future<void> save(TripSession session) async {
    _items.removeWhere((item) => item.id == session.id);
    _items.add(session);
  }
}

class _InMemoryFuelRepo implements FuelLogRepository {
  final List<FuelLog> _items = [];

  @override
  Future<void> add(FuelLog log) async => _items.add(log);

  @override
  Future<void> clear() async => _items.clear();

  @override
  Future<void> delete(String id) async => _items.removeWhere((e) => e.id == id);

  @override
  Future<List<FuelLog>> loadAll() async => List<FuelLog>.unmodifiable(_items);
}

class _FakeTripLocationProvider implements TripLocationProvider {
  final StreamController<TripLocationSample> _controller =
      StreamController<TripLocationSample>.broadcast();

  bool hasAccess = true;
  int accessCheckCalls = 0;
  int streamStartCalls = 0;
  int? lastDistanceFilterMeters;

  @override
  Future<bool> hasLocationAccess() async {
    accessCheckCalls++;
    return hasAccess;
  }

  @override
  Stream<TripLocationSample> getPositionStream({
    int distanceFilterMeters = 35,
  }) {
    streamStartCalls++;
    lastDistanceFilterMeters = distanceFilterMeters;
    return _controller.stream;
  }

  void emit(TripLocationSample sample) => _controller.add(sample);

  Future<void> dispose() async => _controller.close();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('SharedPreferencesTripSessionRepository', () {
    test('Persiste y recarga TripSession correctamente en rc_trip_sessions_v1', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final repo = SharedPreferencesTripSessionRepository(prefs: prefs);

      final t0 = DateTime(2026, 12, 19, 8, 0);
      final session = TripSession(
        id: 'trip_1',
        startedAt: t0,
        endedAt: t0.add(const Duration(minutes: 25)),
        distanceKm: 18.4,
        durationSeconds: 1500,
        mode: TripRecordingMode.guidedBridge,
        hadExternalNavigation: true,
        pointCount: 42,
        estimatedAvgSpeedKmh: 44.16,
      );

      await repo.save(session);

      final reloadedRepo = SharedPreferencesTripSessionRepository(prefs: prefs);
      final loaded = await reloadedRepo.loadAll();

      expect(loaded.length, equals(1));
      expect(loaded.first, equals(session));
      expect(
        prefs.getString(SharedPreferencesTripSessionRepository.storageKey),
        isNotNull,
      );
    });
  });

  group('TripDistanceTracker - Rastreo automático ligado a BLE', () {
    late EntitlementService entitlementService;
    late _InMemoryTripSessionRepo tripRepo;
    late _FakeTripLocationProvider locationProvider;
    late StreamController<TripperConnectionState> bleController;
    late StreamController<bool> extNavController;
    late DateTime fakeNow;
    late TripDistanceTracker tracker;

    final origin = Coordinates(5.0689, -75.5174);

    setUp(() async {
      fakeNow = DateTime(2026, 12, 19, 9, 0, 0);
      entitlementService = EntitlementService(
        repository: _InMemoryEntitlementRepo(),
        clock: () => fakeNow,
      );
      await entitlementService.initialize();

      tripRepo = _InMemoryTripSessionRepo();
      locationProvider = _FakeTripLocationProvider();
      bleController = StreamController<TripperConnectionState>.broadcast();
      extNavController = StreamController<bool>.broadcast();

      tracker = TripDistanceTracker(
        repository: tripRepo,
        entitlementService: entitlementService,
        locationProvider: locationProvider,
        bleStateStream: bleController.stream,
        externalNavigationActiveStream: extNavController.stream,
        graceDuration: const Duration(milliseconds: 120),
        clock: () => fakeNow,
      );
      await tracker.initialize();
    });

    tearDown(() async {
      tracker.dispose();
      entitlementService.dispose();
      await locationProvider.dispose();
      await bleController.close();
      await extNavController.close();
    });

    test(
      '1. En plan Gratis NO arranca el GPS ni guarda tramos al conectarse BLE',
      () async {
        expect(tracker.hasTrackingAccess, isFalse);

        bleController.add(TripperConnectionState.connected);
        await Future<void>.delayed(const Duration(milliseconds: 30));

        expect(tracker.isRecording, isFalse);
        expect(locationProvider.accessCheckCalls, equals(0));
        expect(locationProvider.streamStartCalls, equals(0));

        bleController.add(TripperConnectionState.disconnected);
        await Future<void>.delayed(const Duration(milliseconds: 160));

        expect(tracker.sessions, isEmpty);
      },
    );

    test(
      '2. Flujo Solo Tripper (freeRide): conecta BLE, acumula distancia exacta, desconecta y persiste tras periodo de gracia',
      () async {
        await entitlementService.grantPro();
        expect(tracker.hasTrackingAccess, isTrue);

        bleController.add(TripperConnectionState.connected);
        await Future<void>.delayed(const Duration(milliseconds: 30));

        expect(tracker.isRecording, isTrue);
        expect(tracker.activeMode, equals(TripRecordingMode.freeRide));
        expect(locationProvider.lastDistanceFilterMeters, equals(35));

        // 3 puntos separados por 500 m cada 30 s (~60 km/h) -> total 1000 m = 1.0 km
        final p0 = origin;
        final p1 = p0.project(0.0, 500.0);
        final p2 = p1.project(0.0, 500.0);

        locationProvider.emit(
          TripLocationSample(
            latitude: p0.latitude,
            longitude: p0.longitude,
            accuracyMeters: 12.0,
            timestamp: fakeNow,
          ),
        );
        fakeNow = fakeNow.add(const Duration(seconds: 30));
        locationProvider.emit(
          TripLocationSample(
            latitude: p1.latitude,
            longitude: p1.longitude,
            accuracyMeters: 10.0,
            timestamp: fakeNow,
          ),
        );
        fakeNow = fakeNow.add(const Duration(seconds: 30));
        locationProvider.emit(
          TripLocationSample(
            latitude: p2.latitude,
            longitude: p2.longitude,
            accuracyMeters: 10.0,
            timestamp: fakeNow,
          ),
        );
        await Future<void>.delayed(const Duration(milliseconds: 20));

        expect(tracker.activeDistanceKm, closeTo(1.0, 0.02));
        expect(tracker.activePointCount, equals(3));

        // Desconectar BLE -> entra en periodo de gracia y luego persiste
        bleController.add(TripperConnectionState.disconnected);
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(tracker.isInGracePeriod, isTrue);
        expect(tracker.sessions, isEmpty);

        await Future<void>.delayed(const Duration(milliseconds: 150));

        expect(tracker.isRecording, isFalse);
        expect(tracker.isInGracePeriod, isFalse);
        expect(tracker.sessions.length, equals(1));

        final saved = tracker.sessions.first;
        expect(saved.mode, equals(TripRecordingMode.freeRide));
        expect(saved.hadExternalNavigation, isFalse);
        expect(saved.distanceKm, closeTo(1.0, 0.02));
        expect(saved.durationSeconds, equals(60));
        expect(saved.pointCount, equals(3));
        expect(saved.estimatedAvgSpeedKmh, closeTo(60.0, 2.0));
      },
    );

    test(
      '3. Flujo Con Maps/Waze (guidedBridge): promueve el tramo activo sin perder kilómetros previos',
      () async {
        await entitlementService.startTrial();

        bleController.add(TripperConnectionState.connected);
        await Future<void>.delayed(const Duration(milliseconds: 30));
        expect(tracker.activeMode, equals(TripRecordingMode.freeRide));

        final p0 = origin;
        final p1 = p0.project(0.0, 400.0);
        final p2 = p1.project(90.0, 600.0);

        // Tramo inicial antes de abrir Google Maps / Waze (400 m)
        locationProvider.emit(
          TripLocationSample(
            latitude: p0.latitude,
            longitude: p0.longitude,
            accuracyMeters: 8.0,
            timestamp: fakeNow,
          ),
        );
        fakeNow = fakeNow.add(const Duration(seconds: 30));
        locationProvider.emit(
          TripLocationSample(
            latitude: p1.latitude,
            longitude: p1.longitude,
            accuracyMeters: 8.0,
            timestamp: fakeNow,
          ),
        );
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(tracker.activeDistanceKm, closeTo(0.4, 0.02));

        // Se detecta navegación externa activa (Maps/Waze) -> promueve a guidedBridge sin reiniciar km
        extNavController.add(true);
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(tracker.activeMode, equals(TripRecordingMode.guidedBridge));
        expect(tracker.activeHadExternalNavigation, isTrue);
        expect(tracker.activeDistanceKm, closeTo(0.4, 0.02));

        // Continúa recorriendo otros 600 m -> total 1.0 km
        fakeNow = fakeNow.add(const Duration(seconds: 40));
        locationProvider.emit(
          TripLocationSample(
            latitude: p2.latitude,
            longitude: p2.longitude,
            accuracyMeters: 9.0,
            timestamp: fakeNow,
          ),
        );
        await Future<void>.delayed(const Duration(milliseconds: 20));

        bleController.add(TripperConnectionState.disconnected);
        await Future<void>.delayed(const Duration(milliseconds: 180));

        expect(tracker.sessions.length, equals(1));
        final saved = tracker.sessions.first;
        expect(saved.mode, equals(TripRecordingMode.guidedBridge));
        expect(saved.hadExternalNavigation, isTrue);
        expect(saved.distanceKm, closeTo(1.0, 0.02));
      },
    );

    test(
      '4. Reconexión BLE antes del periodo de gracia continúa el mismo tramo en lugar de partirlo en dos',
      () async {
        await entitlementService.grantPro();

        bleController.add(TripperConnectionState.connected);
        await Future<void>.delayed(const Duration(milliseconds: 30));

        final p0 = origin;
        final p1 = p0.project(0.0, 300.0);
        final p2 = p1.project(0.0, 400.0);

        locationProvider.emit(
          TripLocationSample(
            latitude: p0.latitude,
            longitude: p0.longitude,
            accuracyMeters: 10.0,
            timestamp: fakeNow,
          ),
        );
        fakeNow = fakeNow.add(const Duration(seconds: 25));
        locationProvider.emit(
          TripLocationSample(
            latitude: p1.latitude,
            longitude: p1.longitude,
            accuracyMeters: 10.0,
            timestamp: fakeNow,
          ),
        );
        await Future<void>.delayed(const Duration(milliseconds: 20));

        // Breve corte BLE (< graceDuration de 120 ms)
        bleController.add(TripperConnectionState.disconnected);
        await Future<void>.delayed(const Duration(milliseconds: 40));
        expect(tracker.isInGracePeriod, isTrue);
        expect(tracker.sessions, isEmpty);

        // Reconecta antes de vencer el periodo de gracia
        fakeNow = fakeNow.add(const Duration(seconds: 30));
        bleController.add(TripperConnectionState.connected);
        await Future<void>.delayed(const Duration(milliseconds: 30));
        expect(tracker.isRecording, isTrue);
        expect(tracker.isInGracePeriod, isFalse);

        // Continúa el mismo tramo sumando 400 m adicionales
        fakeNow = fakeNow.add(const Duration(seconds: 30));
        locationProvider.emit(
          TripLocationSample(
            latitude: p2.latitude,
            longitude: p2.longitude,
            accuracyMeters: 10.0,
            timestamp: fakeNow,
          ),
        );
        await Future<void>.delayed(const Duration(milliseconds: 20));

        // Ahora sí desconecta definitivamente y vence el periodo de gracia
        bleController.add(TripperConnectionState.disconnected);
        await Future<void>.delayed(const Duration(milliseconds: 180));

        expect(tracker.sessions.length, equals(1));
        expect(tracker.sessions.first.distanceKm, closeTo(0.7, 0.02));
      },
    );

    test(
      '5. Descarta ruido (accuracy > 50 m, saltos > 160 km/h, movimientos < 15 m y tramos < 50 m)',
      () async {
        await entitlementService.grantPro();

        // A) Tramo con solo ruido y desplazamiento total < 50 m -> NO debe guardarse
        bleController.add(TripperConnectionState.connected);
        await Future<void>.delayed(const Duration(milliseconds: 30));

        final p0 = origin;
        // Muestra inicial con accuracy > 50 m -> ignorada
        locationProvider.emit(
          TripLocationSample(
            latitude: p0.latitude,
            longitude: p0.longitude,
            accuracyMeters: 65.0,
            timestamp: fakeNow,
          ),
        );
        // Primera muestra válida
        locationProvider.emit(
          TripLocationSample(
            latitude: p0.latitude,
            longitude: p0.longitude,
            accuracyMeters: 12.0,
            timestamp: fakeNow,
          ),
        );
        // Micro-ruido estacionario (8 m < 15 m) -> ignorado
        fakeNow = fakeNow.add(const Duration(seconds: 10));
        final tinyMove = p0.project(0.0, 8.0);
        locationProvider.emit(
          TripLocationSample(
            latitude: tinyMove.latitude,
            longitude: tinyMove.longitude,
            accuracyMeters: 10.0,
            timestamp: fakeNow,
          ),
        );
        // Salto imposible: 1000 m en 5 s = 720 km/h (> 160 km/h) -> ignorado
        fakeNow = fakeNow.add(const Duration(seconds: 5));
        final teleport = p0.project(0.0, 1000.0);
        locationProvider.emit(
          TripLocationSample(
            latitude: teleport.latitude,
            longitude: teleport.longitude,
            accuracyMeters: 10.0,
            timestamp: fakeNow,
          ),
        );
        // Movimiento válido pequeño de 30 m (total 30 m < 50 m mínimo para persistir)
        fakeNow = fakeNow.add(const Duration(seconds: 10));
        final smallValid = p0.project(0.0, 30.0);
        locationProvider.emit(
          TripLocationSample(
            latitude: smallValid.latitude,
            longitude: smallValid.longitude,
            accuracyMeters: 10.0,
            timestamp: fakeNow,
          ),
        );
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(tracker.activeDistanceMeters, closeTo(30.0, 3.0));

        bleController.add(TripperConnectionState.disconnected);
        await Future<void>.delayed(const Duration(milliseconds: 180));

        // Al ser < 50 m (0.05 km), el tramo se descarta completamente
        expect(tracker.sessions, isEmpty);
      },
    );
  });

  group('FuelTrackerScreen - Sección Tramos registrados', () {
    testWidgets(
      'Muestra banner Estela Pro en Gratis y estado en vivo + historial en Pro',
      (tester) async {
        tester.view.physicalSize = const Size(1080, 2400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final now = DateTime(2026, 12, 19, 10, 0);
        final entitlementService = EntitlementService(
          repository: _InMemoryEntitlementRepo(),
          clock: () => now,
        );
        await entitlementService.initialize();

        final fuelService = FuelTrackerService(
          repository: _InMemoryFuelRepo(),
          entitlementService: entitlementService,
          clock: () => now,
        );
        await fuelService.initialize();

        final tripRepo = _InMemoryTripSessionRepo();
        final locProvider = _FakeTripLocationProvider();
        final bleCtrl = StreamController<TripperConnectionState>.broadcast();
        final tracker = TripDistanceTracker(
          repository: tripRepo,
          entitlementService: entitlementService,
          locationProvider: locProvider,
          bleStateStream: bleCtrl.stream,
          graceDuration: const Duration(milliseconds: 100),
          clock: () => now,
        );
        await tracker.initialize();

        addTearDown(() async {
          tracker.dispose();
          fuelService.dispose();
          entitlementService.dispose();
          await locProvider.dispose();
          await bleCtrl.close();
        });

        await tester.pumpWidget(
          MaterialApp(
            home: FuelTrackerScreen(
              fuelTrackerService: fuelService,
              tripDistanceTracker: tracker,
            ),
          ),
        );
        await tester.pumpAndSettle();

        // En plan Gratis muestra la sección y el banner discreto de Estela Pro
        expect(find.text('TRAMOS REGISTRADOS'), findsOneWidget);
        expect(
          find.textContaining('rastreo automático de tramos'),
          findsOneWidget,
        );

        // Activar Pro y conectar BLE -> muestra tarjeta en vivo "Solo Tripper"
        await entitlementService.grantPro();
        bleCtrl.add(TripperConnectionState.connected);
        await tester.pump(const Duration(milliseconds: 50));
        await tester.pumpAndSettle();

        expect(find.text('Grabando en vivo'), findsOneWidget);
        expect(find.text('Solo Tripper'), findsOneWidget);
      },
    );
  });
}
