import 'moto_profile.dart';

/// Estado evaluado de un recordatorio de mantenimiento frente al odómetro estimado y la fecha actual.
enum MaintenanceStatus {
  /// Dentro de margen seguro.
  ok,

  /// Próximo a vencer (`<= 250 km` o `<= 15 días`).
  upcoming,

  /// Vencido (`<= 0 km` o fecha cumplida/superada).
  overdue;

  String get displayLabel {
    switch (this) {
      case MaintenanceStatus.ok:
        return 'Al día';
      case MaintenanceStatus.upcoming:
        return 'Próximo';
      case MaintenanceStatus.overdue:
        return 'Vencido';
    }
  }

  /// Prioridad de ordenamiento (mayor severidad primero).
  int get severityRank {
    switch (this) {
      case MaintenanceStatus.overdue:
        return 0;
      case MaintenanceStatus.upcoming:
        return 1;
      case MaintenanceStatus.ok:
        return 2;
    }
  }
}

/// Entidad inmutable de un recordatorio de mantenimiento por kilometraje y/o fecha.
class MaintenanceReminder {
  static const String categoryOil = 'oil';
  static const String categoryService = 'service';
  static const String categoryChain = 'chain';
  static const String categoryTires = 'tires';
  static const String categoryDocs = 'docs';
  static const String categoryOther = 'other';

  static const List<String> allCategories = [
    categoryOil,
    categoryService,
    categoryChain,
    categoryTires,
    categoryDocs,
    categoryOther,
  ];

  static const String triggerKm = 'km';
  static const String triggerDate = 'date';
  static const String triggerBoth = 'both';

  final String id;
  final String motorcycleId;
  final String title;
  final String category;
  final String triggerType;
  final double? lastServiceKm;
  final double? intervalKm;
  final double? nextDueKm;
  final double? nextOverrideDueKm;
  final double? recurringIntervalKm;
  final DateTime? purchaseDate;
  final DateTime? nextDueDate;
  final String? plate;
  final String? notes;
  final DateTime? updatedAt;
  final bool isActive;

  const MaintenanceReminder({
    required this.id,
    this.motorcycleId = MotoProfile.defaultPrimaryId,
    required this.title,
    this.category = categoryService,
    this.triggerType = triggerKm,
    this.lastServiceKm,
    this.intervalKm,
    this.nextDueKm,
    this.nextOverrideDueKm,
    this.recurringIntervalKm,
    this.purchaseDate,
    this.nextDueDate,
    this.plate,
    this.notes,
    this.updatedAt,
    this.isActive = true,
  });

  /// Etiqueta legible en español para [category].
  String get categoryLabel => labelForCategory(category);

  static String labelForCategory(String category) {
    switch (category) {
      case categoryOil:
        return 'Aceite';
      case categoryService:
        return 'Revisión';
      case categoryChain:
        return 'Cadena';
      case categoryTires:
        return 'Llantas';
      case categoryDocs:
        return 'Documentos';
      case categoryOther:
      default:
        return 'Otro';
    }
  }

  bool get usesKm => triggerType == triggerKm || triggerType == triggerBoth;
  bool get usesDate => triggerType == triggerDate || triggerType == triggerBoth;

  /// Kilometraje objetivo efectivo del próximo servicio.
  double? get effectiveNextDueKm {
    if (!usesKm) return null;
    if (nextDueKm != null) return nextDueKm;
    if (lastServiceKm != null && intervalKm != null && intervalKm! > 0) {
      return lastServiceKm! + intervalKm!;
    }
    return intervalKm;
  }

  MaintenanceReminder copyWith({
    String? id,
    String? motorcycleId,
    String? title,
    String? category,
    String? triggerType,
    double? lastServiceKm,
    bool clearLastServiceKm = false,
    double? intervalKm,
    bool clearIntervalKm = false,
    double? nextDueKm,
    bool clearNextDueKm = false,
    double? nextOverrideDueKm,
    bool clearNextOverrideDueKm = false,
    double? recurringIntervalKm,
    bool clearRecurringIntervalKm = false,
    DateTime? purchaseDate,
    bool clearPurchaseDate = false,
    DateTime? nextDueDate,
    bool clearNextDueDate = false,
    String? plate,
    bool clearPlate = false,
    String? notes,
    bool clearNotes = false,
    DateTime? updatedAt,
    bool? isActive,
  }) {
    return MaintenanceReminder(
      id: id ?? this.id,
      motorcycleId: motorcycleId ?? this.motorcycleId,
      title: title ?? this.title,
      category: category ?? this.category,
      triggerType: triggerType ?? this.triggerType,
      lastServiceKm: clearLastServiceKm
          ? null
          : (lastServiceKm ?? this.lastServiceKm),
      intervalKm: clearIntervalKm ? null : (intervalKm ?? this.intervalKm),
      nextDueKm: clearNextDueKm ? null : (nextDueKm ?? this.nextDueKm),
      nextOverrideDueKm: clearNextOverrideDueKm
          ? null
          : (nextOverrideDueKm ?? this.nextOverrideDueKm),
      recurringIntervalKm: clearRecurringIntervalKm
          ? null
          : (recurringIntervalKm ?? this.recurringIntervalKm),
      purchaseDate: clearPurchaseDate
          ? null
          : (purchaseDate ?? this.purchaseDate),
      nextDueDate: clearNextDueDate ? null : (nextDueDate ?? this.nextDueDate),
      plate: clearPlate ? null : (plate ?? this.plate),
      notes: clearNotes ? null : (notes ?? this.notes),
      updatedAt: updatedAt ?? this.updatedAt,
      isActive: isActive ?? this.isActive,
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'motorcycleId': motorcycleId,
    'title': title,
    'category': category,
    'triggerType': triggerType,
    'lastServiceKm': lastServiceKm,
    'intervalKm': intervalKm,
    'nextDueKm': nextDueKm,
    if (nextOverrideDueKm != null) 'nextOverrideDueKm': nextOverrideDueKm,
    if (recurringIntervalKm != null) 'recurringIntervalKm': recurringIntervalKm,
    if (purchaseDate != null) 'purchaseDate': purchaseDate!.toIso8601String(),
    'nextDueDate': nextDueDate?.toIso8601String(),
    if (plate != null && plate!.trim().isNotEmpty)
      'plate': MotoProfile.normalizePlate(plate),
    if (notes != null && notes!.trim().isNotEmpty) 'notes': notes!.trim(),
    if (updatedAt != null) 'updatedAt': updatedAt!.toUtc().toIso8601String(),
    'isActive': isActive,
  };

  factory MaintenanceReminder.fromJson(Map<String, dynamic> json) {
    final rawMotoId =
        (json['motorcycleId'] ?? json['motorcycle_local_uuid'] ?? json['motorcycle_id'])
            ?.toString()
            .trim();
    final purchaseRaw = (json['purchaseDate'] ?? json['purchase_date']) as String?;
    final dateRaw = (json['nextDueDate'] ?? json['next_due_date'] ?? json['due_date']) as String?;
    final rawPlate = MotoProfile.normalizePlate(
      (json['plate'] ?? json['plate_number']) as String?,
    );
    final rawNotes = (json['notes'] as String?)?.trim();
    final rawUpdated =
        (json['updatedAt'] ?? json['client_updated_at'] ?? json['updated_at'])
            as String?;
    final rawCategory =
        (json['category'] ?? json['type']) as String? ?? categoryOther;
    final safeCategory = allCategories.contains(rawCategory)
        ? rawCategory
        : categoryOther;
    final rawTrigger =
        (json['triggerType'] ?? json['trigger_type']) as String? ?? triggerKm;
    final safeTrigger =
        (rawTrigger == triggerKm ||
            rawTrigger == triggerDate ||
            rawTrigger == triggerBoth)
        ? rawTrigger
        : triggerKm;

    return MaintenanceReminder(
      id: (json['id'] ?? json['local_uuid'] ?? '').toString().trim(),
      motorcycleId: (rawMotoId != null && rawMotoId.isNotEmpty)
          ? rawMotoId
          : MotoProfile.defaultPrimaryId,
      title: (json['title'] as String?) ?? '',
      category: safeCategory,
      triggerType: safeTrigger,
      lastServiceKm:
          ((json['lastServiceKm'] ?? json['last_service_km']) as num?)
              ?.toDouble(),
      intervalKm:
          ((json['intervalKm'] ?? json['interval_km']) as num?)?.toDouble(),
      nextDueKm:
          ((json['nextDueKm'] ??
                      json['next_due_km'] ??
                      json['target_odometer_km'])
                  as num?)
              ?.toDouble(),
      nextOverrideDueKm:
          ((json['nextOverrideDueKm'] ?? json['next_override_due_km']) as num?)
              ?.toDouble(),
      recurringIntervalKm:
          ((json['recurringIntervalKm'] ?? json['recurring_interval_km'])
                  as num?)
              ?.toDouble(),
      purchaseDate: purchaseRaw != null ? DateTime.tryParse(purchaseRaw) : null,
      nextDueDate: dateRaw != null ? DateTime.tryParse(dateRaw) : null,
      plate: rawPlate,
      notes: (rawNotes != null && rawNotes.isNotEmpty) ? rawNotes : null,
      updatedAt: rawUpdated != null ? DateTime.tryParse(rawUpdated)?.toUtc() : null,
      isActive: (json['isActive'] ?? json['is_active']) as bool? ?? true,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is MaintenanceReminder &&
        other.id == id &&
        other.motorcycleId == motorcycleId &&
        other.title == title &&
        other.category == category &&
        other.triggerType == triggerType &&
        other.lastServiceKm == lastServiceKm &&
        other.intervalKm == intervalKm &&
        other.nextDueKm == nextDueKm &&
        other.nextOverrideDueKm == nextOverrideDueKm &&
        other.recurringIntervalKm == recurringIntervalKm &&
        other.purchaseDate == purchaseDate &&
        other.nextDueDate == nextDueDate &&
        other.plate == plate &&
        other.notes == notes &&
        other.updatedAt == updatedAt &&
        other.isActive == isActive;
  }

  @override
  int get hashCode => Object.hash(
    id,
    motorcycleId,
    title,
    category,
    triggerType,
    lastServiceKm,
    intervalKm,
    nextDueKm,
    nextOverrideDueKm,
    recurringIntervalKm,
    purchaseDate,
    nextDueDate,
    plate,
    notes,
    updatedAt,
    isActive,
  );
}

/// Resultado evaluado de un [MaintenanceReminder] en un instante y odómetro dados.
class MaintenanceEvaluation {
  final MaintenanceReminder reminder;
  final MaintenanceStatus status;
  final double? remainingKm;
  final int? remainingDays;
  final double progress;

  const MaintenanceEvaluation({
    required this.reminder,
    required this.status,
    this.remainingKm,
    this.remainingDays,
    this.progress = 0.0,
  });
}
