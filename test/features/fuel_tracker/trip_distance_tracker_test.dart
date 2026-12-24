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
  StreamController<TripLocationSample> _controller =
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
    int distanceFilterMeters = 15,
  }) {
    streamStartCalls++;
    lastDistanceFilterMeters = distanceFilterMeters;
    if (_controller.isClosed) {
      _controller = StreamController<TripLocationSample>.broadcast();
    }
    return _controller.stream;
  }

  void emit(TripLocationSample sample) => _controller.add(sample);

  void emitError(Object error) => _controller.addError(error);

  Future<void> closeCurrentStream() async {
    await _controller.close();
  }

  Future<void> dispose() async {
    if (!_controller.isClosed) {
      await _controller.close();
    }
  }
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
        expect(locationProvider.lastDistanceFilterMeters, equals(15));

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

        // Desconectar BLE -> entra en periodo de gracia y guarda checkpoint defensivo inmediato
        bleController.add(TripperConnectionState.disconnected);
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(tracker.isInGracePeriod, isTrue);
        expect(tracker.sessions.length, equals(1));
        expect(tracker.sessions.first.distanceKm, closeTo(1.0, 0.02));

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
        expect(saved.receivedPointCount, equals(3));
        expect(saved.discardedByAccuracyCount, equals(0));
        expect(saved.discardedBySpeedCount, equals(0));
        expect(saved.discardedByMinMoveCount, equals(0));
        expect(saved.streamRecoveryCount, equals(0));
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

        // Breve corte BLE (< graceDuration de 120 ms) -> checkpoint guardado con el mismo id
        bleController.add(TripperConnectionState.disconnected);
        await Future<void>.delayed(const Duration(milliseconds: 40));
        expect(tracker.isInGracePeriod, isTrue);
        expect(tracker.sessions.length, equals(1));
        final checkpointId = tracker.sessions.first.id;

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

        // Se actualiza el mismo registro (1 solo tramo, no partido en dos)
        expect(tracker.sessions.length, equals(1));
        expect(tracker.sessions.first.id, equals(checkpointId));
        expect(tracker.sessions.first.distanceKm, closeTo(0.7, 0.02));
      },
    );

    test(
      '5. Descarta ruido (accuracy > 65 m, saltos > 160 km/h, movimientos < 15 m y tramos < 50 m) y registra contadores de diagnóstico',
      () async {
        await entitlementService.grantPro();

        // A) Tramo con solo ruido y desplazamiento total < 50 m -> NO debe guardarse
        bleController.add(TripperConnectionState.connected);
        await Future<void>.delayed(const Duration(milliseconds: 30));

        final p0 = origin;
        // Muestra inicial con accuracy > 65 m -> ignorada
        locationProvider.emit(
          TripLocationSample(
            latitude: p0.latitude,
            longitude: p0.longitude,
            accuracyMeters: 72.0,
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
        expect(tracker.receivedPointCount, equals(5));
        expect(tracker.acceptedPointCount, equals(2));
        expect(tracker.discardedByAccuracyCount, equals(1));
        expect(tracker.discardedByMinMoveCount, equals(1));
        expect(tracker.discardedBySpeedCount, equals(1));
        expect(tracker.lastAccuracyMeters, equals(10.0));

        bleController.add(TripperConnectionState.disconnected);
        await Future<void>.delayed(const Duration(milliseconds: 180));

        // Al ser < 50 m (0.05 km), el tramo se descarta completamente
        expect(tracker.sessions, isEmpty);
      },
    );

    test(
      '6. Acepta muestras entre 51 y 65 m, descarta > 65 m y persiste checkpoint al iniciar ventana de gracia sin esperar 2 min',
      () async {
        // Tracker con ventana de gracia larga (2 minutos reales) para verificar checkpoint inmediato
        final longGraceRepo = _InMemoryTripSessionRepo();
        final longGraceTracker = TripDistanceTracker(
          repository: longGraceRepo,
          entitlementService: entitlementService,
          locationProvider: locationProvider,
          bleStateStream: bleController.stream,
          graceDuration: const Duration(minutes: 2),
          clock: () => fakeNow,
        );
        await longGraceTracker.initialize();
        addTearDown(longGraceTracker.dispose);

        await entitlementService.grantPro();
        bleController.add(TripperConnectionState.connected);
        await Future<void>.delayed(const Duration(milliseconds: 30));

        final p0 = origin;
        final p1 = p0.project(0.0, 120.0);
        final p2 = p1.project(0.0, 80.0);
        final p3 = p2.project(0.0, 100.0);

        // Muestra con 58 m (dentro de 51-65 m) -> ACEPTADA
        locationProvider.emit(
          TripLocationSample(
            latitude: p0.latitude,
            longitude: p0.longitude,
            accuracyMeters: 58.0,
            timestamp: fakeNow,
          ),
        );
        // Muestra con 65 m (límite exacto) -> ACEPTADA (+120 m)
        fakeNow = fakeNow.add(const Duration(seconds: 12));
        locationProvider.emit(
          TripLocationSample(
            latitude: p1.latitude,
            longitude: p1.longitude,
            accuracyMeters: 65.0,
            timestamp: fakeNow,
          ),
        );
        // Muestra con 66 m (> 65 m) -> DESCARTADA
        fakeNow = fakeNow.add(const Duration(seconds: 8));
        locationProvider.emit(
          TripLocationSample(
            latitude: p2.latitude,
            longitude: p2.longitude,
            accuracyMeters: 66.0,
            timestamp: fakeNow,
          ),
        );
        // Muestra válida con 52 m -> ACEPTADA (+~180 m desde p1)
        fakeNow = fakeNow.add(const Duration(seconds: 12));
        locationProvider.emit(
          TripLocationSample(
            latitude: p3.latitude,
            longitude: p3.longitude,
            accuracyMeters: 52.0,
            timestamp: fakeNow,
          ),
        );
        await Future<void>.delayed(const Duration(milliseconds: 30));

        expect(longGraceTracker.receivedPointCount, equals(4));
        expect(longGraceTracker.acceptedPointCount, equals(3));
        expect(longGraceTracker.discardedByAccuracyCount, equals(1));
        expect(longGraceTracker.lastAccuracyMeters, equals(52.0));
        expect(longGraceTracker.activeDistanceMeters, closeTo(300.0, 10.0));

        // Al desconectar BLE, incluso con timer de gracia de 2 min aún activo,
        // el tramo ya queda guardado defensivamente en el repositorio
        bleController.add(TripperConnectionState.disconnected);
        await Future<void>.delayed(const Duration(milliseconds: 30));

        expect(longGraceTracker.isInGracePeriod, isTrue);
        final persistedNow = await longGraceRepo.loadAll();
        expect(persistedNow.length, equals(1));
        expect(persistedNow.first.distanceKm, closeTo(0.3, 0.02));
      },
    );

    test(
      '7. Inicio manual en plan Gratis NO arranca GPS ni crea tramo',
      () async {
        expect(tracker.hasTrackingAccess, isFalse);

        final started = await tracker.startManualTrip();

        expect(started, isFalse);
        expect(tracker.isRecording, isFalse);
        expect(locationProvider.accessCheckCalls, equals(0));
        expect(locationProvider.streamStartCalls, equals(0));
      },
    );

    test(
      '8. Inicio manual en Trial/Pro acumula puntos sin BLE, guarda checkpoint, tolera conexión/desconexión BLE y stopManualTrip persiste de inmediato',
      () async {
        final manualRepo = _InMemoryTripSessionRepo();
        final manualTracker = TripDistanceTracker(
          repository: manualRepo,
          entitlementService: entitlementService,
          locationProvider: locationProvider,
          bleStateStream: bleController.stream,
          graceDuration: const Duration(minutes: 2),
          clock: () => fakeNow,
        );
        await manualTracker.initialize();
        addTearDown(manualTracker.dispose);

        await entitlementService.startTrial();

        // Iniciar tramo manualmente sin ningún evento BLE
        final started = await manualTracker.startManualTrip();
        expect(started, isTrue);
        expect(manualTracker.isRecording, isTrue);
        expect(manualTracker.isManualTrip, isTrue);
        expect(manualTracker.activeMode, equals(TripRecordingMode.freeRide));
        final initialTripId = manualTracker.activeTripId;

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
        await Future<void>.delayed(const Duration(milliseconds: 30));

        // Checkpoint ya guardado tras 300 m (>= 250 m)
        expect((await manualRepo.loadAll()).length, equals(1));

        // Conectar y desconectar BLE durante el tramo manual no duplica ni interrumpe el control
        bleController.add(TripperConnectionState.connected);
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(manualTracker.activeTripId, equals(initialTripId));

        bleController.add(TripperConnectionState.disconnected);
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(manualTracker.isRecording, isTrue);
        expect(manualTracker.isInGracePeriod, isFalse);

        // Sigue acumulando tras desconexión BLE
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

        // Finalizar manualmente persiste de inmediato sin esperar 2 min de gracia
        final saved = await manualTracker.stopManualTrip();
        expect(saved, isNotNull);
        expect(saved!.id, equals(initialTripId));
        expect(saved.distanceKm, closeTo(0.7, 0.02));
        expect(manualTracker.isRecording, isFalse);
        expect(manualTracker.isInGracePeriod, isFalse);
        expect(manualTracker.sessions.length, equals(1));
      },
    );

    test(
      '9. Watchdog anti-congelamiento y recuperación ante cierre/error del stream GPS re-suscriben sin perder km previos',
      () async {
        final recoveryRepo = _InMemoryTripSessionRepo();
        final recoveryLoc = _FakeTripLocationProvider();
        final recoveryTracker = TripDistanceTracker(
          repository: recoveryRepo,
          entitlementService: entitlementService,
          locationProvider: recoveryLoc,
          bleStateStream: bleController.stream,
          graceDuration: const Duration(milliseconds: 120),
          watchdogInterval: const Duration(milliseconds: 40),
          streamStallThreshold: const Duration(seconds: 45),
          streamRecoveryRetryDelay: const Duration(milliseconds: 30),
          clock: () => fakeNow,
        );
        await recoveryTracker.initialize();
        addTearDown(() async {
          recoveryTracker.dispose();
          await recoveryLoc.dispose();
        });

        await entitlementService.grantPro();
        await recoveryTracker.startManualTrip();
        expect(recoveryLoc.streamStartCalls, equals(1));

        final p0 = origin;
        final p1 = p0.project(0.0, 400.0);
        final p2 = p1.project(0.0, 500.0);
        final p3 = p2.project(0.0, 600.0);

        recoveryLoc.emit(
          TripLocationSample(
            latitude: p0.latitude,
            longitude: p0.longitude,
            accuracyMeters: 10.0,
            timestamp: fakeNow,
          ),
        );
        fakeNow = fakeNow.add(const Duration(seconds: 30));
        recoveryLoc.emit(
          TripLocationSample(
            latitude: p1.latitude,
            longitude: p1.longitude,
            accuracyMeters: 10.0,
            timestamp: fakeNow,
          ),
        );
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(recoveryTracker.activeDistanceKm, closeTo(0.4, 0.02));

        // 1) Simular silencio GPS >= 45 s (pantalla apagada / Doze) -> watchdog re-suscribe
        fakeNow = fakeNow.add(const Duration(seconds: 50));
        await Future<void>.delayed(const Duration(milliseconds: 70));
        expect(recoveryLoc.streamStartCalls, greaterThanOrEqualTo(2));
        expect(recoveryTracker.streamRecoveryCount, greaterThanOrEqualTo(1));

        // Sigue acumulando tras recuperación del watchdog (+500 m -> 0.9 km)
        recoveryLoc.emit(
          TripLocationSample(
            latitude: p2.latitude,
            longitude: p2.longitude,
            accuracyMeters: 12.0,
            timestamp: fakeNow,
          ),
        );
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(recoveryTracker.activeDistanceKm, closeTo(0.9, 0.03));

        // 2) Simular cierre inesperado del stream (onDone) -> se re-suscribe automáticamente
        final callsBeforeClose = recoveryLoc.streamStartCalls;
        await recoveryLoc.closeCurrentStream();
        await Future<void>.delayed(const Duration(milliseconds: 70));
        expect(recoveryLoc.streamStartCalls, greaterThan(callsBeforeClose));

        // Continúa acumulando tras recuperación de onDone (+600 m -> 1.5 km)
        fakeNow = fakeNow.add(const Duration(seconds: 40));
        recoveryLoc.emit(
          TripLocationSample(
            latitude: p3.latitude,
            longitude: p3.longitude,
            accuracyMeters: 11.0,
            timestamp: fakeNow,
          ),
        );
        await Future<void>.delayed(const Duration(milliseconds: 20));

        final saved = await recoveryTracker.stopManualTrip();
        expect(saved, isNotNull);
        expect(saved!.distanceKm, closeTo(1.5, 0.04));
        expect(saved.pointCount, equals(4));
        expect(saved.receivedPointCount, equals(4));
        expect(saved.streamRecoveryCount, greaterThanOrEqualTo(2));
      },
    );

    test(
      '10. Re-anclaje seguro desbloquea el tracker si el punto inicial fue un salto en frío y llegan 3 muestras válidas consecutivas',
      () async {
        await entitlementService.grantPro();
        await tracker.startManualTrip();

        // Punto inicial erróneo 2 km lejos del rider real
        final bogusOrigin = origin.project(0.0, 2000.0);
        final realStart = origin;
        final realStep1 = realStart.project(90.0, 30.0);
        final realStep2 = realStep1.project(90.0, 30.0);
        final realStep3 = realStep2.project(90.0, 300.0);

        locationProvider.emit(
          TripLocationSample(
            latitude: bogusOrigin.latitude,
            longitude: bogusOrigin.longitude,
            accuracyMeters: 55.0,
            timestamp: fakeNow,
          ),
        );

        // 3 muestras reales de alta precisión (< 35 m) rechazadas por > 160 km/h frente al ancla errónea
        fakeNow = fakeNow.add(const Duration(seconds: 3));
        locationProvider.emit(
          TripLocationSample(
            latitude: realStart.latitude,
            longitude: realStart.longitude,
            accuracyMeters: 10.0,
            timestamp: fakeNow,
          ),
        );
        fakeNow = fakeNow.add(const Duration(seconds: 3));
        locationProvider.emit(
          TripLocationSample(
            latitude: realStep1.latitude,
            longitude: realStep1.longitude,
            accuracyMeters: 10.0,
            timestamp: fakeNow,
          ),
        );
        fakeNow = fakeNow.add(const Duration(seconds: 3));
        locationProvider.emit(
          TripLocationSample(
            latitude: realStep2.latitude,
            longitude: realStep2.longitude,
            accuracyMeters: 10.0,
            timestamp: fakeNow,
          ),
        );
        await Future<void>.delayed(const Duration(milliseconds: 20));

        // No debe haber sumado el salto falso de 2 km, pero ya quedó re-anclado en realStep2
        expect(tracker.activeDistanceMeters, equals(0.0));
        expect(tracker.discardedBySpeedCount, equals(3));

        // Ahora un desplazamiento real de 300 m en 20 s (~54 km/h) SÍ se acumula correctamente
        fakeNow = fakeNow.add(const Duration(seconds: 20));
        locationProvider.emit(
          TripLocationSample(
            latitude: realStep3.latitude,
            longitude: realStep3.longitude,
            accuracyMeters: 9.0,
            timestamp: fakeNow,
          ),
        );
        await Future<void>.delayed(const Duration(milliseconds: 20));

        expect(tracker.activeDistanceMeters, closeTo(300.0, 10.0));
        final saved = await tracker.stopManualTrip();
        expect(saved, isNotNull);
        expect(saved!.distanceKm, closeTo(0.3, 0.02));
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

        // En plan Gratis muestra la sección y el banner discreto de Estela Pro (sin botón manual)
        expect(find.text('TRAMOS REGISTRADOS'), findsOneWidget);
        expect(
          find.textContaining('rastreo automático de tramos'),
          findsOneWidget,
        );
        expect(find.text('Iniciar tramo manual'), findsNothing);

        // Activar Pro -> aparece botón "Iniciar tramo manual" y permite iniciar y finalizar tramo
        await entitlementService.grantPro();
        await tester.pumpAndSettle();

        expect(find.text('Iniciar tramo manual'), findsOneWidget);
        await tester.ensureVisible(find.text('Iniciar tramo manual'));
        await tester.tap(find.text('Iniciar tramo manual'));
        await tester.pump(const Duration(milliseconds: 50));
        await tester.pumpAndSettle();

        expect(find.text('Grabando en vivo'), findsOneWidget);
        expect(find.text('Solo Tripper'), findsOneWidget);
        expect(find.text('Finalizar tramo'), findsOneWidget);

        await tester.ensureVisible(find.text('Finalizar tramo'));
        await tester.tap(find.text('Finalizar tramo'));
        await tester.pump(const Duration(milliseconds: 50));
        await tester.pumpAndSettle();

        expect(tracker.isRecording, isFalse);
        expect(find.text('Iniciar tramo manual'), findsOneWidget);

        // Conectar Tripper BLE -> inicia automáticamente sin pulsar "Iniciar tramo manual"
        bleCtrl.add(TripperConnectionState.connected);
        await tester.pump(const Duration(milliseconds: 50));
        await tester.pumpAndSettle();

        expect(tracker.isRecording, isTrue);
        expect(tracker.isAutoRecordingWithTripper, isTrue);
        expect(find.text('Iniciar tramo manual'), findsNothing);
        expect(
          find.text('Auto-activo con tu Tripper · No necesitas iniciar el tramo'),
          findsOneWidget,
        );

        await tester.ensureVisible(find.text('Finalizar tramo'));
        await tester.tap(find.text('Finalizar tramo'));
        await tester.pump(const Duration(milliseconds: 50));
        await tester.pumpAndSettle();
      },
    );
  });
}
