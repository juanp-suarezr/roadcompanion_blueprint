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

/// Perfil parametrizable de la motocicleta para intervalos de mantenimiento.
class MotoProfile {
  final MotoBrandPreset brandPreset;
  final String modelName;
  final bool hasFirstService;
  final double firstServiceKm;
  final double recurringServiceIntervalKm;
  final double chainIntervalKm;

  const MotoProfile({
    required this.brandPreset,
    required this.modelName,
    required this.hasFirstService,
    required this.firstServiceKm,
    required this.recurringServiceIntervalKm,
    required this.chainIntervalKm,
  });

  /// Preset por defecto para Royal Enfield (1.ª revisión 500 km → 5.000 km → +5.000 km; cadena cada 500 km).
  factory MotoProfile.royalEnfieldDefault({String modelName = 'Meteor 350'}) {
    return MotoProfile(
      brandPreset: MotoBrandPreset.royalEnfield,
      modelName: modelName,
      hasFirstService: true,
      firstServiceKm: 500.0,
      recurringServiceIntervalKm: 5000.0,
      chainIntervalKm: 500.0,
    );
  }

  /// Preset general para otras motocicletas (revisiones cada 3.000 km; cadena cada 500 km).
  factory MotoProfile.generalDefault({String modelName = 'Mi motocicleta'}) {
    return MotoProfile(
      brandPreset: MotoBrandPreset.other,
      modelName: modelName,
      hasFirstService: false,
      firstServiceKm: 500.0,
      recurringServiceIntervalKm: 3000.0,
      chainIntervalKm: 500.0,
    );
  }

  MotoProfile copyWith({
    MotoBrandPreset? brandPreset,
    String? modelName,
    bool? hasFirstService,
    double? firstServiceKm,
    double? recurringServiceIntervalKm,
    double? chainIntervalKm,
  }) {
    return MotoProfile(
      brandPreset: brandPreset ?? this.brandPreset,
      modelName: modelName ?? this.modelName,
      hasFirstService: hasFirstService ?? this.hasFirstService,
      firstServiceKm: firstServiceKm ?? this.firstServiceKm,
      recurringServiceIntervalKm:
          recurringServiceIntervalKm ?? this.recurringServiceIntervalKm,
      chainIntervalKm: chainIntervalKm ?? this.chainIntervalKm,
    );
  }

  Map<String, dynamic> toJson() => {
    'brandPreset': brandPreset.wireValue,
    'modelName': modelName,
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
    final rawModel = (json['modelName'] as String?)?.trim();
    return MotoProfile(
      brandPreset: preset,
      modelName: (rawModel != null && rawModel.isNotEmpty)
          ? rawModel
          : defaults.modelName,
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
        other.modelName == modelName &&
        other.hasFirstService == hasFirstService &&
        other.firstServiceKm == firstServiceKm &&
        other.recurringServiceIntervalKm == recurringServiceIntervalKm &&
        other.chainIntervalKm == chainIntervalKm;
  }

  @override
  int get hashCode => Object.hash(
    brandPreset,
    modelName,
    hasFirstService,
    firstServiceKm,
    recurringServiceIntervalKm,
    chainIntervalKm,
  );
}
