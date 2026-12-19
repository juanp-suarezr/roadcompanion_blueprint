import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:road_companion/domain/entities/coordinates.dart';
import 'package:road_companion/features/navigation/infrastructure/services/nominatim_geocoding_service.dart';

void main() {
  group('NominatimGeocodingService - Pruebas de Geocodificación y Búsqueda', () {
    test(
      '1. Retorna lista de destinos estructurada ante respuesta HTTP 200 válida',
      () async {
        final mockClient = MockClient((request) async {
          expect(request.url.host, equals('nominatim.openstreetmap.org'));
          expect(request.url.path, equals('/search'));
          expect(request.headers['User-Agent'], contains('REstelar'));

          final sampleJson = jsonEncode([
            {
              'place_id': 12345,
              'name': 'Catedral Basílica de Manizales',
              'display_name':
                  'Catedral Basílica de Manizales, Carrera 22, Manizales, Caldas, Colombia',
              'lat': '5.06889',
              'lon': '-75.51738',
              'type': 'place_of_worship',
            },
            {
              'place_id': 67890,
              'name': 'Nevado del Ruiz',
              'display_name': 'Nevado del Ruiz, Villamaría, Caldas, Colombia',
              'lat': '4.89528',
              'lon': '-75.32222',
              'type': 'volcano',
            },
          ]);

          return http.Response(
            sampleJson,
            200,
            headers: {'content-type': 'application/json'},
          );
        });

        final service = NominatimGeocodingService(client: mockClient);
        final results = await service.search('Manizales');

        expect(results.length, equals(2));
        expect(results.first.title, equals('Catedral Basílica de Manizales'));
        expect(results.first.coordinates.latitude, closeTo(5.06889, 0.0001));
        expect(results.first.coordinates.longitude, closeTo(-75.51738, 0.0001));
        expect(results.first.category, equals('place_of_worship'));

        expect(results.last.title, equals('Nevado del Ruiz'));
      },
    );

    test(
      '2. Retorna lista vacía si la consulta es menor a 2 caracteres o vacía',
      () async {
        final service = NominatimGeocodingService(
          client: MockClient((_) async => http.Response('[]', 200)),
        );
        expect(await service.search(''), isEmpty);
        expect(await service.search(' '), isEmpty);
        expect(await service.search('a'), isEmpty);
      },
    );

    test(
      '3. Lanza excepción explicativa ante error del servidor (HTTP 500)',
      () async {
        final mockClient = MockClient(
          (_) async => http.Response('Internal Server Error', 500),
        );
        final service = NominatimGeocodingService(client: mockClient);

        expect(() => service.search('Bogotá'), throwsException);
      },
    );

    test('4. Realiza geocodificación inversa con éxito', () async {
      final mockClient = MockClient((request) async {
        expect(request.url.path, equals('/reverse'));
        final sampleJson = jsonEncode({
          'place_id': 999,
          'name': 'Plaza de Bolívar',
          'display_name': 'Plaza de Bolívar, Manizales, Caldas, Colombia',
          'type': 'plaza',
        });
        return http.Response(sampleJson, 200);
      });

      final service = NominatimGeocodingService(client: mockClient);
      final dest = await service.reverseGeocode(Coordinates(5.068, -75.517));

      expect(dest, isNotNull);
      expect(dest!.title, equals('Plaza de Bolívar'));
    });

    test(
      '5. Envía parámetro limit configurable (default 10) y viewbox con bounded=0',
      () async {
        final capturedUris = <Uri>[];
        final mockClient = MockClient((request) async {
          capturedUris.add(request.url);
          return http.Response(
            '[]',
            200,
            headers: {'content-type': 'application/json'},
          );
        });

        final service = NominatimGeocodingService(client: mockClient);
        await service.search(
          'Gasolinera',
          proximityHint: Coordinates(5.068, -75.517),
          limit: 10,
        );

        final nominatimUri = capturedUris.firstWhere(
          (u) => u.host == 'nominatim.openstreetmap.org',
        );

        expect(nominatimUri.queryParameters['limit'], equals('10'));
        expect(nominatimUri.queryParameters['bounded'], equals('0'));
        expect(nominatimUri.queryParameters['viewbox'], isNotNull);
      },
    );

    test(
      '6. Procesa hasta 10 resultados devueltos por el proveedor sin truncar a 2',
      () async {
        final tenResults = List.generate(
          10,
          (i) => {
            'place_id': i + 1,
            'name': 'Punto $i',
            'display_name': 'Punto $i, Vía $i, Manizales, Caldas, Colombia',
            'lat': '${5.0 + (i * 0.01)}',
            'lon': '-75.5',
            'type': 'attraction',
          },
        );

        final mockClient = MockClient((request) async {
          return http.Response(
            jsonEncode(tenResults),
            200,
            headers: {'content-type': 'application/json'},
          );
        });

        final service = NominatimGeocodingService(client: mockClient);
        final results = await service.search('Punto', limit: 10);

        expect(results.length, equals(10));
        expect(results.first.title, equals('Punto 0'));
        expect(results.last.title, equals('Punto 9'));
      },
    );

    test(
      '7. Extrae municipio y departamento a partir de address details estructurado',
      () async {
        final sampleItem = [
          {
            'place_id': 777,
            'name': 'Mirador de Chipre',
            'display_name':
                'Mirador de Chipre, Carrera 15, Manizales, Caldas, 170001, Colombia',
            'lat': '5.071',
            'lon': '-75.524',
            'type': 'viewpoint',
            'address': {
              'road': 'Carrera 15',
              'city': 'Manizales',
              'state': 'Caldas',
              'country': 'Colombia',
            },
          },
        ];

        final mockClient = MockClient((request) async {
          return http.Response(
            jsonEncode(sampleItem),
            200,
            headers: {'content-type': 'application/json'},
          );
        });

        final service = NominatimGeocodingService(client: mockClient);
        final results = await service.search('Chipre');

        expect(results.length, equals(1));
        expect(results.first.title, equals('Mirador de Chipre'));
        expect(results.first.subtitle, equals('Carrera 15, Manizales, Caldas'));
      },
    );

    test(
      '8. Buscar gasolineras con GPS en Pereira utiliza amenity=fuel, viewbox y bounded=1',
      () async {
        final pereiraGps = Coordinates(4.8133, -75.6961);
        late Uri capturedUri;

        final mockStations = [
          {
            'place_id': 101,
            'name': 'EDS El Viaducto',
            'display_name':
                'EDS El Viaducto, Dosquebradas, Risaralda, Colombia',
            'lat': '4.8259',
            'lon': '-75.6852',
            'type': 'fuel',
            'address': {
              'road': 'Avenida del Ferrocarril',
              'city': 'Pereira',
              'state': 'Risaralda',
            },
          },
          {
            'place_id': 102,
            'name': 'Econogas Pereira',
            'display_name':
                'Econogas Pereira, Calle 14, Pereira, Risaralda, Colombia',
            'lat': '4.8017',
            'lon': '-75.6927',
            'type': 'fuel',
            'address': {
              'road': 'Calle 14',
              'city': 'Pereira',
              'state': 'Risaralda',
            },
          },
        ];

        final mockClient = MockClient((request) async {
          capturedUri = request.url;
          expect(request.url.queryParameters['amenity'], equals('fuel'));
          expect(request.url.queryParameters['bounded'], equals('1'));
          expect(request.url.queryParameters['viewbox'], isNotNull);

          return http.Response(
            jsonEncode(mockStations),
            200,
            headers: {'content-type': 'application/json'},
          );
        });

        final service = NominatimGeocodingService(client: mockClient);
        final results = await service.searchNearbyCategory(
          category: 'fuel',
          center: pereiraGps,
          limit: 10,
        );

        expect(results.length, equals(2));
        expect(results.any((d) => d.title.contains('El Viaducto')), isTrue);
        expect(results.any((d) => d.title.contains('Econogas')), isTrue);
        expect(capturedUri.queryParameters['bounded'], equals('1'));
      },
    );

    test(
      '9. Rechaza resultados de otros países en una búsqueda local de gasolineras',
      () async {
        final pereiraGps = Coordinates(4.8133, -75.6961);

        // Simula que Nominatim devolvió por error un resultado distante de España
        final mixedResults = [
          {
            'place_id': 888,
            'name': 'Gasolinera Barajas Madrid',
            'display_name': 'Gasolinera Barajas, Madrid, España',
            'lat': '40.4168',
            'lon': '-3.7038', // Coordenadas en España (~8000 km de Pereira)
            'type': 'fuel',
          },
          {
            'place_id': 999,
            'name': 'Terpel Centro Pereira',
            'display_name':
                'Terpel Centro, Carrera 8, Pereira, Risaralda, Colombia',
            'lat': '4.8140',
            'lon': '-75.6950', // Local en Pereira
            'type': 'fuel',
            'address': {
              'road': 'Carrera 8',
              'city': 'Pereira',
              'state': 'Risaralda',
            },
          },
        ];

        final mockClient = MockClient((request) async {
          return http.Response(
            jsonEncode(mixedResults),
            200,
            headers: {'content-type': 'application/json'},
          );
        });

        final service = NominatimGeocodingService(client: mockClient);
        final results = await service.searchNearbyCategory(
          category: 'fuel',
          center: pereiraGps,
        );

        // El resultado de España debe ser descartado estrictamente por el filtro geodésico
        expect(results.length, equals(1));
        expect(results.first.title, equals('Terpel Centro Pereira'));
        expect(results.any((d) => d.title.contains('Madrid')), isFalse);
      },
    );

    test(
      '10. Ordena estaciones de servicio ascendentemente por distancia real desde el usuario',
      () async {
        final userGps = Coordinates(4.8133, -75.6961); // Plaza Bolívar Pereira

        final stations = [
          {
            'place_id': 1,
            'name': 'Estación Lejana Dosquebradas',
            'lat': '4.8500',
            'lon': '-75.6700', // ~5.0 km
            'type': 'fuel',
          },
          {
            'place_id': 2,
            'name': 'Estación Muy Cercana Centro',
            'lat': '4.8145',
            'lon': '-75.6955', // ~150 metros
            'type': 'fuel',
          },
          {
            'place_id': 3,
            'name': 'Estación Media Invico',
            'lat': '4.8250',
            'lon': '-75.6900', // ~1.5 km
            'type': 'fuel',
          },
        ];

        final mockClient = MockClient((request) async {
          return http.Response(
            jsonEncode(stations),
            200,
            headers: {'content-type': 'application/json'},
          );
        });

        final service = NominatimGeocodingService(client: mockClient);
        final results = await service.searchNearbyCategory(
          category: 'fuel',
          center: userGps,
        );

        expect(results.length, equals(3));
        expect(results[0].title, equals('Estación Muy Cercana Centro'));
        expect(results[1].title, equals('Estación Media Invico'));
        expect(results[2].title, equals('Estación Lejana Dosquebradas'));

        final dist0 = userGps.distanceTo(results[0].coordinates);
        final dist1 = userGps.distanceTo(results[1].coordinates);
        final dist2 = userGps.distanceTo(results[2].coordinates);
        expect(dist0 < dist1 && dist1 < dist2, isTrue);
      },
    );

    test(
      '11. Busca una ciudad distante cuando el usuario la solicita explícitamente (ej. Cali desde Pereira)',
      () async {
        final pereiraGps = Coordinates(4.8133, -75.6961);

        final caliResult = [
          {
            'place_id': 5555,
            'name': 'Cali',
            'display_name': 'Cali, Valle del Cauca, RAP Pacífico, Colombia',
            'lat': '3.4516',
            'lon': '-76.5320',
            'type': 'city',
            'address': {
              'city': 'Cali',
              'state': 'Valle del Cauca',
              'country': 'Colombia',
            },
          },
        ];

        late Uri capturedUri;
        final mockClient = MockClient((request) async {
          capturedUri = request.url;
          expect(request.url.queryParameters['q'], equals('Cali'));
          expect(
            request.url.queryParameters['bounded'],
            equals('0'),
          ); // Permite ciudades lejanas
          expect(request.url.queryParameters['countrycodes'], equals('co'));

          return http.Response(
            jsonEncode(caliResult),
            200,
            headers: {'content-type': 'application/json'},
          );
        });

        final service = NominatimGeocodingService(client: mockClient);
        final results = await service.search('Cali', proximityHint: pereiraGps);

        expect(results.length, equals(1));
        expect(results.first.title, equals('Cali'));
        expect(results.first.subtitle, contains('Valle del Cauca'));
        expect(capturedUri.queryParameters['bounded'], equals('0'));
      },
    );

    test(
      '12. Desambigua homónimos geográficos del destino Guadalupe con municipios y departamentos claros',
      () async {
        final guadalupeHomonyms = [
          {
            'place_id': 201,
            'name': 'Guadalupe',
            'display_name':
                'Guadalupe, Dosquebradas, Risaralda, RAP Eje Cafetero, Colombia',
            'lat': '4.8366',
            'lon': '-75.6723',
            'type': 'administrative',
            'address': {
              'suburb': 'Guadalupe',
              'town': 'Dosquebradas',
              'state': 'Risaralda',
              'country': 'Colombia',
            },
          },
          {
            'place_id': 202,
            'name': 'Guadalupe',
            'display_name': 'Guadalupe, Centro, Huila, Colombia',
            'lat': '2.0248',
            'lon': '-75.7564',
            'type': 'administrative',
            'address': {
              'municipality': 'Guadalupe',
              'state': 'Huila',
              'country': 'Colombia',
            },
          },
          {
            'place_id': 203,
            'name': 'Guadalupe',
            'display_name': 'Guadalupe, Comunera, Santander, Colombia',
            'lat': '6.2468',
            'lon': '-73.4181',
            'type': 'administrative',
            'address': {
              'municipality': 'Guadalupe',
              'state': 'Santander',
              'country': 'Colombia',
            },
          },
        ];

        final mockClient = MockClient((request) async {
          return http.Response(
            jsonEncode(guadalupeHomonyms),
            200,
            headers: {'content-type': 'application/json'},
          );
        });

        final service = NominatimGeocodingService(client: mockClient);
        final results = await service.search('Guadalupe');

        expect(results.length, equals(3));
        expect(results[0].subtitle, contains('Risaralda'));
        expect(results[1].subtitle, contains('Huila'));
        expect(results[2].subtitle, contains('Santander'));
      },
    );

    test(
      '13. Gestiona timeout de red, error HTTP 429 (rate-limit), respuesta vacía y fallback de dirección colombiana',
      () async {
        // Caso A: Timeout lanza SocketException descriptivo
        final timeoutService = NominatimGeocodingService(
          requestTimeout: const Duration(milliseconds: 50),
          client: MockClient((_) async {
            await Future<void>.delayed(const Duration(milliseconds: 200));
            return http.Response('[]', 200);
          }),
        );
        await expectLater(
          timeoutService.search('Pereira'),
          throwsA(isA<Exception>()),
        );

        // Caso B: HTTP 429 lanza HttpException indicando límite de solicitudes
        final rateLimitService = NominatimGeocodingService(
          client: MockClient(
            (_) async => http.Response('Too Many Requests', 429),
          ),
        );
        await expectLater(
          rateLimitService.search('Manizales'),
          throwsA(predicate<Object>((e) => e.toString().contains('429'))),
        );

        // Caso C: Consulta con abreviatura colombiana ("Cra 23 # 45-12, Manizales")
        // reintenta con consulta normalizada ("Carrera 23, Manizales") cuando la primera devuelve []
        final capturedQueries = <String>[];
        final fallbackClient = MockClient((request) async {
          final q = request.url.queryParameters['q'] ?? '';
          capturedQueries.add(q);
          if (q.contains('#')) {
            return http.Response('[]', 200);
          }
          return http.Response(
            jsonEncode([
              {
                'place_id': 301,
                'name': 'Carrera 23',
                'display_name':
                    'Carrera 23, El Cable, Manizales, Caldas, Colombia',
                'lat': '5.0620',
                'lon': '-75.4950',
                'type': 'residential',
              },
            ]),
            200,
            headers: {'content-type': 'application/json'},
          );
        });
        final fallbackService = NominatimGeocodingService(
          client: fallbackClient,
        );
        final fallbackResults = await fallbackService.search(
          'Cra 23 # 45-12, Manizales',
        );
        expect(capturedQueries.length, equals(2));
        expect(capturedQueries.first, equals('Cra 23 # 45-12, Manizales'));
        expect(capturedQueries.last, equals('Carrera 23, Manizales'));
        expect(fallbackResults.length, equals(1));
        expect(fallbackResults.first.title, equals('Carrera 23'));

        // Caso D: Nominatim falla con HTTP 500, pero Photon resuelve exitosamente el destino rural
        final resilientClient = MockClient((request) async {
          if (request.url.host == 'nominatim.openstreetmap.org') {
            return http.Response('Internal Server Error', 500);
          }
          if (request.url.host == 'photon.komoot.io') {
            return http.Response(
              jsonEncode({
                'features': [
                  {
                    'properties': {
                      'osm_id': 9999,
                      'name': 'Vereda El Rosario',
                      'city': 'Manizales',
                      'state': 'Caldas',
                      'country': 'Colombia',
                      'countrycode': 'CO',
                      'osm_value': 'hamlet',
                    },
                    'geometry': {
                      'coordinates': [-75.5000, 5.0800],
                    },
                  },
                ],
              }),
              200,
              headers: {'content-type': 'application/json'},
            );
          }
          return http.Response('Not Found', 404);
        });
        final resilientService = NominatimGeocodingService(
          client: resilientClient,
        );
        final resilientResults = await resilientService.search(
          'Vereda El Rosario',
        );
        expect(resilientResults.length, equals(1));
        expect(resilientResults.first.title, equals('Vereda El Rosario'));
        expect(
          resilientResults.first.coordinates.latitude,
          closeTo(5.0800, 0.0001),
        );
        expect(
          resilientResults.first.coordinates.longitude,
          closeTo(-75.5000, 0.0001),
        );
      },
    );

    test(
      '14. searchNearbyCategory conserva resultados parciales cuando un paso posterior responde HTTP 429',
      () async {
        final userGps = Coordinates(4.8133, -75.6961);
        var callCount = 0;

        final mockClient = MockClient((request) async {
          callCount++;
          if (callCount == 1) {
            return http.Response(
              jsonEncode([
                {
                  'place_id': 701,
                  'name': 'EDS Terpel Paso 1',
                  'display_name': 'EDS Terpel Paso 1, Pereira, Risaralda',
                  'lat': '4.8142',
                  'lon': '-75.6952',
                  'type': 'fuel',
                },
              ]),
              200,
              headers: {'content-type': 'application/json'},
            );
          }
          // Paso 2 (~15 km) devuelve HTTP 429
          return http.Response('Too Many Requests', 429);
        });

        final service = NominatimGeocodingService(
          client: mockClient,
          minRequestInterval: Duration.zero,
        );
        final results = await service.searchNearbyCategory(
          category: 'fuel',
          center: userGps,
        );

        expect(callCount, equals(2));
        expect(results.length, equals(1));
        expect(results.first.title, equals('EDS Terpel Paso 1'));
      },
    );

    test(
      '15. Caché en memoria reutiliza resultados en búsquedas repetidas sin emitir una segunda petición HTTP',
      () async {
        var httpCalls = 0;
        final mockClient = MockClient((request) async {
          httpCalls++;
          return http.Response(
            jsonEncode([
              {
                'place_id': 801,
                'name': 'Salento',
                'display_name': 'Salento, Quindío, Colombia',
                'lat': '4.6378',
                'lon': '-75.5703',
                'type': 'town',
              },
            ]),
            200,
            headers: {'content-type': 'application/json'},
          );
        });

        final service = NominatimGeocodingService(
          client: mockClient,
          minRequestInterval: Duration.zero,
        );

        final first = await service.search('  Salento  ');
        final second = await service.search('salento');

        expect(httpCalls, equals(1));
        expect(first.length, equals(1));
        expect(second.length, equals(1));
        expect(second.first.title, equals('Salento'));
      },
    );

    test(
      '16. Respeta el intervalo mínimo de 1000 ms entre solicitudes consecutivas a Nominatim',
      () async {
        final timestamps = <DateTime>[];
        final mockClient = MockClient((request) async {
          timestamps.add(DateTime.now());
          return http.Response(
            jsonEncode([
              {
                'place_id': timestamps.length,
                'name': 'Destino ${timestamps.length}',
                'display_name': 'Destino ${timestamps.length}, Colombia',
                'lat': '5.0688',
                'lon': '-75.5174',
                'type': 'town',
              },
            ]),
            200,
            headers: {'content-type': 'application/json'},
          );
        });

        final service = NominatimGeocodingService(client: mockClient);

        await service.search('Pereira');
        await service.search('Armenia');

        expect(timestamps.length, equals(2));
        final elapsedMs = timestamps[1].difference(timestamps[0]).inMilliseconds;
        expect(elapsedMs, greaterThanOrEqualTo(950));
      },
    );

    test(
      '17. Fallback de Photon acepta direcciones sin name usando street + housenumber y recibe consulta normalizada',
      () async {
        final photonQueries = <String>[];
        final mockClient = MockClient((request) async {
          if (request.url.host == 'nominatim.openstreetmap.org') {
            return http.Response('[]', 200);
          }
          if (request.url.host == 'photon.komoot.io') {
            photonQueries.add(request.url.queryParameters['q'] ?? '');
            return http.Response(
              jsonEncode({
                'features': [
                  {
                    'properties': {
                      'osm_id': 7711,
                      'street': 'Carrera 23',
                      'housenumber': '45-12',
                      'city': 'Manizales',
                      'state': 'Caldas',
                      'country': 'Colombia',
                      'countrycode': 'CO',
                      'osm_value': 'house',
                    },
                    'geometry': {
                      'coordinates': [-75.5174, 5.0689],
                    },
                  },
                ],
              }),
              200,
              headers: {'content-type': 'application/json'},
            );
          }
          return http.Response('Not Found', 404);
        });

        final service = NominatimGeocodingService(
          client: mockClient,
          minRequestInterval: Duration.zero,
        );

        final results = await service.search('Cr 23 # 45-12, Manizales');

        expect(photonQueries, isNotEmpty);
        expect(photonQueries.first, equals('Carrera 23, Manizales'));
        expect(results.length, equals(1));
        expect(results.first.title, equals('Carrera 23 45-12'));
        expect(results.first.subtitle, equals('Manizales, Caldas'));
      },
    );

    test(
      '18. Búsqueda que retorna lista vacía [] NO queda congelada en caché en memoria',
      () async {
        var nominatimCalls = 0;
        final mockClient = MockClient((request) async {
          if (request.url.host == 'nominatim.openstreetmap.org') {
            nominatimCalls++;
            if (nominatimCalls == 1) {
              return http.Response('[]', 200);
            }
            return http.Response(
              jsonEncode([
                {
                  'place_id': 910,
                  'name': 'Vereda La Linda',
                  'display_name': 'Vereda La Linda, Manizales, Caldas, Colombia',
                  'lat': '5.0750',
                  'lon': '-75.5300',
                  'type': 'hamlet',
                },
              ]),
              200,
              headers: {'content-type': 'application/json'},
            );
          }
          // Simula Photon devolviendo vacío en el primer intento
          return http.Response(jsonEncode({'features': []}), 200);
        });

        final service = NominatimGeocodingService(
          client: mockClient,
          minRequestInterval: Duration.zero,
        );

        final firstTry = await service.search('Vereda La Linda');
        expect(firstTry, isEmpty);
        expect(nominatimCalls, equals(1));

        // Al reintentar la misma búsqueda, NO debe devolverse [] cacheado
        final secondTry = await service.search('Vereda La Linda');
        expect(nominatimCalls, equals(2));
        expect(secondTry.length, equals(1));
        expect(secondTry.first.title, equals('Vereda La Linda'));
      },
    );

    test(
      '19. normalizeColombianQuery expande variantes Cr, Clle, Ak y Ac correctamente',
      () {
        expect(
          NominatimGeocodingService.normalizeColombianQuery(
            'Cr 23 # 45-12, Manizales',
          ),
          equals('Carrera 23, Manizales'),
        );
        expect(
          NominatimGeocodingService.normalizeColombianQuery(
            'Clle 45 # 10-20, Pereira',
          ),
          equals('Calle 45, Pereira'),
        );
        expect(
          NominatimGeocodingService.normalizeColombianQuery(
            'Ak 7 # 72-10, Bogotá',
          ),
          equals('Avenida Carrera 7, Bogotá'),
        );
        expect(
          NominatimGeocodingService.normalizeColombianQuery(
            'Ac 26 # 68-15, Bogotá',
          ),
          equals('Avenida Calle 26, Bogotá'),
        );
      },
    );
  });
}
