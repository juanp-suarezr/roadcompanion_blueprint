import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../entitlements/domain/entities/feature_key.dart';
import '../../../entitlements/domain/services/entitlement_service.dart';
import '../../../fuel_tracker/domain/services/fuel_analytics_service.dart';
import '../../infrastructure/repositories/shared_preferences_maintenance_repository.dart';
import '../entities/maintenance_reminder.dart';
import '../entities/moto_profile.dart';
import '../repositories/maintenance_repository.dart';

/// Excepción lanzada cuando un usuario en plan Gratis intenta crear más de 2
/// recordatorios de mantenimiento activos sin contar con `FeatureKey.unlimitedMaintenance`.
class FreeMaintenanceLimitException implements Exception {
  final int maxFreeReminders;

  const FreeMaintenanceLimitException({this.maxFreeReminders = 2});

  String get message =>
      'El plan Gratis permite hasta $maxFreeReminders recordatorios activos. Desbloquea REstellar Pro para agregar recordatorios ilimitados.';

  @override
  String toString() => 'FreeMaintenanceLimitException: $message';
}

/// Plantillas rápidas de mantenimiento en 1 toque.
enum MaintenanceTemplate {
  service500Km,
  oilChange,
  chainTension,
  soat;

  String get title {
    switch (this) {
      case MaintenanceTemplate.service500Km:
        return 'Revisión 500 km';
      case MaintenanceTemplate.oilChange:
        return 'Cambio de aceite';
      case MaintenanceTemplate.chainTension:
        return 'Tensión de cadena';
      case MaintenanceTemplate.soat:
        return 'SOAT';
    }
  }
}

/// Servicio central de recordatorios de mantenimiento ligados al odómetro estimado y fecha.
class MaintenanceService extends ChangeNotifier {
  static const String motoProfileStorageKey = 'rc_moto_profile_v1';
  static const int freeMaxActiveReminders = 2;
  static const double upcomingKmThreshold = 250.0;
  static const int upcomingDaysThreshold = 15;

  static MaintenanceService? _instance;

  static MaintenanceService get instance => _instance ??= MaintenanceService(
    repository: SharedPreferencesMaintenanceRepository.instance,
    entitlementService: EntitlementService.instance,
    analyticsService: FuelAnalyticsService.instance,
  );

  @visibleForTesting
  static void setMockInstance(MaintenanceService? mock) {
    _instance = mock;
  }

  @visibleForTesting
  static void resetForTesting() {
    _instance?.dispose();
    _instance = null;
  }

  final MaintenanceRepository _repository;
  final EntitlementService _entitlementService;
  final FuelAnalyticsService? _analyticsService;
  final double Function()? _odometerProvider;
  final DateTime Function() _clock;
  SharedPreferences? _prefs;
  bool _prefsUnavailable = false;

  List<MaintenanceReminder> _reminders = const [];
  MotoProfile _motoProfile;
  bool _initialized = false;
  bool _isDisposed = false;

  MaintenanceService({
    required MaintenanceRepository repository,
    required EntitlementService entitlementService,
    FuelAnalyticsService? analyticsService,
    double Function()? odometerProvider,
    MotoProfile? initialMotoProfile,
    SharedPreferences? prefs,
    DateTime Function()? clock,
  }) : _repository = repository,
       _entitlementService = entitlementService,
       _analyticsService = analyticsService,
       _odometerProvider = odometerProvider,
       _motoProfile = initialMotoProfile ?? MotoProfile.royalEnfieldDefault(),
       _prefs = prefs,
       _clock = clock ?? DateTime.now {
    _entitlementService.addListener(_onDependencyChanged);
    _analyticsService?.addListener(_onDependencyChanged);
  }

  bool get isInitialized => _initialized;
  EntitlementService get entitlementService => _entitlementService;
  FuelAnalyticsService? get analyticsService => _analyticsService;
  MotoProfile get motoProfile => _motoProfile;

  double get currentEstimatedOdometerKm =>
      _odometerProvider?.call() ?? _analyticsService?.estimatedOdometerKm ?? 0.0;

  bool get hasUnlimitedReminders =>
      _entitlementService.hasAccess(FeatureKey.unlimitedMaintenance);

  List<MaintenanceReminder> get reminders => List.unmodifiable(_reminders);

  int get activeRemindersCount => _reminders.where((r) => r.isActive).length;

  bool get canAddActiveReminder =>
      hasUnlimitedReminders || activeRemindersCount < freeMaxActiveReminders;

  /// Evaluaciones de todos los recordatorios ordenadas por urgencia (`overdue` → `upcoming` → `ok`).
  List<MaintenanceEvaluation> get evaluations {
    final odo = currentEstimatedOdometerKm;
    final now = _clock();
    final items = _reminders
        .map((r) => evaluate(r, odometerKm: odo, now: now))
        .toList();
    items.sort((a, b) {
      if (a.reminder.isActive != b.reminder.isActive) {
        return a.reminder.isActive ? -1 : 1;
      }
      final sevCmp = a.status.severityRank.compareTo(b.status.severityRank);
      if (sevCmp != 0) return sevCmp;
      return a.reminder.title.compareTo(b.reminder.title);
    });
    return List.unmodifiable(items);
  }

  Future<SharedPreferences?> _resolvePrefs() async {
    if (_prefs != null) return _prefs;
    if (_prefsUnavailable) return null;
    try {
      _prefs = await SharedPreferences.getInstance();
      return _prefs;
    } catch (_) {
      _prefsUnavailable = true;
      return null;
    }
  }

  /// Carga los recordatorios y el [MotoProfile] persistidos.
  Future<void> initialize() async {
    if (_isDisposed) return;
    _reminders = List.unmodifiable(await _repository.loadAll());

    final prefs = await _resolvePrefs();
    if (prefs != null) {
      final rawProfile = prefs.getString(motoProfileStorageKey);
      if (rawProfile != null && rawProfile.trim().isNotEmpty) {
        try {
          final decoded = jsonDecode(rawProfile);
          if (decoded is Map<String, dynamic>) {
            _motoProfile = MotoProfile.fromJson(decoded);
          } else if (decoded is Map) {
            _motoProfile = MotoProfile.fromJson(
              Map<String, dynamic>.from(decoded),
            );
          }
        } catch (_) {}
      }
    }

    _initialized = true;
    _safeNotifyListeners();
  }

  /// Actualiza y persiste el [MotoProfile] del vehículo.
  Future<void> updateMotoProfile(MotoProfile profile) async {
    if (_isDisposed) return;
    _motoProfile = profile;
    final prefs = await _resolvePrefs();
    if (prefs != null) {
      await prefs.setString(
        motoProfileStorageKey,
        jsonEncode(profile.toJson()),
      );
    }
    _safeNotifyListeners();
  }

  /// Evalúa un [MaintenanceReminder] contra [odometerKm] y [now].
  MaintenanceEvaluation evaluate(
    MaintenanceReminder reminder, {
    double? odometerKm,
    DateTime? now,
  }) {
    final currentOdo = odometerKm ?? currentEstimatedOdometerKm;
    final currentTime = now ?? _clock();

    double? remainingKm;
    double? kmProgress;
    MaintenanceStatus? kmStatus;

    if (reminder.usesKm) {
      final dueKm = reminder.effectiveNextDueKm;
      if (dueKm != null) {
        remainingKm = dueKm - currentOdo;
        if (remainingKm <= 0) {
          kmStatus = MaintenanceStatus.overdue;
        } else if (remainingKm <= upcomingKmThreshold) {
          kmStatus = MaintenanceStatus.upcoming;
        } else {
          kmStatus = MaintenanceStatus.ok;
        }

        final interval =
            (reminder.intervalKm != null && reminder.intervalKm! > 0)
            ? reminder.intervalKm!
            : (dueKm - (reminder.lastServiceKm ?? 0.0));
        if (interval > 0) {
          final startKm = reminder.lastServiceKm ?? (dueKm - interval);
          kmProgress = ((currentOdo - startKm) / interval).clamp(0.0, 1.0);
        } else {
          kmProgress = remainingKm <= 0 ? 1.0 : 0.0;
        }
      }
    }

    int? remainingDays;
    double? dateProgress;
    MaintenanceStatus? dateStatus;

    if (reminder.usesDate && reminder.nextDueDate != null) {
      final today = DateTime(
        currentTime.year,
        currentTime.month,
        currentTime.day,
      );
      final target = DateTime(
        reminder.nextDueDate!.year,
        reminder.nextDueDate!.month,
        reminder.nextDueDate!.day,
      );
      remainingDays = target.difference(today).inDays;

      if (remainingDays <= 0) {
        dateStatus = MaintenanceStatus.overdue;
      } else if (remainingDays <= upcomingDaysThreshold) {
        dateStatus = MaintenanceStatus.upcoming;
      } else {
        dateStatus = MaintenanceStatus.ok;
      }

      if (remainingDays <= 0) {
        dateProgress = 1.0;
      } else {
        dateProgress = (1.0 - (remainingDays / 365.0)).clamp(0.0, 1.0);
      }
    }

    // Combinar severidad cuando el disparador es 'both' (prioriza el estado más urgente)
    MaintenanceStatus finalStatus = MaintenanceStatus.ok;
    if (kmStatus != null && dateStatus != null) {
      finalStatus = kmStatus.severityRank <= dateStatus.severityRank
          ? kmStatus
          : dateStatus;
    } else {
      finalStatus = kmStatus ?? dateStatus ?? MaintenanceStatus.ok;
    }

    final progress = (kmProgress != null && dateProgress != null)
        ? (kmProgress >= dateProgress ? kmProgress : dateProgress)
        : (kmProgress ?? dateProgress ?? 0.0);

    return MaintenanceEvaluation(
      reminder: reminder,
      status: finalStatus,
      remainingKm: remainingKm,
      remainingDays: remainingDays,
      progress: progress,
    );
  }

  /// Agrega un nuevo recordatorio validando el límite del plan Gratis (máx. 2 activos).
  Future<void> addReminder(MaintenanceReminder reminder) async {
    if (_isDisposed) return;
    final cleanTitle = reminder.title.trim();
    if (cleanTitle.isEmpty) {
      throw ArgumentError.value(
        reminder.title,
        'title',
        'El título del recordatorio no puede estar vacío.',
      );
    }

    final existsActive = _reminders.any(
      (r) => r.id == reminder.id && r.isActive,
    );
    if (reminder.isActive && !existsActive && !canAddActiveReminder) {
      throw const FreeMaintenanceLimitException(
        maxFreeReminders: freeMaxActiveReminders,
      );
    }

    final normalized = reminder.copyWith(title: cleanTitle);
    await _repository.save(normalized);
    _reminders = List.unmodifiable(await _repository.loadAll());
    _safeNotifyListeners();
  }

  /// Crea y guarda en 1 toque una de las plantillas rápidas comunes respetando [motoProfile].
  Future<MaintenanceReminder> addTemplate(MaintenanceTemplate template) async {
    final odo = currentEstimatedOdometerKm;
    final now = _clock();
    final id = 'maint_${template.name}_${now.millisecondsSinceEpoch}';

    final MaintenanceReminder reminder;
    switch (template) {
      case MaintenanceTemplate.service500Km:
        final useFirstService =
            _motoProfile.hasFirstService && odo < _motoProfile.firstServiceKm;
        if (useFirstService) {
          reminder = MaintenanceReminder(
            id: id,
            title: _motoProfile.firstServiceKm == 500.0
                ? template.title
                : '1.ª revisión (${_motoProfile.firstServiceKm.toStringAsFixed(0)} km)',
            category: MaintenanceReminder.categoryService,
            triggerType: MaintenanceReminder.triggerKm,
            lastServiceKm: 0.0,
            intervalKm: _motoProfile.firstServiceKm,
            nextDueKm: _motoProfile.firstServiceKm,
            nextOverrideDueKm: _motoProfile.recurringServiceIntervalKm,
            recurringIntervalKm: _motoProfile.recurringServiceIntervalKm,
          );
        } else {
          final recurring = _motoProfile.recurringServiceIntervalKm;
          reminder = MaintenanceReminder(
            id: id,
            title: _motoProfile.hasFirstService
                ? 'Revisión periódica'
                : 'Revisión general',
            category: MaintenanceReminder.categoryService,
            triggerType: MaintenanceReminder.triggerKm,
            lastServiceKm: odo,
            intervalKm: recurring,
            nextDueKm: odo + recurring,
          );
        }
        break;
      case MaintenanceTemplate.oilChange:
        final oilInterval = _motoProfile.recurringServiceIntervalKm;
        reminder = MaintenanceReminder(
          id: id,
          title: template.title,
          category: MaintenanceReminder.categoryOil,
          triggerType: MaintenanceReminder.triggerKm,
          lastServiceKm: odo,
          intervalKm: oilInterval,
          nextDueKm: odo + oilInterval,
        );
        break;
      case MaintenanceTemplate.chainTension:
        final chainInterval = _motoProfile.chainIntervalKm;
        reminder = MaintenanceReminder(
          id: id,
          title: template.title,
          category: MaintenanceReminder.categoryChain,
          triggerType: MaintenanceReminder.triggerKm,
          lastServiceKm: odo,
          intervalKm: chainInterval,
          nextDueKm: odo + chainInterval,
        );
        break;
      case MaintenanceTemplate.soat:
        reminder = MaintenanceReminder(
          id: id,
          title: template.title,
          category: MaintenanceReminder.categoryDocs,
          triggerType: MaintenanceReminder.triggerDate,
          nextDueDate: DateTime(now.year + 1, now.month, now.day),
        );
        break;
    }

    await addReminder(reminder);
    return reminder;
  }

  /// Marca un recordatorio como completado, actualizando `lastServiceKm`, `nextDueKm`
  /// (aplicando el salto `nextOverrideDueKm` / `recurringIntervalKm` tras una 1.ª revisión)
  /// y/o avanzando `nextDueDate` en 1 año para renovaciones periódicas.
  Future<MaintenanceReminder?> completeReminder(
    String id, {
    double? completedAtKm,
    DateTime? completedAtDate,
  }) async {
    if (_isDisposed) return null;
    final idx = _reminders.indexWhere((r) => r.id == id);
    if (idx < 0) return null;

    final current = _reminders[idx];
    final effectiveKm = completedAtKm ?? currentEstimatedOdometerKm;
    final effectiveDate = completedAtDate ?? _clock();

    double? updatedNextKm = current.nextDueKm;
    double? updatedIntervalKm = current.intervalKm;
    bool clearOverride = false;

    if (current.usesKm) {
      if (current.nextOverrideDueKm != null) {
        final nextRecurring =
            current.recurringIntervalKm ?? current.nextOverrideDueKm!;
        updatedIntervalKm = nextRecurring;
        updatedNextKm = current.nextOverrideDueKm! > effectiveKm
            ? current.nextOverrideDueKm!
            : effectiveKm + nextRecurring;
        clearOverride = true;
      } else {
        final interval =
            (current.recurringIntervalKm != null &&
                current.recurringIntervalKm! > 0)
            ? current.recurringIntervalKm!
            : ((current.intervalKm != null && current.intervalKm! > 0)
                  ? current.intervalKm!
                  : ((current.nextDueKm != null &&
                            current.lastServiceKm != null)
                        ? (current.nextDueKm! - current.lastServiceKm!)
                        : 0.0));
        if (interval > 0) {
          updatedIntervalKm = interval;
          updatedNextKm = effectiveKm + interval;
        } else {
          updatedNextKm = effectiveKm;
        }
      }
    }

    DateTime? updatedNextDate = current.nextDueDate;
    if (current.usesDate) {
      updatedNextDate = DateTime(
        effectiveDate.year + 1,
        effectiveDate.month,
        effectiveDate.day,
      );
    }

    final updated = current.copyWith(
      lastServiceKm: current.usesKm ? effectiveKm : current.lastServiceKm,
      intervalKm: updatedIntervalKm,
      nextDueKm: updatedNextKm,
      clearNextOverrideDueKm: clearOverride,
      nextDueDate: updatedNextDate,
    );

    await _repository.save(updated);
    _reminders = List.unmodifiable(await _repository.loadAll());
    _safeNotifyListeners();
    return updated;
  }

  /// Elimina un recordatorio por su [id].
  Future<void> deleteReminder(String id) async {
    if (_isDisposed) return;
    await _repository.delete(id);
    _reminders = List.unmodifiable(await _repository.loadAll());
    _safeNotifyListeners();
  }

  void _onDependencyChanged() {
    _safeNotifyListeners();
  }

  void _safeNotifyListeners() {
    if (!_isDisposed) notifyListeners();
  }

  @override
  void dispose() {
    if (_isDisposed) return;
    _isDisposed = true;
    _entitlementService.removeListener(_onDependencyChanged);
    _analyticsService?.removeListener(_onDependencyChanged);
    super.dispose();
  }
}
