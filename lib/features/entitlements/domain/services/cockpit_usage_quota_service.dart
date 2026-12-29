import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../entities/feature_key.dart';
import 'entitlement_service.dart';

/// Servicio de cuota de uso para **Cockpit / Solo Tripper** en plan Free.
///
/// Reglas de negocio:
/// - **Pro / Trial / Focus Group:** acceso ilimitado (bypass total, no consume cuota).
/// - **Free:** permite **1 sesión por día** y hasta **15 sesiones por mes calendario**.
/// - Reinicio automático al cambiar el día calendario (`YYYY-MM-DD`) y al iniciar
///   un nuevo mes (`YYYY-MM`), persistido en `SharedPreferences`.
class CockpitUsageQuotaService extends ChangeNotifier {
  static const int freeDailyLimit = 1;
  static const int freeMonthlyLimit = 15;
  static const String storageKey = 'restelar_cockpit_usage_quota_v1';

  static const List<String> _spanishMonths = [
    'enero',
    'febrero',
    'marzo',
    'abril',
    'mayo',
    'junio',
    'julio',
    'agosto',
    'septiembre',
    'octubre',
    'noviembre',
    'diciembre',
  ];

  static CockpitUsageQuotaService? _instance;

  static CockpitUsageQuotaService get instance =>
      _instance ??= CockpitUsageQuotaService(
        entitlementService: EntitlementService.instance,
      );

  @visibleForTesting
  static void setMockInstance(CockpitUsageQuotaService? mock) {
    _instance = mock;
  }

  @visibleForTesting
  static void resetForTesting() {
    _instance?.dispose();
    _instance = null;
  }

  final EntitlementService _entitlementService;
  final SharedPreferences? _injectedPrefs;
  final DateTime Function() _clock;

  bool _initialized = false;
  bool _isDisposed = false;
  String _dayKey = '';
  int _dailyUsed = 0;
  String _monthKey = '';
  int _monthlyUsed = 0;
  bool _hasActiveFreeSession = false;

  CockpitUsageQuotaService({
    required EntitlementService entitlementService,
    SharedPreferences? prefs,
    DateTime Function()? clock,
  }) : _entitlementService = entitlementService,
       _injectedPrefs = prefs,
       _clock = clock ?? DateTime.now {
    _entitlementService.addListener(_onEntitlementChanged);
    _rolloverIfNeeded();
  }

  bool get isInitialized => _initialized;
  EntitlementService get entitlementService => _entitlementService;

  /// `true` en Pro, Trial activo o Focus Group (bypass total).
  bool get isUnlimited =>
      _entitlementService.hasAccess(FeatureKey.gpsTripTracking);

  int get dailyUsed {
    _rolloverIfNeeded();
    return _dailyUsed;
  }

  int get monthlyUsed {
    _rolloverIfNeeded();
    return _monthlyUsed;
  }

  int get dailyRemaining {
    if (isUnlimited) return freeDailyLimit;
    return (freeDailyLimit - dailyUsed).clamp(0, freeDailyLimit);
  }

  int get monthlyRemaining {
    if (isUnlimited) return freeMonthlyLimit;
    return (freeMonthlyLimit - monthlyUsed).clamp(0, freeMonthlyLimit);
  }

  bool get isDailyLimitReached => !isUnlimited && dailyUsed >= freeDailyLimit;

  bool get isMonthlyLimitReached =>
      !isUnlimited && monthlyUsed >= freeMonthlyLimit;

  /// `true` si el usuario puede iniciar una sesión nueva hoy (o es ilimitado).
  bool get hasRemainingQuota =>
      isUnlimited || (!isDailyLimitReached && !isMonthlyLimitReached);

  /// `true` si ya consumió su sesión gratuita actual y sigue activa en pantalla.
  bool get hasActiveFreeSession => _hasActiveFreeSession;

  /// `true` si el Cockpit puede usar GPS/velocímetro en esta sesión.
  bool get canUseCockpitNow =>
      isUnlimited || _hasActiveFreeSession || hasRemainingQuota;

  /// Etiqueta corta para la tarjeta de Cockpit en `HomeScreen`.
  String get homeBadgeLabel {
    if (isUnlimited) return 'PRO';
    return hasRemainingQuota ? '1/día' : '0/día';
  }

  /// Mensaje claro indicando cuándo se renueva el próximo uso gratis.
  String get renewalMessage {
    if (isUnlimited) {
      return 'Acceso ilimitado activo.';
    }
    if (isMonthlyLimitReached) {
      final now = _clock();
      final nextMonthIndex = now.month % 12; // 0-based para mes siguiente
      final nextMonthName = _spanishMonths[nextMonthIndex];
      return 'Alcanzaste los $freeMonthlyLimit usos gratis de este mes. Tu próximo uso se renueva el 1.° de $nextMonthName.';
    }
    if (isDailyLimitReached) {
      return 'Ya usaste tu sesión gratis de hoy ($freeDailyLimit/día). Tu próximo uso gratis se renueva mañana.';
    }
    return 'Tienes $dailyRemaining uso gratis hoy ($monthlyRemaining de $freeMonthlyLimit restantes este mes).';
  }

  Future<void> initialize() async {
    if (_isDisposed) return;
    final prefs = await _resolvePrefs();
    final raw = prefs?.getString(storageKey);
    if (raw != null && raw.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map<String, dynamic>) {
          _dayKey = decoded['dayKey']?.toString() ?? '';
          _dailyUsed = (decoded['dailyUsed'] as num?)?.toInt() ?? 0;
          _monthKey = decoded['monthKey']?.toString() ?? '';
          _monthlyUsed = (decoded['monthlyUsed'] as num?)?.toInt() ?? 0;
        }
      } catch (_) {}
    }

    final rolled = _rolloverIfNeeded();
    _initialized = true;
    if (rolled) {
      await _persist();
    }
    _safeNotify();
  }

  /// Consume 1 sesión gratuita (si no es ilimitado y aún no hay sesión activa).
  ///
  /// Retorna `true` si se autoriza el uso del Cockpit (GPS/velocímetro/tramo),
  /// o `false` si se agotó el cupo diario (1/día) o mensual (15/mes).
  Future<bool> consumeSessionIfAllowed() async {
    if (_isDisposed) return false;
    if (!_initialized) {
      await initialize();
    }
    if (isUnlimited) {
      return true;
    }
    _rolloverIfNeeded();
    if (_hasActiveFreeSession) {
      return true;
    }
    if (!hasRemainingQuota) {
      _safeNotify();
      return false;
    }

    _dailyUsed += 1;
    _monthlyUsed += 1;
    _hasActiveFreeSession = true;
    await _persist();
    _safeNotify();
    return true;
  }

  /// Marca el cierre de la sesión gratuita en curso (conservando el consumo del día).
  void endActiveFreeSession() {
    if (!_hasActiveFreeSession) return;
    _hasActiveFreeSession = false;
    _safeNotify();
  }

  bool _rolloverIfNeeded() {
    final now = _clock();
    final currentDayKey = _formatDayKey(now);
    final currentMonthKey = _formatMonthKey(now);
    var changed = false;

    if (_monthKey != currentMonthKey) {
      _monthKey = currentMonthKey;
      _monthlyUsed = 0;
      _dayKey = currentDayKey;
      _dailyUsed = 0;
      _hasActiveFreeSession = false;
      changed = true;
    } else if (_dayKey != currentDayKey) {
      _dayKey = currentDayKey;
      _dailyUsed = 0;
      _hasActiveFreeSession = false;
      changed = true;
    }
    return changed;
  }

  String _formatDayKey(DateTime dt) =>
      '${dt.year.toString().padLeft(4, '0')}-${dt.month.toString().padLeft(2, '0')}-${dt.day.toString().padLeft(2, '0')}';

  String _formatMonthKey(DateTime dt) =>
      '${dt.year.toString().padLeft(4, '0')}-${dt.month.toString().padLeft(2, '0')}';

  Future<SharedPreferences?> _resolvePrefs() async {
    if (_injectedPrefs != null) return _injectedPrefs;
    try {
      return await SharedPreferences.getInstance();
    } catch (_) {
      return null;
    }
  }

  Future<void> _persist() async {
    try {
      final prefs = await _resolvePrefs();
      await prefs?.setString(
        storageKey,
        jsonEncode({
          'dayKey': _dayKey,
          'dailyUsed': _dailyUsed,
          'monthKey': _monthKey,
          'monthlyUsed': _monthlyUsed,
        }),
      );
    } catch (_) {}
  }

  void _onEntitlementChanged() {
    _safeNotify();
  }

  void _safeNotify() {
    if (!_isDisposed) {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    if (_isDisposed) return;
    _isDisposed = true;
    _entitlementService.removeListener(_onEntitlementChanged);
    super.dispose();
  }
}
