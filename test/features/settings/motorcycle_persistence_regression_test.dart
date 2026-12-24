import 'dart:async';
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
import 'package:road_companion/features/fuel_tracker/domain/entities/fuel_log.dart';
import 'package:road_companion/features/fuel_tracker/domain/entities/trip_session.dart';
import 'package:road_companion/features/fuel_tracker/domain/repositories/fuel_log_repository.dart';
import 'package:road_companion/features/fuel_tracker/domain/repositories/trip_session_repository.dart';
import 'package:road_companion/features/fuel_tracker/domain/services/fuel_analytics_service.dart';
import 'package:road_companion/features/fuel_tracker/domain/services/fuel_tracker_service.dart';
import 'package:road_companion/features/fuel_tracker/domain/services/trip_distance_tracker.dart';
import 'package:road_companion/features/fuel_tracker/presentation/screens/fuel_tracker_screen.dart';
import 'package:road_companion/features/fuel_tracker/presentation/screens/solo_cockpit_screen.dart';
import 'package:road_companion/features/maintenance/domain/entities/maintenance_reminder.dart';
import 'package:road_companion/features/maintenance/domain/repositories/maintenance_repository.dart';
import 'package:road_companion/features/maintenance/domain/services/maintenance_service.dart';
import 'package:road_companion/features/maintenance/presentation/screens/maintenance_screen.dart';
import 'package:road_companion/features/navigation/domain/entities/tripper_connection_state.dart';
import 'package:road_companion/features/navigation/domain/services/tripper_ble_service.dart';
import 'package:road_companion/features/settings/domain/services/motorcycle_brands_service.dart';
import 'package:road_companion/features/settings/presentation/motorcycle_screen.dart';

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

class _InMemoryEntitlementRepo implements EntitlementRepository {
  EntitlementSnapshot _snapshot = EntitlementSnapshot(tier: UserTier.pro);
  @override
  Future<void> clear() async =>
      _snapshot = EntitlementSnapshot(tier: UserTier.free);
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
  Future<List<TripSession>> loadAll() async =>
      List<TripSession>.unmodifiable(_items);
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

class _FakeBleService implements TripperBleService {
  final StreamController<TripperConnectionState> _ctrl =
      StreamController<TripperConnectionState>.broadcast();

  @override
  TripperConnectionState get currentState =>
      TripperConnectionState.disconnected;

  @override
  Stream<TripperConnectionState> get stateStream => _ctrl.stream;

  Future<void> close() => _ctrl.close();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'Regresión crítica: odómetro, color y año persisten tras guardar, sincronizar (sin sobrescribir con vacíos) y reiniciar completamente',
    (tester) async {
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      SharedPreferences.setMockInitialValues({
        'rc_moto_brand': 'Royal Enfield',
        'rc_moto_model': 'Meteor 350',
        'rc_moto_custom_name': 'StormBlue',
      });
      final prefs = await SharedPreferences.getInstance();

      // --- SESIÓN 1: Editar color, año y odómetro en MotorcycleScreen ---
      final settings1 = AppSettingsState(AppSettingsService(prefs));
      final entitlement1 = EntitlementService(
        repository: _InMemoryEntitlementRepo(),
      );
      await entitlement1.initialize();
      addTearDown(entitlement1.dispose);

      final fuel1 = FuelTrackerService(
        repository: _InMemoryFuelRepo(),
        entitlementService: entitlement1,
      );
      await fuel1.initialize();
      addTearDown(fuel1.dispose);

      final tripRepo = _InMemoryTripRepo();
      final tracker1 = TripDistanceTracker(
        repository: tripRepo,
        entitlementService: entitlement1,
        locationProvider: _NoopLocationProvider(),
        bleStateStream: const Stream.empty(),
        currentBleStateProvider: () => TripperConnectionState.disconnected,
      );
      await tracker1.initialize();
      addTearDown(tracker1.dispose);

      final analytics1 = FuelAnalyticsService(
        fuelTrackerService: fuel1,
        tripDistanceTracker: tracker1,
        entitlementService: entitlement1,
        prefs: prefs,
      );
      await analytics1.initialize();
      addTearDown(analytics1.dispose);

      final maintenance1 = MaintenanceService(
        repository: _InMemoryMaintenanceRepo(),
        entitlementService: entitlement1,
        analyticsService: analytics1,
        prefs: prefs,
      );
      await maintenance1.initialize();
      addTearDown(maintenance1.dispose);

      final brands1 = MotorcycleBrandsService(
        apiClient: EstelaApiClient(
          httpClient: _FakeHttpClient(
            (_) async => http.Response('{"ok":false}', 503),
          ),
        ),
        prefs: prefs,
      );
      await brands1.initialize();
      addTearDown(brands1.dispose);

      await tester.pumpWidget(
        AppSettingsScope(
          settings: settings1,
          child: MaterialApp(
            home: MotorcycleScreen(
              analyticsService: analytics1,
              maintenanceService: maintenance1,
              brandsService: brands1,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 1) Editar Color y Año y pulsar "Guardar ficha de motocicleta"
      await tester.enterText(
        find.byKey(const Key('motorcycle_color_field')),
        'Azul Estelar',
      );
      await tester.enterText(
        find.byKey(const Key('motorcycle_year_field')),
        '2027',
      );
      final saveBtn = find.byKey(const Key('motorcycle_save_identity_button'));
      await tester.ensureVisible(saveBtn);
      await tester.tap(saveBtn);
      await tester.pumpAndSettle();

      // 2) Editar Odómetro desde el modal AdjustOdometerSheet
      final editOdoBtn = find.byKey(
        const Key('motorcycle_edit_odometer_button'),
      );
      await tester.ensureVisible(editOdoBtn);
      await tester.tap(editOdoBtn);
      await tester.pumpAndSettle();

      final odoTextField = find.descendant(
        of: find.byType(BottomSheet),
        matching: find.byType(TextField),
      );
      await tester.enterText(odoTextField, '12345.6');
      await tester.tap(find.text('Guardar odómetro'));
      await tester.pumpAndSettle();

      // Verificar en memoria activa del garaje
      expect(settings1.activeMotorcycle.color, equals('Azul Estelar'));
      expect(settings1.activeMotorcycle.modelYear, equals(2027));
      expect(settings1.activeMotorcycle.odometerKm, closeTo(12345.6, 0.01));
      expect(settings1.activeMotorcycle.updatedAt, isNotNull);
      expect(analytics1.estimatedOdometerKm, closeTo(12345.6, 0.01));

      // 3) Ejecutar Cloud Sync (push + pull con valores viejos/vacíos del servidor)
      Map<String, dynamic>? capturedPush;
      final fakeSyncHttp = _FakeHttpClient((req) async {
        if (req.url.path == '/api/sync/push') {
          capturedPush =
              jsonDecode((req as http.Request).body) as Map<String, dynamic>;
          return http.Response(
            jsonEncode({
              'ok': true,
              'counts': {
                'motorcycles': 1,
                'odometer_anchors': 1,
                'trip_sessions': 0,
              },
            }),
            200,
          );
        }
        if (req.url.path == '/api/sync/pull') {
          // El servidor responde con valores antiguos/vacíos que NO deben sobrescribir lo local
          return http.Response(
            jsonEncode({
              'ok': true,
              'data': {
                'motorcycles': [
                  {
                    'local_uuid': settings1.activeMotorcycleId,
                    'custom_name': 'StormBlue',
                    'brand': 'Royal Enfield',
                    'brand_preset': 'royal_enfield',
                    'model_name': 'Meteor 350',
                    'color': null,
                    'model_year': null,
                    'client_updated_at': '2025-01-01T00:00:00Z',
                  },
                ],
                'odometer_anchors': [
                  {
                    'local_uuid': 'odo_old_1',
                    'motorcycle_local_uuid': settings1.activeMotorcycleId,
                    'odometer_km': 500.0,
                    'source': 'initial',
                    'recorded_at': '2025-01-01T00:00:00Z',
                  },
                ],
                'trip_sessions': [],
              },
            }),
            200,
          );
        }
        return http.Response('{"ok":false}', 404);
      });

      final syncService = SyncService(
        apiClient: EstelaApiClient(httpClient: fakeSyncHttp),
        deviceIdentityService: DeviceIdentityService(prefs: prefs),
        prefs: prefs,
      );
      await syncService.initialize(fetchRemoteStatus: false);
      addTearDown(syncService.dispose);

      final syncRes = await syncService.syncGarageAndTrips(
        bearerToken: 'test-token',
        settings: settings1,
        tripTracker: tracker1,
        analyticsService: analytics1,
      );
      expect(syncRes.ok, isTrue);

      // Push incluyó color, año y ancla de odómetro
      final pushedMotos = capturedPush?['motorcycles'] as List;
      expect(pushedMotos.first['color'], equals('Azul Estelar'));
      expect(pushedMotos.first['model_year'], equals(2027));
      final pushedAnchors = capturedPush?['odometer_anchors'] as List;
      expect(pushedAnchors.length, equals(1));
      expect(pushedAnchors.first['odometer_km'], closeTo(12345.6, 0.01));

      // Pull con datos viejos/vacíos NO borró color, año ni odómetro
      expect(settings1.activeMotorcycle.color, equals('Azul Estelar'));
      expect(settings1.activeMotorcycle.modelYear, equals(2027));
      expect(analytics1.estimatedOdometerKm, closeTo(12345.6, 0.01));

      // --- SESIÓN 2: Simular REINICIO COMPLETO desde SharedPreferences ---
      final settings2 = AppSettingsState(AppSettingsService(prefs));
      expect(settings2.activeMotorcycle.color, equals('Azul Estelar'));
      expect(settings2.activeMotorcycle.modelYear, equals(2027));
      expect(settings2.activeMotorcycle.odometerKm, closeTo(12345.6, 0.01));

      final entitlement2 = EntitlementService(
        repository: _InMemoryEntitlementRepo(),
      );
      await entitlement2.initialize();
      addTearDown(entitlement2.dispose);

      final fuel2 = FuelTrackerService(
        repository: _InMemoryFuelRepo(),
        entitlementService: entitlement2,
      );
      await fuel2.initialize();
      addTearDown(fuel2.dispose);

      final tracker2 = TripDistanceTracker(
        repository: tripRepo,
        entitlementService: entitlement2,
        locationProvider: _NoopLocationProvider(),
        bleStateStream: const Stream.empty(),
        currentBleStateProvider: () => TripperConnectionState.disconnected,
      );
      await tracker2.initialize();
      addTearDown(tracker2.dispose);

      final analytics2 = FuelAnalyticsService(
        fuelTrackerService: fuel2,
        tripDistanceTracker: tracker2,
        entitlementService: entitlement2,
        prefs: prefs,
      );
      await analytics2.initialize();
      addTearDown(analytics2.dispose);

      final maintenance2 = MaintenanceService(
        repository: _InMemoryMaintenanceRepo(),
        entitlementService: entitlement2,
        analyticsService: analytics2,
        prefs: prefs,
      );
      await maintenance2.initialize();
      addTearDown(maintenance2.dispose);

      final fakeBle = _FakeBleService();
      addTearDown(fakeBle.close);

      // 4A) Verificar en Motocicleta tras reinicio
      await tester.pumpWidget(
        AppSettingsScope(
          settings: settings2,
          child: MaterialApp(
            home: MotorcycleScreen(
              analyticsService: analytics2,
              maintenanceService: maintenance2,
              brandsService: brands1,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('12345.6 km'), findsOneWidget);
      expect(find.text('Royal Enfield Meteor 350 · 2027'), findsOneWidget);
      final colorField = tester.widget<TextField>(
        find.byKey(const Key('motorcycle_color_field')),
      );
      final yearField = tester.widget<TextField>(
        find.byKey(const Key('motorcycle_year_field')),
      );
      expect(colorField.controller?.text, equals('Azul Estelar'));
      expect(yearField.controller?.text, equals('2027'));

      // 4B) Verificar en Combustible tras reinicio
      await tester.pumpWidget(
        AppSettingsScope(
          settings: settings2,
          child: MaterialApp(
            home: FuelTrackerScreen(
              fuelTrackerService: fuel2,
              tripDistanceTracker: tracker2,
              analyticsService: analytics2,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('12345.6 km'), findsOneWidget);

      // 4C) Verificar en Mantenimiento tras reinicio
      await tester.pumpWidget(
        AppSettingsScope(
          settings: settings2,
          child: MaterialApp(
            home: MaintenanceScreen(maintenanceService: maintenance2),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('12345.6 km'), findsOneWidget);

      // 4D) Verificar en Cockpit tras reinicio (y etiqueta compacta StormBlue sin "· Motocicleta")
      await tester.pumpWidget(
        AppSettingsScope(
          settings: settings2,
          child: MaterialApp(
            home: SoloCockpitScreen(
              tripDistanceTracker: tracker2,
              analyticsService: analytics2,
              maintenanceService: maintenance2,
              bleService: fakeBle,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('12345.6 km'), findsOneWidget);
      expect(find.text('StormBlue'), findsOneWidget);
      expect(find.textContaining('· Motocicleta'), findsNothing);
    },
  );
}
