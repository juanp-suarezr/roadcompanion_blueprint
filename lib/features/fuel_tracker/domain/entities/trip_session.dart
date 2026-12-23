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
        return 'Navegación Estela';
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

  const TripSession({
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
  });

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
  };

  factory TripSession.fromJson(Map<String, dynamic> json) {
    final startedRaw = json['startedAt'] as String?;
    final endedRaw = json['endedAt'] as String?;
    final titleRaw = (json['title'] as String?)?.trim();
    final notesRaw = (json['notes'] as String?)?.trim();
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
    );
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
        other.notes == notes;
  }

  @override
  int get hashCode => Object.hash(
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
  );
}
