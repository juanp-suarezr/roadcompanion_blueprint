/// Llaves de capacidades controladas por el módulo de entitlements y feature flags.
enum FeatureKey {
  /// Reconexión automática BLE con backoff al encender la moto o perder enlace.
  autoReconnectBle,

  /// Filtros inteligentes de notificaciones externas hacia el Tripper Pod.
  smartNotificationFilters,

  /// Temas de alto contraste optimizados para luz solar directa y noche.
  highContrastThemes,

  /// Historial ilimitado de tanqueos y gastos de combustible.
  unlimitedFuelHistory,

  /// Registro automático de viajes GPS y bitácora detallada.
  gpsTripTracking,

  /// Analítica avanzada de rendimiento km/L y costo por km.
  fuelAnalytics,

  /// Registro ilimitado de mantenimientos y recordatorios.
  unlimitedMaintenance,

  /// Exportación de recorridos a formato GPX.
  gpxExport,

  /// Filtros avanzados de POIs y capas en mapa.
  advancedMapFilters,

  /// Gestión avanzada de lugares favoritos.
  favoritePlaces;

  static FeatureKey? fromStorageKey(String? raw) {
    if (raw == null) return null;
    for (final value in FeatureKey.values) {
      if (value.name == raw) return value;
    }
    return null;
  }
}
