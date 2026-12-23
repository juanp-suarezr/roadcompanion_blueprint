/// Configuración centralizada de conexión hacia la API REST de Estela.
///
/// Permite sobrescribir la URL base en tiempo de compilación mediante:
/// `--dart-define=ESTELA_API_URL=https://...`
class ApiConfig {
  ApiConfig._();

  static const String defaultBaseUrl = 'https://restelar.glbmultienvios.com';

  static const String baseUrl = String.fromEnvironment(
    'ESTELA_API_URL',
    defaultValue: defaultBaseUrl,
  );

  static const String appVersion = String.fromEnvironment(
    'ESTELA_APP_VERSION',
    defaultValue: '0.1.0',
  );

  static const Duration defaultTimeout = Duration(seconds: 9);

  /// Nombre de host legible para etiquetas de estado (ej. `restelar.glbmultienvios.com`).
  static String get displayHost => hostFromUrl(baseUrl);

  static String hostFromUrl(String url) {
    final parsed = Uri.tryParse(url.trim());
    if (parsed != null && parsed.host.isNotEmpty) {
      return parsed.host;
    }
    return 'restelar.glbmultienvios.com';
  }

  /// Construye un [Uri] normalizado combinando [base] con [path] y parámetros opcionales.
  static Uri endpoint(
    String path, {
    String base = baseUrl,
    Map<String, String>? queryParameters,
  }) {
    final cleanBase = base.trim().replaceAll(RegExp(r'/+$'), '');
    final cleanPath = path.startsWith('/') ? path : '/$path';
    final uri = Uri.parse('$cleanBase$cleanPath');
    if (queryParameters == null || queryParameters.isEmpty) {
      return uri;
    }
    return uri.replace(queryParameters: queryParameters);
  }
}
