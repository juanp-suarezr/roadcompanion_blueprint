/// Registro inmutable de una tanqueada de combustible de la motocicleta.
class FuelLog {
  static const String unitGallons = 'gal';
  static const String unitLiters = 'L';
  static const String defaultCurrency = 'COP';

  static const Object _unset = Object();

  final String id;
  final String? motorcycleId;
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
  final DateTime? updatedAt;

  const FuelLog({
    required this.id,
    this.motorcycleId,
    required this.timestamp,
    required this.odometerKm,
    required this.volumeAmount,
    this.volumeUnit = unitGallons,
    required this.totalCost,
    this.currency = defaultCurrency,
    this.isFullTank = true,
    this.stationName,
    this.notes,
    this.updatedAt,
  });

  /// Precio unitario aproximado por galón o litro.
  double get pricePerUnit => volumeAmount > 0 ? totalCost / volumeAmount : 0.0;

  FuelLog copyWith({
    String? id,
    Object? motorcycleId = _unset,
    DateTime? timestamp,
    double? odometerKm,
    double? volumeAmount,
    String? volumeUnit,
    double? totalCost,
    String? currency,
    bool? isFullTank,
    Object? stationName = _unset,
    Object? notes = _unset,
    Object? updatedAt = _unset,
  }) {
    return FuelLog(
      id: id ?? this.id,
      motorcycleId: identical(motorcycleId, _unset)
          ? this.motorcycleId
          : motorcycleId as String?,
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
      updatedAt: identical(updatedAt, _unset)
          ? this.updatedAt
          : updatedAt as DateTime?,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      if (motorcycleId != null && motorcycleId!.trim().isNotEmpty)
        'motorcycleId': motorcycleId!.trim(),
      'timestamp': timestamp.toIso8601String(),
      'odometerKm': odometerKm,
      'volumeAmount': volumeAmount,
      'volumeUnit': volumeUnit,
      'totalCost': totalCost,
      'currency': currency,
      'isFullTank': isFullTank,
      'stationName': stationName,
      'notes': notes,
      if (updatedAt != null) 'updatedAt': updatedAt!.toUtc().toIso8601String(),
    };
  }

  factory FuelLog.fromJson(Map<String, dynamic> json) {
    final rawUnit =
        ((json['volumeUnit'] ?? json['volume_unit']) as String? ?? unitGallons)
            .trim();
    final normalizedUnit = rawUnit.toUpperCase() == 'L'
        ? unitLiters
        : unitGallons;
    final rawCurrency = (json['currency'] as String? ?? defaultCurrency).trim();
    final rawTimestamp =
        (json['timestamp'] ?? json['logged_at']) as String?;
    final parsedTimestamp = rawTimestamp != null
        ? DateTime.tryParse(rawTimestamp) ??
              DateTime.fromMillisecondsSinceEpoch(0)
        : DateTime.fromMillisecondsSinceEpoch(0);
    final rawMotoId =
        (json['motorcycleId'] ??
                json['motorcycle_local_uuid'] ??
                json['motorcycle_id'])
            ?.toString()
            .trim();
    final rawUpdated =
        (json['updatedAt'] ?? json['client_updated_at'] ?? json['updated_at'])
            as String?;

    return FuelLog(
      id: (json['id'] ?? json['local_uuid'] ?? '').toString().trim(),
      motorcycleId: (rawMotoId != null && rawMotoId.isNotEmpty)
          ? rawMotoId
          : null,
      timestamp: parsedTimestamp,
      odometerKm:
          ((json['odometerKm'] ?? json['odometer_km']) as num?)?.toDouble() ??
          0.0,
      volumeAmount:
          ((json['volumeAmount'] ?? json['volume_amount'] ?? json['volume'])
                  as num?)
              ?.toDouble() ??
          0.0,
      volumeUnit: normalizedUnit,
      totalCost:
          ((json['totalCost'] ?? json['total_cost']) as num?)?.toDouble() ??
          0.0,
      currency: rawCurrency.isNotEmpty ? rawCurrency : defaultCurrency,
      isFullTank: _parseBool(
        json['isFullTank'] ?? json['is_full_tank'],
        fallback: true,
      ),
      stationName: ((json['stationName'] ?? json['station_name']) as String?)
          ?.trim(),
      notes: (json['notes'] as String?)?.trim(),
      updatedAt:
          rawUpdated != null ? DateTime.tryParse(rawUpdated)?.toUtc() : null,
    );
  }

  static bool _parseBool(dynamic raw, {required bool fallback}) {
    if (raw is bool) return raw;
    if (raw is num) return raw != 0;
    if (raw is String) {
      final clean = raw.trim().toLowerCase();
      if (clean == 'true' || clean == '1' || clean == 'yes') return true;
      if (clean == 'false' || clean == '0' || clean == 'no') return false;
    }
    return fallback;
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is FuelLog &&
        other.id == id &&
        other.motorcycleId == motorcycleId &&
        other.timestamp.isAtSameMomentAs(timestamp) &&
        other.odometerKm == odometerKm &&
        other.volumeAmount == volumeAmount &&
        other.volumeUnit == volumeUnit &&
        other.totalCost == totalCost &&
        other.currency == currency &&
        other.isFullTank == isFullTank &&
        other.stationName == stationName &&
        other.notes == notes &&
        other.updatedAt == updatedAt;
  }

  @override
  int get hashCode => Object.hash(
    id,
    motorcycleId,
    timestamp.millisecondsSinceEpoch,
    odometerKm,
    volumeAmount,
    volumeUnit,
    totalCost,
    currency,
    isFullTank,
    stationName,
    notes,
    updatedAt,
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
