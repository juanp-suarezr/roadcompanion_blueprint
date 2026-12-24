import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:road_companion/features/entitlements/domain/entities/entitlement_snapshot.dart';
import 'package:road_companion/features/entitlements/domain/repositories/entitlement_repository.dart';
import 'package:road_companion/features/entitlements/domain/services/entitlement_service.dart';
import 'package:road_companion/features/fuel_tracker/domain/entities/fuel_log.dart';
import 'package:road_companion/features/fuel_tracker/domain/repositories/fuel_log_repository.dart';
import 'package:road_companion/features/fuel_tracker/domain/services/fuel_tracker_service.dart';
import 'package:road_companion/features/fuel_tracker/infrastructure/repositories/shared_preferences_fuel_log_repository.dart';
import 'package:road_companion/features/fuel_tracker/presentation/screens/fuel_tracker_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _InMemoryEntitlementRepo implements EntitlementRepository {
  EntitlementSnapshot? _stored;

  @override
  Future<EntitlementSnapshot?> load() async => _stored;

  @override
  Future<void> save(EntitlementSnapshot snapshot) async {
    _stored = snapshot;
  }

  @override
  Future<void> clear() async => _stored = null;
}

class _InMemoryFuelRepo implements FuelLogRepository {
  final List<FuelLog> _items = [];

  @override
  Future<List<FuelLog>> loadAll() async {
    final sorted = List<FuelLog>.from(_items)
      ..sort((a, b) => b.timestamp.compareTo(a.timestamp));
    return sorted;
  }

  @override
  Future<void> add(FuelLog log) async {
    _items.removeWhere((e) => e.id == log.id);
    _items.add(log);
  }

  @override
  Future<void> delete(String id) async {
    _items.removeWhere((e) => e.id == id);
  }

  @override
  Future<void> clear() async => _items.clear();
}

void main() {
  group('SharedPreferencesFuelLogRepository - Persistencia offline', () {
    test('Guarda y recarga registros FuelLog en SharedPreferences', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final repo = SharedPreferencesFuelLogRepository(prefs: prefs);

      final log1 = FuelLog(
        id: 'fuel_1',
        timestamp: DateTime(2026, 12, 10, 9, 0),
        odometerKm: 10000,
        volumeAmount: 2.5,
        volumeUnit: 'gal',
        totalCost: 39000,
        isFullTank: true,
        stationName: 'Terpel Centro',
        notes: 'Corriente',
      );
      final log2 = FuelLog(
        id: 'fuel_2',
        timestamp: DateTime(2026, 12, 15, 14, 30),
        odometerKm: 10300,
        volumeAmount: 2.4,
        volumeUnit: 'gal',
        totalCost: 37500,
        isFullTank: true,
        stationName: 'Primax Norte',
      );

      await repo.add(log1);
      await repo.add(log2);

      final reloadedRepo = SharedPreferencesFuelLogRepository(prefs: prefs);
      final loaded = await reloadedRepo.loadAll();

      expect(loaded.length, equals(2));
      // Ordenado del más reciente al más antiguo
      expect(loaded.first.id, equals('fuel_2'));
      expect(loaded.first.stationName, equals('Primax Norte'));
      expect(loaded.last.id, equals('fuel_1'));
      expect(loaded.last.notes, equals('Corriente'));
    });
  });

  group('FuelTrackerService - Consumo, Odómetro y Límites Gratis vs. Pro', () {
    late _InMemoryFuelRepo fuelRepo;
    late _InMemoryEntitlementRepo entitlementRepo;
    late EntitlementService entitlementService;
    late FuelTrackerService service;
    late DateTime now;

    setUp(() async {
      now = DateTime(2026, 12, 17, 20, 0);
      fuelRepo = _InMemoryFuelRepo();
      entitlementRepo = _InMemoryEntitlementRepo();
      entitlementService = EntitlementService(
        repository: entitlementRepo,
        clock: () => now,
      );
      await entitlementService.initialize();

      service = FuelTrackerService(
        repository: fuelRepo,
        entitlementService: entitlementService,
        clock: () => now,
      );
      await service.initialize();
    });

    tearDown(() {
      service.dispose();
      entitlementService.dispose();
    });

    test(
      'Calcula latestConsumption con dos tanqueos completos consecutivos y retorna null con 1 registro o último parcial',
      () async {
        // 1 solo registro -> null
        await service.addLog(
          FuelLog(
            id: 'f1',
            timestamp: now.subtract(const Duration(days: 5)),
            odometerKm: 5000,
            volumeAmount: 2.5,
            volumeUnit: 'gal',
            totalCost: 38000,
            isFullTank: true,
          ),
        );
        expect(service.latestConsumption, isNull);

        // 2º registro completo: +300 km con 2.5 gal -> 120.0 km/gal
        await service.addLog(
          FuelLog(
            id: 'f2',
            timestamp: now.subtract(const Duration(days: 2)),
            odometerKm: 5300,
            volumeAmount: 2.5,
            volumeUnit: 'gal',
            totalCost: 39000,
            isFullTank: true,
          ),
        );
        final consumption = service.latestConsumption;
        expect(consumption, isNotNull);
        expect(consumption!.value, closeTo(120.0, 0.01));
        expect(consumption.unitLabel, equals('km/gal'));
        expect(consumption.distanceKm, closeTo(300.0, 0.01));

        // 3er registro parcial -> latestConsumption debe ser null
        await service.addLog(
          FuelLog(
            id: 'f3',
            timestamp: now.subtract(const Duration(days: 1)),
            odometerKm: 5420,
            volumeAmount: 1.0,
            volumeUnit: 'gal',
            totalCost: 15500,
            isFullTank: false,
          ),
        );
        expect(service.latestConsumption, isNull);
      },
    );

    test(
      'Validación de odómetro menor al anterior bloquea por defecto y permite con allowOdometerReset: true',
      () async {
        await service.addLog(
          FuelLog(
            id: 'f1',
            timestamp: now.subtract(const Duration(days: 2)),
            odometerKm: 12000,
            volumeAmount: 2.0,
            volumeUnit: 'gal',
            totalCost: 32000,
            isFullTank: true,
          ),
        );

        final regressionLog = FuelLog(
          id: 'f2',
          timestamp: now,
          odometerKm: 150,
          volumeAmount: 2.0,
          volumeUnit: 'gal',
          totalCost: 32000,
          isFullTank: true,
        );

        await expectLater(
          service.addLog(regressionLog),
          throwsA(isA<OdometerRegressionException>()),
        );
        expect(service.totalLogsCount, equals(1));

        // Con confirmación explícita de reinicio de tablero -> permite guardar
        await service.addLog(regressionLog, allowOdometerReset: true);
        expect(service.totalLogsCount, equals(2));
        expect(service.latestOdometerKm, equals(150));
      },
    );

    test(
      'Plan Gratis permite historial ilimitado de tanqueadas sin ocultar registros antiguos',
      () async {
        // 6 registros recientes (últimos 10 días) + 2 antiguos (> 30 días) = 8 totales
        await service.addLog(
          FuelLog(
            id: 'old_1',
            timestamp: now.subtract(const Duration(days: 45)),
            odometerKm: 1000,
            volumeAmount: 2.0,
            totalCost: 30000,
          ),
        );
        await service.addLog(
          FuelLog(
            id: 'old_2',
            timestamp: now.subtract(const Duration(days: 35)),
            odometerKm: 1250,
            volumeAmount: 2.0,
            totalCost: 30000,
          ),
        );

        for (int i = 1; i <= 6; i++) {
          await service.addLog(
            FuelLog(
              id: 'recent_$i',
              timestamp: now.subtract(Duration(days: 7 - i)),
              odometerKm: 1500.0 + (i * 250.0),
              volumeAmount: 2.0,
              totalCost: 31000,
            ),
          );
        }

        // En plan Gratis: todos los registros son visibles sin límite artificial
        expect(service.hasUnlimitedHistory, isTrue);
        expect(service.totalLogsCount, equals(8));
        expect(service.visibleLogs.length, equals(8));
        expect(service.hiddenLogsCount, equals(0));
        expect(service.visibleLogs.first.id, equals('recent_6'));
        expect(service.visibleLogs.last.id, equals('old_1'));

        // En Trial y Pro se mantienen igualmente todos visibles
        await entitlementService.startTrial();
        expect(service.visibleLogs.length, equals(8));
        expect(service.hiddenLogsCount, equals(0));

        await entitlementService.grantPro();
        expect(service.visibleLogs.length, equals(8));
        expect(service.hiddenLogsCount, equals(0));
      },
    );
  });

  group('FuelTrackerScreen - Renderizado y Registro de Tanqueada', () {
    testWidgets(
      'Renderiza estado inicial, registra una tanqueada mediante formulario y actualiza el historial',
      (tester) async {
        tester.view.physicalSize = const Size(1080, 2400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final now = DateTime(2026, 12, 17, 20, 0);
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
        addTearDown(() {
          fuelService.dispose();
          entitlementService.dispose();
        });

        await tester.pumpWidget(
          MaterialApp(
            home: FuelTrackerScreen(fuelTrackerService: fuelService),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Combustible'), findsOneWidget);
        expect(find.text('Sin cálculo aún'), findsOneWidget);
        expect(
          find.text('Aún no tienes tanqueadas registradas'),
          findsOneWidget,
        );

        // Abrir formulario modal
        await tester.tap(find.text('Registrar tanqueada'));
        await tester.pumpAndSettle();

        // De entrada solo son visibles Costo total y Fecha; los detalles opcionales están colapsados
        expect(find.byKey(const Key('fuel_cost_field')), findsOneWidget);
        expect(
          find.byKey(const Key('fuel_date_picker_button')),
          findsOneWidget,
        );
        expect(find.byKey(const Key('fuel_odometer_field')), findsNothing);
        expect(find.byKey(const Key('fuel_volume_field')), findsNothing);

        await tester.enterText(
          find.byKey(const Key('fuel_cost_field')),
          '38500',
        );

        // Expandir "Más detalles (opcional)" para diligenciar odómetro, volumen y estación
        await tester.tap(find.byKey(const Key('fuel_more_details_tile')));
        await tester.pumpAndSettle();

        await tester.enterText(
          find.byKey(const Key('fuel_odometer_field')),
          '12450',
        );
        await tester.enterText(
          find.byKey(const Key('fuel_volume_field')),
          '2.5',
        );
        await tester.enterText(
          find.byKey(const Key('fuel_station_field')),
          'Terpel El Cable',
        );

        await tester.tap(find.text('Guardar tanqueada'));
        await tester.pumpAndSettle();

        expect(fuelService.totalLogsCount, equals(1));
        expect(find.text('Terpel El Cable'), findsOneWidget);
        expect(find.text('12450.0 km'), findsWidgets);
        expect(find.text('2.50 gal'), findsOneWidget);
        expect(find.text('38500 COP'), findsWidgets);
      },
    );

    testWidgets(
      'Permite guardar una tanqueada rápida solo con Costo total y Fecha sin exigir odómetro ni volumen',
      (tester) async {
        tester.view.physicalSize = const Size(1080, 2400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final now = DateTime.now();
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
        addTearDown(() {
          fuelService.dispose();
          entitlementService.dispose();
        });

        // Pre-cargar una tanqueada con odómetro para verificar que el registro rápido no lo borra ni dispara regresión
        await fuelService.addLog(
          FuelLog(
            id: 'f_prev',
            timestamp: now.subtract(const Duration(days: 2)),
            odometerKm: 8500,
            volumeAmount: 2.2,
            totalCost: 34000,
            isFullTank: true,
          ),
        );

        await tester.pumpWidget(
          MaterialApp(
            home: FuelTrackerScreen(fuelTrackerService: fuelService),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text('Registrar tanqueada'));
        await tester.pumpAndSettle();

        // Solo Costo total y Fecha visibles por defecto
        expect(find.byKey(const Key('fuel_cost_field')), findsOneWidget);
        expect(
          find.byKey(const Key('fuel_date_picker_button')),
          findsOneWidget,
        );
        expect(find.text('Más detalles (opcional)'), findsOneWidget);
        expect(find.byKey(const Key('fuel_odometer_field')), findsNothing);

        // Guardar únicamente con Costo total y Fecha (hoy por defecto)
        await tester.enterText(
          find.byKey(const Key('fuel_cost_field')),
          '25000',
        );
        await tester.tap(find.text('Guardar tanqueada'));
        await tester.pumpAndSettle();

        expect(fuelService.totalLogsCount, equals(2));
        final savedQuick = fuelService.allLogs.first;
        expect(savedQuick.totalCost, equals(25000.0));
        expect(savedQuick.odometerKm, equals(0.0));
        expect(savedQuick.volumeAmount, equals(0.0));
        // El último odómetro válido se conserva intacto en 8500 km
        expect(fuelService.latestOdometerKm, equals(8500.0));
        expect(find.text('25000 COP'), findsWidgets);
        expect(find.text('8500.0 km'), findsWidgets);
      },
    );

    testWidgets(
      'FuelTrackerScreen muestra odómetro en solo lectura (sin botón Editar) y navega a Motocicleta para editarlo',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        tester.view.physicalSize = const Size(1080, 2400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final now = DateTime(2026, 12, 17, 20, 0);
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
        addTearDown(() {
          fuelService.dispose();
          entitlementService.dispose();
        });

        await tester.pumpWidget(
          MaterialApp(
            home: FuelTrackerScreen(fuelTrackerService: fuelService),
          ),
        );
        await tester.pumpAndSettle();

        // Ya no existe botón "Editar" en Combustible (edición centralizada en Motocicleta)
        expect(find.byKey(const Key('fuel_edit_odometer_button')), findsNothing);
        expect(find.text('Editar'), findsNothing);
        expect(find.text('Motocicleta'), findsOneWidget);

        // Navegar a Motocicleta y editar odómetro desde allí sin bloqueo PRO
        await tester.tap(find.text('Motocicleta'));
        await tester.pumpAndSettle();

        final editBtn = find.byKey(
          const Key('motorcycle_edit_odometer_button'),
        );
        expect(editBtn, findsOneWidget);
        await tester.tap(editBtn);
        await tester.pumpAndSettle();

        expect(find.text('Ajustar odómetro real'), findsOneWidget);
        await tester.enterText(find.byType(TextField).last, '4321');
        await tester.tap(find.text('Guardar odómetro'));
        await tester.pumpAndSettle();

        expect(find.text('4321.0 km'), findsOneWidget);
      },
    );
  });
}
