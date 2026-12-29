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
import 'package:road_companion/features/fuel_tracker/domain/services/fuel_analytics_service.dart';
import 'package:road_companion/features/fuel_tracker/domain/services/fuel_tracker_service.dart';
import 'package:road_companion/features/fuel_tracker/domain/services/trip_distance_tracker.dart';
import 'package:road_companion/features/fuel_tracker/presentation/screens/solo_cockpit_screen.dart';
import 'package:road_companion/features/maintenance/domain/entities/maintenance_reminder.dart';
import 'package:road_companion/features/maintenance/domain/repositories/maintenance_repository.dart';
import 'package:road_companion/features/maintenance/domain/services/maintenance_service.dart';
import 'package:road_companion/features/navigation/domain/entities/tripper_connection_state.dart';
import 'package:road_companion/features/navigation/domain/services/tripper_ble_service.dart';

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

class _InMemoryMaintenanceRepo implements MaintenanceRepository {
  final List<MaintenanceReminder> _items = [];
  @override
  Future<void> clear() async => _items.clear();
  @override
  Future<void> delete(String id) async => _items.removeWhere((e) => e.id == id);
  @override
  Future<List<MaintenanceReminder>> loadAll() async =>
      List<MaintenanceReminder>.unmodifiable(_items);
  @override
  Future<void> save(MaintenanceReminder reminder) async {
    final idx = _items.indexWhere((e) => e.id == reminder.id);
    if (idx >= 0) {
      _items[idx] = reminder;
    } else {
      _items.add(reminder);
    }
  }
}

class _FakeTripLocationProvider implements TripLocationProvider {
  final StreamController<TripLocationSample> _controller =
      StreamController<TripLocationSample>.broadcast();

  int streamStartCalls = 0;

  @override
  Future<bool> hasLocationAccess() async => true;

  @override
  Stream<TripLocationSample> getPositionStream({
    int distanceFilterMeters = 25,
  }) {
    streamStartCalls++;
    return _controller.stream;
  }

  void emit(TripLocationSample sample) => _controller.add(sample);

  Future<void> dispose() async => _controller.close();
}

class _FakeBleService implements TripperBleService {
  final StreamController<TripperConnectionState> _ctrl =
      StreamController<TripperConnectionState>.broadcast();
  TripperConnectionState _state = TripperConnectionState.disconnected;

  @override
  TripperConnectionState get currentState => _state;

  @override
  Stream<TripperConnectionState> get stateStream => _ctrl.stream;

  void emitState(TripperConnectionState next) {
    _state = next;
    _ctrl.add(next);
  }

  Future<void> close() => _ctrl.close();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _CockpitTestFixture {
  DateTime now = DateTime(2026, 12, 19, 14, 0, 0);
  late final EntitlementService entitlementService;
  late final FuelTrackerService fuelService;
  late final _FakeTripLocationProvider locationProvider;
  late final _FakeBleService fakeBle;
  late final TripDistanceTracker tripTracker;
  late final FuelAnalyticsService analytics;
  late final MaintenanceService maintenance;

  Future<void> init() async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();

    entitlementService = EntitlementService(
      repository: _InMemoryEntitlementRepo(),
      clock: () => now,
    );
    await entitlementService.initialize();

    fuelService = FuelTrackerService(
      repository: _InMemoryFuelRepo(),
      entitlementService: entitlementService,
      clock: () => now,
    );
    await fuelService.initialize();

    locationProvider = _FakeTripLocationProvider();
    fakeBle = _FakeBleService();

    tripTracker = TripDistanceTracker(
      repository: _InMemoryTripRepo(),
      entitlementService: entitlementService,
      locationProvider: locationProvider,
      bleStateStream: fakeBle.stateStream,
      currentBleStateProvider: () => fakeBle.currentState,
      graceDuration: const Duration(minutes: 2),
      clock: () => now,
    );
    await tripTracker.initialize();

    analytics = FuelAnalyticsService(
      fuelTrackerService: fuelService,
      tripDistanceTracker: tripTracker,
      entitlementService: entitlementService,
      tankCapacityLiters: 15.0,
      prefs: prefs,
      clock: () => now,
    );
    await analytics.initialize();

    maintenance = MaintenanceService(
      repository: _InMemoryMaintenanceRepo(),
      entitlementService: entitlementService,
      analyticsService: analytics,
      prefs: prefs,
      clock: () => now,
    );
    await maintenance.initialize();
  }

  Future<void> dispose() async {
    maintenance.dispose();
    analytics.dispose();
    tripTracker.dispose();
    fuelService.dispose();
    entitlementService.dispose();
    await locationProvider.dispose();
    await fakeBle.close();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final origin = Coordinates(5.0689, -75.5174);

  group('SoloCockpitScreen - Tablero en vivo sin mapa', () {
    testWidgets(
      '1. Renderiza modo sin tramo activo y respeta gating en plan Gratis sin arrancar GPS',
      (tester) async {
        tester.view.physicalSize = const Size(1080, 2400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final fx = _CockpitTestFixture();
        await fx.init();
        addTearDown(fx.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: SoloCockpitScreen(
              tripDistanceTracker: fx.tripTracker,
              analyticsService: fx.analytics,
              maintenanceService: fx.maintenance,
              bleService: fx.fakeBle,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Cockpit'), findsOneWidget);
        expect(find.text('Modo universal'), findsOneWidget);
        expect(find.text('Sin tramo activo'), findsOneWidget);
        expect(find.text('Detenido / Pausa'), findsOneWidget);
        // En plan Gratis con cupo 1/día disponible, permite iniciar su sesión gratuita
        expect(find.text('Iniciar tramo'), findsOneWidget);
        expect(find.textContaining('Tienes 1 uso gratis hoy'), findsOneWidget);
        expect(find.text('Autonomía · Pro'), findsOneWidget);
        expect(fx.locationProvider.streamStartCalls, equals(0));

        // Al iniciar y finalizar la sesión gratis diaria, habilita GPS y luego bloquea hasta mañana
        await tester.tap(find.text('Iniciar tramo'));
        await tester.pump(const Duration(milliseconds: 50));
        await tester.pumpAndSettle();
        expect(fx.tripTracker.isRecording, isTrue);
        expect(fx.locationProvider.streamStartCalls, equals(1));

        await tester.tap(find.text('Finalizar tramo'));
        await tester.pump(const Duration(milliseconds: 50));
        await tester.pumpAndSettle();
        expect(fx.tripTracker.isRecording, isFalse);
        expect(find.text('Pasar a REstelar Pro'), findsOneWidget);
        expect(find.textContaining('se renueva mañana'), findsOneWidget);

        // Odómetro en Cockpit es solo lectura (sin botón Editar) y navega a Motocicleta
        expect(
          find.byKey(const Key('cockpit_edit_odometer_button')),
          findsNothing,
        );
        expect(find.text('Editar'), findsNothing);
        expect(find.text('Motocicleta'), findsOneWidget);

        await tester.tap(find.text('Motocicleta'));
        await tester.pumpAndSettle();

        final editBtn = find.byKey(
          const Key('motorcycle_edit_odometer_button'),
        );
        expect(editBtn, findsOneWidget);
        await tester.tap(editBtn);
        await tester.pumpAndSettle();
        expect(find.text('Ajustar odómetro real'), findsOneWidget);
        await tester.enterText(find.byType(TextField).last, '1525');
        await tester.tap(find.text('Guardar odómetro'));
        await tester.pumpAndSettle();
        expect(find.text('1525.0 km'), findsOneWidget);
      },
    );

    testWidgets(
      '2. Con tramo Solo Tripper activo reacciona a velocidad y variación de rumbo (Recto -> Giro der. -> Giro izq.), autonomía y mantenimiento',
      (tester) async {
        tester.view.physicalSize = const Size(1080, 2400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final fx = _CockpitTestFixture();
        await fx.init();
        addTearDown(fx.dispose);

        await fx.entitlementService.grantPro();

        // Dos tanqueos completos (30 km/L con tanque 15 L => autonomía ~450 km)
        await fx.fuelService.addLog(
          FuelLog(
            id: 'f1',
            timestamp: fx.now.subtract(const Duration(days: 5)),
            odometerKm: 1000.0,
            volumeAmount: 10.0,
            volumeUnit: FuelLog.unitLiters,
            totalCost: 40000,
            isFullTank: true,
          ),
        );
        await fx.fuelService.addLog(
          FuelLog(
            id: 'f2',
            timestamp: fx.now.subtract(const Duration(days: 1)),
            odometerKm: 1300.0,
            volumeAmount: 10.0,
            volumeUnit: FuelLog.unitLiters,
            totalCost: 40000,
            isFullTank: true,
          ),
        );

        await fx.maintenance.addReminder(
          const MaintenanceReminder(
            id: 'm_chain',
            title: 'Tensión de cadena',
            category: MaintenanceReminder.categoryChain,
            triggerType: MaintenanceReminder.triggerKm,
            lastServiceKm: 1000.0,
            intervalKm: 500.0,
            nextDueKm: 1500.0,
          ),
        );

        await tester.pumpWidget(
          MaterialApp(
            home: SoloCockpitScreen(
              tripDistanceTracker: fx.tripTracker,
              analyticsService: fx.analytics,
              maintenanceService: fx.maintenance,
              bleService: fx.fakeBle,
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Conectar Tripper BLE -> arranca Solo Tripper automáticamente
        fx.fakeBle.emitState(TripperConnectionState.connected);
        await tester.pump(const Duration(milliseconds: 50));
        await tester.pumpAndSettle();

        expect(find.text('Tripper conectado'), findsOneWidget);
        expect(find.text('Solo Tripper'), findsOneWidget);
        expect(
          find.text('Auto-activo con tu Tripper · No necesitas iniciar el tramo'),
          findsOneWidget,
        );
        expect(find.text('Iniciar tramo'), findsNothing);
        expect(find.text('Tensión de cadena'), findsOneWidget);
        expect(find.text('~450 km'), findsOneWidget);

        // Emitir puntos: tramo recto al norte a ~54 km/h (150 m en 10 s)
        final p0 = origin;
        final p1 = p0.project(0.0, 150.0);
        final p2 = p1.project(35.0, 150.0); // +35° -> Giro der.
        final p3 = p2.project(355.0, 150.0); // -40° -> Giro izq.

        fx.locationProvider.emit(
          TripLocationSample(
            latitude: p0.latitude,
            longitude: p0.longitude,
            accuracyMeters: 8.0,
            timestamp: fx.now,
          ),
        );
        fx.now = fx.now.add(const Duration(seconds: 10));
        fx.locationProvider.emit(
          TripLocationSample(
            latitude: p1.latitude,
            longitude: p1.longitude,
            accuracyMeters: 8.0,
            timestamp: fx.now,
          ),
        );
        await tester.pumpAndSettle();

        expect(fx.tripTracker.motionState, equals(TripMotionState.straight));
        expect(find.text('Recto'), findsOneWidget);
        expect(
          find.textContaining('GPS: 2 recibidos · 2 válidos'),
          findsOneWidget,
        );

        // Giro a la derecha (+35°)
        fx.now = fx.now.add(const Duration(seconds: 10));
        fx.locationProvider.emit(
          TripLocationSample(
            latitude: p2.latitude,
            longitude: p2.longitude,
            accuracyMeters: 8.0,
            timestamp: fx.now,
          ),
        );
        await tester.pumpAndSettle();

        expect(
          fx.tripTracker.motionState,
          equals(TripMotionState.turningRight),
        );
        expect(find.text('Giro der.'), findsOneWidget);

        // Giro a la izquierda (-40°)
        fx.now = fx.now.add(const Duration(seconds: 10));
        fx.locationProvider.emit(
          TripLocationSample(
            latitude: p3.latitude,
            longitude: p3.longitude,
            accuracyMeters: 8.0,
            timestamp: fx.now,
          ),
        );
        await tester.pumpAndSettle();

        expect(fx.tripTracker.motionState, equals(TripMotionState.turningLeft));
        expect(find.text('Giro izq.'), findsOneWidget);

        // Detener limpiamente al cerrar el test
        await tester.ensureVisible(find.text('Finalizar tramo'));
        await tester.tap(find.text('Finalizar tramo'));
        await tester.pump(const Duration(milliseconds: 50));
        await tester.pumpAndSettle();
      },
    );

    testWidgets(
      '3. Botón Iniciar tramo / Finalizar tramo controla el ciclo completo en Pro sin BLE',
      (tester) async {
        tester.view.physicalSize = const Size(1080, 2400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final fx = _CockpitTestFixture();
        await fx.init();
        addTearDown(fx.dispose);

        await fx.entitlementService.startTrial();

        await tester.pumpWidget(
          MaterialApp(
            home: SoloCockpitScreen(
              tripDistanceTracker: fx.tripTracker,
              analyticsService: fx.analytics,
              maintenanceService: fx.maintenance,
              bleService: fx.fakeBle,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Iniciar tramo'), findsOneWidget);
        await tester.tap(find.text('Iniciar tramo'));
        await tester.pump(const Duration(milliseconds: 50));
        await tester.pumpAndSettle();

        expect(fx.tripTracker.isRecording, isTrue);
        expect(find.text('Finalizar tramo'), findsOneWidget);
        expect(find.text('Solo Tripper'), findsOneWidget);

        await tester.tap(find.text('Finalizar tramo'));
        await tester.pump(const Duration(milliseconds: 50));
        await tester.pumpAndSettle();

        expect(fx.tripTracker.isRecording, isFalse);
        expect(find.text('Iniciar tramo'), findsOneWidget);
        expect(find.text('Sin tramo activo'), findsOneWidget);
      },
    );
  });
}
