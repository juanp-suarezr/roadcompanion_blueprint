/// Preset de marca/plan de mantenimiento base para la motocicleta.
enum MotoBrandPreset {
  royalEnfield,
  other;

  String get wireValue {
    switch (this) {
      case MotoBrandPreset.royalEnfield:
        return 'royal_enfield';
      case MotoBrandPreset.other:
        return 'other';
    }
  }

  String get displayLabel {
    switch (this) {
      case MotoBrandPreset.royalEnfield:
        return 'Royal Enfield';
      case MotoBrandPreset.other:
        return 'Otra moto';
    }
  }

  static MotoBrandPreset fromWireValue(String? raw) {
    switch (raw) {
      case 'other':
      case 'general':
        return MotoBrandPreset.other;
      case 'royal_enfield':
      case 'royalEnfield':
      default:
        return MotoBrandPreset.royalEnfield;
    }
  }
}

/// Perfil parametrizable de la motocicleta (identidad e intervalos de mantenimiento).
class MotoProfile {
  static const Object _unset = Object();

  final MotoBrandPreset brandPreset;
  final String brand;
  final String modelName;
  final String? color;
  final int? modelYear;
  final bool hasFirstService;
  final double firstServiceKm;
  final double recurringServiceIntervalKm;
  final double chainIntervalKm;

  const MotoProfile({
    required this.brandPreset,
    String? brand,
    required this.modelName,
    this.color,
    this.modelYear,
    required this.hasFirstService,
    required this.firstServiceKm,
    required this.recurringServiceIntervalKm,
    required this.chainIntervalKm,
  }) : brand =
           brand ??
           (brandPreset == MotoBrandPreset.royalEnfield
               ? 'Royal Enfield'
               : 'Otra moto');

  /// Preset por defecto para Royal Enfield (1.ª revisión 500 km → 5.000 km → +5.000 km; cadena cada 500 km).
  factory MotoProfile.royalEnfieldDefault({
    String modelName = 'Meteor 350',
    String? color,
    int? modelYear,
  }) {
    return MotoProfile(
      brandPreset: MotoBrandPreset.royalEnfield,
      brand: 'Royal Enfield',
      modelName: modelName,
      color: color,
      modelYear: modelYear,
      hasFirstService: true,
      firstServiceKm: 500.0,
      recurringServiceIntervalKm: 5000.0,
      chainIntervalKm: 500.0,
    );
  }

  /// Preset general para otras motocicletas (revisiones cada 3.000 km; cadena cada 500 km).
  factory MotoProfile.generalDefault({
    String brand = 'Otra moto',
    String modelName = 'Mi motocicleta',
    String? color,
    int? modelYear,
  }) {
    return MotoProfile(
      brandPreset: MotoBrandPreset.other,
      brand: brand,
      modelName: modelName,
      color: color,
      modelYear: modelYear,
      hasFirstService: false,
      firstServiceKm: 500.0,
      recurringServiceIntervalKm: 3000.0,
      chainIntervalKm: 500.0,
    );
  }

  MotoProfile copyWith({
    MotoBrandPreset? brandPreset,
    String? brand,
    String? modelName,
    Object? color = _unset,
    Object? modelYear = _unset,
    bool? hasFirstService,
    double? firstServiceKm,
    double? recurringServiceIntervalKm,
    double? chainIntervalKm,
  }) {
    return MotoProfile(
      brandPreset: brandPreset ?? this.brandPreset,
      brand: brand ?? this.brand,
      modelName: modelName ?? this.modelName,
      color: identical(color, _unset) ? this.color : color as String?,
      modelYear: identical(modelYear, _unset)
          ? this.modelYear
          : modelYear as int?,
      hasFirstService: hasFirstService ?? this.hasFirstService,
      firstServiceKm: firstServiceKm ?? this.firstServiceKm,
      recurringServiceIntervalKm:
          recurringServiceIntervalKm ?? this.recurringServiceIntervalKm,
      chainIntervalKm: chainIntervalKm ?? this.chainIntervalKm,
    );
  }

  Map<String, dynamic> toJson() => {
    'brandPreset': brandPreset.wireValue,
    'brand': brand,
    'modelName': modelName,
    if (color != null && color!.trim().isNotEmpty) 'color': color!.trim(),
    if (modelYear != null) 'modelYear': modelYear,
    'hasFirstService': hasFirstService,
    'firstServiceKm': firstServiceKm,
    'recurringServiceIntervalKm': recurringServiceIntervalKm,
    'chainIntervalKm': chainIntervalKm,
  };

  factory MotoProfile.fromJson(Map<String, dynamic> json) {
    final preset = MotoBrandPreset.fromWireValue(
      json['brandPreset'] as String?,
    );
    final defaults = preset == MotoBrandPreset.royalEnfield
        ? MotoProfile.royalEnfieldDefault()
        : MotoProfile.generalDefault();
    final rawBrand = (json['brand'] as String?)?.trim();
    final rawModel = (json['modelName'] as String?)?.trim();
    final rawColor = (json['color'] as String?)?.trim();
    final rawYear = json['modelYear'] ?? json['model_year'];
    final parsedYear = rawYear is num
        ? rawYear.toInt()
        : (rawYear is String ? int.tryParse(rawYear.trim()) : null);

    return MotoProfile(
      brandPreset: preset,
      brand: (rawBrand != null && rawBrand.isNotEmpty)
          ? rawBrand
          : defaults.brand,
      modelName: (rawModel != null && rawModel.isNotEmpty)
          ? rawModel
          : defaults.modelName,
      color: (rawColor != null && rawColor.isNotEmpty) ? rawColor : null,
      modelYear: (parsedYear != null && parsedYear >= 1950 && parsedYear <= 2100)
          ? parsedYear
          : null,
      hasFirstService:
          json['hasFirstService'] as bool? ?? defaults.hasFirstService,
      firstServiceKm:
          (json['firstServiceKm'] as num?)?.toDouble() ??
          defaults.firstServiceKm,
      recurringServiceIntervalKm:
          (json['recurringServiceIntervalKm'] as num?)?.toDouble() ??
          defaults.recurringServiceIntervalKm,
      chainIntervalKm:
          (json['chainIntervalKm'] as num?)?.toDouble() ??
          defaults.chainIntervalKm,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is MotoProfile &&
        other.brandPreset == brandPreset &&
        other.brand == brand &&
        other.modelName == modelName &&
        other.color == color &&
        other.modelYear == modelYear &&
        other.hasFirstService == hasFirstService &&
        other.firstServiceKm == firstServiceKm &&
        other.recurringServiceIntervalKm == recurringServiceIntervalKm &&
        other.chainIntervalKm == chainIntervalKm;
  }

  @override
  int get hashCode => Object.hash(
    brandPreset,
    brand,
    modelName,
    color,
    modelYear,
    hasFirstService,
    firstServiceKm,
    recurringServiceIntervalKm,
    chainIntervalKm,
  );
}
