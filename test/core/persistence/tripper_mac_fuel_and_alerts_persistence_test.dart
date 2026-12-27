import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:road_companion/app/state/app_settings_service.dart';
import 'package:road_companion/app/state/app_settings_state.dart';
import 'package:road_companion/core/network/sync_service.dart';
import 'package:road_companion/features/entitlements/domain/entities/entitlement_snapshot.dart';
import 'package:road_companion/features/entitlements/domain/entities/user_tier.dart';
import 'package:road_companion/features/entitlements/domain/repositories/entitlement_repository.dart';
import 'package:road_companion/features/entitlements/domain/services/entitlement_service.dart';
import 'package:road_companion/features/fuel_tracker/domain/entities/fuel_log.dart';
import 'package:road_companion/features/fuel_tracker/domain/entities/trip_session.dart';
import 'package:road_companion/features/fuel_tracker/domain/services/fuel_analytics_service.dart';
import 'package:road_companion/features/fuel_tracker/domain/services/fuel_tracker_service.dart';
import 'package:road_companion/features/fuel_tracker/domain/services/trip_distance_tracker.dart';
import 'package:road_companion/features/fuel_tracker/infrastructure/repositories/shared_preferences_fuel_log_repository.dart';
import 'package:road_companion/features/fuel_tracker/infrastructure/repositories/shared_preferences_trip_session_repository.dart';
import 'package:road_companion/features/fuel_tracker/presentation/screens/fuel_tracker_screen.dart';
import 'package:road_companion/features/navigation/domain/entities/tripper_connection_state.dart';
import 'package:road_companion/features/navigation/domain/entities/tripper_device.dart';
import 'package:road_companion/features/navigation/domain/services/tripper_ble_service.dart';
import 'package:road_companion/features/navigation/infrastructure/repositories/shared_preferences_paired_device_repository.dart';
import 'package:road_companion/features/navigation/infrastructure/services/tripper_reconnection_coordinator.dart';
import 'package:road_companion/features/settings/presentation/settings_screen.dart';
import 'package:road_companion/features/trips/domain/services/trip_stats_calculator.dart';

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

class _IdleLocationProvider implements TripLocationProvider {
  @override
  Future<bool> hasLocationAccess() async => true;

  @override
  Stream<TripLocationSample> getPositionStream({
    int distanceFilterMeters = 15,
  }) => const Stream<TripLocationSample>.empty();
}

class _StubTripperBleService implements TripperBleService {
  final _stateCtrl = StreamController<TripperConnectionState>.broadcast();

  @override
  TripperConnectionState get currentState => TripperConnectionState.idle;

  @override
  Stream<TripperConnectionState> get stateStream => _stateCtrl.stream;

  @override
  TripperDevice? get connectedDevice => null;

  @override
  bool get isConnecting => false;

  @override
  bool get isLocalDisconnectRequested => false;

  @override
  Future<bool> isBluetoothAvailable() async => true;

  void dispose() {
    _stateCtrl.close();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const controlChannel = MethodChannel('es.estela/bridge_controls');

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(controlChannel, null);
  });

  group('1. Persistencia inmediata del MAC del Tripper Pod al primer intento', () {
    test(
      'Guarda la MAC en la moto activa y en paired_devices al primer intento sin esperar GATT, sobrevive reinicio y no se borra con null/vacío',
      () async {
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        final settingsService = AppSettingsService(prefs);
        final settings = AppSettingsState(settingsService);

        expect(settings.motorcycleTripperMac, isNull);

        const rawMac = '00:60:37:c8:f3:ad';
        final device = TripperDevice.evaluate(
          id: rawMac,
          name: 'RE_DISP',
          rssi: -58,
        );

        // Simular primer intento de conexión ANTES de confirmar GATT
        final bound = await settings.bindTripperMacOnConnectionAttempt(
          device.id,
        );
        expect(bound, isNotNull);
        expect(settings.motorcycleTripperMac, equals('00:60:37:C8:F3:AD'));
        expect(SyncService.instance.hasPendingChanges, isTrue);

        // Coordinador guarda inmediatamente el dispositivo emparejado al intentar
        final pairedRepo = SharedPreferencesPairedDeviceRepository(
          prefs: prefs,
        );
        final ble = _StubTripperBleService();
        final coordinator = TripperReconnectionCoordinator(
          bleService: ble,
          repository: pairedRepo,
        );
        await coordinator.initialize();
        await coordinator.rememberDeviceOnAttempt(device);
        expect(
          coordinator.primaryDevice?.deviceId,
          equals('00:60:37:C8:F3:AD'),
        );
        expect(
          coordinator.lastAttemptedDeviceId,
          equals('00:60:37:C8:F3:AD'),
        );

        // updateMotorcycle sin MAC (null / vacío) NO debe pisar la MAC ya guardada
        await settings.updateMotorcycle(
          settings.activeMotorcycle.copyWith(
            color: 'Stellar Blue',
            tripperMacAddress: null,
          ),
        );
        expect(settings.motorcycleTripperMac, equals('00:60:37:C8:F3:AD'));

        await settings.updateMotorcycle(
          settings.activeMotorcycle.copyWith(tripperMacAddress: '   '),
        );
        expect(settings.motorcycleTripperMac, equals('00:60:37:C8:F3:AD'));

        // Simular reinicio completo de la app cargando desde el mismo SharedPreferences
        final restartedSettings = AppSettingsState(AppSettingsService(prefs));
        expect(
          restartedSettings.motorcycleTripperMac,
          equals('00:60:37:C8:F3:AD'),
        );
        final reloadedPaired = await pairedRepo.getPrimaryDevice();
        expect(reloadedPaired?.deviceId, equals('00:60:37:C8:F3:AD'));

        coordinator.dispose();
        ble.dispose();
        settings.dispose();
        restartedSettings.dispose();
      },
    );
  });

  group('2a. Conteo de manualAdjustment en estadísticas de viajes', () {
    test(
      'Cuenta manualAdjustment en totalTrips, totalDistanceKm y mes actual sin distorsionar velocidad promedio',
      () {
        final now = DateTime(2026, 12, 27, 12, 0);
        final sessions = [
          TripSession(
            id: 'gps_1',
            startedAt: DateTime(2026, 12, 27, 8, 0),
            endedAt: DateTime(2026, 12, 27, 8, 30),
            distanceKm: 20.0,
            durationSeconds: 1800, // 0.5h -> 40 km/h
            mode: TripRecordingMode.guidedBridge,
            pointCount: 25,
          ),
          TripSession(
            id: 'adj_1',
            startedAt: DateTime(2026, 12, 27, 9, 0),
            endedAt: DateTime(2026, 12, 27, 9, 0),
            distanceKm: 30.15,
            durationSeconds: 0,
            mode: TripRecordingMode.manualAdjustment,
            pointCount: 0,
          ),
        ];

        final completed = TripStatsCalculator.completedRealTrips(sessions);
        expect(completed.length, equals(2));

        final stats = TripStatsCalculator.calculate(sessions, now: now);
        expect(stats.totalTrips, equals(2));
        expect(stats.totalDistanceKm, closeTo(50.15, 0.001));
        expect(stats.thisMonthTrips, equals(2));
        expect(stats.thisMonthDistanceKm, closeTo(50.15, 0.001));
        // La velocidad promedio usa únicamente tramos cronometrados (20 km / 0.5 h = 40 km/h)
        expect(stats.averageSpeedKmh, closeTo(40.0, 0.01));
      },
    );
  });

  group('2b. Persistencia del switch "Tanque lleno" al crear, editar y parsear JSON', () {
    test('FuelLog.fromJson tolera bool, int (0/1) y string ("0"/"1") en is_full_tank', () {
      final fromInt1 = FuelLog.fromJson({
        'local_uuid': 'f1',
        'logged_at': '2026-12-27T10:00:00Z',
        'odometer_km': 1000,
        'volume_amount': 2.0,
        'volume_unit': 'gal',
        'total_cost': 32000,
        'is_full_tank': 1,
      });
      final fromInt0 = FuelLog.fromJson({
        'local_uuid': 'f2',
        'logged_at': '2026-12-27T10:00:00Z',
        'odometer_km': 0,
        'volume_amount': 0,
        'volume_unit': 'gal',
        'total_cost': 15000,
        'is_full_tank': 0,
      });
      final fromStr0 = FuelLog.fromJson({
        'local_uuid': 'f3',
        'logged_at': '2026-12-27T10:00:00Z',
        'total_cost': 15000,
        'is_full_tank': '0',
      });
      expect(fromInt1.isFullTank, isTrue);
      expect(fromInt0.isFullTank, isFalse);
      expect(fromStr0.isFullTank, isFalse);
    });

    testWidgets(
      'Conserva isFullTank al crear tanqueada rápida (sin odómetro/volumen) y al editarlo',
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

        final fuelService = FuelTrackerService(
          repository: fuelRepo,
          entitlementService: entitlement,
        );
        await fuelService.initialize();

        final tripTracker = TripDistanceTracker(
          repository: tripRepo,
          entitlementService: entitlement,
          locationProvider: _IdleLocationProvider(),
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

        // 1. Crear tanqueada rápida (solo Costo total, sin odómetro ni volumen) con Tanque lleno ON (default)
        await tester.tap(find.byType(FloatingActionButton));
        await tester.pumpAndSettle();

        await tester.enterText(
          find.byKey(const Key('fuel_cost_field')),
          '38000',
        );
        await tester.tap(find.text('Guardar tanqueada'));
        await tester.pumpAndSettle();

        expect(fuelService.allLogs.length, equals(1));
        final created = fuelService.allLogs.first;
        expect(created.isFullTank, isTrue);
        expect(created.odometerKm, equals(0));
        expect(created.volumeAmount, equals(0));

        // Verificar persistencia real en SharedPreferences
        final reloaded = await SharedPreferencesFuelLogRepository(
          prefs: prefs,
        ).loadAll();
        expect(reloaded.first.isFullTank, isTrue);

        // 2. Abrir edición -> expandir detalles y confirmar switch ON, luego cambiar a OFF y guardar
        final editBtn = find.byKey(ValueKey('edit_fuel_log_${created.id}'));
        await tester.ensureVisible(editBtn);
        await tester.tap(editBtn);
        await tester.pumpAndSettle();

        // Expandir "Más detalles (opcional)" para ver el switch
        await tester.tap(find.byKey(const Key('fuel_more_details_tile')));
        await tester.pumpAndSettle();

        final switchBefore = tester.widget<SwitchListTile>(
          find.byKey(const Key('fuel_full_tank_switch')),
        );
        expect(switchBefore.value, isTrue);

        // Apagar el switch y guardar cambios
        await tester.tap(find.byKey(const Key('fuel_full_tank_switch')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Guardar cambios'));
        await tester.pumpAndSettle();

        expect(fuelService.allLogs.length, equals(1));
        expect(fuelService.allLogs.first.id, equals(created.id));
        expect(fuelService.allLogs.first.isFullTank, isFalse);

        // 3. Reabrir edición -> debe abrir expandido con switch en OFF, volver a encenderlo y guardar
        await tester.tap(find.byKey(ValueKey('edit_fuel_log_${created.id}')));
        await tester.pumpAndSettle();

        final switchWhenOff = tester.widget<SwitchListTile>(
          find.byKey(const Key('fuel_full_tank_switch')),
        );
        expect(switchWhenOff.value, isFalse);

        await tester.tap(find.byKey(const Key('fuel_full_tank_switch')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Guardar cambios'));
        await tester.pumpAndSettle();

        expect(fuelService.allLogs.first.isFullTank, isTrue);

        analytics.dispose();
        tripTracker.dispose();
        fuelService.dispose();
      },
    );
  });

  group('3. Persistencia del switch de alertas en Tripper al reiniciar/actualizar', () {
    testWidgets(
      'Activar switch en Ajustes persiste inmediatamente, sobrevive reinicio y no se pisa a false durante sync',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        bool? nativeStored;
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(controlChannel, (call) async {
              if (call.method == 'setTripperAlertsEnabled') {
                nativeStored = (call.arguments as Map)['enabled'] as bool?;
                return true;
              }
              if (call.method == 'getTripperAlertsEnabled') {
                return nativeStored;
              }
              return null;
            });

        final settings = AppSettingsState(AppSettingsService(prefs));
        expect(settings.enableTripperAlerts, isFalse);

        tester.view.physicalSize = const Size(1080, 2400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(
          AppSettingsScope(
            settings: settings,
            child: const MaterialApp(home: SettingsScreen()),
          ),
        );
        await tester.pumpAndSettle();

        final switchFinder = find.byKey(
          const Key('settings_tripper_alerts_switch'),
        );
        await tester.scrollUntilVisible(
          switchFinder,
          300,
          scrollable: find.byType(Scrollable).first,
        );
        expect(
          tester.widget<SwitchListTile>(switchFinder).value,
          isFalse,
        );

        await tester.tap(switchFinder);
        await tester.pumpAndSettle();

        expect(settings.enableTripperAlerts, isTrue);
        expect(prefs.getBool('rc_enable_tripper_alerts_v1'), isTrue);
        expect(nativeStored, isTrue);

        // Simular reinicio completo de la app: crear nuevo AppSettingsService + AppSettingsState
        final restarted = AppSettingsState(AppSettingsService(prefs));
        expect(restarted.enableTripperAlerts, isTrue);

        // Simular consulta de arranque/resume sin perder el valor true
        await restarted.syncTripperAlertsFromStorage();
        expect(restarted.enableTripperAlerts, isTrue);

        // Simular actualización donde falta clave Flutter pero existe respaldo nativo = true
        await prefs.remove('rc_enable_tripper_alerts_v1');
        final updatedApp = AppSettingsState(AppSettingsService(prefs));
        expect(updatedApp.enableTripperAlerts, isFalse);
        await updatedApp.syncTripperAlertsFromStorage();
        expect(updatedApp.enableTripperAlerts, isTrue);
        expect(prefs.getBool('rc_enable_tripper_alerts_v1'), isTrue);

        settings.dispose();
        restarted.dispose();
        updatedApp.dispose();
      },
    );
  });
}
