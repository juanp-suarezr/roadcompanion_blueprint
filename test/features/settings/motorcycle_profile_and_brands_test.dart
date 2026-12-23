import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'package:road_companion/app/state/app_settings_service.dart';
import 'package:road_companion/app/state/app_settings_state.dart';
import 'package:road_companion/core/network/estela_api_client.dart';
import 'package:road_companion/features/entitlements/domain/entities/entitlement_snapshot.dart';
import 'package:road_companion/features/entitlements/domain/repositories/entitlement_repository.dart';
import 'package:road_companion/features/entitlements/domain/services/entitlement_service.dart';
import 'package:road_companion/features/maintenance/domain/entities/maintenance_reminder.dart';
import 'package:road_companion/features/maintenance/domain/entities/moto_profile.dart';
import 'package:road_companion/features/maintenance/domain/repositories/maintenance_repository.dart';
import 'package:road_companion/features/maintenance/domain/services/maintenance_service.dart';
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
    _items.removeWhere((e) => e.id == reminder.id);
    _items.add(reminder);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('MotoProfile y AppSettings - Migración compatible hacia atrás', () {
    test('MotoProfile.fromJson tolera JSON legado sin brand/color/modelYear y persiste campos nuevos', () {
      final legacy = MotoProfile.fromJson({
        'brandPreset': 'royal_enfield',
        'modelName': 'Meteor 350',
        'hasFirstService': true,
        'firstServiceKm': 500,
        'recurringServiceIntervalKm': 5000,
        'chainIntervalKm': 500,
      });

      expect(legacy.brand, equals('Royal Enfield'));
      expect(legacy.modelName, equals('Meteor 350'));
      expect(legacy.color, isNull);
      expect(legacy.modelYear, isNull);

      final updated = legacy.copyWith(
        brand: 'Royal Enfield',
        color: 'Stellar Blue',
        modelYear: 2027,
      );
      final restored = MotoProfile.fromJson(updated.toJson());
      expect(restored, equals(updated));
      expect(restored.color, equals('Stellar Blue'));
      expect(restored.modelYear, equals(2027));
    });

    test('AppSettingsService conserva compatibilidad con preferencias antiguas y guarda color y año', () async {
      SharedPreferences.setMockInitialValues({
        'rc_moto_brand': 'Royal Enfield',
        'rc_moto_model': 'Meteor 350',
        'rc_moto_custom_name': 'StormBlue',
      });
      final prefs = await SharedPreferences.getInstance();
      final state = AppSettingsState(AppSettingsService(prefs));

      expect(state.motorcycleBrand, equals('Royal Enfield'));
      expect(state.motorcycleColor, isNull);
      expect(state.motorcycleYear, isNull);

      state.updateMotorcycleProfile(
        brand: 'Royal Enfield',
        model: 'Meteor 350',
        customName: 'StormBlue',
        color: 'Stellar Blue',
        modelYear: 2027,
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));

      final reloaded = AppSettingsState(AppSettingsService(prefs));
      expect(reloaded.motorcycleColor, equals('Stellar Blue'));
      expect(reloaded.motorcycleYear, equals(2027));
    });
  });

  group('MotorcycleBrandsService - Caché offline y registro de nueva marca', () {
    test('Carga marcas semilla sin internet, fusiona GET /api/brands y registra marca nueva en POST /api/brands', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      var online = true;
      String? postedBrandName;

      final fakeClient = _FakeHttpClient((req) async {
        if (!online) throw const SocketException('Offline');
        if (req.method == 'GET' && req.url.path == '/api/brands') {
          return http.Response(
            jsonEncode({
              'ok': true,
              'count': 2,
              'brands': [
                {
                  'id': 1,
                  'name': 'Royal Enfield',
                  'slug': 'royal-enfield',
                  'is_verified': true,
                },
                {
                  'id': 23,
                  'name': 'Voge',
                  'slug': 'voge',
                  'is_verified': false,
                },
              ],
            }),
            200,
          );
        }
        if (req.method == 'POST' && req.url.path == '/api/brands') {
          final body = jsonDecode((req as http.Request).body) as Map<String, dynamic>;
          postedBrandName = body['name'] as String?;
          return http.Response(
            jsonEncode({
              'ok': true,
              'created': true,
              'brand': {
                'id': 24,
                'name': 'Zontes',
                'slug': 'zontes',
                'is_verified': false,
              },
            }),
            201,
          );
        }
        return http.Response('{"ok":false}', 404);
      });

      final service = MotorcycleBrandsService(
        apiClient: EstelaApiClient(httpClient: fakeClient),
        prefs: prefs,
      );
      addTearDown(service.dispose);

      // Inicializa con red -> fusiona las 22 marcas semilla + "Voge" del servidor
      await service.initialize();
      expect(service.brandNames, contains('Royal Enfield'));
      expect(service.brandNames, contains('CFMOTO'));
      expect(service.brandNames, contains('Voge'));

      // Registrar "zontes" -> normaliza, envía POST /api/brands y guarda en caché
      final saved = await service.registerCustomBrand('  zontes  ');
      expect(saved, equals('Zontes'));
      expect(postedBrandName, equals('Zontes'));
      expect(service.brandNames, contains('Zontes'));

      // Sin conexión: nueva instancia conserva tanto "Voge" como "Zontes" desde caché local
      online = false;
      final offlineService = MotorcycleBrandsService(
        apiClient: EstelaApiClient(httpClient: fakeClient),
        prefs: prefs,
      );
      addTearDown(offlineService.dispose);
      await offlineService.initialize();
      expect(offlineService.brandNames, contains('Voge'));
      expect(offlineService.brandNames, contains('Zontes'));

      // Incluso sin internet permite agregar una marca nueva localmente
      final offlineCustom = await offlineService.registerCustomBrand(
        'moto morini',
      );
      expect(offlineCustom, equals('Moto Morini'));
      expect(offlineService.brandNames, contains('Moto Morini'));
    });
  });

  group('MotorcycleScreen - Flujo completo ficha con Otra marca..., Color y Año', () {
    testWidgets(
      'Permite elegir Otra marca..., registrar marca nueva y guardar Modelo, Color y Año',
      (tester) async {
        SharedPreferences.setMockInitialValues({
          'rc_moto_brand': 'Royal Enfield',
          'rc_moto_model': 'Meteor 350',
          'rc_moto_custom_name': 'StormBlue',
        });
        final prefs = await SharedPreferences.getInstance();
        final settings = AppSettingsState(AppSettingsService(prefs));

        tester.view.physicalSize = const Size(1080, 2400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final entitlement = EntitlementService(
          repository: _InMemoryEntitlementRepo(),
        );
        await entitlement.initialize();
        final maintenance = MaintenanceService(
          repository: _InMemoryMaintenanceRepo(),
          entitlementService: entitlement,
          odometerProvider: () => 1200.0,
          prefs: prefs,
        );
        await maintenance.initialize();

        var postBrandCalled = false;
        final fakeClient = _FakeHttpClient((req) async {
          if (req.method == 'GET' && req.url.path == '/api/brands') {
            return http.Response(
              jsonEncode({'ok': true, 'count': 0, 'brands': []}),
              200,
            );
          }
          if (req.method == 'POST' && req.url.path == '/api/brands') {
            postBrandCalled = true;
            return http.Response(
              jsonEncode({
                'ok': true,
                'created': true,
                'brand': {
                  'id': 30,
                  'name': 'Zontes',
                  'slug': 'zontes',
                  'is_verified': false,
                },
              }),
              201,
            );
          }
          return http.Response('{"ok":false}', 404);
        });

        final brandsService = MotorcycleBrandsService(
          apiClient: EstelaApiClient(httpClient: fakeClient),
          prefs: prefs,
        );
        await brandsService.initialize(refreshFromNetwork: false);
        addTearDown(() {
          brandsService.dispose();
          maintenance.dispose();
          entitlement.dispose();
        });

        await tester.pumpWidget(
          AppSettingsScope(
            settings: settings,
            child: MaterialApp(
              home: MotorcycleScreen(
                maintenanceService: maintenance,
                brandsService: brandsService,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Abrir dropdown de Marca y elegir "Otra marca..."
        await tester.tap(find.byKey(const Key('motorcycle_brand_dropdown')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Otra marca...').last);
        await tester.pumpAndSettle();

        // Aparece el campo de texto libre para la nueva marca
        final customBrandField = find.byKey(
          const Key('motorcycle_custom_brand_field'),
        );
        expect(customBrandField, findsOneWidget);

        await tester.enterText(customBrandField, 'zontes');
        await tester.enterText(
          find.byKey(const Key('motorcycle_model_field')),
          '350T',
        );
        await tester.enterText(
          find.byKey(const Key('motorcycle_color_field')),
          'Stellar Blue',
        );
        await tester.enterText(
          find.byKey(const Key('motorcycle_year_field')),
          '2027',
        );

        await tester.tap(
          find.byKey(const Key('motorcycle_save_identity_button')),
        );
        await tester.pumpAndSettle();

        expect(postBrandCalled, isTrue);
        expect(brandsService.brandNames, contains('Zontes'));
        expect(settings.motorcycleBrand, equals('Zontes'));
        expect(settings.motorcycleModel, equals('350T'));
        expect(settings.motorcycleColor, equals('Stellar Blue'));
        expect(settings.motorcycleYear, equals(2027));
        expect(maintenance.motoProfile.brand, equals('Zontes'));
        expect(maintenance.motoProfile.color, equals('Stellar Blue'));
        expect(maintenance.motoProfile.modelYear, equals(2027));
      },
    );
  });
}
