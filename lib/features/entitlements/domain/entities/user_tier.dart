/// Nivel de acceso del usuario dentro del ecosistema RoadCompanion Blue.
enum UserTier {
  /// Plan gratuito permanente (incluye conexión BLE, navegación y reconexión en 1 toque).
  free,

  /// Periodo de prueba offline (7 días o 7 viajes, lo primero que se cumpla).
  trial,

  /// Licencia Pro vitalicia o activa.
  pro,

  /// Suscripción futura Plus preparada mediante feature flags.
  plus;

  String get displayName {
    switch (this) {
      case UserTier.free:
        return 'Gratis';
      case UserTier.trial:
        return 'Prueba Pro';
      case UserTier.pro:
        return 'Pro';
      case UserTier.plus:
        return 'Plus';
    }
  }

  static UserTier fromStorageKey(String? raw) {
    switch (raw?.trim().toLowerCase()) {
      case 'trial':
        return UserTier.trial;
      case 'pro':
        return UserTier.pro;
      case 'plus':
        return UserTier.plus;
      case 'free':
      default:
        return UserTier.free;
    }
  }
}
