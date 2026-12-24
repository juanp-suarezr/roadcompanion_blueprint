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

/// Perfil parametrizable de una motocicleta dentro del garaje multi-moto
/// (identidad, MAC opcional del Tripper Pod e intervalos de mantenimiento).
class MotoProfile {
  static const Object _unset = Object();
  static const String defaultPrimaryId = 'moto_primary';

  /// Patrón oficial colombiano de placa para moto (`ABC12D`) o vehículo (`ABC123`).
  static final RegExp platePattern = RegExp(
    r'^(?:[A-Z]{3}[0-9]{2}[A-Z]|[A-Z]{3}[0-9]{3})$',
  );

  final String id;
  final String? nickname;
  final MotoBrandPreset brandPreset;
  final String brand;
  final String modelName;
  final String? color;
  final int? modelYear;
  final String? plate;
  final String? tripperMacAddress;
  final double? odometerKm;
  final DateTime? updatedAt;
  final bool hasFirstService;
  final double firstServiceKm;
  final double recurringServiceIntervalKm;
  final double chainIntervalKm;

  const MotoProfile({
    this.id = defaultPrimaryId,
    this.nickname,
    required this.brandPreset,
    String? brand,
    required this.modelName,
    this.color,
    this.modelYear,
    this.plate,
    this.tripperMacAddress,
    this.odometerKm,
    this.updatedAt,
    required this.hasFirstService,
    required this.firstServiceKm,
    required this.recurringServiceIntervalKm,
    required this.chainIntervalKm,
  }) : brand =
           brand ??
           (brandPreset == MotoBrandPreset.royalEnfield
               ? 'Royal Enfield'
               : 'Otra moto');

  /// Normaliza una placa eliminando espacios/guiones y pasando a mayúsculas.
  static String? normalizePlate(String? raw) {
    if (raw == null) return null;
    final clean = raw.trim().replaceAll(RegExp(r'[\s-]+'), '').toUpperCase();
    return clean.isEmpty ? null : clean;
  }

  /// Valida el formato de placa (`^[A-Z]{3}[0-9]{2}[A-Z]$` o `^[A-Z]{3}[0-9]{3}$`).
  static bool isValidPlate(String? raw) {
    final normalized = normalizePlate(raw);
    if (normalized == null) return false;
    return platePattern.hasMatch(normalized);
  }

  /// Normaliza una dirección MAC Bluetooth a mayúsculas (`AA:BB:CC:DD:EE:FF`).
  static String? normalizeMac(String? raw) {
    if (raw == null) return null;
    final clean = raw.trim().toUpperCase();
    return clean.isEmpty ? null : clean;
  }

  /// Nombre principal visible (apodo si existe, o modelo).
  String get displayName {
    final nick = nickname?.trim();
    if (nick != null && nick.isNotEmpty) return nick;
    return modelName;
  }

  /// Etiqueta corta legible (ej. `StormBlue · Meteor 350` o `Yamaha MT-03`).
  String get shortLabel {
    final nick = nickname?.trim();
    if (nick != null && nick.isNotEmpty && nick.toLowerCase() != modelName.toLowerCase()) {
      return '$nick · $modelName';
    }
    return '$brand $modelName';
  }

  bool get hasTripperMac =>
      tripperMacAddress != null && tripperMacAddress!.trim().isNotEmpty;

  /// Preset por defecto para Royal Enfield (1.ª revisión 500 km → 5.000 km → +5.000 km; cadena cada 500 km).
  factory MotoProfile.royalEnfieldDefault({
    String id = defaultPrimaryId,
    String? nickname,
    String modelName = 'Meteor 350',
    String? color,
    int? modelYear,
    String? plate,
    String? tripperMacAddress,
  }) {
    return MotoProfile(
      id: id,
      nickname: nickname,
      brandPreset: MotoBrandPreset.royalEnfield,
      brand: 'Royal Enfield',
      modelName: modelName,
      color: color,
      modelYear: modelYear,
      plate: normalizePlate(plate),
      tripperMacAddress: normalizeMac(tripperMacAddress),
      hasFirstService: true,
      firstServiceKm: 500.0,
      recurringServiceIntervalKm: 5000.0,
      chainIntervalKm: 500.0,
    );
  }

  /// Preset general para otras motocicletas (revisiones cada 3.000 km; cadena cada 500 km).
  factory MotoProfile.generalDefault({
    String id = defaultPrimaryId,
    String? nickname,
    String brand = 'Otra moto',
    String modelName = 'Mi motocicleta',
    String? color,
    int? modelYear,
    String? plate,
    String? tripperMacAddress,
  }) {
    return MotoProfile(
      id: id,
      nickname: nickname,
      brandPreset: MotoBrandPreset.other,
      brand: brand,
      modelName: modelName,
      color: color,
      modelYear: modelYear,
      plate: normalizePlate(plate),
      tripperMacAddress: normalizeMac(tripperMacAddress),
      hasFirstService: false,
      firstServiceKm: 500.0,
      recurringServiceIntervalKm: 3000.0,
      chainIntervalKm: 500.0,
    );
  }

  MotoProfile copyWith({
    String? id,
    Object? nickname = _unset,
    MotoBrandPreset? brandPreset,
    String? brand,
    String? modelName,
    Object? color = _unset,
    Object? modelYear = _unset,
    Object? plate = _unset,
    Object? tripperMacAddress = _unset,
    Object? odometerKm = _unset,
    Object? updatedAt = _unset,
    bool? hasFirstService,
    double? firstServiceKm,
    double? recurringServiceIntervalKm,
    double? chainIntervalKm,
  }) {
    final nextNick = identical(nickname, _unset)
        ? this.nickname
        : nickname as String?;
    final nextPlate = identical(plate, _unset)
        ? this.plate
        : normalizePlate(plate as String?);
    final nextMac = identical(tripperMacAddress, _unset)
        ? this.tripperMacAddress
        : normalizeMac(tripperMacAddress as String?);
    return MotoProfile(
      id: id ?? this.id,
      nickname: (nextNick != null && nextNick.trim().isNotEmpty)
          ? nextNick.trim()
          : null,
      brandPreset: brandPreset ?? this.brandPreset,
      brand: brand ?? this.brand,
      modelName: modelName ?? this.modelName,
      color: identical(color, _unset) ? this.color : color as String?,
      modelYear: identical(modelYear, _unset)
          ? this.modelYear
          : modelYear as int?,
      plate: nextPlate,
      tripperMacAddress: nextMac,
      odometerKm: identical(odometerKm, _unset)
          ? this.odometerKm
          : odometerKm as double?,
      updatedAt: identical(updatedAt, _unset)
          ? this.updatedAt
          : updatedAt as DateTime?,
      hasFirstService: hasFirstService ?? this.hasFirstService,
      firstServiceKm: firstServiceKm ?? this.firstServiceKm,
      recurringServiceIntervalKm:
          recurringServiceIntervalKm ?? this.recurringServiceIntervalKm,
      chainIntervalKm: chainIntervalKm ?? this.chainIntervalKm,
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    if (nickname != null && nickname!.trim().isNotEmpty)
      'nickname': nickname!.trim(),
    'brandPreset': brandPreset.wireValue,
    'brand': brand,
    'modelName': modelName,
    if (color != null && color!.trim().isNotEmpty) 'color': color!.trim(),
    if (modelYear != null) 'modelYear': modelYear,
    if (plate != null && plate!.trim().isNotEmpty)
      'plate': normalizePlate(plate),
    if (tripperMacAddress != null && tripperMacAddress!.trim().isNotEmpty)
      'tripperMacAddress': normalizeMac(tripperMacAddress),
    if (odometerKm != null && odometerKm!.isFinite && odometerKm! >= 0)
      'odometerKm': odometerKm,
    if (updatedAt != null) 'updatedAt': updatedAt!.toUtc().toIso8601String(),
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
    final rawId = (json['id'] as String?)?.trim();
    final rawNickname = (json['nickname'] as String?)?.trim();
    final rawBrand = (json['brand'] as String?)?.trim();
    final rawModel = (json['modelName'] as String?)?.trim();
    final rawColor = (json['color'] as String?)?.trim();
    final rawPlate = (json['plate'] ?? json['license_plate']) as String?;
    final rawMac =
        (json['tripperMacAddress'] ?? json['tripper_mac_address']) as String?;
    final rawYear = json['modelYear'] ?? json['model_year'];
    final parsedYear = rawYear is num
        ? rawYear.toInt()
        : (rawYear is String ? int.tryParse(rawYear.trim()) : null);
    final rawOdo = json['odometerKm'] ?? json['odometer_km'];
    final parsedOdo = rawOdo is num
        ? rawOdo.toDouble()
        : (rawOdo is String ? double.tryParse(rawOdo.trim()) : null);
    final rawUpdatedAt =
        (json['updatedAt'] ?? json['updated_at'] ?? json['client_updated_at'])
            as String?;
    final parsedUpdatedAt = rawUpdatedAt != null
        ? DateTime.tryParse(rawUpdatedAt.trim())
        : null;

    return MotoProfile(
      id: (rawId != null && rawId.isNotEmpty) ? rawId : defaultPrimaryId,
      nickname: (rawNickname != null && rawNickname.isNotEmpty)
          ? rawNickname
          : null,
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
      plate: normalizePlate(rawPlate),
      tripperMacAddress: normalizeMac(rawMac),
      odometerKm: (parsedOdo != null && parsedOdo.isFinite && parsedOdo >= 0)
          ? parsedOdo
          : null,
      updatedAt: parsedUpdatedAt,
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
        other.id == id &&
        other.nickname == nickname &&
        other.brandPreset == brandPreset &&
        other.brand == brand &&
        other.modelName == modelName &&
        other.color == color &&
        other.modelYear == modelYear &&
        other.plate == plate &&
        other.tripperMacAddress == tripperMacAddress &&
        other.odometerKm == odometerKm &&
        other.updatedAt == updatedAt &&
        other.hasFirstService == hasFirstService &&
        other.firstServiceKm == firstServiceKm &&
        other.recurringServiceIntervalKm == recurringServiceIntervalKm &&
        other.chainIntervalKm == chainIntervalKm;
  }

  @override
  int get hashCode => Object.hash(
    id,
    nickname,
    brandPreset,
    brand,
    modelName,
    color,
    modelYear,
    plate,
    tripperMacAddress,
    odometerKm,
    updatedAt,
    hasFirstService,
    firstServiceKm,
    recurringServiceIntervalKm,
    chainIntervalKm,
  );
}
