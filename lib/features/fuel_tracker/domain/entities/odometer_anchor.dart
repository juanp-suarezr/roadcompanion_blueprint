/// Origen del ancla de odómetro utilizada como base para estimar el kilometraje actual.
enum OdometerAnchorSource {
  /// Kilometraje inicial ingresado por primera vez por el usuario.
  initial,

  /// Ajuste manual realizado por el usuario para sincronizar con el tablero real.
  manualAdjust,

  /// Ancla derivada de una tanqueada registrada manualmente.
  fuelLog;

  String get wireValue {
    switch (this) {
      case OdometerAnchorSource.initial:
        return 'initial';
      case OdometerAnchorSource.manualAdjust:
        return 'manual_adjust';
      case OdometerAnchorSource.fuelLog:
        return 'fuel_log';
    }
  }

  static OdometerAnchorSource fromWireValue(String? raw) {
    switch (raw) {
      case 'manual_adjust':
      case 'manualAdjust':
        return OdometerAnchorSource.manualAdjust;
      case 'fuel_log':
      case 'fuelLog':
        return OdometerAnchorSource.fuelLog;
      case 'initial':
      default:
        return OdometerAnchorSource.initial;
    }
  }
}

/// Ancla inmutable del odómetro real del tablero, desacoplada del registro de tanqueadas.
class OdometerAnchor {
  final double odometerKm;
  final DateTime timestamp;
  final OdometerAnchorSource source;
  final double? previousEstimatedKm;
  final double? deltaKm;

  const OdometerAnchor({
    required this.odometerKm,
    required this.timestamp,
    required this.source,
    this.previousEstimatedKm,
    this.deltaKm,
  });

  OdometerAnchor copyWith({
    double? odometerKm,
    DateTime? timestamp,
    OdometerAnchorSource? source,
    double? previousEstimatedKm,
    double? deltaKm,
  }) {
    return OdometerAnchor(
      odometerKm: odometerKm ?? this.odometerKm,
      timestamp: timestamp ?? this.timestamp,
      source: source ?? this.source,
      previousEstimatedKm: previousEstimatedKm ?? this.previousEstimatedKm,
      deltaKm: deltaKm ?? this.deltaKm,
    );
  }

  Map<String, dynamic> toJson() => {
    'odometerKm': odometerKm,
    'timestamp': timestamp.toIso8601String(),
    'source': source.wireValue,
    'previousEstimatedKm': previousEstimatedKm,
    'deltaKm': deltaKm,
  };

  factory OdometerAnchor.fromJson(Map<String, dynamic> json) {
    final tsRaw = json['timestamp'] as String?;
    return OdometerAnchor(
      odometerKm: (json['odometerKm'] as num?)?.toDouble() ?? 0.0,
      timestamp:
          (tsRaw != null ? DateTime.tryParse(tsRaw) : null) ??
          DateTime.fromMillisecondsSinceEpoch(0),
      source: OdometerAnchorSource.fromWireValue(json['source'] as String?),
      previousEstimatedKm: (json['previousEstimatedKm'] as num?)?.toDouble(),
      deltaKm: (json['deltaKm'] as num?)?.toDouble(),
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is OdometerAnchor &&
        other.odometerKm == odometerKm &&
        other.timestamp == timestamp &&
        other.source == source &&
        other.previousEstimatedKm == previousEstimatedKm &&
        other.deltaKm == deltaKm;
  }

  @override
  int get hashCode =>
      Object.hash(odometerKm, timestamp, source, previousEstimatedKm, deltaKm);
}
