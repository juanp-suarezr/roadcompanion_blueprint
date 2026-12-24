import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:road_companion/app/state/app_settings_service.dart';
import 'package:road_companion/app/state/app_settings_state.dart';
import 'package:road_companion/domain/entities/coordinates.dart';
import 'package:road_companion/features/entitlements/domain/entities/entitlement_snapshot.dart';
import 'package:road_companion/features/entitlements/domain/entities/user_tier.dart';
import 'package:road_companion/features/entitlements/domain/repositories/entitlement_repository.dart';
import 'package:road_companion/features/entitlements/domain/services/entitlement_service.dart';
import 'package:road_companion/features/fuel_tracker/domain/entities/trip_session.dart';
import 'package:road_companion/features/fuel_tracker/domain/services/trip_distance_tracker.dart';
import 'package:road_companion/features/fuel_tracker/infrastructure/repositories/shared_preferences_trip_session_repository.dart';
import 'package:road_companion/features/maintenance/domain/entities/moto_profile.dart';
import 'package:road_companion/features/maintenance/domain/services/maintenance_service.dart';
import 'package:road_companion/features/settings/domain/services/motorcycle_brands_service.dart';
import 'package:road_companion/features/settings/presentation/motorcycle_screen.dart';
import 'package:road_companion/features/trips/presentation/screens/my_trips_screen.dart';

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

class _FakeTripLocProvider implements TripLocationProvider {
  final StreamController<TripLocationSample> _controller =
      StreamController<TripLocationSample>.broadcast();

  @override
  Future<bool> hasLocationAccess() async => true;

  @override
  Stream<TripLocationSample> getPositionStream({
    int distanceFilterMeters = 15,
  }) => _controller.stream;

  void emit(TripLocationSample s) => _controller.add(s);

  Future<void> dispose() async => _controller.close();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Multi-Moto Garage - Migración, CRUD y auto-selección por MAC', () {
    test(
      'Migra automáticamente la moto única legada hacia el garaje y soporta CRUD completo de N motos',
      () async {
        SharedPreferences.setMockInitialValues({
          'rc_moto_brand': 'Royal Enfield',
          'rc_moto_model': 'Meteor 350',
          'rc_moto_custom_name': 'StormBlue',
          'rc_moto_color': 'Stellar Blue',
          'rc_moto_year': 2027,
        });
        final prefs = await SharedPreferences.getInstance();
        final state = AppSettingsState(AppSettingsService(prefs));

        // Migración automática 100 % retrocompatible
        expect(state.garage.length, equals(1));
        expect(state.activeMotorcycle.id, equals(MotoProfile.defaultPrimaryId));
        expect(state.motorcycleBrand, equals('Royal Enfield'));
        expect(state.motorcycleModel, equals('Meteor 350'));
        expect(state.motorcycleCustomName, equals('StormBlue'));
        expect(state.motorcycleColor, equals('Stellar Blue'));
        expect(state.motorcycleYear, equals(2027));

        // Impide eliminar la última moto cuando solo queda 1
        final cannotDeleteLast = await state.removeMotorcycle(
          state.activeMotorcycleId,
        );
        expect(cannotDeleteLast, isFalse);
        expect(state.garage.length, equals(1));

        // Agregar moto 2 y moto 3
        final yamaha = await state.addMotorcycle(
          MotoProfile.generalDefault(
            id: 'moto_mt03',
            nickname: 'Rayo',
            brand: 'Yamaha',
            modelName: 'MT-03',
            color: 'Azul Racing',
            modelYear: 2025,
          ),
          setActive: true,
        );
        final himalayan = await state.addMotorcycle(
          MotoProfile.royalEnfieldDefault(
            id: 'moto_hima',
            nickname: 'Cumbre',
            modelName: 'Himalayan 450',
            tripperMacAddress: 'aa:bb:cc:dd:ee:ff',
          ),
        );

        expect(state.garage.length, equals(3));
        expect(state.activeMotorcycleId, equals(yamaha.id));
        expect(state.motorcycleBrand, equals('Yamaha'));
        expect(state.motorcycleModel, equals('MT-03'));
        expect(state.motorcycleCustomName, equals('Rayo'));

        // Actualizar StormBlue para vincular su MAC de Tripper Pod
        await state.updateMotorcycle(
          state.garage.first.copyWith(tripperMacAddress: '00:60:37:c8:f3:ad'),
        );

        // Recargar en una nueva instancia de AppSettingsState -> persiste todo el garaje y moto activa
        final reloaded = AppSettingsState(AppSettingsService(prefs));
        expect(reloaded.garage.length, equals(3));
        expect(reloaded.activeMotorcycleId, equals(yamaha.id));
        expect(reloaded.motorcycleCustomName, equals('Rayo'));

        // Auto-selección por MAC del Tripper Pod (case-insensitive)
        final matched = await reloaded.selectMotorcycleByTripperMac(
          '00:60:37:C8:F3:AD',
        );
        expect(matched, isNotNull);
        expect(matched!.displayName, equals('StormBlue'));
        expect(reloaded.activeMotorcycleId, equals(MotoProfile.defaultPrimaryId));

        // MAC desconocida no cambia la moto activa
        final unknown = await reloaded.selectMotorcycleByTripperMac(
          '11:22:33:44:55:66',
        );
        expect(unknown, isNull);
        expect(reloaded.activeMotorcycleId, equals(MotoProfile.defaultPrimaryId));

        // Cambiar a Himalayan por su MAC
        final matchedHima = await reloaded.selectMotorcycleByTripperMac(
          'AA:BB:CC:DD:EE:FF',
        );
        expect(matchedHima?.id, equals(himalayan.id));
        expect(reloaded.activeMotorcycleId, equals(himalayan.id));

        // Eliminar la moto activa -> selecciona otra disponible
        final deleted = await reloaded.removeMotorcycle(himalayan.id);
        expect(deleted, isTrue);
        expect(reloaded.garage.length, equals(2));
        expect(reloaded.activeMotorcycleId, equals(MotoProfile.defaultPrimaryId));
      },
    );
  });

  group('TripSession & TripDistanceTracker - Asociación a moto activa', () {
    test(
      'Asocia motorcycleId y motorcycleName al viaje GPS y mantiene retrocompatibilidad JSON',
      () async {
        // Retrocompatibilidad JSON legado sin motorcycleId/motorcycleName
        final legacy = TripSession.fromJson({
          'id': 'trip_legacy',
          'startedAt': '2026-12-01T08:00:00.000',
          'distanceKm': 10.0,
          'durationSeconds': 900,
          'mode': 'free_ride',
        });
        expect(legacy.motorcycleId, isNull);
        expect(legacy.motorcycleName, isNull);

        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        final repo = SharedPreferencesTripSessionRepository(prefs: prefs);
        final entitlement = EntitlementService(
          repository: _InMemoryEntitlementRepo(
            EntitlementSnapshot(tier: UserTier.pro),
          ),
        );
        await entitlement.initialize();

        final loc = _FakeTripLocProvider();
        var now = DateTime(2026, 12, 24, 9, 0);
        final tracker = TripDistanceTracker(
          repository: repo,
          entitlementService: entitlement,
          locationProvider: loc,
          activeMotorcycleProvider: () => const ActiveMotorcycleSnapshot(
            id: 'moto_primary',
            name: 'StormBlue · Meteor 350',
          ),
          clock: () => now,
        );
        await tracker.initialize();
        addTearDown(() async {
          tracker.dispose();
          entitlement.dispose();
          await loc.dispose();
        });

        await tracker.startManualTrip();
        final p0 = Coordinates(6.2442, -75.5812);
        final p1 = p0.project(0.0, 400.0);

        loc.emit(
          TripLocationSample(
            latitude: p0.latitude,
            longitude: p0.longitude,
            accuracyMeters: 10.0,
            timestamp: now,
          ),
        );
        now = now.add(const Duration(seconds: 30));
        loc.emit(
          TripLocationSample(
            latitude: p1.latitude,
            longitude: p1.longitude,
            accuracyMeters: 10.0,
            timestamp: now,
          ),
        );
        await Future<void>.delayed(const Duration(milliseconds: 25));

        final saved = await tracker.stopManualTrip();
        expect(saved, isNotNull);
        expect(saved!.motorcycleId, equals('moto_primary'));
        expect(saved.motorcycleName, equals('StormBlue · Meteor 350'));

        final reloaded = await repo.loadAll();
        expect(reloaded.first.motorcycleId, equals('moto_primary'));
        expect(reloaded.first.motorcycleName, equals('StormBlue · Meteor 350'));
      },
    );
  });

  group('UI Multi-Moto - MotorcycleScreen y MyTripsScreen', () {
    testWidgets(
      'MotorcycleScreen permite ver TU GARAJE, capturar MAC, agregar moto y cambiar la activa',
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
        final settings = AppSettingsState(AppSettingsService(prefs));
        final brandsService = MotorcycleBrandsService(prefs: prefs);
        await brandsService.initialize(refreshFromNetwork: false);
        final maintenance = MaintenanceService.instance;
        await maintenance.initialize();
        addTearDown(brandsService.dispose);

        await tester.pumpWidget(
          AppSettingsScope(
            settings: settings,
            child: MaterialApp(
              home: MotorcycleScreen(
                maintenanceService: maintenance,
                brandsService: brandsService,
                connectedTripperMacProvider: () => '00:60:37:C8:F3:AD',
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('TU GARAJE (1)'), findsOneWidget);
        expect(find.text('Activa'), findsOneWidget);

        // Capturar MAC conectada en la ficha de la moto activa y guardar
        await tester.tap(find.byKey(const Key('motorcycle_capture_mac_button')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('motorcycle_save_identity_button')),
        );
        await tester.pumpAndSettle();

        expect(settings.motorcycleTripperMac, equals('00:60:37:C8:F3:AD'));

        // Abrir modal "+ Agregar moto" y registrar una segunda moto
        await tester.tap(find.byKey(const Key('garage_add_moto_button')));
        await tester.pumpAndSettle();

        await tester.enterText(
          find.byKey(const Key('add_moto_nickname_field')),
          'Tornado',
        );
        await tester.enterText(
          find.byKey(const Key('add_moto_model_field')),
          'XR 250',
        );
        await tester.tap(find.byKey(const Key('add_moto_submit_button')));
        await tester.pumpAndSettle();

        expect(settings.garage.length, equals(2));
        expect(find.text('TU GARAJE (2)'), findsOneWidget);
        expect(settings.motorcycleCustomName, equals('Tornado'));

        // Volver a activar StormBlue con el botón "Usar esta moto"
        await tester.tap(
          find.byKey(const ValueKey('garage_activate_moto_primary')),
        );
        await tester.pumpAndSettle();

        expect(settings.activeMotorcycleId, equals('moto_primary'));
        expect(settings.motorcycleCustomName, equals('StormBlue'));
      },
    );

    testWidgets(
      'MyTripsScreen muestra moto activa, permite cambiarla rápido y muestra badge de moto en viajes',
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
        final settings = AppSettingsState(AppSettingsService(prefs));
        final secondMoto = await settings.addMotorcycle(
          MotoProfile.generalDefault(
            id: 'moto_yamaha',
            nickname: 'Rayo',
            brand: 'Yamaha',
            modelName: 'MT-03',
          ),
        );

        final repo = SharedPreferencesTripSessionRepository(prefs: prefs);
        final now = DateTime(2026, 12, 24, 10, 0);
        await repo.save(
          TripSession(
            id: 'trip_1',
            startedAt: DateTime(2026, 12, 24, 7, 30),
            endedAt: DateTime(2026, 12, 24, 7, 50),
            distanceKm: 6.0,
            durationSeconds: 1200,
            mode: TripRecordingMode.freeRide,
            pointCount: 51,
            estimatedAvgSpeedKmh: 18.0,
            motorcycleId: 'moto_primary',
            motorcycleName: 'StormBlue · Meteor 350',
          ),
        );

        final entitlement = EntitlementService(
          repository: _InMemoryEntitlementRepo(
            EntitlementSnapshot(tier: UserTier.pro),
          ),
        );
        await entitlement.initialize();
        final loc = _FakeTripLocProvider();
        final tracker = TripDistanceTracker(
          repository: repo,
          entitlementService: entitlement,
          locationProvider: loc,
          clock: () => now,
        );
        await tracker.initialize();
        addTearDown(() async {
          tracker.dispose();
          entitlement.dispose();
          await loc.dispose();
        });

        await tester.pumpWidget(
          AppSettingsScope(
            settings: settings,
            child: MaterialApp(
              home: MyTripsScreen(tripTracker: tracker, clock: () => now),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('MOTO ACTIVA (2 en garaje)'), findsOneWidget);
        expect(find.text('StormBlue · Meteor 350'), findsWidgets);

        // Cambiar moto activa desde el selector rápido
        await tester.tap(find.byKey(const Key('my_trips_switch_moto_button')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(ValueKey('quick_switch_moto_${secondMoto.id}')),
        );
        await tester.pumpAndSettle();

        expect(settings.activeMotorcycleId, equals(secondMoto.id));
        expect(find.text('Rayo · MT-03'), findsOneWidget);
      },
    );
  });
}
