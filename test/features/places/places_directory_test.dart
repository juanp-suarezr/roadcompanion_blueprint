import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'package:road_companion/app/theme/app_colors.dart';
import 'package:road_companion/core/network/estela_api_client.dart';
import 'package:road_companion/features/places/domain/services/divipola_service.dart';
import 'package:road_companion/features/places/domain/services/places_directory_service.dart';
import 'package:road_companion/features/places/presentation/screens/places_directory_screen.dart';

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

List<Map<String, dynamic>> _samplePlacesJson({bool includeDivipola = true}) => [
  {
    'id': 1,
    'slug': 'nitro-motos-la-46-medellin',
    'name': 'Nitro motos la 46 - Edward',
    'category': 'taller',
    'description':
        'Asesor: Edward · Mecánico especializado en la marca Royal Enfield',
    'address': null,
    'city': 'Medellín',
    'department': 'Antioquia',
    if (includeDivipola) 'department_code': '05',
    if (includeDivipola) 'municipality_code': '05001',
    'country_code': 'CO',
    'latitude': null,
    'longitude': null,
    'distance_km': null,
    'phone': '3046703327',
    'whatsapp': '573046703327',
    'website_url': null,
    'is_royal_enfield_specialist': true,
    'is_verified_ally': true,
    'ally_tier': 'community',
    'benefit_summary': null,
  },
  {
    'id': 2,
    'slug': 'wraptor-medellin',
    'name': 'Wraptor',
    'category': 'lavadero',
    'description': 'Asesor: Yuliana · Lavadero y detailing de motos.',
    'address': null,
    'city': 'Medellín',
    'department': 'Antioquia',
    if (includeDivipola) 'department_code': '05',
    if (includeDivipola) 'municipality_code': '05001',
    'country_code': 'CO',
    'latitude': null,
    'longitude': null,
    'distance_km': null,
    'phone': null,
    'whatsapp': null,
    'website_url': 'https://maps.app.goo.gl/H1DPA3BT7hp4bJ6N8',
    'is_royal_enfield_specialist': false,
    'is_verified_ally': true,
    'ally_tier': 'community',
    'benefit_summary': null,
  },
  {
    'id': 3,
    'slug': 'hotel-las-palmas-villa-de-leyva',
    'name': 'Hotel las palmas',
    'category': 'hotel',
    'description':
        'Muy cómodo, cerca a la plaza del pueblo, desayuno incluido, parqueadero',
    'address': null,
    'city': 'Villa de Leyva',
    'department': 'Boyacá',
    if (includeDivipola) 'department_code': '15',
    if (includeDivipola) 'municipality_code': '15407',
    'country_code': 'CO',
    'latitude': null,
    'longitude': null,
    'distance_km': null,
    'phone': '3229458514',
    'whatsapp': '573229458514',
    'website_url': null,
    'is_royal_enfield_specialist': false,
    'is_verified_ally': true,
    'ally_tier': 'community',
    'benefit_summary': null,
  },
];

List<Map<String, dynamic>> _sampleDepartmentsJson() => [
  {'code': '05', 'name': 'Antioquia', 'slug': 'antioquia', 'places_count': 2},
  {'code': '11', 'name': 'Bogotá, D.C.', 'slug': 'bogota-dc', 'places_count': 0},
  {'code': '15', 'name': 'Boyacá', 'slug': 'boyaca', 'places_count': 1},
];

List<Map<String, dynamic>> _sampleMunicipalitiesJson() => [
  {
    'code': '05001',
    'department_code': '05',
    'name': 'Medellín',
    'slug': 'medellin',
    'places_count': 2,
  },
  {
    'code': '05615',
    'department_code': '05',
    'name': 'Rionegro',
    'slug': 'rionegro',
    'places_count': 0,
  },
  {
    'code': '11001',
    'department_code': '11',
    'name': 'Bogotá, D.C.',
    'slug': 'bogota-dc',
    'places_count': 0,
  },
  {
    'code': '15407',
    'department_code': '15',
    'name': 'Villa de Leyva',
    'slug': 'villa-de-leyva',
    'places_count': 1,
  },
  {
    'code': '15001',
    'department_code': '15',
    'name': 'Tunja',
    'slug': 'tunja',
    'places_count': 0,
  },
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('DivipolaService & EstelaApiClient - Catálogo DIVIPOLA y caché offline', () {
    test('Consulta endpoints DIVIPOLA, guarda caché y sobrevive en modo offline', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      var online = true;
      final requestedUris = <Uri>[];

      final fakeClient = _FakeHttpClient((req) async {
        requestedUris.add(req.url);
        if (!online) throw const SocketException('Offline');
        if (req.url.path == '/api/divipola/departments') {
          return http.Response(
            jsonEncode({
              'ok': true,
              'count': 3,
              'departments': _sampleDepartmentsJson(),
            }),
            200,
          );
        }
        if (req.url.path == '/api/divipola/municipalities') {
          return http.Response(
            jsonEncode({
              'ok': true,
              'count': 5,
              'municipalities': _sampleMunicipalitiesJson(),
            }),
            200,
          );
        }
        return http.Response('{"ok":false}', 404);
      });

      final apiClient = EstelaApiClient(httpClient: fakeClient);
      final service = DivipolaService(apiClient: apiClient, prefs: prefs);
      addTearDown(service.dispose);

      await service.initialize();
      expect(service.isOfflineCache, isFalse);
      expect(service.departments.length, equals(3));
      expect(service.municipalities.length, equals(5));
      expect(
        service.municipalitiesFor('15').map((m) => m.name).toList(),
        equals(['Tunja', 'Villa de Leyva']),
      );
      expect(
        service.formatLocation(
          municipalityCode: '15407',
          departmentCode: '15',
        ),
        equals('Villa de Leyva, Boyacá'),
      );
      expect(
        service.formatLocation(
          municipalityCode: '11001',
          departmentCode: '11',
        ),
        equals('Bogotá, D.C.'),
      );

      // Recarga offline desde SharedPreferences
      online = false;
      final offlineService = DivipolaService(
        apiClient: EstelaApiClient(httpClient: fakeClient),
        prefs: prefs,
      );
      addTearDown(offlineService.dispose);

      await offlineService.initialize();
      expect(offlineService.isOfflineCache, isTrue);
      expect(offlineService.departments.length, equals(3));
      expect(offlineService.municipalitiesFor('05').length, equals(2));

      // Verificar parámetros opcionales de API (only_with_places y department_code)
      online = true;
      await apiClient.fetchDepartments(onlyWithPlaces: true);
      await apiClient.fetchMunicipalities(
        departmentCode: '05',
        onlyWithPlaces: true,
      );
      expect(
        requestedUris.any(
          (u) =>
              u.path == '/api/divipola/departments' &&
              u.queryParameters['only_with_places'] == '1',
        ),
        isTrue,
      );
      expect(
        requestedUris.any(
          (u) =>
              u.path == '/api/divipola/municipalities' &&
              u.queryParameters['department_code'] == '05' &&
              u.queryParameters['only_with_places'] == '1',
        ),
        isTrue,
      );
    });

    test('Respaldo local integrado funciona sin conexión ni caché previo', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final offlineClient = _FakeHttpClient(
        (_) async => throw const SocketException('Offline'),
      );

      final service = DivipolaService(
        apiClient: EstelaApiClient(httpClient: offlineClient),
        prefs: prefs,
      );
      addTearDown(service.dispose);

      await service.initialize();
      expect(service.departments.length, equals(33));
      expect(service.departmentNameFor('66'), equals('Risaralda'));
      expect(service.municipalityNameFor('66682'), equals('Santa Rosa de Cabal'));
      expect(service.municipalityNameFor('20710'), equals('San Alberto'));
    });
  });

  group('PlacesDirectoryService - API, caché offline y filtros en cascada', () {
    test('Consulta GET /api/places sin lat/lng, guarda caché offline y filtra en cascada DIVIPOLA', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      var online = true;
      Uri? lastPlacesUri;

      final fakeClient = _FakeHttpClient((req) async {
        if (!online) throw const SocketException('Offline');
        lastPlacesUri = req.url;
        expect(req.url.path, equals('/api/places'));
        expect(req.url.queryParameters.containsKey('lat'), isFalse);
        expect(req.url.queryParameters.containsKey('lng'), isFalse);
        return http.Response(
          jsonEncode({
            'ok': true,
            'count': 3,
            'cities': ['Medellín', 'Villa de Leyva'],
            'places': _samplePlacesJson(),
          }),
          200,
        );
      });

      final apiClient = EstelaApiClient(httpClient: fakeClient);
      final service = PlacesDirectoryService(
        apiClient: apiClient,
        prefs: prefs,
      );
      addTearDown(service.dispose);

      await service.initialize();
      expect(service.allPlaces.length, equals(3));
      expect(service.isOfflineCache, isFalse);
      expect(service.availableCities, equals(['Medellín', 'Villa de Leyva']));
      expect(service.allPlaces.first.departmentCode, equals('05'));
      expect(service.allPlaces.first.municipalityCode, equals('05001'));

      // Filtro en cascada por departamento DIVIPOLA ('05' Antioquia)
      service.setDepartmentFilter('05', departmentName: 'Antioquia');
      expect(service.filteredPlaces.length, equals(2));
      expect(service.selectedMunicipalityCode, isNull);

      // Seleccionar municipio + categoría
      service.setMunicipalityFilter(
        '05001',
        municipalityName: 'Medellín',
        departmentCode: '05',
      );
      service.setCategoryFilter('lavadero');
      expect(service.filteredPlaces.length, equals(1));
      expect(service.filteredPlaces.first.name, equals('Wraptor'));
      expect(service.filteredPlaces.first.hasMapUrl, isTrue);

      // Al cambiar de departamento, se reinicia el municipio seleccionado
      service.setDepartmentFilter('15', departmentName: 'Boyacá');
      expect(service.selectedMunicipalityCode, isNull);
      service.setCategoryFilter(null);
      expect(service.filteredPlaces.length, equals(1));
      expect(service.filteredPlaces.first.name, equals('Hotel las palmas'));

      // Retrocompatibilidad: filtro por ciudad (insensible a tildes)
      service.clearFilters();
      service.setCityFilter('Medellin');
      expect(service.filteredPlaces.length, equals(2));

      // Categoría 'grua' soportada aunque no tenga registros aún
      service.clearFilters();
      service.setCategoryFilter('grua');
      expect(service.filteredPlaces, isEmpty);

      // Búsqueda por texto libre
      service.clearFilters();
      service.setSearchQuery('parqueadero');
      expect(service.filteredPlaces.length, equals(1));
      expect(service.filteredPlaces.first.name, equals('Hotel las palmas'));

      // Verifica envío de department_code y municipality_code en EstelaApiClient.fetchPlaces
      await apiClient.fetchPlaces(
        departmentCode: '15',
        municipalityCode: '15407',
      );
      expect(lastPlacesUri?.queryParameters['department_code'], equals('15'));
      expect(
        lastPlacesUri?.queryParameters['municipality_code'],
        equals('15407'),
      );

      // Sin conexión: una nueva instancia recarga el caché desde SharedPreferences
      online = false;
      final offlineService = PlacesDirectoryService(
        apiClient: EstelaApiClient(httpClient: fakeClient),
        prefs: prefs,
      );
      addTearDown(offlineService.dispose);

      await offlineService.initialize();
      expect(offlineService.allPlaces.length, equals(3));
      expect(offlineService.isOfflineCache, isTrue);
      expect(
        offlineService.statusMessage,
        contains('directorio guardado localmente'),
      );
    });

    test('Retrocompatibilidad: filtra por DIVIPOLA incluso si caché legado no trae códigos', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();

      final fakeClient = _FakeHttpClient((_) async {
        return http.Response(
          jsonEncode({
            'ok': true,
            'count': 3,
            'places': _samplePlacesJson(includeDivipola: false),
          }),
          200,
        );
      });

      final service = PlacesDirectoryService(
        apiClient: EstelaApiClient(httpClient: fakeClient),
        prefs: prefs,
      );
      addTearDown(service.dispose);

      await service.initialize();
      service.setDepartmentFilter('15', departmentName: 'Boyacá');
      expect(service.filteredPlaces.length, equals(1));
      expect(service.filteredPlaces.first.name, equals('Hotel las palmas'));
    });
  });

  group('PlacesDirectoryScreen - UI, filtros en cascada y acciones rápidas', () {
    testWidgets(
      'Muestra Municipio, Departamento, filtra en cascada Departamento -> Municipio -> Categoría y dispara acciones',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        final launchedUrls = <String>[];

        final fakeClient = _FakeHttpClient((req) async {
          if (req.url.path == '/api/divipola/departments') {
            return http.Response(
              jsonEncode({
                'ok': true,
                'count': 3,
                'departments': _sampleDepartmentsJson(),
              }),
              200,
            );
          }
          if (req.url.path == '/api/divipola/municipalities') {
            return http.Response(
              jsonEncode({
                'ok': true,
                'count': 5,
                'municipalities': _sampleMunicipalitiesJson(),
              }),
              200,
            );
          }
          return http.Response(
            jsonEncode({
              'ok': true,
              'count': 3,
              'cities': ['Medellín', 'Villa de Leyva'],
              'places': _samplePlacesJson(),
            }),
            200,
          );
        });

        final apiClient = EstelaApiClient(httpClient: fakeClient);
        final service = PlacesDirectoryService(
          apiClient: apiClient,
          prefs: prefs,
        );
        final divipola = DivipolaService(
          apiClient: apiClient,
          prefs: prefs,
        );
        await Future.wait([service.initialize(), divipola.initialize()]);
        addTearDown(() {
          service.dispose();
          divipola.dispose();
        });

        await tester.pumpWidget(
          MaterialApp(
            home: PlacesDirectoryScreen(
              directoryService: service,
              divipolaService: divipola,
              urlOpener: (url) async {
                launchedUrls.add(url);
                return true;
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Directorio Motero'), findsOneWidget);
        expect(find.text('Nitro motos la 46 - Edward'), findsOneWidget);
        expect(find.text('Wraptor'), findsOneWidget);
        // Ubicación legible Municipio, Departamento
        expect(find.text('Medellín, Antioquia'), findsNWidgets(2));

        // 1) Probar acciones rápidas: Llamar, WhatsApp y Abrir mapa
        await tester.tap(find.text('Llamar').first);
        await tester.pumpAndSettle();
        expect(launchedUrls.last, equals('tel:3046703327'));

        await tester.tap(find.text('WhatsApp').first);
        await tester.pumpAndSettle();
        expect(launchedUrls.last, equals('https://wa.me/573046703327'));

        final abrirMapa = find.text('Abrir mapa');
        await tester.ensureVisible(abrirMapa);
        await tester.tap(abrirMapa);
        await tester.pumpAndSettle();
        expect(
          launchedUrls.last,
          equals('https://maps.app.goo.gl/H1DPA3BT7hp4bJ6N8'),
        );

        // 2) Cascada: seleccionar Departamento = Boyacá
        await tester.tap(find.byKey(const Key('places_department_dropdown')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Boyacá').last);
        await tester.pumpAndSettle();

        expect(find.text('Hotel las palmas'), findsOneWidget);
        expect(find.text('Villa de Leyva, Boyacá'), findsOneWidget);
        expect(find.text('Wraptor'), findsNothing);

        // Verificar que Municipio solo muestre municipios de Boyacá (no Medellín)
        await tester.tap(find.byKey(const Key('places_municipality_dropdown')));
        await tester.pumpAndSettle();
        expect(find.text('Villa de Leyva'), findsWidgets);
        expect(find.text('Medellín'), findsNothing);
        await tester.tap(find.text('Villa de Leyva').last);
        await tester.pumpAndSettle();
        expect(service.selectedMunicipalityCode, equals('15407'));
        expect(find.text('Hotel las palmas'), findsOneWidget);

        // 3) Al cambiar Departamento a Antioquia, se reinicia Municipio
        await tester.tap(find.byKey(const Key('places_department_dropdown')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Antioquia').last);
        await tester.pumpAndSettle();

        expect(service.selectedMunicipalityCode, isNull);
        expect(find.text('Nitro motos la 46 - Edward'), findsOneWidget);
        expect(find.text('Wraptor'), findsOneWidget);
        expect(find.text('Hotel las palmas'), findsNothing);

        // 4) Probar filtro Grúa (categoría soportada con estado vacío claro)
        final gruaChip = find.byKey(const ValueKey('places_cat_grua'));
        await tester.dragUntilVisible(
          gruaChip,
          find.byKey(const Key('places_category_list')),
          const Offset(-200, 0),
        );
        await tester.pumpAndSettle();
        await tester.tap(gruaChip);
        await tester.pumpAndSettle();
        expect(
          find.text('Aún no hay servicios de grúa registrados'),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'Pagina de 10 en 10, reinicia al filtrar y usa contraste oscuro en chips seleccionados',
      (tester) async {
        tester.view.physicalSize = const Size(1080, 2400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();

        final manyPlaces = List.generate(
          15,
          (i) => {
            'id': i + 1,
            'slug': 'taller-aliado-${i + 1}',
            'name': 'Taller Aliado #${i + 1}',
            'category': i < 12 ? 'taller' : 'hotel',
            'description': 'Servicio verificado #${i + 1}',
            'address': null,
            'city': 'Medellín',
            'department': 'Antioquia',
            'department_code': '05',
            'municipality_code': '05001',
            'country_code': 'CO',
            'latitude': null,
            'longitude': null,
            'distance_km': null,
            'phone': null,
            'whatsapp': null,
            'website_url': null,
            'is_royal_enfield_specialist': false,
            'is_verified_ally': true,
            'ally_tier': 'community',
            'benefit_summary': null,
          },
        );

        final fakeClient = _FakeHttpClient((req) async {
          if (req.url.path == '/api/divipola/departments') {
            return http.Response(
              jsonEncode({
                'ok': true,
                'count': 3,
                'departments': _sampleDepartmentsJson(),
              }),
              200,
            );
          }
          if (req.url.path == '/api/divipola/municipalities') {
            return http.Response(
              jsonEncode({
                'ok': true,
                'count': 5,
                'municipalities': _sampleMunicipalitiesJson(),
              }),
              200,
            );
          }
          return http.Response(
            jsonEncode({
              'ok': true,
              'count': 15,
              'cities': ['Medellín'],
              'places': manyPlaces,
            }),
            200,
          );
        });

        final apiClient = EstelaApiClient(httpClient: fakeClient);
        final service = PlacesDirectoryService(
          apiClient: apiClient,
          prefs: prefs,
        );
        final divipola = DivipolaService(apiClient: apiClient, prefs: prefs);
        await Future.wait([service.initialize(), divipola.initialize()]);
        addTearDown(() {
          service.dispose();
          divipola.dispose();
        });

        await tester.pumpWidget(
          MaterialApp(
            home: PlacesDirectoryScreen(
              directoryService: service,
              divipolaService: divipola,
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Muestra inicialmente 10 de 15 y el botón "Cargar más (5 restantes)"
        expect(
          find.text('RECOMENDACIONES ENTREMOTEROS · 10 de 15'),
          findsOneWidget,
        );
        expect(find.text('Taller Aliado #1'), findsOneWidget);
        expect(find.text('Taller Aliado #15'), findsNothing);

        // Verificar modo claro adaptativo y contraste blanco sobre fondo azul en chip activo "Todos"
        final scaffold = tester.widget<Scaffold>(find.byType(Scaffold));
        expect(scaffold.backgroundColor, equals(AppColors.lightBackground));
        final allChip = tester.widget<ChoiceChip>(
          find.byKey(const ValueKey('places_cat_all')),
        );
        expect(allChip.selected, isTrue);
        expect(allChip.checkmarkColor, equals(Colors.white));

        // Cargar la siguiente página
        final loadMoreBtn = find.byKey(const Key('places_load_more_button'));
        await tester.scrollUntilVisible(
          loadMoreBtn,
          400,
          scrollable: find.byType(Scrollable).last,
        );
        await tester.tap(loadMoreBtn);
        await tester.pumpAndSettle();

        expect(find.text('RECOMENDACIONES ENTREMOTEROS · 15'), findsOneWidget);
        expect(find.byKey(const Key('places_load_more_button')), findsNothing);

        // Al cambiar el filtro de categoría a "Talleres" (12 resultados), reinicia a página 1 (10 de 12)
        await tester.tap(find.byKey(const ValueKey('places_cat_taller')));
        await tester.pumpAndSettle();

        expect(
          find.text('RECOMENDACIONES ENTREMOTEROS · 10 de 12'),
          findsOneWidget,
        );
      },
    );
  });
}
