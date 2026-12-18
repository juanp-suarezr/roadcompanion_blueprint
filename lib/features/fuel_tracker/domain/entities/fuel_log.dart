/// Registro inmutable de una tanqueada de combustible de la motocicleta.
class FuelLog {
  static const String unitGallons = 'gal';
  static const String unitLiters = 'L';
  static const String defaultCurrency = 'COP';

  static const Object _unset = Object();

  final String id;
  final DateTime timestamp;
  final double odometerKm;
  final double volumeAmount;

  /// Unidad de volumen: `'gal'` (galones US) o `'L'` (litros).
  final String volumeUnit;
  final double totalCost;
  final String currency;
  final bool isFullTank;
  final String? stationName;
  final String? notes;

  const FuelLog({
    required this.id,
    required this.timestamp,
    required this.odometerKm,
    required this.volumeAmount,
    this.volumeUnit = unitGallons,
    required this.totalCost,
    this.currency = defaultCurrency,
    this.isFullTank = true,
    this.stationName,
    this.notes,
  });

  /// Precio unitario aproximado por galón o litro.
  double get pricePerUnit => volumeAmount > 0 ? totalCost / volumeAmount : 0.0;

  FuelLog copyWith({
    String? id,
    DateTime? timestamp,
    double? odometerKm,
    double? volumeAmount,
    String? volumeUnit,
    double? totalCost,
    String? currency,
    bool? isFullTank,
    Object? stationName = _unset,
    Object? notes = _unset,
  }) {
    return FuelLog(
      id: id ?? this.id,
      timestamp: timestamp ?? this.timestamp,
      odometerKm: odometerKm ?? this.odometerKm,
      volumeAmount: volumeAmount ?? this.volumeAmount,
      volumeUnit: volumeUnit ?? this.volumeUnit,
      totalCost: totalCost ?? this.totalCost,
      currency: currency ?? this.currency,
      isFullTank: isFullTank ?? this.isFullTank,
      stationName: identical(stationName, _unset)
          ? this.stationName
          : stationName as String?,
      notes: identical(notes, _unset) ? this.notes : notes as String?,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'timestamp': timestamp.toIso8601String(),
      'odometerKm': odometerKm,
      'volumeAmount': volumeAmount,
      'volumeUnit': volumeUnit,
      'totalCost': totalCost,
      'currency': currency,
      'isFullTank': isFullTank,
      'stationName': stationName,
      'notes': notes,
    };
  }

  factory FuelLog.fromJson(Map<String, dynamic> json) {
    final rawUnit = (json['volumeUnit'] as String? ?? unitGallons).trim();
    final normalizedUnit = rawUnit.toUpperCase() == 'L'
        ? unitLiters
        : unitGallons;
    final rawCurrency = (json['currency'] as String? ?? defaultCurrency).trim();
    final rawTimestamp = json['timestamp'] as String?;
    final parsedTimestamp = rawTimestamp != null
        ? DateTime.tryParse(rawTimestamp) ??
              DateTime.fromMillisecondsSinceEpoch(0)
        : DateTime.fromMillisecondsSinceEpoch(0);

    return FuelLog(
      id: (json['id'] as String? ?? '').trim(),
      timestamp: parsedTimestamp,
      odometerKm: (json['odometerKm'] as num?)?.toDouble() ?? 0.0,
      volumeAmount: (json['volumeAmount'] as num?)?.toDouble() ?? 0.0,
      volumeUnit: normalizedUnit,
      totalCost: (json['totalCost'] as num?)?.toDouble() ?? 0.0,
      currency: rawCurrency.isNotEmpty ? rawCurrency : defaultCurrency,
      isFullTank: json['isFullTank'] as bool? ?? true,
      stationName: (json['stationName'] as String?)?.trim(),
      notes: (json['notes'] as String?)?.trim(),
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is FuelLog &&
        other.id == id &&
        other.timestamp.isAtSameMomentAs(timestamp) &&
        other.odometerKm == odometerKm &&
        other.volumeAmount == volumeAmount &&
        other.volumeUnit == volumeUnit &&
        other.totalCost == totalCost &&
        other.currency == currency &&
        other.isFullTank == isFullTank &&
        other.stationName == stationName &&
        other.notes == notes;
  }

  @override
  int get hashCode => Object.hash(
    id,
    timestamp.millisecondsSinceEpoch,
    odometerKm,
    volumeAmount,
    volumeUnit,
    totalCost,
    currency,
    isFullTank,
    stationName,
    notes,
  );

  @override
  String toString() =>
      'FuelLog(id: $id, odometerKm: $odometerKm, volume: $volumeAmount $volumeUnit, totalCost: $totalCost $currency, isFullTank: $isFullTank)';
}

/// Resultado del último cálculo de consumo real tanque-a-tanque.
class FuelConsumptionSummary {
  /// Rendimiento calculado en `km/gal` o `km/L`.
  final double value;

  /// Etiqueta de unidad (`'km/gal'` o `'km/L'`).
  final String unitLabel;

  /// Distancia recorrida entre los dos tanqueos completos en kilómetros.
  final double distanceKm;

  /// Volumen consumido total en la unidad del tanqueo más reciente.
  final double volumeUsed;

  const FuelConsumptionSummary({
    required this.value,
    required this.unitLabel,
    required this.distanceKm,
    required this.volumeUsed,
  });

  String get formatted => '${value.toStringAsFixed(1)} $unitLabel';
}
