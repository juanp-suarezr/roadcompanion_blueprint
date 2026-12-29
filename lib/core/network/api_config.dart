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

  /// Client ID OAuth 2.0 Web configurado en Google Cloud Console (proyecto Estela).
  /// Puede sobrescribirse mediante `--dart-define=GOOGLE_WEB_CLIENT_ID=...`.
  static const String defaultGoogleWebClientId =
      '700629416164-3i6pdgl03mmt84q4n7os3saeauk2unon.apps.googleusercontent.com';

  static const String googleWebClientId = String.fromEnvironment(
    'GOOGLE_WEB_CLIENT_ID',
    defaultValue: defaultGoogleWebClientId,
  );

  static const Duration defaultTimeout = Duration(seconds: 9);

  /// Timeout ampliado para subida de lotes de sincronización (`POST /api/sync/push`)
  /// en zonas de carretera con señal móvil intermitente.
  static const Duration syncPushTimeout = Duration(seconds: 18);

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
