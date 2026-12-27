import 'dart:async';
import 'package:http/http.dart' as http;

/// Registro de ubicación compartida extraída: `(lat, lng, label)`.
typedef SharedLocationRecord = (double lat, double lng, String? label);

/// Resultado detallado del análisis de un texto o enlace compartido.
class SharedLocationParseResult {
  final SharedLocationRecord? location;
  final String? errorMessage;

  const SharedLocationParseResult({this.location, this.errorMessage});

  bool get isSuccess => location != null;

  factory SharedLocationParseResult.success(
    double lat,
    double lng, {
    String? label,
  }) => SharedLocationParseResult(location: (lat, lng, label));

  factory SharedLocationParseResult.failure(String message) =>
      SharedLocationParseResult(errorMessage: message);
}

/// Parser de ubicaciones compartidas desde Google Maps, Waze, WhatsApp, `geo:` y texto plano.
///
/// Soporta:
/// - URLs largas de Google Maps (`!3dLAT!4dLNG`, `@lat,lng`, `?q=lat,lng`, `destination=lat,lng`).
/// - URLs cortas de Google Maps (`maps.app.goo.gl`, `goo.gl/maps`) y Waze siguiendo redirecciones
///   HTTP con timeout de 4 segundos sin bloquear la UI.
/// - URLs de Waze (`waze.com/ul?ll=lat,lng`, `ul.waze.com/...`).
/// - Enlaces `geo:lat,lng` y coordenadas en texto plano (`"4.8133, -75.6961"`).
class SharedLocationParser {
  static const Duration defaultTimeout = Duration(seconds: 4);
  static const int _maxRedirects = 5;

  final http.Client _httpClient;
  final bool _ownsHttpClient;
  final Duration timeout;

  SharedLocationParser({
    http.Client? httpClient,
    this.timeout = defaultTimeout,
  }) : _httpClient = httpClient ?? http.Client(),
       _ownsHttpClient = httpClient == null;

  /// Analiza [rawInput] y retorna `(lat, lng, label)` o `null` si no contiene
  /// una ubicación válida o no fue posible resolver un enlace corto.
  Future<SharedLocationRecord?> parse(String rawInput) async {
    final result = await parseDetailed(rawInput);
    return result.location;
  }

  /// Analiza [rawInput] devolviendo tanto las coordenadas como un mensaje claro
  /// para el usuario en caso de error o falta de conexión.
  Future<SharedLocationParseResult> parseDetailed(String rawInput) async {
    final trimmed = rawInput.trim();
    if (trimmed.isEmpty) {
      return SharedLocationParseResult.failure(
        'No se recibió ninguna ubicación válida para abrir en el mapa.',
      );
    }

    try {
      // 1. Extraer etiqueta contextual si el texto trae un título antes del enlace (ej. WhatsApp)
      final contextLabel = _extractLeadingContextLabel(trimmed);

      // 2. Verificar URI geo:lat,lng
      final geoMatch = _parseGeoUri(trimmed, fallbackLabel: contextLabel);
      if (geoMatch != null) return geoMatch;

      // 3. Buscar URLs dentro del texto compartido
      final urls = _extractUrls(trimmed);
      for (final urlStr in urls) {
        final direct = _parseUrlDirectly(urlStr, fallbackLabel: contextLabel);
        if (direct != null) return direct;

        if (_isShortRedirectUrl(urlStr)) {
          final resolved = await _resolveShortUrl(
            urlStr,
            fallbackLabel: contextLabel,
          );
          if (resolved.isSuccess) return resolved;
          return resolved;
        }
      }

      // 4. Fallback: coordenadas en texto plano (ej. "4.8133, -75.6961")
      final plain = _parsePlainCoordinates(
        trimmed,
        fallbackLabel: contextLabel,
      );
      if (plain != null) return plain;

      return SharedLocationParseResult.failure(
        'No se encontraron coordenadas válidas en el enlace o texto compartido.',
      );
    } catch (_) {
      return SharedLocationParseResult.failure(
        'No fue posible interpretar la ubicación compartida.',
      );
    }
  }

  SharedLocationParseResult? _parseGeoUri(
    String input, {
    String? fallbackLabel,
  }) {
    final match = RegExp(
      r'geo:([+-]?\d+(?:\.\d+)?)\s*,\s*([+-]?\d+(?:\.\d+)?)([^\s]*)',
      caseSensitive: false,
    ).firstMatch(input);
    if (match == null) return null;

    final lat = double.tryParse(match.group(1)!);
    final lng = double.tryParse(match.group(2)!);
    final tail = match.group(3) ?? '';

    String? label = fallbackLabel;
    // Extraer etiqueta en geo:lat,lng?q=lat,lng(Nombre) o geo:0,0?q=lat,lng(Nombre)
    final parenLabel = RegExp(r'\(([^)]+)\)').firstMatch(tail);
    if (parenLabel != null) {
      label =
          _cleanLabel(
            _safeDecode(parenLabel.group(1)!.replaceAll('+', ' ')),
          ) ??
          label;
    }

    // Si geo:0,0?q=lat,lng, priorizar las coordenadas del parámetro q=
    if (lat != null && lng != null && lat == 0.0 && lng == 0.0) {
      final qPair = RegExp(
        r'[?&]q=([+-]?\d+(?:\.\d+)?)\s*(?:,|%2C)\s*([+-]?\d+(?:\.\d+)?)',
        caseSensitive: false,
      ).firstMatch(tail);
      if (qPair != null) {
        final qLat = double.tryParse(qPair.group(1)!);
        final qLng = double.tryParse(qPair.group(2)!);
        if (_isValidLatLng(qLat, qLng)) {
          return SharedLocationParseResult.success(
            qLat!,
            qLng!,
            label: label,
          );
        }
      }
    }

    if (_isValidLatLng(lat, lng)) {
      return SharedLocationParseResult.success(lat!, lng!, label: label);
    }
    return null;
  }

  SharedLocationParseResult? _parseUrlDirectly(
    String rawUrl, {
    String? fallbackLabel,
  }) {
    final uri = Uri.tryParse(rawUrl);
    if (uri == null || !uri.hasScheme) return null;

    final host = uri.host.toLowerCase();
    final fullDecoded = _safeDecode(rawUrl);

    // Extraer posible etiqueta de ruta /maps/place/<Nombre>/ o query q=/name=
    String? label = _extractLabelFromUri(uri, fullDecoded) ?? fallbackLabel;

    // A. Waze (https://waze.com/ul?ll=lat,lng, https://ul.waze.com/...)
    if (host.contains('waze.com')) {
      final ll = uri.queryParameters['ll'] ?? uri.queryParameters['to'];
      if (ll != null) {
        final coords = _parseCoordPairFromString(ll);
        if (coords != null) {
          final wazeLabel =
              _cleanLabel(uri.queryParameters['q']) ??
              _cleanLabel(uri.queryParameters['name']) ??
              label;
          return SharedLocationParseResult.success(
            coords.$1,
            coords.$2,
            label: wazeLabel,
          );
        }
      }
    }

    // B. Google Maps: prioridad 1 -> pin exacto !3dLAT!4dLNG (más preciso que @lat,lng)
    final bangMatch = RegExp(
      r'!3d([+-]?\d+\.\d+)!4d([+-]?\d+\.\d+)',
    ).firstMatch(fullDecoded);
    if (bangMatch != null) {
      final lat = double.tryParse(bangMatch.group(1)!);
      final lng = double.tryParse(bangMatch.group(2)!);
      if (_isValidLatLng(lat, lng)) {
        return SharedLocationParseResult.success(lat!, lng!, label: label);
      }
    }

    // C. Parámetros estándar de consulta (?q=lat,lng, ?query=, ?destination=, ?ll=, ?daddr=, ?center=)
    for (final key in const [
      'destination',
      'daddr',
      'q',
      'query',
      'll',
      'center',
    ]) {
      final val = uri.queryParameters[key];
      if (val == null || val.trim().isEmpty) continue;
      final coords = _parseCoordPairFromString(val);
      if (coords != null) {
        final paren = RegExp(r'\(([^)]+)\)').firstMatch(val);
        final paramLabel = paren != null
            ? (_cleanLabel(
                    _safeDecode(paren.group(1)!.replaceAll('+', ' ')),
                  ) ??
                  label)
            : label;
        return SharedLocationParseResult.success(
          coords.$1,
          coords.$2,
          label: paramLabel,
        );
      }
    }

    // D. Coordenadas en segmento @lat,lng (ej. /maps/@4.8133,-75.6961,15z)
    final atMatch = RegExp(
      r'@([+-]?\d+(?:\.\d+)?)\s*,\s*([+-]?\d+(?:\.\d+)?)',
    ).firstMatch(fullDecoded);
    if (atMatch != null) {
      final lat = double.tryParse(atMatch.group(1)!);
      final lng = double.tryParse(atMatch.group(2)!);
      if (_isValidLatLng(lat, lng)) {
        return SharedLocationParseResult.success(lat!, lng!, label: label);
      }
    }

    // E. Ruta /maps/search/lat,lng o /maps/dir//lat,lng
    final pathPair = RegExp(
      r'/(?:search|dir/[^/]*|place)/([+-]?\d+\.\d+)\s*,\s*([+-]?\d+\.\d+)',
      caseSensitive: false,
    ).firstMatch(fullDecoded);
    if (pathPair != null) {
      final lat = double.tryParse(pathPair.group(1)!);
      final lng = double.tryParse(pathPair.group(2)!);
      if (_isValidLatLng(lat, lng)) {
        return SharedLocationParseResult.success(lat!, lng!, label: label);
      }
    }

    return null;
  }

  bool _isShortRedirectUrl(String rawUrl) {
    final uri = Uri.tryParse(rawUrl);
    if (uri == null) return false;
    final host = uri.host.toLowerCase();
    return host == 'maps.app.goo.gl' ||
        host == 'goo.gl' ||
        host == 'g.co' ||
        host == 'ul.waze.com' ||
        (host.endsWith('waze.com') && uri.path.startsWith('/ul/'));
  }

  Future<SharedLocationParseResult> _resolveShortUrl(
    String shortUrl, {
    String? fallbackLabel,
  }) async {
    try {
      var currentUri = Uri.parse(shortUrl);
      String? lastBody;

      for (int hop = 0; hop < _maxRedirects; hop++) {
        final req = http.Request('GET', currentUri)
          ..followRedirects = false
          ..headers['User-Agent'] = 'REstelar-Mobile/1.0';

        final streamed = await _httpClient.send(req).timeout(timeout);
        final status = streamed.statusCode;

        if (status >= 300 && status < 400) {
          final locationHeader = streamed.headers['location'];
          // Drenar stream para liberar el socket inmediatamente
          await streamed.stream.drain<void>().catchError((_) {});
          if (locationHeader == null || locationHeader.trim().isEmpty) {
            break;
          }
          currentUri = currentUri.resolve(locationHeader.trim());
          final parsed = _parseUrlDirectly(
            currentUri.toString(),
            fallbackLabel: fallbackLabel,
          );
          if (parsed != null) return parsed;
          continue;
        }

        // Si devuelve 200 OK, revisar URL final y cuerpo HTML (meta/canonical/!3d!4d)
        final bytes = await streamed.stream.toBytes().timeout(timeout);
        lastBody = String.fromCharCodes(bytes);
        final parsedUrl = _parseUrlDirectly(
          currentUri.toString(),
          fallbackLabel: fallbackLabel,
        );
        if (parsedUrl != null) return parsedUrl;
        break;
      }

      if (lastBody != null && lastBody.isNotEmpty) {
        final parsedFromBody = _parseFromHtmlSnippet(
          lastBody,
          fallbackLabel: fallbackLabel,
        );
        if (parsedFromBody != null) return parsedFromBody;
      }

      return SharedLocationParseResult.failure(
        'El enlace compartido no contiene coordenadas válidas.',
      );
    } on TimeoutException {
      return SharedLocationParseResult.failure(
        'Tiempo de espera agotado al abrir el enlace corto. Verifica tu conexión a internet.',
      );
    } catch (_) {
      return SharedLocationParseResult.failure(
        'No hay conexión para resolver el enlace corto compartido. Intenta de nuevo con señal.',
      );
    }
  }

  SharedLocationParseResult? _parseFromHtmlSnippet(
    String html, {
    String? fallbackLabel,
  }) {
    final decoded = _safeDecode(html);
    final bang = RegExp(
      r'!3d([+-]?\d+\.\d+)!4d([+-]?\d+\.\d+)',
    ).firstMatch(decoded);
    if (bang != null) {
      final lat = double.tryParse(bang.group(1)!);
      final lng = double.tryParse(bang.group(2)!);
      if (_isValidLatLng(lat, lng)) {
        return SharedLocationParseResult.success(
          lat!,
          lng!,
          label: fallbackLabel,
        );
      }
    }

    final urlInBody = RegExp(
      r'https?://(?:www\.)?(?:google\.[^\s"<>]+/maps[^\s"<>]*|waze\.com/ul[^\s"<>]*)',
      caseSensitive: false,
    ).firstMatch(html);
    if (urlInBody != null) {
      final candidate = urlInBody.group(0)!.replaceAll('&amp;', '&');
      return _parseUrlDirectly(candidate, fallbackLabel: fallbackLabel);
    }
    return null;
  }

  SharedLocationParseResult? _parsePlainCoordinates(
    String input, {
    String? fallbackLabel,
  }) {
    final match = RegExp(
      r'(?<![\d.])([+-]?\d{1,2}\.\d{3,})\s*[,;\s]\s*([+-]?\d{1,3}\.\d{3,})(?![\d.])',
    ).firstMatch(input);
    if (match == null) return null;

    final lat = double.tryParse(match.group(1)!);
    final lng = double.tryParse(match.group(2)!);
    if (!_isValidLatLng(lat, lng)) return null;

    // Extraer texto limpio alrededor de las coordenadas si existiera etiqueta
    final before = input.substring(0, match.start).trim();
    final label = _cleanLabel(before) ?? fallbackLabel;
    return SharedLocationParseResult.success(lat!, lng!, label: label);
  }

  (double, double)? _parseCoordPairFromString(String raw) {
    final decoded = _safeDecode(raw);
    final match = RegExp(
      r'([+-]?\d{1,2}(?:\.\d+)?)\s*,\s*([+-]?\d{1,3}(?:\.\d+)?)',
    ).firstMatch(decoded);
    if (match == null) return null;
    final lat = double.tryParse(match.group(1)!);
    final lng = double.tryParse(match.group(2)!);
    if (!_isValidLatLng(lat, lng)) return null;
    return (lat!, lng!);
  }

  List<String> _extractUrls(String input) {
    final matches = RegExp(
      r'https?://[^\s<>"]+',
      caseSensitive: false,
    ).allMatches(input);
    return matches.map((m) {
      var url = m.group(0)!.replaceAll(RegExp(r'[,.;]+$'), '');
      // Conservar paréntesis de cierre si la URL contiene '(' balanceado (ej. ?q=lat,lng(Nombre))
      while (url.endsWith(')') && !url.contains('(')) {
        url = url.substring(0, url.length - 1);
      }
      return url;
    }).toList(growable: false);
  }

  String? _extractLeadingContextLabel(String input) {
    final firstUrlIdx = input.indexOf(RegExp(r'https?://|geo:', caseSensitive: false));
    if (firstUrlIdx <= 0) return null;
    final prefix = input.substring(0, firstUrlIdx).trim();
    return _cleanLabel(prefix);
  }

  String? _extractLabelFromUri(Uri uri, String fullDecoded) {
    // /maps/place/<Nombre del lugar>/@lat,lng
    final placeMatch = RegExp(
      r'/maps/place/([^/@?]+)',
      caseSensitive: false,
    ).firstMatch(fullDecoded);
    if (placeMatch != null) {
      final candidate = _cleanLabel(
        _safeDecode(placeMatch.group(1)!.replaceAll('+', ' ')),
      );
      if (candidate != null && _parseCoordPairFromString(candidate) == null) {
        return candidate;
      }
    }

    for (final key in const ['q', 'query', 'name']) {
      final val = uri.queryParameters[key];
      if (val == null || val.trim().isEmpty) continue;
      if (_parseCoordPairFromString(val) == null) {
        final cleaned = _cleanLabel(val);
        if (cleaned != null) return cleaned;
      }
    }
    return null;
  }

  String? _cleanLabel(String? raw) {
    if (raw == null) return null;
    var cleaned = raw
        .replaceAll(RegExp(r'[\r\n]+'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .replaceAll(RegExp(r'^[:\-–•\s]+|[:\-–•\s]+$'), '')
        .trim();
    if (cleaned.isEmpty) return null;
    final lower = cleaned.toLowerCase();
    // Ignorar prefijos genéricos de apps al compartir
    if (lower == 'ubicación' ||
        lower == 'ubicacion' ||
        lower == 'location' ||
        lower == 'ver ubicación' ||
        lower == 'google maps' ||
        lower == 'waze') {
      return null;
    }
    if (cleaned.length > 80) {
      cleaned = cleaned.substring(0, 80).trim();
    }
    return cleaned;
  }

  String _safeDecode(String raw) {
    try {
      return Uri.decodeFull(raw);
    } catch (_) {
      return raw;
    }
  }

  bool _isValidLatLng(double? lat, double? lng) {
    if (lat == null || lng == null) return false;
    if (!lat.isFinite || !lng.isFinite) return false;
    if (lat < -90.0 || lat > 90.0) return false;
    if (lng < -180.0 || lng > 180.0) return false;
    if (lat == 0.0 && lng == 0.0) return false;
    return true;
  }

  void dispose() {
    if (_ownsHttpClient) {
      _httpClient.close();
    }
  }
}
