/// Configuración centralizada del control de expiración y Kill Switch
/// para compilaciones Beta de REstelar.
///
/// Edita estas constantes antes de compilar la APK Beta o desactiva
/// [isBetaBuild] (`false`) para la versión de producción en tienda.
class BetaGateConfig {
  BetaGateConfig._();

  /// Activa o desactiva toda la capa Beta Gate en tiempo de compilación.
  /// En `false`, la app omite por completo el chequeo y permite acceso inmediato.
  static const bool isBetaBuild = true;

  /// URL del endpoint PHP desplegado en Hostinger.
  /// REEMPLAZAR antes de compilar la APK Beta (ej. `https://restelar.glbmultienvios.com/api/beta-status.php`).
  static const String betaStatusUrl =
    'https://restelar.glbmultienvios.com/api/beta-status.php';

  /// Código numérico de compilación actual de esta APK Beta.
  /// Debe ser `>= min_version_code` devuelto por el servidor.
  static const int currentVersionCode = 1;

  /// Fecha límite local quemada en el código (~60 días) como respaldo offline
  /// si el dispositivo no vuelve a conectarse a internet.
  static final DateTime hardExpirationDate = DateTime(2027, 2, 28, 23, 59, 59);

  /// Tiempo máximo de espera HTTP para evitar demoras cuando no hay señal en ruta.
  static const Duration requestTimeout = Duration(seconds: 3);

  /// Mensaje local por defecto si la beta expiró estando sin conexión.
  static const String defaultExpiredMessage =
      '¡Gracias por probar REstelar Beta! Este periodo de pruebas ha finalizado. '
      'Descarga la nueva versión oficial para seguir rodando.';

  /// Mensaje por defecto cuando el servidor exige una versión más reciente.
  static const String defaultUpdateRequiredMessage =
      'Hay una nueva versión disponible de REstelar Beta con mejoras importantes. '
      'Actualiza la aplicación para continuar.';
}
