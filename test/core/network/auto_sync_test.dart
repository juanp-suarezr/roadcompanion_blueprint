import 'dart:async';
import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'package:road_companion/app/state/app_settings_service.dart';
import 'package:road_companion/app/state/app_settings_state.dart';
import 'package:road_companion/core/network/auth_service.dart';
import 'package:road_companion/core/network/device_identity_service.dart';
import 'package:road_companion/core/network/estela_api_client.dart';
import 'package:road_companion/core/network/sync_service.dart';
import 'package:road_companion/features/entitlements/domain/entities/entitlement_snapshot.dart';
import 'package:road_companion/features/entitlements/domain/entities/user_tier.dart';
import 'package:road_companion/features/entitlements/domain/repositories/entitlement_repository.dart';
import 'package:road_companion/features/entitlements/domain/services/entitlement_service.dart';
import 'package:road_companion/features/fuel_tracker/domain/entities/fuel_log.dart';
import 'package:road_companion/features/fuel_tracker/domain/entities/trip_session.dart';
import 'package:road_companion/features/fuel_tracker/domain/repositories/fuel_log_repository.dart';
import 'package:road_companion/features/fuel_tracker/domain/repositories/trip_session_repository.dart';
import 'package:road_companion/features/fuel_tracker/domain/services/fuel_analytics_service.dart';
import 'package:road_companion/features/fuel_tracker/domain/services/fuel_tracker_service.dart';
import 'package:road_companion/features/fuel_tracker/domain/services/trip_distance_tracker.dart';
import 'package:road_companion/features/maintenance/domain/entities/maintenance_reminder.dart';
import 'package:road_companion/features/maintenance/domain/repositories/maintenance_repository.dart';
import 'package:road_companion/features/maintenance/domain/services/maintenance_service.dart';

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

class _FakeGoogleTokenProvider implements GoogleSignInTokenProvider {
  @override
  Future<String?> requestIdToken({required String serverClientId}) async =>
      'fake-id-token';

  @override
  Future<void> signOut() async {}
}

class _InMemoryEntitlementRepo implements EntitlementRepository {
  EntitlementSnapshot _snap = EntitlementSnapshot(tier: UserTier.free);
  @override
  Future<void> clear() async => _snap = EntitlementSnapshot(tier: UserTier.free);
  @override
  Future<EntitlementSnapshot?> load() async => _snap;
  @override
  Future<void> save(EntitlementSnapshot snapshot) async => _snap = snapshot;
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
  Future<List<FuelLog>> loadAll() async => List.unmodifiable(_items);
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

class _InMemoryMaintenanceRepo implements MaintenanceRepository {
  final List<MaintenanceReminder> _items = [];
  @override
  Future<void> clear() async => _items.clear();
  @override
  Future<void> delete(String id) async => _items.removeWhere((e) => e.id == id);
  @override
  Future<List<MaintenanceReminder>> loadAll() async => List.unmodifiable(_items);
  @override
  Future<void> save(MaintenanceReminder reminder) async {
    _items.removeWhere((e) => e.id == reminder.id);
    _items.add(reminder);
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

Future<
  ({
    SyncService syncService,
    AuthService authService,
    AppSettingsState settings,
    void Function() disposeAll,
  })
>
_buildTestRig({
  required Future<http.Response> Function(http.BaseRequest req) httpHandler,
  required DateTime Function() clock,
  bool withAuthenticatedSession = true,
}) async {
  final initialPrefs = <String, Object>{};
  if (withAuthenticatedSession) {
    initialPrefs[AuthService.sessionStorageKey] = jsonEncode({
      'user_id': 42,
      'email': 'rider@restelar.app',
      'display_name': 'Rider Test',
      'bearer_token': 'jwt-auto-sync-token',
      'signed_in_at': clock().toUtc().toIso8601String(),
    });
  }
  SharedPreferences.setMockInitialValues(initialPrefs);
  final prefs = await SharedPreferences.getInstance();

  final apiClient = EstelaApiClient(
    baseUrl: 'https://restelar.glbmultienvios.com',
    httpClient: _FakeHttpClient(httpHandler),
  );
  final deviceIdentity = DeviceIdentityService(prefs: prefs);
  final authService = AuthService(
    apiClient: apiClient,
    deviceIdentityService: deviceIdentity,
    tokenProvider: _FakeGoogleTokenProvider(),
    prefs: prefs,
    clock: clock,
  );
  await authService.initialize();

  final settings = AppSettingsState(await AppSettingsService.create());
  final entitlement = EntitlementService(
    repository: _InMemoryEntitlementRepo(),
    clock: clock,
  );
  await entitlement.initialize();

  final fuelService = FuelTrackerService(
    repository: _InMemoryFuelRepo(),
    entitlementService: entitlement,
    clock: clock,
  );
  await fuelService.initialize();

  final tripTracker = TripDistanceTracker(
    repository: _InMemoryTripRepo(),
    entitlementService: entitlement,
    locationProvider: _NoopLocationProvider(),
  );
  await tripTracker.initialize();

  final analytics = FuelAnalyticsService(
    fuelTrackerService: fuelService,
    tripDistanceTracker: tripTracker,
    entitlementService: entitlement,
    prefs: prefs,
    clock: clock,
  );
  await analytics.initialize();

  final maintService = MaintenanceService(
    repository: _InMemoryMaintenanceRepo(),
    entitlementService: entitlement,
    analyticsService: analytics,
    prefs: prefs,
    clock: clock,
  );
  await maintService.initialize();

  final syncService = SyncService(
    apiClient: apiClient,
    deviceIdentityService: deviceIdentity,
    prefs: prefs,
    clock: clock,
  );
  await syncService.initialize(fetchRemoteStatus: false);
  syncService.configureAutoSync(
    settings: settings,
    authService: authService,
    tripTracker: tripTracker,
    analyticsService: analytics,
    fuelTrackerService: fuelService,
    maintenanceService: maintService,
    entitlementService: entitlement,
  );

  return (
    syncService: syncService,
    authService: authService,
    settings: settings,
    disposeAll: () {
      syncService.dispose();
      authService.dispose();
      maintService.dispose();
      analytics.dispose();
      tripTracker.dispose();
      fuelService.dispose();
      entitlement.dispose();
      apiClient.dispose();
    },
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('SyncService - Auto-sync silencioso con debounce y no concurrencia', () {
    test(
      '1. scheduleAutoSync agrupa múltiples cambios rápidos en una sola llamada push/pull',
      () async {
        var now = DateTime.utc(2026, 12, 24, 18, 0);
        var pushCount = 0;
        var pullCount = 0;

        final rig = await _buildTestRig(
          clock: () => now,
          httpHandler: (req) async {
            if (req.url.path.endsWith('/api/sync/push')) {
              pushCount++;
              return http.Response(
                jsonEncode({
                  'ok': true,
                  'counts': {'motorcycles': 1, 'trip_sessions': 0},
                }),
                200,
              );
            }
            if (req.url.path.endsWith('/api/sync/pull')) {
              pullCount++;
              return http.Response(
                jsonEncode({
                  'ok': true,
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
            }
            return http.Response('{"ok":true}', 200);
          },
        );
        addTearDown(rig.disposeAll);

        // Disparar 5 cambios seguidos dentro de la ventana de debounce
        for (int i = 0; i < 5; i++) {
          rig.syncService.scheduleAutoSync(
            delay: const Duration(milliseconds: 60),
          );
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }

        expect(rig.syncService.isAutoSyncScheduled, isTrue);
        expect(pushCount, equals(0));

        // Esperar a que dispare el debounce único
        await Future<void>.delayed(const Duration(milliseconds: 120));

        expect(pushCount, equals(1));
        expect(pullCount, equals(1));
        expect(rig.syncService.hasPendingChanges, isFalse);
        expect(rig.syncService.isServerReachable, isTrue);
      },
    );

    test(
      '2. Evita ejecuciones concurrentes y ejecuta una única re-sincronización pendiente al terminar',
      () async {
        var now = DateTime.utc(2026, 12, 24, 18, 10);
        var pushCount = 0;
        var activeInFlight = 0;
        var maxConcurrent = 0;
        final firstPushGate = Completer<void>();

        final rig = await _buildTestRig(
          clock: () => now,
          httpHandler: (req) async {
            if (req.url.path.endsWith('/api/sync/push')) {
              pushCount++;
              activeInFlight++;
              if (activeInFlight > maxConcurrent) {
                maxConcurrent = activeInFlight;
              }
              if (pushCount == 1) {
                await firstPushGate.future;
              }
              activeInFlight--;
              return http.Response(
                jsonEncode({
                  'ok': true,
                  'counts': {'motorcycles': 1, 'trip_sessions': 0},
                }),
                200,
              );
            }
            return http.Response(
              jsonEncode({
                'ok': true,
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
          },
        );
        addTearDown(rig.disposeAll);

        // Iniciar primer sync que quedará retenido en firstPushGate
        rig.syncService.scheduleAutoSync(
          delay: const Duration(milliseconds: 10),
        );
        await Future<void>.delayed(const Duration(milliseconds: 40));

        expect(rig.syncService.isSyncing, isTrue);
        expect(pushCount, equals(1));

        // Múltiples cambios mientras el primer sync sigue en curso -> no concurrencia, marca _pendingResync
        rig.syncService.scheduleAutoSync(
          delay: const Duration(milliseconds: 10),
        );
        rig.syncService.scheduleAutoSync(
          delay: const Duration(milliseconds: 10),
        );
        rig.syncService.scheduleAutoSync(
          delay: const Duration(milliseconds: 10),
        );
        expect(rig.syncService.hasPendingResync, isTrue);
        expect(pushCount, equals(1));

        // Liberar el primer sync -> dispara automáticamente 1 único resync
        firstPushGate.complete();
        await Future<void>.delayed(const Duration(milliseconds: 80));

        expect(maxConcurrent, equals(1));
        expect(pushCount, equals(2));
        expect(rig.syncService.isSyncing, isFalse);
        expect(rig.syncService.hasPendingResync, isFalse);
        expect(rig.syncService.hasPendingChanges, isFalse);
      },
    );

    test(
      '3. Tolera modo sin sesión y fallos de red silenciosamente sin lanzar excepciones',
      () async {
        final now = DateTime.utc(2026, 12, 24, 18, 20);
        var called = 0;

        // Caso A: Sin sesión Google -> no agenda Timer ni llama red
        final noAuthRig = await _buildTestRig(
          clock: () => now,
          withAuthenticatedSession: false,
          httpHandler: (_) async {
            called++;
            return http.Response('{"ok":true}', 200);
          },
        );
        addTearDown(noAuthRig.disposeAll);

        noAuthRig.syncService.scheduleAutoSync(
          delay: const Duration(milliseconds: 20),
        );
        expect(noAuthRig.syncService.hasPendingChanges, isTrue);
        expect(noAuthRig.syncService.isAutoSyncScheduled, isFalse);
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(called, equals(0));

        // Caso B: Con sesión pero servidor 503 -> registra detalle en diagnóstico sin lanzar excepción
        final offlineRig = await _buildTestRig(
          clock: () => now,
          withAuthenticatedSession: true,
          httpHandler: (_) async =>
              http.Response('{"ok":false,"error":"maintenance"}', 503),
        );
        addTearDown(offlineRig.disposeAll);

        offlineRig.syncService.scheduleAutoSync(
          delay: const Duration(milliseconds: 20),
        );
        await Future<void>.delayed(const Duration(milliseconds: 70));

        expect(offlineRig.syncService.isServerReachable, isFalse);
        expect(offlineRig.syncService.lastErrorDetail, contains('HTTP 503'));
        expect(offlineRig.syncService.hasPendingChanges, isTrue);
      },
    );

    test(
      '4. triggerSyncIfStale respeta la ventana de 5 minutos en resume salvo que haya cambios pendientes',
      () async {
        var now = DateTime.utc(2026, 12, 24, 18, 30);
        var pushCount = 0;

        final rig = await _buildTestRig(
          clock: () => now,
          httpHandler: (req) async {
            if (req.url.path.endsWith('/api/sync/push')) {
              pushCount++;
              return http.Response('{"ok":true,"counts":{"motorcycles":1}}', 200);
            }
            return http.Response(
              jsonEncode({
                'ok': true,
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
          },
        );
        addTearDown(rig.disposeAll);

        // Primera apertura (lastSyncAt == null) -> sincroniza
        await rig.syncService.triggerSyncIfStale();
        expect(pushCount, equals(1));

        // Resume a los 2 minutos sin cambios pendientes -> no sincroniza
        now = now.add(const Duration(minutes: 2));
        await rig.syncService.triggerSyncIfStale();
        expect(pushCount, equals(1));

        // Resume a los 6 minutos -> sí sincroniza automáticamente
        now = now.add(const Duration(minutes: 4));
        await rig.syncService.triggerSyncIfStale();
        expect(pushCount, equals(2));
      },
    );

    test(
      '5. Viajes: hidrata desde repositorio antes de push, sube ediciones con updatedAt y fusiona pull sin sobrescribir cambios locales más recientes',
      () async {
        final now = DateTime.utc(2026, 12, 26, 20, 0);
        SharedPreferences.setMockInitialValues({
          AuthService.sessionStorageKey: jsonEncode({
            'user_id': 9,
            'email': 'motero@restelar.app',
            'display_name': 'Motero Beta',
            'bearer_token': 'jwt-trips-token',
            'signed_in_at': now.toIso8601String(),
          }),
        });
        final prefs = await SharedPreferences.getInstance();

        Map<String, dynamic>? capturedPushBody;
        final apiClient = EstelaApiClient(
          baseUrl: 'https://restelar.glbmultienvios.com',
          httpClient: _FakeHttpClient((req) async {
            if (req.url.path.endsWith('/api/sync/push')) {
              final raw = utf8.decode((req as http.Request).bodyBytes);
              capturedPushBody = jsonDecode(raw) as Map<String, dynamic>;
              final trips = (capturedPushBody!['trip_sessions'] as List).length;
              return http.Response(
                jsonEncode({
                  'ok': true,
                  'counts': {'motorcycles': 1, 'trip_sessions': trips},
                }),
                200,
              );
            }
            return http.Response(
              jsonEncode({
                'ok': true,
                'data': {
                  'motorcycles': [],
                  'odometer_anchors': [],
                  'fuel_logs': [],
                  'maintenance_reminders': [],
                  'trip_sessions': [
                    // Viaje local más reciente (no debe ser sobrescrito por versión vieja del servidor)
                    {
                      'local_uuid': 'trip_local_edited',
                      'motorcycle_local_uuid': 'moto_primary',
                      'started_at': '2026-12-26T14:00:00Z',
                      'ended_at': '2026-12-26T14:40:00Z',
                      'distance_km': 24.5,
                      'duration_seconds': 2400,
                      'mode': 'guided_bridge',
                      'title': 'Título viejo servidor',
                      'notes': 'Nota vieja',
                      'client_updated_at': '2026-12-26T14:45:00Z',
                    },
                    // Viaje editado más recientemente en otro dispositivo (sí debe actualizarse)
                    {
                      'local_uuid': 'trip_remote_newer',
                      'motorcycle_local_uuid': 'moto_primary',
                      'started_at': '2026-12-25T10:00:00Z',
                      'ended_at': '2026-12-25T10:50:00Z',
                      'distance_km': 32.0,
                      'duration_seconds': 3000,
                      'mode': 'free_ride',
                      'title': 'Título actualizado desde otro cel',
                      'notes': 'Nota nueva remota',
                      'client_updated_at': '2026-12-26T19:50:00Z',
                    },
                    // Viaje completamente nuevo proveniente de otro dispositivo
                    {
                      'local_uuid': 'trip_other_device',
                      'motorcycle_local_uuid': 'moto_primary',
                      'started_at': '2026-12-24T08:00:00Z',
                      'ended_at': '2026-12-24T09:15:00Z',
                      'distance_km': 51.2,
                      'duration_seconds': 4500,
                      'mode': 'free_ride',
                      'title': 'Ruta Eje Cafetero',
                      'client_updated_at': '2026-12-24T09:15:00Z',
                    },
                  ],
                },
              }),
              200,
            );
          }),
        );

        final settings = AppSettingsState(await AppSettingsService.create());
        final entitlement = EntitlementService(
          repository: _InMemoryEntitlementRepo(),
          clock: () => now,
        );
        await entitlement.initialize();

        final tripRepo = _InMemoryTripRepo();
        // Sembrar 2 viajes persistidos en el repositorio ANTES de hidratar tracker
        await tripRepo.save(
          TripSession(
            id: 'trip_local_edited',
            startedAt: DateTime.utc(2026, 12, 26, 14, 0),
            endedAt: DateTime.utc(2026, 12, 26, 14, 40),
            distanceKm: 24.5,
            durationSeconds: 2400,
            mode: TripRecordingMode.guidedBridge,
            hadExternalNavigation: true,
            pointCount: 112,
            estimatedAvgSpeedKmh: 36.75,
            title: 'Subida a Las Palmas (editado local)',
            notes: 'Editado sin señal',
            motorcycleId: 'moto_primary',
            updatedAt: DateTime.utc(2026, 12, 26, 19, 55),
          ),
        );
        await tripRepo.save(
          TripSession(
            id: 'trip_remote_newer',
            startedAt: DateTime.utc(2026, 12, 25, 10, 0),
            endedAt: DateTime.utc(2026, 12, 25, 10, 50),
            distanceKm: 32.0,
            durationSeconds: 3000,
            mode: TripRecordingMode.freeRide,
            title: 'Título viejo local',
            motorcycleId: 'moto_primary',
            updatedAt: DateTime.utc(2026, 12, 25, 11, 0),
          ),
        );

        // Tracker SIN inicializar aún -> syncGarageAndTrips debe hidratarlo automáticamente
        final tripTracker = TripDistanceTracker(
          repository: tripRepo,
          entitlementService: entitlement,
          locationProvider: _NoopLocationProvider(),
          clock: () => now,
        );
        final fuelService = FuelTrackerService(
          repository: _InMemoryFuelRepo(),
          entitlementService: entitlement,
          clock: () => now,
        );
        final analytics = FuelAnalyticsService(
          fuelTrackerService: fuelService,
          tripDistanceTracker: tripTracker,
          entitlementService: entitlement,
          prefs: prefs,
          clock: () => now,
        );
        final maintenance = MaintenanceService(
          repository: _InMemoryMaintenanceRepo(),
          entitlementService: entitlement,
          analyticsService: analytics,
          prefs: prefs,
          clock: () => now,
        );
        final syncService = SyncService(
          apiClient: apiClient,
          deviceIdentityService: DeviceIdentityService(prefs: prefs),
          prefs: prefs,
          clock: () => now,
        );
        addTearDown(() {
          syncService.dispose();
          maintenance.dispose();
          analytics.dispose();
          fuelService.dispose();
          tripTracker.dispose();
          entitlement.dispose();
          apiClient.dispose();
        });

        final res = await syncService.syncGarageAndTrips(
          bearerToken: 'jwt-trips-token',
          settings: settings,
          tripTracker: tripTracker,
          analyticsService: analytics,
          fuelTrackerService: fuelService,
          maintenanceService: maintenance,
          entitlementService: entitlement,
        );

        expect(res.ok, isTrue);
        expect(res.pushedTrips, equals(2));
        expect(res.pulledTrips, equals(2)); // trip_remote_newer + trip_other_device

        // Confirmar que el payload enviado incluyó client_updated_at actualizado de la edición local
        final pushedList =
            (capturedPushBody!['trip_sessions'] as List).cast<Map>();
        final pushedEdited = pushedList.firstWhere(
          (e) => e['local_uuid'] == 'trip_local_edited',
        );
        expect(
          pushedEdited['title'],
          equals('Subida a Las Palmas (editado local)'),
        );
        expect(
          pushedEdited['client_updated_at'],
          equals('2026-12-26T19:55:00.000Z'),
        );

        // Confirmar fusión no destructiva en almacenamiento local
        final byId = {for (final s in tripTracker.sessions) s.id: s};
        expect(byId.length, equals(3));
        expect(
          byId['trip_local_edited']!.title,
          equals('Subida a Las Palmas (editado local)'),
        );
        expect(
          byId['trip_remote_newer']!.title,
          equals('Título actualizado desde otro cel'),
        );
        expect(byId['trip_other_device']!.distanceKm, equals(51.2));
      },
    );

    test(
      '6. refreshDeviceStatus NO bloquea triggerSyncIfStale al abrir la app',
      () async {
        final now = DateTime.utc(2026, 12, 26, 20, 10);
        var pushCount = 0;

        final rig = await _buildTestRig(
          clock: () => now,
          httpHandler: (req) async {
            if (req.url.path.endsWith('/api/device/status')) {
              return http.Response(
                jsonEncode({
                  'ok': true,
                  'device': {'device_uuid': 'dev-1', 'linked_user_id': 42},
                  'subscription': {'plan': 'free', 'status': 'active'},
                  'ads': {'enabled': true},
                  'app_config': {'ads_enabled_free': true},
                }),
                200,
              );
            }
            if (req.url.path.endsWith('/api/sync/push')) {
              pushCount++;
              return http.Response(
                '{"ok":true,"counts":{"motorcycles":1,"trip_sessions":0}}',
                200,
              );
            }
            return http.Response(
              jsonEncode({
                'ok': true,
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
          },
        );
        addTearDown(rig.disposeAll);

        await rig.syncService.refreshDeviceStatus();
        expect(rig.syncService.lastDataSyncAt, isNull);

        await rig.syncService.triggerSyncIfStale();
        expect(pushCount, equals(1));
        expect(rig.syncService.lastDataSyncAt, isNotNull);
      },
    );

    test(
      '7. pendingSync persiste sin red, respeta navegación activa y sube al recuperar conexión',
      () async {
        final now = DateTime.utc(2026, 12, 26, 20, 20);
        var serverOnline = false;
        var activeRide = false;
        var pushCount = 0;

        final rig = await _buildTestRig(
          clock: () => now,
          httpHandler: (req) async {
            if (!serverOnline) {
              return http.Response('{"ok":false,"error":"offline"}', 503);
            }
            if (req.url.path.endsWith('/api/sync/push')) {
              pushCount++;
              return http.Response(
                '{"ok":true,"counts":{"motorcycles":1,"trip_sessions":0}}',
                200,
              );
            }
            return http.Response(
              jsonEncode({
                'ok': true,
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
          },
        );
        addTearDown(rig.disposeAll);

        rig.syncService.configureAutoSync(
          settings: rig.settings,
          authService: rig.authService,
          isActiveRideProvider: () => activeRide,
          connectivityProbe: () async => serverOnline,
          connectivityRecoveryInterval: const Duration(hours: 1),
        );

        // Cambio offline -> queda pendiente de conexión
        rig.syncService.scheduleAutoSync(
          delay: const Duration(milliseconds: 20),
        );
        await Future<void>.delayed(const Duration(milliseconds: 60));
        expect(rig.syncService.hasPendingChanges, isTrue);
        expect(
          rig.syncService.syncUiStatus,
          equals(SyncUiStatus.pendingConnection),
        );
        expect(
          rig.syncService.discreteSyncStatusLabel,
          equals('Pendiente de conexión'),
        );

        // Vuelve internet pero el usuario está en navegación activa -> difiere sin molestar
        serverOnline = true;
        activeRide = true;
        await rig.syncService.retryPendingSyncOnConnectivityRecovery();
        expect(pushCount, equals(0));
        expect(rig.syncService.hasPendingChanges, isTrue);

        // Termina navegación activa -> recuperación sube cambios pendientes automáticamente
        activeRide = false;
        final recovered =
            await rig.syncService.retryPendingSyncOnConnectivityRecovery();
        expect(recovered?.ok, isTrue);
        expect(pushCount, equals(1));
        expect(rig.syncService.hasPendingChanges, isFalse);
        expect(rig.syncService.syncUiStatus, equals(SyncUiStatus.synced));
        expect(rig.syncService.discreteSyncStatusLabel, equals('Sincronizado'));
      },
    );
  });
}
