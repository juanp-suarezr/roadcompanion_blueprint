import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'package:road_companion/app/state/app_settings_service.dart';
import 'package:road_companion/app/state/app_settings_state.dart';
import 'package:road_companion/core/network/device_identity_service.dart';
import 'package:road_companion/core/network/estela_api_client.dart';
import 'package:road_companion/core/network/sync_service.dart';
import 'package:road_companion/features/entitlements/domain/entities/entitlement_snapshot.dart';
import 'package:road_companion/features/entitlements/domain/entities/user_tier.dart';
import 'package:road_companion/features/entitlements/domain/repositories/entitlement_repository.dart';
import 'package:road_companion/features/entitlements/domain/services/entitlement_service.dart';
import 'package:road_companion/features/entitlements/infrastructure/repositories/shared_preferences_entitlement_repository.dart';
import 'package:road_companion/features/fuel_tracker/domain/entities/trip_session.dart';
import 'package:road_companion/features/fuel_tracker/domain/repositories/trip_session_repository.dart';
import 'package:road_companion/features/fuel_tracker/domain/services/fuel_analytics_service.dart';
import 'package:road_companion/features/fuel_tracker/domain/services/fuel_tracker_service.dart';
import 'package:road_companion/features/fuel_tracker/domain/services/trip_distance_tracker.dart';
import 'package:road_companion/features/fuel_tracker/infrastructure/repositories/shared_preferences_fuel_log_repository.dart';
import 'package:road_companion/features/fuel_tracker/presentation/screens/fuel_tracker_screen.dart';
import 'package:road_companion/features/maintenance/domain/entities/maintenance_reminder.dart';
import 'package:road_companion/features/maintenance/domain/entities/moto_profile.dart';
import 'package:road_companion/features/maintenance/domain/services/maintenance_service.dart';
import 'package:road_companion/features/maintenance/infrastructure/repositories/shared_preferences_maintenance_repository.dart';
import 'package:road_companion/features/maintenance/presentation/screens/maintenance_screen.dart';

class _FakeHttpClient extends http.BaseClient {
  Future<http.Response> Function(http.BaseRequest request) handler;
  _FakeHttpClient(this.handler);

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final res = await handler(request);
    return http.StreamedResponse(
      Stream<List<int>>.fromIterable([utf8.encode(res.body)]),
      res.statusCode,
      headers: res.headers,
      request: request,
    );
  }
}

class _ProEntitlementRepo implements EntitlementRepository {
  EntitlementSnapshot _snap = EntitlementSnapshot(tier: UserTier.pro);
  @override
  Future<void> clear() async => _snap = EntitlementSnapshot(tier: UserTier.free);
  @override
  Future<EntitlementSnapshot?> load() async => _snap;
  @override
  Future<void> save(EntitlementSnapshot snapshot) async => _snap = snapshot;
}

class _InMemoryTripRepo implements TripSessionRepository {
  final List<TripSession> _items = [];
  @override
  Future<void> clear() async => _items.clear();
  @override
  Future<void> delete(String id) async => _items.removeWhere((e) => e.id == id);
  @override
  Future<List<TripSession>> loadAll() async => List.unmodifiable(_items);
  @override
  Future<void> save(TripSession session) async {
    _items.removeWhere((e) => e.id == session.id);
    _items.add(session);
  }
}

class _NoopLocationProvider implements TripLocationProvider {
  @override
  Future<bool> hasLocationAccess() async => true;
  @override
  Stream<TripLocationSample> getPositionStream({
    int distanceFilterMeters = 15,
  }) => const Stream<TripLocationSample>.empty();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'Regresión multi-moto: Moto A y Moto B conservan SOAT, placa, tanqueada rápida y alertas independientes en local, reinicio en frío y Cloud Sync push/pull',
    (tester) async {
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();

      // --- 1. Arranque inicial con 2 motos en el garaje (Moto A y Moto B) ---
      final settingsService1 = await AppSettingsService.create();
      final settings1 = AppSettingsState(settingsService1);

      await settings1.updateMotorcycleProfile(
        customName: 'Moto A',
        brand: 'Royal Enfield',
        model: 'Meteor 350',
        color: 'Azul Estelar',
        modelYear: 2027,
        plate: 'AAA11A',
        odometerKm: 1200.0,
      );
      final motoA = settings1.activeMotorcycle;

      final motoB = await settings1.addMotorcycle(
        MotoProfile.generalDefault(
          id: 'moto_b',
          nickname: 'Moto B',
          brand: 'Yamaha',
          modelName: 'MT-03',
          color: 'Rojo Rally',
          modelYear: 2026,
          plate: 'BBB22B',
        ).copyWith(odometerKm: 4500.0),
        setActive: false,
      );

      final entitlement1 = EntitlementService(repository: _ProEntitlementRepo());
      await entitlement1.initialize();
      addTearDown(entitlement1.dispose);

      final fuelRepo1 = SharedPreferencesFuelLogRepository(prefs: prefs);
      final fuelService1 = FuelTrackerService(
        repository: fuelRepo1,
        entitlementService: entitlement1,
      );
      await fuelService1.initialize();
      fuelService1.setActiveMotorcycleId(motoA.id);
      addTearDown(fuelService1.dispose);

      final tripTracker1 = TripDistanceTracker(
        repository: _InMemoryTripRepo(),
        entitlementService: entitlement1,
        locationProvider: _NoopLocationProvider(),
      );
      addTearDown(tripTracker1.dispose);

      final analytics1 = FuelAnalyticsService(
        fuelTrackerService: fuelService1,
        tripDistanceTracker: tripTracker1,
        entitlementService: entitlement1,
        prefs: prefs,
      );
      await analytics1.initialize();
      await analytics1.seedOdometerFromMotoIfEmpty(motoA.odometerKm);
      addTearDown(analytics1.dispose);

      final maintRepo1 = SharedPreferencesMaintenanceRepository(prefs: prefs);
      final maintService1 = MaintenanceService(
        repository: maintRepo1,
        entitlementService: entitlement1,
        analyticsService: analytics1,
        initialMotoProfile: motoA,
        prefs: prefs,
      );
      await maintService1.initialize();
      await maintService1.updateMotoProfile(motoA);
      addTearDown(maintService1.dispose);

      // --- 2. En Moto A: guardar SOAT, Cadena (revisar/lubricar) y tanqueada rápida ---
      await tester.pumpWidget(
        AppSettingsScope(
          settings: settings1,
          child: MaterialApp(
            home: MaintenanceScreen(maintenanceService: maintService1),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Atajo SOAT en Moto A
      await tester.tap(find.text('SOAT'));
      await tester.pumpAndSettle();
      expect(find.text('Configurar SOAT'), findsOneWidget);
      await tester.enterText(find.byKey(const Key('soat_plate_field')), 'AAA11A');
      await tester.tap(find.byKey(const Key('soat_save_button')));
      await tester.pumpAndSettle();

      // Atajo Cadena (revisar/lubricar) en Moto A
      await tester.tap(find.text('Cadena (revisar/lubricar)'));
      await tester.pumpAndSettle();

      expect(maintService1.reminders.length, equals(2));
      expect(
        maintService1.reminders.every((r) => r.motorcycleId == motoA.id),
        isTrue,
      );
      expect(
        find.textContaining('Revisar y lubricar cada 500 km'),
        findsOneWidget,
      );

      // Tanqueada rápida (solo Costo total + Fecha) en Moto A
      await tester.pumpWidget(
        AppSettingsScope(
          settings: settings1,
          child: MaterialApp(
            home: FuelTrackerScreen(
              fuelTrackerService: fuelService1,
              tripDistanceTracker: tripTracker1,
              analyticsService: analytics1,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Registrar tanqueada'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const Key('fuel_cost_field')), '28000');
      await tester.tap(find.text('Guardar tanqueada'));
      await tester.pumpAndSettle();

      expect(fuelService1.totalLogsCount, equals(1));
      expect(fuelService1.allLogs.first.motorcycleId, equals(motoA.id));
      expect(fuelService1.allLogs.first.totalCost, equals(28000.0));
      expect(fuelService1.allLogs.first.odometerKm, equals(0.0));
      expect(fuelService1.allLogs.first.volumeAmount, equals(0.0));

      // --- 3. Cambiar a Moto B: confirmar aislamiento y registrar sus propios datos ---
      await settings1.setActiveMotorcycle(motoB.id);
      await maintService1.updateMotoProfile(motoB);
      fuelService1.setActiveMotorcycleId(motoB.id);

      // Al cambiar a Moto B, sus alertas y tanqueos arrancan vacíos (sin mezclar con Moto A)
      expect(maintService1.reminders, isEmpty);
      expect(fuelService1.allLogs, isEmpty);

      await tester.pumpWidget(
        AppSettingsScope(
          settings: settings1,
          child: MaterialApp(
            home: MaintenanceScreen(maintenanceService: maintService1),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // SOAT propio de Moto B
      await tester.tap(find.text('SOAT'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const Key('soat_plate_field')), 'BBB22B');
      await tester.tap(find.byKey(const Key('soat_mode_expiry')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('soat_save_button')));
      await tester.pumpAndSettle();

      // Recordatorio distinto exclusivo de Moto B
      await maintService1.addReminder(
        MaintenanceReminder(
          id: 'maint_frenos_b',
          motorcycleId: motoB.id,
          title: 'Revisión de frenos Moto B',
          category: MaintenanceReminder.categoryService,
          triggerType: MaintenanceReminder.triggerKm,
          lastServiceKm: 4500,
          intervalKm: 3000,
          nextDueKm: 7500,
        ),
      );
      await tester.pumpAndSettle();

      expect(maintService1.reminders.length, equals(2));
      expect(
        maintService1.reminders.every((r) => r.motorcycleId == motoB.id),
        isTrue,
      );
      expect(find.text('Revisión de frenos Moto B'), findsOneWidget);
      // Solo existe el botón del atajo rápido (no la tarjeta de recordatorio de Moto A)
      expect(find.text('Cadena (revisar/lubricar)'), findsOneWidget);
      expect(
        find.textContaining('Revisar y lubricar cada 500 km'),
        findsNothing,
      );

      // Tanqueada rápida en Moto B
      await tester.pumpWidget(
        AppSettingsScope(
          settings: settings1,
          child: MaterialApp(
            home: FuelTrackerScreen(
              fuelTrackerService: fuelService1,
              tripDistanceTracker: tripTracker1,
              analyticsService: analytics1,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Registrar tanqueada'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const Key('fuel_cost_field')), '42000');
      await tester.tap(find.text('Guardar tanqueada'));
      await tester.pumpAndSettle();

      expect(fuelService1.totalLogsCount, equals(1));
      expect(fuelService1.allLogs.first.motorcycleId, equals(motoB.id));
      expect(fuelService1.allLogs.first.totalCost, equals(42000.0));
      expect(fuelService1.allLogsForSync.length, equals(2));

      // --- 4. Simular Sync Push + Pull contra servidor Hostinger (SyncController) ---
      Map<String, dynamic>? capturedPush;
      final fakeClient = _FakeHttpClient((request) async {
        if (request.url.path.endsWith('/api/sync/push')) {
          final rawBody = request is http.Request ? request.body : '{}';
          capturedPush = jsonDecode(rawBody) as Map<String, dynamic>;
          return http.Response(
            jsonEncode({
              'ok': true,
              'counts': {
                'motorcycles': (capturedPush!['motorcycles'] as List).length,
                'fuel_logs': (capturedPush!['fuel_logs'] as List).length,
                'maintenance_reminders':
                    (capturedPush!['maintenance_reminders'] as List).length,
                'trip_sessions': 0,
              },
            }),
            200,
          );
        }
        if (request.url.path.endsWith('/api/sync/pull')) {
          // Simular respuesta de Hostinger devolviendo exactamente lo almacenado en BD
          return http.Response(
            jsonEncode({
              'ok': true,
              'data': {
                'motorcycles': capturedPush?['motorcycles'] ?? [],
                'odometer_anchors': capturedPush?['odometer_anchors'] ?? [],
                'fuel_logs': capturedPush?['fuel_logs'] ?? [],
                'maintenance_reminders':
                    capturedPush?['maintenance_reminders'] ?? [],
                'trip_sessions': [],
              },
            }),
            200,
          );
        }
        return http.Response('{"ok":true}', 200);
      });

      final apiClient = EstelaApiClient(
        baseUrl: 'https://restelar.glbmultienvios.com',
        httpClient: fakeClient,
      );
      final syncService = SyncService(
        apiClient: apiClient,
        deviceIdentityService: DeviceIdentityService(prefs: prefs),
        prefs: prefs,
      );
      addTearDown(syncService.dispose);
      await syncService.initialize(fetchRemoteStatus: false);

      final syncResult = await syncService.syncGarageAndTrips(
        bearerToken: 'token_test_multi',
        settings: settings1,
        tripTracker: tripTracker1,
        analyticsService: analytics1,
        fuelTrackerService: fuelService1,
        maintenanceService: maintService1,
      );

      expect(syncResult.ok, isTrue);
      expect(capturedPush, isNotNull);

      // Verificar payload de motorcycles en push
      final pushedMotos = (capturedPush!['motorcycles'] as List)
          .cast<Map<String, dynamic>>();
      expect(pushedMotos.length, equals(2));
      final pushedA = pushedMotos.firstWhere((m) => m['local_uuid'] == motoA.id);
      final pushedB = pushedMotos.firstWhere((m) => m['local_uuid'] == motoB.id);
      expect(pushedA['plate_number'], equals('AAA11A'));
      expect(pushedA['color'], equals('Azul Estelar'));
      expect(pushedA['model_year'], equals(2027));
      expect(pushedA['odometer_km'], equals(1200.0));
      expect(pushedB['plate_number'], equals('BBB22B'));
      expect(pushedB['color'], equals('Rojo Rally'));
      expect(pushedB['model_year'], equals(2026));
      expect(pushedB['odometer_km'], equals(4500.0));

      // Verificar payload de fuel_logs rápidos por motorcycle_local_uuid
      final pushedFuel = (capturedPush!['fuel_logs'] as List)
          .cast<Map<String, dynamic>>();
      expect(pushedFuel.length, equals(2));
      final fuelA = pushedFuel.firstWhere(
        (f) => f['motorcycle_local_uuid'] == motoA.id,
      );
      final fuelB = pushedFuel.firstWhere(
        (f) => f['motorcycle_local_uuid'] == motoB.id,
      );
      expect(fuelA['total_cost'], equals(28000.0));
      expect(fuelA['odometer_km'], equals(0.0));
      expect(fuelA['volume_amount'], equals(0.0));
      expect(fuelB['total_cost'], equals(42000.0));
      expect(fuelB['odometer_km'], equals(0.0));
      expect(fuelB['volume_amount'], equals(0.0));

      // Verificar payload de maintenance_reminders por motorcycle_local_uuid
      final pushedMaint = (capturedPush!['maintenance_reminders'] as List)
          .cast<Map<String, dynamic>>();
      expect(pushedMaint.length, equals(4));
      final maintA = pushedMaint
          .where((r) => r['motorcycle_local_uuid'] == motoA.id)
          .toList();
      final maintB = pushedMaint
          .where((r) => r['motorcycle_local_uuid'] == motoB.id)
          .toList();
      expect(maintA.length, equals(2));
      expect(maintB.length, equals(2));
      final soatPushA = maintA.firstWhere((r) => r['title'] == 'SOAT');
      expect(soatPushA['plate_number'], equals('AAA11A'));
      expect(soatPushA['purchase_date'], isNotNull);
      expect(soatPushA['next_due_date'], isNotNull);
      final soatPushB = maintB.firstWhere((r) => r['title'] == 'SOAT');
      expect(soatPushB['plate_number'], equals('BBB22B'));
      expect(soatPushB['purchase_date'], isNotNull);
      expect(soatPushB['next_due_date'], isNotNull);

      // --- 5. Simular REINICIO EN FRÍO leyendo desde SharedPreferences ---
      final settingsService2 = await AppSettingsService.create();
      final settings2 = AppSettingsState(settingsService2);
      expect(settings2.garage.length, equals(2));

      final reloadedMotoA = settings2.garage.firstWhere((m) => m.id == motoA.id);
      final reloadedMotoB = settings2.garage.firstWhere((m) => m.id == motoB.id);
      expect(reloadedMotoA.plate, equals('AAA11A'));
      expect(reloadedMotoB.plate, equals('BBB22B'));

      final fuelService2 = FuelTrackerService(
        repository: SharedPreferencesFuelLogRepository(prefs: prefs),
        entitlementService: entitlement1,
      );
      await fuelService2.initialize();
      addTearDown(fuelService2.dispose);

      final maintService2 = MaintenanceService(
        repository: SharedPreferencesMaintenanceRepository(prefs: prefs),
        entitlementService: entitlement1,
        initialMotoProfile: reloadedMotoA,
        prefs: prefs,
      );
      await maintService2.initialize();
      addTearDown(maintService2.dispose);

      // Verificar aislamiento tras reinicio en Moto A
      await maintService2.updateMotoProfile(reloadedMotoA);
      fuelService2.setActiveMotorcycleId(reloadedMotoA.id);
      expect(maintService2.reminders.length, equals(2));
      expect(
        maintService2.reminders.map((r) => r.title),
        containsAll(['SOAT', 'Cadena (revisar/lubricar)']),
      );
      expect(
        maintService2.reminders.any((r) => r.title == 'Revisión de frenos Moto B'),
        isFalse,
      );
      expect(fuelService2.allLogs.length, equals(1));
      expect(fuelService2.allLogs.first.totalCost, equals(28000.0));

      // Verificar aislamiento tras reinicio en Moto B
      await maintService2.updateMotoProfile(reloadedMotoB);
      fuelService2.setActiveMotorcycleId(reloadedMotoB.id);
      expect(maintService2.reminders.length, equals(2));
      expect(
        maintService2.reminders.map((r) => r.title),
        containsAll(['SOAT', 'Revisión de frenos Moto B']),
      );
      expect(
        maintService2.reminders.any((r) => r.title == 'Cadena (revisar/lubricar)'),
        isFalse,
      );
      expect(fuelService2.allLogs.length, equals(1));
      expect(fuelService2.allLogs.first.totalCost, equals(42000.0));

      // --- 6. Simular restauración en dispositivo limpio mediante Pull ---
      SharedPreferences.setMockInitialValues({});
      final cleanPrefs = await SharedPreferences.getInstance();
      final cleanSettings = AppSettingsState(await AppSettingsService.create());
      final cleanFuel = FuelTrackerService(
        repository: SharedPreferencesFuelLogRepository(prefs: cleanPrefs),
        entitlementService: entitlement1,
      );
      await cleanFuel.initialize();
      addTearDown(cleanFuel.dispose);

      final cleanMaint = MaintenanceService(
        repository: SharedPreferencesMaintenanceRepository(prefs: cleanPrefs),
        entitlementService: entitlement1,
        prefs: cleanPrefs,
      );
      await cleanMaint.initialize();
      addTearDown(cleanMaint.dispose);

      final cleanTripTracker = TripDistanceTracker(
        repository: _InMemoryTripRepo(),
        entitlementService: entitlement1,
        locationProvider: _NoopLocationProvider(),
      );
      addTearDown(cleanTripTracker.dispose);

      final cleanAnalytics = FuelAnalyticsService(
        fuelTrackerService: cleanFuel,
        tripDistanceTracker: cleanTripTracker,
        entitlementService: entitlement1,
        prefs: cleanPrefs,
      );
      await cleanAnalytics.initialize();
      addTearDown(cleanAnalytics.dispose);

      // En el dispositivo limpio, Pull trae las 2 motos, sus tanqueos y sus 4 alertas
      final pullOnlyClient = _FakeHttpClient((request) async {
        if (request.url.path.endsWith('/api/sync/push')) {
          return http.Response('{"ok":true,"counts":{}}', 200);
        }
        return http.Response(
          jsonEncode({
            'ok': true,
            'data': {
              'motorcycles': capturedPush?['motorcycles'] ?? [],
              'odometer_anchors': capturedPush?['odometer_anchors'] ?? [],
              'fuel_logs': capturedPush?['fuel_logs'] ?? [],
              'maintenance_reminders':
                  capturedPush?['maintenance_reminders'] ?? [],
              'trip_sessions': [],
            },
          }),
          200,
        );
      });
      final cleanSync = SyncService(
        apiClient: EstelaApiClient(
          baseUrl: 'https://restelar.glbmultienvios.com',
          httpClient: pullOnlyClient,
        ),
        deviceIdentityService: DeviceIdentityService(prefs: cleanPrefs),
        prefs: cleanPrefs,
      );
      addTearDown(cleanSync.dispose);
      await cleanSync.initialize(fetchRemoteStatus: false);

      final restoreRes = await cleanSync.syncGarageAndTrips(
        bearerToken: 'token_restore',
        settings: cleanSettings,
        tripTracker: cleanTripTracker,
        analyticsService: cleanAnalytics,
        fuelTrackerService: cleanFuel,
        maintenanceService: cleanMaint,
      );
      expect(restoreRes.ok, isTrue);
      expect(restoreRes.pulledFuelLogs, equals(2));
      expect(restoreRes.pulledReminders, equals(4));
      expect(cleanSettings.garage.any((m) => m.plate == 'AAA11A'), isTrue);
      expect(cleanSettings.garage.any((m) => m.plate == 'BBB22B'), isTrue);
      expect(cleanMaint.remindersForMotorcycle(motoA.id).length, equals(2));
      expect(cleanMaint.remindersForMotorcycle(motoB.id).length, equals(2));
      expect(cleanFuel.logsForMotorcycle(motoA.id).single.totalCost, equals(28000.0));
      expect(cleanFuel.logsForMotorcycle(motoB.id).single.totalCost, equals(42000.0));
    },
  );

  test(
    'Trial Pro de 7 días persiste localmente, se envía en sync push, aparece en el resumen y se restaura en dispositivo limpio mediante pull',
    () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();

      final entRepo = SharedPreferencesEntitlementRepository(prefs: prefs);
      final entitlement = EntitlementService(repository: entRepo);
      await entitlement.initialize();
      addTearDown(entitlement.dispose);

      // Activar prueba gratis de 7 días
      final started = await entitlement.startTrial();
      expect(started, isTrue);
      expect(entitlement.currentTier, equals(UserTier.trial));
      expect(entitlement.isTrialActive, isTrue);
      expect(entitlement.trialDaysRemaining, equals(7));

      // Verificar persistencia local inmediata en SharedPreferences
      final reloadedEnt = EntitlementService(
        repository: SharedPreferencesEntitlementRepository(prefs: prefs),
      );
      await reloadedEnt.initialize();
      addTearDown(reloadedEnt.dispose);
      expect(reloadedEnt.currentTier, equals(UserTier.trial));
      expect(reloadedEnt.isTrialActive, isTrue);
      expect(reloadedEnt.snapshot.trialStartedAt, isNotNull);
      expect(reloadedEnt.snapshot.trialExpiresAt, isNotNull);

      final settings = AppSettingsState(await AppSettingsService.create());
      final fuelService = FuelTrackerService(
        repository: SharedPreferencesFuelLogRepository(prefs: prefs),
        entitlementService: reloadedEnt,
      );
      await fuelService.initialize();
      addTearDown(fuelService.dispose);

      final maintService = MaintenanceService(
        repository: SharedPreferencesMaintenanceRepository(prefs: prefs),
        entitlementService: reloadedEnt,
        prefs: prefs,
      );
      await maintService.initialize();
      addTearDown(maintService.dispose);

      final tripTracker = TripDistanceTracker(
        repository: _InMemoryTripRepo(),
        entitlementService: reloadedEnt,
        locationProvider: _NoopLocationProvider(),
      );
      addTearDown(tripTracker.dispose);

      final analytics = FuelAnalyticsService(
        fuelTrackerService: fuelService,
        tripDistanceTracker: tripTracker,
        entitlementService: reloadedEnt,
        prefs: prefs,
      );
      await analytics.initialize();
      addTearDown(analytics.dispose);

      Map<String, dynamic>? capturedPush;
      final fakeClient = _FakeHttpClient((req) async {
        if (req.url.path.endsWith('/api/sync/push')) {
          capturedPush =
              jsonDecode((req as http.Request).body) as Map<String, dynamic>;
          return http.Response(
            jsonEncode({
              'ok': true,
              'counts': {
                'motorcycles': 1,
                'trip_sessions': 0,
                'fuel_logs': 0,
                'maintenance_reminders': 0,
                'subscription': 1,
              },
            }),
            200,
          );
        }
        return http.Response(
          jsonEncode({
            'ok': true,
            'subscription': capturedPush?['subscription'],
            'data': {
              'motorcycles': [],
              'odometer_anchors': [],
              'fuel_logs': [],
              'maintenance_reminders': [],
              'trip_sessions': [],
            },
          }),
          200,
        );
      });

      final syncService = SyncService(
        apiClient: EstelaApiClient(
          baseUrl: 'https://restelar.glbmultienvios.com',
          httpClient: fakeClient,
        ),
        deviceIdentityService: DeviceIdentityService(prefs: prefs),
        prefs: prefs,
      );
      await syncService.initialize(fetchRemoteStatus: false);
      addTearDown(syncService.dispose);

      final res = await syncService.syncGarageAndTrips(
        bearerToken: 'token_trial_sync',
        settings: settings,
        tripTracker: tripTracker,
        analyticsService: analytics,
        fuelTrackerService: fuelService,
        maintenanceService: maintService,
        entitlementService: reloadedEnt,
      );

      expect(res.ok, isTrue);
      expect(res.pushedSubscription, isTrue);
      expect(capturedPush?['subscription'], isA<Map<String, dynamic>>());
      final subPayload = capturedPush!['subscription'] as Map<String, dynamic>;
      expect(subPayload['plan'], equals('trial'));
      expect(subPayload['status'], equals('active'));
      expect(subPayload['trial_started_at'], isNotNull);
      expect(subPayload['trial_expires_at'], isNotNull);
      expect(subPayload['trial_trips_limit'], equals(7));

      // Resumen de sync incluye el desglose completo (motos, viajes, tanqueadas, alertas y plan)
      expect(syncService.lastSyncSummary, contains('1 motos'));
      expect(syncService.lastSyncSummary, contains('0 viajes'));
      expect(syncService.lastSyncSummary, contains('0 tanqueadas'));
      expect(syncService.lastSyncSummary, contains('0 alertas'));
      expect(syncService.lastSyncSummary, contains('plan trial'));
      expect(syncService.lastSyncSummary, contains('Recibidos:'));

      // Restauración del Trial en un dispositivo limpio (tier inicial free)
      SharedPreferences.setMockInitialValues({});
      final cleanPrefs = await SharedPreferences.getInstance();
      final cleanEnt = EntitlementService(
        repository: SharedPreferencesEntitlementRepository(prefs: cleanPrefs),
      );
      await cleanEnt.initialize();
      addTearDown(cleanEnt.dispose);
      expect(cleanEnt.currentTier, equals(UserTier.free));

      final cleanSync = SyncService(
        apiClient: EstelaApiClient(
          baseUrl: 'https://restelar.glbmultienvios.com',
          httpClient: _FakeHttpClient((req) async {
            if (req.url.path.endsWith('/api/sync/push')) {
              return http.Response('{"ok":true,"counts":{}}', 200);
            }
            return http.Response(
              jsonEncode({
                'ok': true,
                'subscription': subPayload,
                'data': {
                  'motorcycles': [],
                  'odometer_anchors': [],
                  'fuel_logs': [],
                  'maintenance_reminders': [],
                  'trip_sessions': [],
                },
              }),
              200,
            );
          }),
        ),
        deviceIdentityService: DeviceIdentityService(prefs: cleanPrefs),
        prefs: cleanPrefs,
      );
      await cleanSync.initialize(fetchRemoteStatus: false);
      addTearDown(cleanSync.dispose);

      final cleanRes = await cleanSync.syncGarageAndTrips(
        bearerToken: 'token_trial_restore',
        settings: AppSettingsState(await AppSettingsService.create()),
        tripTracker: tripTracker,
        analyticsService: analytics,
        fuelTrackerService: fuelService,
        maintenanceService: maintService,
        entitlementService: cleanEnt,
      );
      expect(cleanRes.ok, isTrue);
      expect(cleanRes.pulledSubscription, isTrue);
      expect(cleanEnt.currentTier, equals(UserTier.trial));
      expect(cleanEnt.isTrialActive, isTrue);
      expect(cleanEnt.trialDaysRemaining, greaterThanOrEqualTo(6));
    },
  );
}
