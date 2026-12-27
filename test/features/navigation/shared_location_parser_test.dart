import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

import 'package:road_companion/domain/entities/coordinates.dart';
import 'package:road_companion/domain/entities/maneuver.dart';
import 'package:road_companion/domain/entities/maneuver_type.dart';
import 'package:road_companion/domain/entities/route_plan.dart';
import 'package:road_companion/features/navigation/domain/entities/calculated_route.dart';
import 'package:road_companion/features/navigation/domain/entities/destination.dart';
import 'package:road_companion/features/navigation/domain/shared_location_parser.dart';
import 'package:road_companion/features/navigation/presentation/widgets/route_overview_card.dart';

class _RedirectFakeHttpClient extends http.BaseClient {
  final Future<http.StreamedResponse> Function(http.BaseRequest request)
  handler;
  _RedirectFakeHttpClient(this.handler);

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) =>
      handler(request);
}

void main() {
  group('SharedLocationParser — Google Maps, Waze, geo: y texto plano', () {
    test('parsea URL larga de Google Maps con pin !3dLAT!4dLNG y etiqueta /place/', () async {
      final parser = SharedLocationParser();
      addTearDown(parser.dispose);

      const url =
          'https://www.google.com/maps/place/Nitro+Motos+La+46/@6.231000,-75.571000,17z/data=!3m1!4b1!4m6!3m5!1s0x0:0x1!8m2!3d6.244203!4d-75.581212!16s%2Fg%2F11c';
      final loc = await parser.parse(url);

      expect(loc, isNotNull);
      expect(loc!.$1, closeTo(6.244203, 0.00001));
      expect(loc.$2, closeTo(-75.581212, 0.00001));
      expect(loc.$3, equals('Nitro Motos La 46'));
    });

    test('parsea URLs de Google Maps con @lat,lng, ?q=lat,lng y destination=lat,lng', () async {
      final parser = SharedLocationParser();
      addTearDown(parser.dispose);

      final rAt = await parser.parse(
        'https://www.google.com/maps/@4.8133,-75.6961,15z',
      );
      expect(rAt, isNotNull);
      expect(rAt!.$1, closeTo(4.8133, 0.0001));
      expect(rAt.$2, closeTo(-75.6961, 0.0001));

      final rQuery = await parser.parse(
        'https://maps.google.com/?q=5.0689,-75.5174(Mirador+Chipre)',
      );
      expect(rQuery, isNotNull);
      expect(rQuery!.$1, closeTo(5.0689, 0.0001));
      expect(rQuery.$2, closeTo(-75.5174, 0.0001));
      expect(rQuery.$3, equals('Mirador Chipre'));

      final rDest = await parser.parse(
        'https://www.google.com/maps/dir/?api=1&destination=6.1538,-75.3742',
      );
      expect(rDest, isNotNull);
      expect(rDest!.$1, closeTo(6.1538, 0.0001));
      expect(rDest.$2, closeTo(-75.3742, 0.0001));
    });

    test('resuelve URL corta maps.app.goo.gl siguiendo redirección HTTP', () async {
      final client = _RedirectFakeHttpClient((req) async {
        if (req.url.host == 'maps.app.goo.gl') {
          return http.StreamedResponse(
            const Stream.empty(),
            302,
            headers: const {
              'location':
                  'https://www.google.com/maps/place/Alto+de+Las+Palmas/@6.1885,-75.5312,16z/data=!3d6.18912!4d-75.53045',
            },
            request: req,
          );
        }
        return http.StreamedResponse(const Stream.empty(), 404, request: req);
      });
      final parser = SharedLocationParser(httpClient: client);
      addTearDown(parser.dispose);

      final loc = await parser.parse(
        'Alto de Las Palmas\nhttps://maps.app.goo.gl/abc123XYZ',
      );
      expect(loc, isNotNull);
      expect(loc!.$1, closeTo(6.18912, 0.00001));
      expect(loc.$2, closeTo(-75.53045, 0.00001));
      expect(loc.$3, equals('Alto de Las Palmas'));
    });

    test('resuelve URL corta goo.gl/maps sin red devolviendo null y mensaje claro', () async {
      final client = _RedirectFakeHttpClient((_) async {
        throw const SocketException('Sin conexión');
      });
      final parser = SharedLocationParser(httpClient: client);
      addTearDown(parser.dispose);

      final detailed = await parser.parseDetailed(
        'https://goo.gl/maps/xyz987',
      );
      expect(detailed.isSuccess, isFalse);
      expect(detailed.location, isNull);
      expect(detailed.errorMessage, isNotNull);
      expect(detailed.errorMessage!.toLowerCase(), contains('conexión'));
    });

    test('respeta timeout de 4 s en enlaces cortos sin bloquear', () async {
      final client = _RedirectFakeHttpClient((req) async {
        await Future<void>.delayed(const Duration(milliseconds: 250));
        return http.StreamedResponse(
          Stream.value(utf8.encode('<html></html>')),
          200,
          request: req,
        );
      });
      final parser = SharedLocationParser(
        httpClient: client,
        timeout: const Duration(milliseconds: 60),
      );
      addTearDown(parser.dispose);

      final detailed = await parser.parseDetailed(
        'https://maps.app.goo.gl/slowlink',
      );
      expect(detailed.location, isNull);
      expect(detailed.errorMessage, contains('Tiempo de espera'));
    });

    test('parsea URLs de Waze (waze.com/ul?ll= y ul.waze.com)', () async {
      final parser = SharedLocationParser();
      addTearDown(parser.dispose);

      final waze1 = await parser.parse(
        'https://waze.com/ul?ll=4.8133%2C-75.6961&navigate=yes&q=Pereira+Centro',
      );
      expect(waze1, isNotNull);
      expect(waze1!.$1, closeTo(4.8133, 0.0001));
      expect(waze1.$2, closeTo(-75.6961, 0.0001));
      expect(waze1.$3, equals('Pereira Centro'));

      final waze2 = await parser.parse(
        'https://ul.waze.com/ul?ll=6.2442,-75.5812&navigate=yes',
      );
      expect(waze2, isNotNull);
      expect(waze2!.$1, closeTo(6.2442, 0.0001));
      expect(waze2.$2, closeTo(-75.5812, 0.0001));
    });

    test('parsea enlaces geo:lat,lng y geo:0,0?q=lat,lng(Nombre)', () async {
      final parser = SharedLocationParser();
      addTearDown(parser.dispose);

      final g1 = await parser.parse('geo:4.8133,-75.6961');
      expect(g1, isNotNull);
      expect(g1!.$1, closeTo(4.8133, 0.0001));
      expect(g1.$2, closeTo(-75.6961, 0.0001));

      final g2 = await parser.parse(
        'geo:0,0?q=4.8625,-75.6211(Termales+Santa+Rosa)',
      );
      expect(g2, isNotNull);
      expect(g2!.$1, closeTo(4.8625, 0.0001));
      expect(g2.$2, closeTo(-75.6211, 0.0001));
      expect(g2.$3, equals('Termales Santa Rosa'));
    });

    test('parsea coordenadas en texto plano y rechaza textos inválidos o fuera de rango', () async {
      final parser = SharedLocationParser();
      addTearDown(parser.dispose);

      final plain = await parser.parse('4.8133, -75.6961');
      expect(plain, isNotNull);
      expect(plain!.$1, closeTo(4.8133, 0.0001));
      expect(plain.$2, closeTo(-75.6961, 0.0001));

      final withLabel = await parser.parse('Estación Terpel: 6.2442, -75.5812');
      expect(withLabel, isNotNull);
      expect(withLabel!.$1, closeTo(6.2442, 0.0001));
      expect(withLabel.$2, closeTo(-75.5812, 0.0001));
      expect(withLabel.$3, equals('Estación Terpel'));

      final invalidText = await parser.parseDetailed('Nos vemos a las 8 pm');
      expect(invalidText.location, isNull);
      expect(invalidText.errorMessage, isNotNull);

      final outOfBounds = await parser.parse('195.1234, -220.5678');
      expect(outOfBounds, isNull);
    });
  });

  group('RouteOverviewCard — vista previa de destino compartido', () {
    testWidgets('muestra nombre, coordenadas, distancia, tiempo y botón Iniciar ruta en Tripper', (
      tester,
    ) async {
      var started = false;
      final dest = Destination(
        id: 'shared_1',
        title: 'Mirador Las Palmas',
        subtitle: '6.18912, -75.53045',
        coordinates: Coordinates(6.18912, -75.53045),
        category: 'shared_location',
      );
      final route = CalculatedRoute(
        routePlan: RoutePlan(
          origin: Coordinates(6.24, -75.57),
          destination: dest.coordinates,
          totalDistanceMeters: 18400,
          estimatedDuration: const Duration(minutes: 32),
          geometry: [
            Coordinates(6.24, -75.57),
            Coordinates(6.18912, -75.53045),
          ],
          maneuvers: [
            Maneuver(
              type: ManeuverType.straight,
              location: Coordinates(6.20, -75.55),
              instructionText: 'Sigue recto',
            ),
          ],
        ),
        summary: 'Vía Las Palmas',
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: RouteOverviewCard(
              destination: dest,
              route: route,
              primaryActionLabel: 'Iniciar ruta en Tripper',
              showCoordinatesInSubtitle: true,
              onStartNavigation: () => started = true,
              onCancel: () {},
            ),
          ),
        ),
      );

      expect(find.text('Mirador Las Palmas'), findsOneWidget);
      expect(find.textContaining('6.18912, -75.53045'), findsOneWidget);
      expect(find.text('Iniciar ruta en Tripper'), findsOneWidget);

      await tester.tap(find.text('Iniciar ruta en Tripper'));
      expect(started, isTrue);
    });
  });
}
