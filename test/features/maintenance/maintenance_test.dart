import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:road_companion/features/entitlements/domain/entities/entitlement_snapshot.dart';
import 'package:road_companion/features/entitlements/domain/repositories/entitlement_repository.dart';
import 'package:road_companion/features/entitlements/domain/services/entitlement_service.dart';
import 'package:road_companion/features/maintenance/domain/entities/maintenance_reminder.dart';
import 'package:road_companion/features/maintenance/domain/entities/moto_profile.dart';
import 'package:road_companion/features/maintenance/domain/repositories/maintenance_repository.dart';
import 'package:road_companion/features/maintenance/domain/services/maintenance_service.dart';
import 'package:road_companion/features/maintenance/infrastructure/repositories/shared_preferences_maintenance_repository.dart';
import 'package:road_companion/features/maintenance/presentation/screens/maintenance_screen.dart';
import 'package:road_companion/features/settings/presentation/motorcycle_screen.dart';

class _InMemoryEntitlementRepo implements EntitlementRepository {
  EntitlementSnapshot? _snapshot;
  @override
  Future<void> clear() async => _snapshot = null;
  @override
  Future<EntitlementSnapshot?> load() async => _snapshot;
  @override
  Future<void> save(EntitlementSnapshot snapshot) async => _snapshot = snapshot;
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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('SharedPreferencesMaintenanceRepository', () {
    test('Persiste y recarga MaintenanceReminder en rc_maintenance_reminders_v1', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final repo = SharedPreferencesMaintenanceRepository(prefs: prefs);

      final reminder = MaintenanceReminder(
        id: 'm_1',
        title: 'Cambio de aceite',
        category: MaintenanceReminder.categoryOil,
        triggerType: MaintenanceReminder.triggerBoth,
        lastServiceKm: 1500,
        intervalKm: 3000,
        nextDueKm: 4500,
        nextDueDate: DateTime(2027, 6, 15),
      );

      await repo.save(reminder);

      final reloaded = await SharedPreferencesMaintenanceRepository(
        prefs: prefs,
      ).loadAll();
      expect(reloaded.length, equals(1));
      expect(reloaded.first, equals(reminder));
    });
  });

  group('MaintenanceService - Límites Gratis vs. Pro y Estados', () {
    late DateTime now;
    late double currentOdometer;
    late EntitlementService entitlementService;
    late _InMemoryMaintenanceRepo repo;
    late MaintenanceService service;

    setUp(() async {
      now = DateTime(2026, 12, 19, 9, 0);
      currentOdometer = 1200.0;
      entitlementService = EntitlementService(
        repository: _InMemoryEntitlementRepo(),
        clock: () => now,
      );
      await entitlementService.initialize();

      repo = _InMemoryMaintenanceRepo();
      service = MaintenanceService(
        repository: repo,
        entitlementService: entitlementService,
        odometerProvider: () => currentOdometer,
        clock: () => now,
      );
      await service.initialize();
    });

    tearDown(() {
      service.dispose();
      entitlementService.dispose();
    });

    test(
      '1. Plan Gratis limita a máximo 2 recordatorios activos; Pro/Trial permite ilimitados',
      () async {
        await service.addTemplate(MaintenanceTemplate.service500Km);
        await service.addTemplate(MaintenanceTemplate.oilChange);
        expect(service.activeRemindersCount, equals(2));
        expect(service.canAddActiveReminder, isFalse);

        // El 3er recordatorio en Gratis lanza FreeMaintenanceLimitException
        await expectLater(
          service.addTemplate(MaintenanceTemplate.chainTension),
          throwsA(isA<FreeMaintenanceLimitException>()),
        );
        expect(service.activeRemindersCount, equals(2));

        // Activar Trial / Pro -> desbloquea recordatorios ilimitados
        await entitlementService.startTrial();
        expect(service.canAddActiveReminder, isTrue);

        await service.addTemplate(MaintenanceTemplate.chainTension);
        await service.addTemplate(MaintenanceTemplate.soat);
        expect(service.activeRemindersCount, equals(4));
      },
    );

    test(
      '2. Evalúa correctamente estados ok, upcoming (<= 250 km o <= 15 días) y overdue',
      () async {
        await entitlementService.grantPro();

        final okKm = MaintenanceReminder(
          id: 'r_ok',
          title: 'Aceite',
          category: MaintenanceReminder.categoryOil,
          triggerType: MaintenanceReminder.triggerKm,
          lastServiceKm: 1000,
          intervalKm: 3000,
          nextDueKm: 4000, // Faltan 2800 km -> ok
        );
        final upcomingKm = MaintenanceReminder(
          id: 'r_up_km',
          title: 'Cadena',
          category: MaintenanceReminder.categoryChain,
          triggerType: MaintenanceReminder.triggerKm,
          lastServiceKm: 400,
          intervalKm: 1000,
          nextDueKm: 1400, // Faltan 200 km (<= 250) -> upcoming
        );
        final overdueKm = MaintenanceReminder(
          id: 'r_over_km',
          title: 'Revisión 500 km',
          category: MaintenanceReminder.categoryService,
          triggerType: MaintenanceReminder.triggerKm,
          lastServiceKm: 0,
          intervalKm: 500,
          nextDueKm: 500, // Pasado por 700 km -> overdue
        );
        final upcomingDate = MaintenanceReminder(
          id: 'r_up_date',
          title: 'SOAT',
          category: MaintenanceReminder.categoryDocs,
          triggerType: MaintenanceReminder.triggerDate,
          nextDueDate: now.add(const Duration(days: 10)), // <= 15 días -> upcoming
        );
        final overdueDate = MaintenanceReminder(
          id: 'r_over_date',
          title: 'Tecnomecánica',
          category: MaintenanceReminder.categoryDocs,
          triggerType: MaintenanceReminder.triggerDate,
          nextDueDate: now.subtract(const Duration(days: 2)), // vencida -> overdue
        );

        expect(service.evaluate(okKm).status, equals(MaintenanceStatus.ok));
        expect(
          service.evaluate(upcomingKm).status,
          equals(MaintenanceStatus.upcoming),
        );
        expect(
          service.evaluate(overdueKm).status,
          equals(MaintenanceStatus.overdue),
        );
        expect(
          service.evaluate(upcomingDate).status,
          equals(MaintenanceStatus.upcoming),
        );
        expect(
          service.evaluate(overdueDate).status,
          equals(MaintenanceStatus.overdue),
        );

        // Completar el recordatorio vencido actualiza lastServiceKm y recalcula nextDueKm
        await service.addReminder(overdueKm);
        final updated = await service.completeReminder(overdueKm.id);
        expect(updated, isNotNull);
        expect(updated!.lastServiceKm, equals(1200.0));
        expect(updated.nextDueKm, equals(1700.0));
        expect(service.evaluate(updated).status, equals(MaintenanceStatus.ok));
      },
    );

    testWidgets(
      '3. MaintenanceScreen muestra odómetro estimado, atajos en 1 toque y banner Pro al tocar el límite Gratis',
      (tester) async {
        tester.view.physicalSize = const Size(1080, 2400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        await tester.pumpWidget(
          MaterialApp(home: MaintenanceScreen(maintenanceService: service)),
        );
        await tester.pumpAndSettle();

        expect(find.text('Mantenimiento'), findsOneWidget);
        expect(find.text('1200.0 km'), findsOneWidget);

        // En Mantenimiento tanto el odómetro como el perfil son solo lectura (sin botón Editar)
        expect(
          find.byKey(const Key('maintenance_edit_odometer_button')),
          findsNothing,
        );
        expect(find.text('Editar'), findsNothing);
        expect(find.text('Cambiar en Motocicleta'), findsOneWidget);

        // Agregar 2 plantillas: Revisión 500 km (1 toque) y SOAT (abre modal editable)
        await tester.tap(find.text('Revisión 500 km'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('SOAT'));
        await tester.pumpAndSettle();

        expect(find.text('Configurar SOAT'), findsOneWidget);
        await tester.tap(find.byKey(const Key('soat_save_button')));
        await tester.pumpAndSettle();

        expect(service.activeRemindersCount, equals(2));
        expect(
          find.textContaining(
            'Activa REstellar Pro para agregar mantenimientos ilimitados',
          ),
          findsOneWidget,
        );

        // Intentar un 3er recordatorio en Gratis mantiene límite en 2 y muestra banner Pro
        await tester.tap(find.text('Cadena (revisar/lubricar)'));
        await tester.pumpAndSettle();
        expect(service.activeRemindersCount, equals(2));
        expect(find.text('REstellar Pro'), findsOneWidget);
      },
    );

    test(
      '4. Persiste MotoProfile y aplica el salto exacto 500 km -> 5.000 km -> 10.000 km en preset Royal Enfield',
      () async {
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        double odo = 120.0;

        final reService = MaintenanceService(
          repository: _InMemoryMaintenanceRepo(),
          entitlementService: entitlementService,
          odometerProvider: () => odo,
          prefs: prefs,
          clock: () => now,
        );
        await reService.initialize();
        addTearDown(reService.dispose);

        await reService.updateMotoProfile(
          MotoProfile.royalEnfieldDefault(modelName: 'Meteor 350'),
        );

        // Recargar en una nueva instancia para verificar persistencia en rc_moto_profile_v1
        final reloaded = MaintenanceService(
          repository: _InMemoryMaintenanceRepo(),
          entitlementService: entitlementService,
          odometerProvider: () => odo,
          prefs: prefs,
          clock: () => now,
        );
        await reloaded.initialize();
        addTearDown(reloaded.dispose);
        expect(
          reloaded.motoProfile.brandPreset,
          equals(MotoBrandPreset.royalEnfield),
        );
        expect(reloaded.motoProfile.modelName, equals('Meteor 350'));
        expect(reloaded.motoProfile.firstServiceKm, equals(500.0));
        expect(reloaded.motoProfile.recurringServiceIntervalKm, equals(5000.0));
        expect(reloaded.motoProfile.chainIntervalKm, equals(500.0));

        // Crear plantilla de 1.ª revisión con odómetro en 120 km (< 500 km)
        final firstService = await reloaded.addTemplate(
          MaintenanceTemplate.service500Km,
        );
        expect(firstService.nextDueKm, equals(500.0));
        expect(firstService.nextOverrideDueKm, equals(5000.0));

        // Completar 1.ª revisión al llegar a 500 km -> salta exactamente a 5.000 km (no 5.500)
        odo = 500.0;
        final afterFirst = await reloaded.completeReminder(firstService.id);
        expect(afterFirst, isNotNull);
        expect(afterFirst!.lastServiceKm, equals(500.0));
        expect(afterFirst.nextDueKm, equals(5000.0));
        expect(afterFirst.intervalKm, equals(5000.0));
        expect(afterFirst.nextOverrideDueKm, isNull);

        // Completar revisión de 5.000 km -> programa la siguiente en 10.000 km
        odo = 5000.0;
        final afterSecond = await reloaded.completeReminder(firstService.id);
        expect(afterSecond, isNotNull);
        expect(afterSecond!.lastServiceKm, equals(5000.0));
        expect(afterSecond.nextDueKm, equals(10000.0));
      },
    );

    test(
      '5. Respeta intervalo independiente de cadena (500 km) y preset Otra moto con intervalos personalizados',
      () async {
        await entitlementService.grantPro();
        double odo = 1000.0;

        final customService = MaintenanceService(
          repository: _InMemoryMaintenanceRepo(),
          entitlementService: entitlementService,
          odometerProvider: () => odo,
          clock: () => now,
        );
        await customService.initialize();
        addTearDown(customService.dispose);

        await customService.updateMotoProfile(
          MotoProfile.generalDefault(modelName: 'Yamaha FZ 25').copyWith(
            recurringServiceIntervalKm: 2500.0,
            chainIntervalKm: 500.0,
          ),
        );

        final chain = await customService.addTemplate(
          MaintenanceTemplate.chainTension,
        );
        expect(chain.title, equals('Cadena (revisar/lubricar)'));
        expect(
          chain.notes,
          contains('Revisar y lubricar cada 500 km'),
        );
        expect(chain.intervalKm, equals(500.0));
        expect(chain.nextDueKm, equals(1500.0));

        odo = 1520.0;
        final completedChain = await customService.completeReminder(chain.id);
        expect(completedChain!.lastServiceKm, equals(1520.0));
        expect(completedChain.nextDueKm, equals(2020.0));

        final oil = await customService.addTemplate(
          MaintenanceTemplate.oilChange,
        );
        expect(oil.intervalKm, equals(2500.0));
        expect(oil.nextDueKm, equals(4020.0));
      },
    );

    testWidgets(
      '6. MotorcycleScreen centraliza Editar odómetro y edición de MotoProfile (Royal Enfield Meteor y Otra moto)',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        tester.view.physicalSize = const Size(1080, 2400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        await tester.pumpWidget(
          MaterialApp(home: MotorcycleScreen(maintenanceService: service)),
        );
        await tester.pumpAndSettle();

        expect(find.text('Motocicleta'), findsOneWidget);
        expect(find.text('ODÓMETRO ACTUAL'), findsOneWidget);

        // Botón Editar odómetro abre AdjustOdometerSheet
        final editOdoBtn = find.byKey(
          const Key('motorcycle_edit_odometer_button'),
        );
        expect(editOdoBtn, findsOneWidget);
        await tester.tap(editOdoBtn);
        await tester.pumpAndSettle();
        expect(find.text('Ajustar odómetro real'), findsOneWidget);
        Navigator.of(tester.element(find.text('Ajustar odómetro real'))).pop();
        await tester.pumpAndSettle();

        // Seleccionar preset Royal Enfield Meteor muestra resumen 500 -> 5000 km
        expect(find.text('Royal Enfield Meteor'), findsOneWidget);
        await tester.tap(find.byKey(const Key('preset_royal_enfield')));
        await tester.pumpAndSettle();
        expect(
          find.textContaining('1.ª revisión: 500 km → cada 5000 km'),
          findsOneWidget,
        );

        // Cambiar a "Otra moto" expande campos parametrizables y persiste el perfil
        await tester.tap(find.byKey(const Key('preset_other_moto')));
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('moto_profile_recurring_field')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('moto_profile_chain_field')),
          findsOneWidget,
        );

        await tester.enterText(
          find.byKey(const Key('moto_profile_model_field')),
          'Yamaha MT-03',
        );
        await tester.enterText(
          find.byKey(const Key('moto_profile_recurring_field')),
          '3500',
        );
        await tester.enterText(
          find.byKey(const Key('moto_profile_chain_field')),
          '600',
        );
        await tester.tap(
          find.byKey(const Key('motorcycle_save_profile_button')),
        );
        await tester.pumpAndSettle();

        expect(service.motoProfile.brandPreset, equals(MotoBrandPreset.other));
        expect(service.motoProfile.modelName, equals('Yamaha MT-03'));
        expect(service.motoProfile.recurringServiceIntervalKm, equals(3500.0));
        expect(service.motoProfile.chainIntervalKm, equals(600.0));
      },
    );

    test('7. Valida formato de placa colombiana (moto ABC12D y vehículo ABC123)', () {
      expect(MotoProfile.isValidPlate('ABC12D'), isTrue);
      expect(MotoProfile.isValidPlate('xyz-99a'), isTrue);
      expect(MotoProfile.isValidPlate('ABC123'), isTrue);
      expect(MotoProfile.isValidPlate('abc 123'), isTrue);

      expect(MotoProfile.isValidPlate('AB1234'), isFalse);
      expect(MotoProfile.isValidPlate('123456'), isFalse);
      expect(MotoProfile.isValidPlate('ABC12'), isFalse);
      expect(MotoProfile.isValidPlate('ABCD12'), isFalse);
      expect(MotoProfile.isValidPlate(''), isFalse);
      expect(MotoProfile.isValidPlate(null), isFalse);
    });

    testWidgets(
      '8. Modal SOAT editable valida placa, recalcula vencimiento y RUNT/SIMIT copian placa y abren URL oficial',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        tester.view.physicalSize = const Size(1080, 2400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        String? copiedClipboard;
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, (call) async {
              if (call.method == 'Clipboard.setData') {
                final args = call.arguments as Map<dynamic, dynamic>?;
                copiedClipboard = args?['text'] as String?;
                return null;
              }
              return null;
            });
        addTearDown(() {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(SystemChannels.platform, null);
        });

        final openedUrls = <String>[];

        await tester.pumpWidget(
          MaterialApp(
            home: MaintenanceScreen(
              maintenanceService: service,
              urlOpener: (url) async {
                openedUrls.add(url);
                return true;
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Abrir modal de SOAT desde el atajo rápido
        await tester.tap(find.text('SOAT'));
        await tester.pumpAndSettle();

        expect(find.text('Configurar SOAT'), findsOneWidget);
        expect(find.byKey(const Key('soat_mode_purchase')), findsOneWidget);
        expect(find.byKey(const Key('soat_mode_expiry')), findsOneWidget);
        expect(
          find.byKey(const Key('soat_recalculated_summary')),
          findsOneWidget,
        );

        // Validar rechazo de placa con formato inválido
        await tester.enterText(
          find.byKey(const Key('soat_plate_field')),
          '12345',
        );
        await tester.tap(find.byKey(const Key('soat_save_button')));
        await tester.pumpAndSettle();
        expect(
          find.textContaining('Formato de placa inválido'),
          findsOneWidget,
        );
        expect(service.activeRemindersCount, equals(0));

        // Ingresar placa válida de moto, alternar a fecha de vencimiento y guardar
        await tester.enterText(
          find.byKey(const Key('soat_plate_field')),
          'abc12d',
        );
        await tester.tap(find.byKey(const Key('soat_mode_expiry')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('soat_save_button')));
        await tester.pumpAndSettle();

        expect(service.activeRemindersCount, equals(1));
        final savedSoat = service.reminders.first;
        expect(savedSoat.title, equals('SOAT'));
        expect(savedSoat.plate, equals('ABC12D'));
        expect(service.motoProfile.plate, equals('ABC12D'));
        expect(
          find.byKey(const Key('maintenance_active_plate_badge')),
          findsOneWidget,
        );

        // Editar el recordatorio existente sin duplicarlo
        await tester.tap(find.byKey(ValueKey('edit_reminder_${savedSoat.id}')));
        await tester.pumpAndSettle();
        expect(find.text('Editar recordatorio de SOAT'), findsOneWidget);
        await tester.enterText(
          find.byKey(const Key('soat_plate_field')),
          'XYZ987',
        );
        await tester.tap(find.byKey(const Key('soat_save_button')));
        await tester.pumpAndSettle();

        expect(service.activeRemindersCount, equals(1));
        expect(service.reminders.first.plate, equals('XYZ987'));
        expect(service.motoProfile.plate, equals('XYZ987'));

        // Probar accesos rápidos RUNT y SIMIT: copian placa y abren URL oficial
        await tester.tap(find.byKey(const Key('maintenance_runt_button')));
        await tester.pumpAndSettle();
        expect(copiedClipboard, equals('XYZ987'));
        expect(openedUrls, contains(MaintenanceScreen.runtUrl));

        copiedClipboard = null;
        await tester.tap(find.byKey(const Key('maintenance_simit_button')));
        await tester.pumpAndSettle();
        expect(copiedClipboard, equals('XYZ987'));
        expect(openedUrls, contains(MaintenanceScreen.simitUrl));
      },
    );
  });
}
