import 'dart:convert';

/// Modo en el que se registró un tramo automático ligado al Tripper Pod.
enum TripRecordingMode {
  /// Rodada libre conectado solo al Tripper Pod (sin app de navegación externa).
  freeRide,

  /// Tramo con guía externa activa (Google Maps o Waze) vía puente de notificaciones.
  guidedBridge,

  /// Tramo con navegación interna de Estela activa.
  internalNav,

  /// Ajuste manual de kilometraje para sincronizar el odómetro real del tablero.
  manualAdjustment;

  /// Identificador estable para persistencia JSON.
  String get wireValue {
    switch (this) {
      case TripRecordingMode.freeRide:
        return 'free_ride';
      case TripRecordingMode.guidedBridge:
        return 'guided_bridge';
      case TripRecordingMode.internalNav:
        return 'internal_nav';
      case TripRecordingMode.manualAdjustment:
        return 'manual_adjustment';
    }
  }

  /// Etiqueta corta legible en español para la interfaz.
  String get displayLabel {
    switch (this) {
      case TripRecordingMode.freeRide:
        return 'Solo Tripper';
      case TripRecordingMode.guidedBridge:
        return 'Con Maps/Waze';
      case TripRecordingMode.internalNav:
        return 'Navegación REstelar';
      case TripRecordingMode.manualAdjustment:
        return 'Ajuste manual';
    }
  }

  static TripRecordingMode fromWireValue(String? raw) {
    switch (raw) {
      case 'guided_bridge':
      case 'guidedBridge':
        return TripRecordingMode.guidedBridge;
      case 'internal_nav':
      case 'internalNav':
        return TripRecordingMode.internalNav;
      case 'manual_adjustment':
      case 'manualAdjustment':
        return TripRecordingMode.manualAdjustment;
      case 'free_ride':
      case 'freeRide':
      default:
        return TripRecordingMode.freeRide;
    }
  }
}

/// Registro inmutable de un tramo recorrido automáticamente al conectarse al Tripper Pod.
class TripSession {
  static const String navAppGoogleMaps = 'google_maps';
  static const String navAppWaze = 'waze';
  static const String navAppInternalMap = 'internal_map';
  static const String navAppNone = 'none';

  final String id;
  final DateTime startedAt;
  final DateTime? endedAt;
  final double distanceKm;
  final int durationSeconds;
  final TripRecordingMode mode;
  final bool hadExternalNavigation;
  final int pointCount;
  final double estimatedAvgSpeedKmh;
  final double? odometerStartKm;
  final double? odometerEndKm;
  final String? title;
  final String? notes;
  final String? motorcycleId;
  final String? motorcycleName;
  final int? receivedPointCount;
  final int? discardedByAccuracyCount;
  final int? discardedBySpeedCount;
  final int? discardedByMinMoveCount;
  final int? streamRecoveryCount;
  final bool incompleteGps;
  final String navigationApp;
  final List<String> routeStops;
  final DateTime? updatedAt;

  TripSession({
    required this.id,
    required this.startedAt,
    this.endedAt,
    required this.distanceKm,
    required this.durationSeconds,
    this.mode = TripRecordingMode.freeRide,
    this.hadExternalNavigation = false,
    this.pointCount = 0,
    this.estimatedAvgSpeedKmh = 0.0,
    this.odometerStartKm,
    this.odometerEndKm,
    this.title,
    this.notes,
    this.motorcycleId,
    this.motorcycleName,
    this.receivedPointCount,
    this.discardedByAccuracyCount,
    this.discardedBySpeedCount,
    this.discardedByMinMoveCount,
    this.streamRecoveryCount,
    this.incompleteGps = false,
    String navigationApp = navAppNone,
    List<String> routeStops = const [],
    this.updatedAt,
  }) : navigationApp = normalizeNavigationApp(navigationApp),
       routeStops = List<String>.unmodifiable(sanitizeRouteStops(routeStops));

  bool get hasDiagnosticStats => receivedPointCount != null;

  /// Normaliza el identificador de aplicación de navegación.
  static String normalizeNavigationApp(String? raw) {
    final clean = (raw ?? '').trim().toLowerCase();
    switch (clean) {
      case 'google_maps':
      case 'googlemaps':
      case 'google maps':
      case 'com.google.android.apps.maps':
        return navAppGoogleMaps;
      case 'waze':
      case 'com.waze':
        return navAppWaze;
      case 'internal_map':
      case 'internal_nav':
      case 'internal':
      case 'restelar':
        return navAppInternalMap;
      case 'none':
      case '':
      default:
        return navAppNone;
    }
  }

  /// Limpia una lista de paradas eliminando entradas vacías y espacios sobrantes.
  static List<String> sanitizeRouteStops(Iterable<String>? rawStops) {
    if (rawStops == null) return const [];
    final out = <String>[];
    for (final stop in rawStops) {
      final clean = stop.trim();
      if (clean.isNotEmpty) {
        out.add(clean);
      }
    }
    return out;
  }

  /// Parsea `routeStops` desde una lista JSON o cadena JSON serializada.
  static List<String> parseRouteStops(dynamic raw) {
    if (raw == null) return const [];
    if (raw is List) {
      return sanitizeRouteStops(raw.map((e) => e?.toString() ?? ''));
    }
    if (raw is String && raw.trim().isNotEmpty) {
      final trimmed = raw.trim();
      try {
        final decoded = jsonDecode(trimmed);
        if (decoded is List) {
          return sanitizeRouteStops(decoded.map((e) => e?.toString() ?? ''));
        }
      } catch (_) {
        // Tolerar cadena separada por flecha o coma como respaldo
        if (trimmed.contains('→')) {
          return sanitizeRouteStops(trimmed.split('→'));
        }
      }
    }
    return const [];
  }

  /// Etiqueta discreta legible de la app de navegación usada en el viaje, o `null` si fue `'none'`.
  String? get navigationAppDisplayLabel {
    switch (navigationApp) {
      case navAppGoogleMaps:
        return 'Google Maps';
      case navAppWaze:
        return 'Waze';
      case navAppInternalMap:
        return 'Mapa REstelar';
      case navAppNone:
      default:
        return null;
    }
  }

  /// Resumen legible de paradas (`A → B` o `A → B → C`), o `null` si hay menos de 2 paradas.
  String? get routeStopsSummary {
    if (routeStops.length < 2) return null;
    return routeStops.join(' → ');
  }

  /// Título legible para mostrar en el historial de Mis viajes.
  String get displayTitle {
    final clean = title?.trim();
    if (clean != null && clean.isNotEmpty) return clean;
    final hour = startedAt.hour;
    if (hour >= 5 && hour < 12) return 'Rodada de la mañana';
    if (hour >= 12 && hour < 18) return 'Rodada de la tarde';
    return 'Rodada nocturna';
  }

  TripSession copyWith({
    String? id,
    DateTime? startedAt,
    DateTime? endedAt,
    bool clearEndedAt = false,
    double? distanceKm,
    int? durationSeconds,
    TripRecordingMode? mode,
    bool? hadExternalNavigation,
    int? pointCount,
    double? estimatedAvgSpeedKmh,
    double? odometerStartKm,
    bool clearOdometerStartKm = false,
    double? odometerEndKm,
    bool clearOdometerEndKm = false,
    String? title,
    bool clearTitle = false,
    String? notes,
    bool clearNotes = false,
    String? motorcycleId,
    String? motorcycleName,
    int? receivedPointCount,
    int? discardedByAccuracyCount,
    int? discardedBySpeedCount,
    int? discardedByMinMoveCount,
    int? streamRecoveryCount,
    bool? incompleteGps,
    String? navigationApp,
    List<String>? routeStops,
    DateTime? updatedAt,
  }) {
    return TripSession(
      id: id ?? this.id,
      startedAt: startedAt ?? this.startedAt,
      endedAt: clearEndedAt ? null : (endedAt ?? this.endedAt),
      distanceKm: distanceKm ?? this.distanceKm,
      durationSeconds: durationSeconds ?? this.durationSeconds,
      mode: mode ?? this.mode,
      hadExternalNavigation:
          hadExternalNavigation ?? this.hadExternalNavigation,
      pointCount: pointCount ?? this.pointCount,
      estimatedAvgSpeedKmh: estimatedAvgSpeedKmh ?? this.estimatedAvgSpeedKmh,
      odometerStartKm: clearOdometerStartKm
          ? null
          : (odometerStartKm ?? this.odometerStartKm),
      odometerEndKm: clearOdometerEndKm
          ? null
          : (odometerEndKm ?? this.odometerEndKm),
      title: clearTitle ? null : (title ?? this.title),
      notes: clearNotes ? null : (notes ?? this.notes),
      motorcycleId: motorcycleId ?? this.motorcycleId,
      motorcycleName: motorcycleName ?? this.motorcycleName,
      receivedPointCount: receivedPointCount ?? this.receivedPointCount,
      discardedByAccuracyCount:
          discardedByAccuracyCount ?? this.discardedByAccuracyCount,
      discardedBySpeedCount:
          discardedBySpeedCount ?? this.discardedBySpeedCount,
      discardedByMinMoveCount:
          discardedByMinMoveCount ?? this.discardedByMinMoveCount,
      streamRecoveryCount: streamRecoveryCount ?? this.streamRecoveryCount,
      incompleteGps: incompleteGps ?? this.incompleteGps,
      navigationApp: navigationApp ?? this.navigationApp,
      routeStops: routeStops ?? this.routeStops,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'startedAt': startedAt.toIso8601String(),
    'endedAt': endedAt?.toIso8601String(),
    'distanceKm': distanceKm,
    'durationSeconds': durationSeconds,
    'mode': mode.wireValue,
    'hadExternalNavigation': hadExternalNavigation,
    'pointCount': pointCount,
    'estimatedAvgSpeedKmh': estimatedAvgSpeedKmh,
    'odometerStartKm': odometerStartKm,
    'odometerEndKm': odometerEndKm,
    if (title != null) 'title': title,
    if (notes != null) 'notes': notes,
    if (motorcycleId != null) 'motorcycleId': motorcycleId,
    if (motorcycleName != null) 'motorcycleName': motorcycleName,
    if (receivedPointCount != null) 'receivedPointCount': receivedPointCount,
    if (discardedByAccuracyCount != null)
      'discardedByAccuracyCount': discardedByAccuracyCount,
    if (discardedBySpeedCount != null)
      'discardedBySpeedCount': discardedBySpeedCount,
    if (discardedByMinMoveCount != null)
      'discardedByMinMoveCount': discardedByMinMoveCount,
    if (streamRecoveryCount != null) 'streamRecoveryCount': streamRecoveryCount,
    if (incompleteGps) 'incompleteGps': true,
    if (navigationApp != navAppNone) 'navigationApp': navigationApp,
    if (routeStops.isNotEmpty) 'routeStops': routeStops,
    if (updatedAt != null) 'updatedAt': updatedAt!.toUtc().toIso8601String(),
  };

  factory TripSession.fromJson(Map<String, dynamic> json) {
    final startedRaw = json['startedAt'] as String?;
    final endedRaw = json['endedAt'] as String?;
    final updatedRaw =
        (json['updatedAt'] ?? json['client_updated_at'] ?? json['updated_at'])
            as String?;
    final titleRaw = (json['title'] as String?)?.trim();
    final notesRaw = (json['notes'] as String?)?.trim();
    final motoIdRaw =
        (json['motorcycleId'] ?? json['motorcycle_id']) as String?;
    final motoNameRaw =
        (json['motorcycleName'] ?? json['motorcycle_name']) as String?;
    return TripSession(
      id: (json['id'] as String?) ?? '',
      startedAt:
          (startedRaw != null ? DateTime.tryParse(startedRaw) : null) ??
          DateTime.fromMillisecondsSinceEpoch(0),
      endedAt: endedRaw != null ? DateTime.tryParse(endedRaw) : null,
      distanceKm: (json['distanceKm'] as num?)?.toDouble() ?? 0.0,
      durationSeconds: (json['durationSeconds'] as num?)?.toInt() ?? 0,
      mode: TripRecordingMode.fromWireValue(json['mode'] as String?),
      hadExternalNavigation: json['hadExternalNavigation'] as bool? ?? false,
      pointCount: (json['pointCount'] as num?)?.toInt() ?? 0,
      estimatedAvgSpeedKmh:
          (json['estimatedAvgSpeedKmh'] as num?)?.toDouble() ?? 0.0,
      odometerStartKm: (json['odometerStartKm'] as num?)?.toDouble(),
      odometerEndKm: (json['odometerEndKm'] as num?)?.toDouble(),
      title: (titleRaw != null && titleRaw.isNotEmpty) ? titleRaw : null,
      notes: (notesRaw != null && notesRaw.isNotEmpty) ? notesRaw : null,
      motorcycleId: (motoIdRaw != null && motoIdRaw.trim().isNotEmpty)
          ? motoIdRaw.trim()
          : null,
      motorcycleName: (motoNameRaw != null && motoNameRaw.trim().isNotEmpty)
          ? motoNameRaw.trim()
          : null,
      receivedPointCount: (json['receivedPointCount'] as num?)?.toInt(),
      discardedByAccuracyCount:
          (json['discardedByAccuracyCount'] as num?)?.toInt(),
      discardedBySpeedCount: (json['discardedBySpeedCount'] as num?)?.toInt(),
      discardedByMinMoveCount:
          (json['discardedByMinMoveCount'] as num?)?.toInt(),
      streamRecoveryCount: (json['streamRecoveryCount'] as num?)?.toInt(),
      incompleteGps: _parseBool(
        json['incompleteGps'] ?? json['incomplete_gps'],
      ),
      navigationApp: normalizeNavigationApp(
        (json['navigationApp'] ?? json['navigation_app'])?.toString(),
      ),
      routeStops: parseRouteStops(json['routeStops'] ?? json['route_stops']),
      updatedAt: updatedRaw != null ? DateTime.tryParse(updatedRaw)?.toUtc() : null,
    );
  }

  static bool _parseBool(dynamic raw) {
    if (raw is bool) return raw;
    if (raw is num) return raw != 0;
    if (raw is String) {
      final clean = raw.trim().toLowerCase();
      return clean == 'true' || clean == '1' || clean == 'yes';
    }
    return false;
  }

  static bool _listEquals(List<String> a, List<String> b) {
    if (a.length != b.length) return false;
    for (int i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is TripSession &&
        other.id == id &&
        other.startedAt == startedAt &&
        other.endedAt == endedAt &&
        other.distanceKm == distanceKm &&
        other.durationSeconds == durationSeconds &&
        other.mode == mode &&
        other.hadExternalNavigation == hadExternalNavigation &&
        other.pointCount == pointCount &&
        other.estimatedAvgSpeedKmh == estimatedAvgSpeedKmh &&
        other.odometerStartKm == odometerStartKm &&
        other.odometerEndKm == odometerEndKm &&
        other.title == title &&
        other.notes == notes &&
        other.motorcycleId == motorcycleId &&
        other.motorcycleName == motorcycleName &&
        other.receivedPointCount == receivedPointCount &&
        other.discardedByAccuracyCount == discardedByAccuracyCount &&
        other.discardedBySpeedCount == discardedBySpeedCount &&
        other.discardedByMinMoveCount == discardedByMinMoveCount &&
        other.streamRecoveryCount == streamRecoveryCount &&
        other.incompleteGps == incompleteGps &&
        other.navigationApp == navigationApp &&
        _listEquals(other.routeStops, routeStops);
  }

  @override
  int get hashCode => Object.hashAll([
    id,
    startedAt,
    endedAt,
    distanceKm,
    durationSeconds,
    mode,
    hadExternalNavigation,
    pointCount,
    estimatedAvgSpeedKmh,
    odometerStartKm,
    odometerEndKm,
    title,
    notes,
    motorcycleId,
    motorcycleName,
    receivedPointCount,
    discardedByAccuracyCount,
    discardedBySpeedCount,
    discardedByMinMoveCount,
    streamRecoveryCount,
    incompleteGps,
    navigationApp,
    Object.hashAll(routeStops),
  ]);
}
