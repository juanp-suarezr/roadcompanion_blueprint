import '../../../../domain/entities/coordinates.dart';
import '../../../navigation/domain/services/geocoding_service.dart';
import '../../../navigation/domain/services/routing_service.dart';
import '../../../navigation/infrastructure/services/nominatim_geocoding_service.dart';
import '../../../navigation/infrastructure/services/osrm_routing_service.dart';

/// Resultado de la estimación de distancia por carretera (OSRM) para una secuencia de paradas.
class TripRouteEstimateResult {
  final double? distanceKm;
  final List<String> resolvedStopLabels;
  final String? errorMessage;

  const TripRouteEstimateResult({
    this.distanceKm,
    this.resolvedStopLabels = const [],
    this.errorMessage,
  });

  bool get ok => distanceKm != null && distanceKm! > 0;
}

/// Servicio ligero para geocodificar paradas (`A → B → C`) y calcular kilómetros
/// estimados por carretera mediante OSRM desde la edición de "Mis viajes".
class TripRouteEstimatorService {
  final GeocodingService _geocodingService;
  final RoutingService _routingService;

  TripRouteEstimatorService({
    GeocodingService? geocodingService,
    RoutingService? routingService,
  }) : _geocodingService = geocodingService ?? NominatimGeocodingService(),
       _routingService = routingService ?? OsrmRoutingService();

  /// Geocodifica cada parada no vacía y consulta OSRM para proponer los km por carretera.
  Future<TripRouteEstimateResult> estimateDistanceKmForStops(
    List<String> rawStops,
  ) async {
    final stops = rawStops
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList(growable: false);
    if (stops.length < 2) {
      return const TripRouteEstimateResult(
        errorMessage: 'Ingresa al menos 2 paradas (origen y destino) para calcular km.',
      );
    }

    final coords = <Coordinates>[];
    final resolvedLabels = <String>[];
    Coordinates? proximityHint;

    for (final stop in stops) {
      try {
        final results = await _geocodingService.search(
          stop,
          proximityHint: proximityHint,
          limit: 1,
        );
        if (results.isEmpty) {
          return TripRouteEstimateResult(
            errorMessage: 'No se encontró la ubicación "$stop". Verifica el nombre.',
          );
        }
        final first = results.first;
        coords.add(first.coordinates);
        resolvedLabels.add(stop);
        proximityHint = first.coordinates;
      } catch (_) {
        return TripRouteEstimateResult(
          errorMessage:
              'Sin conexión o error consultando "$stop". Puedes ingresar los km manualmente.',
        );
      }
    }

    try {
      final route = coords.length == 2
          ? await _routingService.calculateRoute(
              origin: coords.first,
              destination: coords.last,
            )
          : await _routingService.calculateMultistopRoute(
              origin: coords.first,
              waypoints: coords.sublist(1, coords.length - 1),
              destination: coords.last,
            );
      final km = route.totalDistanceKm;
      if (!km.isFinite || km <= 0) {
        return const TripRouteEstimateResult(
          errorMessage: 'OSRM no devolvió una distancia válida para estas paradas.',
        );
      }
      return TripRouteEstimateResult(
        distanceKm: double.parse(km.toStringAsFixed(2)),
        resolvedStopLabels: resolvedLabels,
      );
    } catch (_) {
      return const TripRouteEstimateResult(
        errorMessage:
            'No se pudo calcular la ruta en OSRM (revisa tu conexión o ajusta los km manualmente).',
      );
    }
  }
}
