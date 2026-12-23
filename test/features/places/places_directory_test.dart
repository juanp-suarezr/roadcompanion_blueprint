import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'package:road_companion/core/network/estela_api_client.dart';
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

List<Map<String, dynamic>> _samplePlacesJson() => [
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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('PlacesDirectoryService - API, caché offline y filtros', () {
    test('Consulta GET /api/places sin lat/lng, guarda caché offline y filtra por ciudad/categoría/q', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      var online = true;

      final fakeClient = _FakeHttpClient((req) async {
        if (!online) throw const SocketException('Offline');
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

      final service = PlacesDirectoryService(
        apiClient: EstelaApiClient(httpClient: fakeClient),
        prefs: prefs,
      );
      addTearDown(service.dispose);

      await service.initialize();
      expect(service.allPlaces.length, equals(3));
      expect(service.isOfflineCache, isFalse);
      expect(service.availableCities, equals(['Medellín', 'Villa de Leyva']));

      // Filtro por ciudad (insensible a tildes)
      service.setCityFilter('Medellin');
      expect(service.filteredPlaces.length, equals(2));

      // Filtro adicional por categoría 'lavadero'
      service.setCategoryFilter('lavadero');
      expect(service.filteredPlaces.length, equals(1));
      expect(service.filteredPlaces.first.name, equals('Wraptor'));
      expect(service.filteredPlaces.first.hasMapUrl, isTrue);

      // Categoría 'grua' soportada aunque no tenga registros aún
      service.clearFilters();
      service.setCategoryFilter('grua');
      expect(service.filteredPlaces, isEmpty);

      // Búsqueda por texto libre
      service.clearFilters();
      service.setSearchQuery('parqueadero');
      expect(service.filteredPlaces.length, equals(1));
      expect(service.filteredPlaces.first.name, equals('Hotel las palmas'));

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
  });

  group('PlacesDirectoryScreen - UI, filtros y acciones rápidas', () {
    testWidgets(
      'Muestra negocios, filtra por Grúa/búsqueda y dispara Llamar, WhatsApp y Abrir mapa',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        final launchedUrls = <String>[];

        final fakeClient = _FakeHttpClient((_) async {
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

        final service = PlacesDirectoryService(
          apiClient: EstelaApiClient(httpClient: fakeClient),
          prefs: prefs,
        );
        await service.initialize();
        addTearDown(service.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: PlacesDirectoryScreen(
              directoryService: service,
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

        // Probar acciones rápidas: Llamar y WhatsApp del primer negocio
        await tester.tap(find.text('Llamar').first);
        await tester.pumpAndSettle();
        expect(launchedUrls.last, equals('tel:3046703327'));

        await tester.tap(find.text('WhatsApp').first);
        await tester.pumpAndSettle();
        expect(launchedUrls.last, equals('https://wa.me/573046703327'));

        // Probar acción Abrir mapa en Wraptor
        final abrirMapa = find.text('Abrir mapa');
        await tester.ensureVisible(abrirMapa);
        await tester.tap(abrirMapa);
        await tester.pumpAndSettle();
        expect(
          launchedUrls.last,
          equals('https://maps.app.goo.gl/H1DPA3BT7hp4bJ6N8'),
        );

        // Probar filtro Grúa (categoría soportada con estado vacío claro)
        await tester.tap(find.byKey(const ValueKey('places_cat_grua')));
        await tester.pumpAndSettle();
        expect(
          find.text('Aún no hay servicios de grúa registrados'),
          findsOneWidget,
        );
      },
    );
  });
}
