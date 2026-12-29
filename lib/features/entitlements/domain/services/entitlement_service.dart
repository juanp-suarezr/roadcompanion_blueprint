import 'package:flutter/foundation.dart';

import '../../../../core/network/estela_api_client.dart';
import '../../../../core/network/sync_service.dart';
import '../../infrastructure/repositories/shared_preferences_entitlement_repository.dart';
import '../entities/entitlement_snapshot.dart';
import '../entities/feature_key.dart';
import '../entities/user_tier.dart';
import '../repositories/entitlement_repository.dart';

/// Servicio central offline de entitlements, periodo de prueba y feature flags.
///
/// Gestiona el nivel de acceso del usuario (`free`, `trial`, `pro`, `plus`) con:
/// - Periodo de prueba offline (7 días o 7 viajes, lo primero que se cumpla).
/// - Protección básica contra manipulación del reloj hacia atrás (`maxSeenTimestamp`).
/// - Hooks limpios para futura integración con Google Play Billing (`grantPro`, `revokeProToFree`).
class EntitlementService extends ChangeNotifier {
  /// Interruptor centralizado de Beta / Focus Group.
  ///
  /// Cuando está en `true`, todos los usuarios en producción
  /// (`EntitlementService.instance`) reciben acceso Pro completo durante las
  /// pruebas del Focus Group. Al cambiarlo a `false`, se reactivan
  /// automáticamente las reglas normales de Free (`1/día · 15/mes` en Cockpit,
  /// tanqueadas ilimitadas y paywall en funciones Pro) y Trial.
  static const bool focusGroupAllProAccess = true;

  static EntitlementService? _instance;

  static EntitlementService get instance => _instance ??= EntitlementService(
    repository: SharedPreferencesEntitlementRepository.instance,
    focusGroupAllProAccess: focusGroupAllProAccess,
  );

  @visibleForTesting
  static void setMockInstance(EntitlementService? mock) {
    _instance = mock;
  }

  @visibleForTesting
  static void resetForTesting() {
    _instance?.dispose();
    _instance = null;
  }

  final EntitlementRepository _repository;
  final DateTime Function() _clock;
  final bool _focusGroupAllProAccess;

  EntitlementSnapshot _snapshot = EntitlementSnapshot.initial();
  bool _initialized = false;
  bool _isDisposed = false;

  EntitlementService({
    required EntitlementRepository repository,
    DateTime Function()? clock,
    bool focusGroupAllProAccess = false,
  }) : _repository = repository,
       _clock = clock ?? DateTime.now,
       _focusGroupAllProAccess = focusGroupAllProAccess;

  EntitlementSnapshot get snapshot => _snapshot;

  /// `true` cuando el acceso Pro completo está activo por el interruptor de Focus Group.
  bool get isFocusGroupProActive => _focusGroupAllProAccess;

  /// Tier efectivo vigente (respeta `focusGroupAllProAccess` sin sobrescribir el tier guardado).
  UserTier get currentTier {
    if (_focusGroupAllProAccess && _snapshot.tier != UserTier.plus) {
      return UserTier.pro;
    }
    return _snapshot.tier;
  }

  /// Tier persistido real sin aplicar el interruptor temporal de Focus Group.
  UserTier get persistedTier => _snapshot.tier;

  bool get isInitialized => _initialized;
  bool get hasUsedTrial => _snapshot.trialStartedAt != null;

  /// Hora efectiva monotónica que impide extender el Trial retrasando el reloj del dispositivo.
  DateTime _effectiveNowFor(EntitlementSnapshot state) {
    final now = _clock();
    final maxSeen = state.maxSeenTimestamp;
    if (maxSeen != null && now.isBefore(maxSeen)) {
      return maxSeen;
    }
    return now;
  }

  bool _isTrialExpired(EntitlementSnapshot state, DateTime effectiveNow) {
    if (state.tier != UserTier.trial) return false;
    if (state.trialTripsUsed >= state.trialTripsLimit) return true;
    final expiresAt = state.trialExpiresAt;
    if (expiresAt == null) return true;
    return effectiveNow.isAfter(expiresAt) ||
        effectiveNow.isAtSameMomentAs(expiresAt);
  }

  /// Indica si el periodo de prueba está actualmente vigente.
  bool get isTrialActive {
    if (_snapshot.tier != UserTier.trial) return false;
    final effectiveNow = _effectiveNowFor(_snapshot);
    return !_isTrialExpired(_snapshot, effectiveNow);
  }

  /// Días calendario restantes del periodo de prueba (redondeo hacia arriba, 0 si expiró o no está en Trial).
  int get trialDaysRemaining {
    if (_snapshot.tier != UserTier.trial) return 0;
    final expiresAt = _snapshot.trialExpiresAt;
    if (expiresAt == null) return 0;
    final effectiveNow = _effectiveNowFor(_snapshot);
    if (_isTrialExpired(_snapshot, effectiveNow)) return 0;
    final remaining = expiresAt.difference(effectiveNow);
    if (remaining <= Duration.zero) return 0;
    return ((remaining.inSeconds - 1) ~/ Duration.secondsPerDay) + 1;
  }

  /// Viajes restantes dentro del periodo de prueba (0 si expiró o no está en Trial).
  int get trialTripsRemaining {
    if (!isTrialActive) return 0;
    return (_snapshot.trialTripsLimit - _snapshot.trialTripsUsed).clamp(
      0,
      _snapshot.trialTripsLimit,
    );
  }

  /// Carga el estado persistido, actualiza `maxSeenTimestamp` y degrada automáticamente
  /// cualquier Trial expirado por tiempo o por límite de viajes.
  Future<void> initialize() async {
    if (_isDisposed) return;

    final loaded = await _repository.load();
    var next = loaded ?? EntitlementSnapshot.initial();
    var shouldPersist = loaded == null;

    final now = _clock();
    if (next.maxSeenTimestamp == null || now.isAfter(next.maxSeenTimestamp!)) {
      next = next.copyWith(maxSeenTimestamp: now);
      shouldPersist = true;
    }

    final effectiveNow = _effectiveNowFor(next);
    if (_isTrialExpired(next, effectiveNow)) {
      next = next.copyWith(tier: UserTier.free);
      shouldPersist = true;
    }

    _snapshot = next;
    _initialized = true;

    if (shouldPersist) {
      await _repository.save(_snapshot);
    }

    _safeNotifyListeners();
  }

  /// Inicia el periodo de prueba offline solo si nunca se ha usado y el tier actual es `free`.
  Future<bool> startTrial({
    Duration duration = const Duration(days: 7),
    int tripsLimit = EntitlementSnapshot.defaultTrialTripsLimit,
  }) async {
    if (_isDisposed) return false;
    if (_snapshot.trialStartedAt != null || _snapshot.tier != UserTier.free) {
      return false;
    }

    final effectiveNow = _effectiveNowFor(_snapshot);
    final safeLimit = tripsLimit < 1 ? 1 : tripsLimit;

    _snapshot = _snapshot.copyWith(
      tier: UserTier.trial,
      trialStartedAt: effectiveNow,
      trialExpiresAt: effectiveNow.add(duration),
      trialTripsUsed: 0,
      trialTripsLimit: safeLimit,
      maxSeenTimestamp: effectiveNow,
    );

    await _repository.save(_snapshot);
    _safeNotifyListeners();
    SyncService.instance.scheduleAutoSync();
    return true;
  }

  /// Registra un viaje completado. Solo incrementa `trialTripsUsed` si el usuario está en `trial`
  /// y degrada automáticamente a `free` si alcanzó el límite de viajes o tiempo.
  Future<void> recordCompletedTrip() async {
    if (_isDisposed) return;

    final now = _clock();
    var next = _snapshot;
    var changed = false;

    if (next.maxSeenTimestamp == null || now.isAfter(next.maxSeenTimestamp!)) {
      next = next.copyWith(maxSeenTimestamp: now);
      changed = true;
    }

    final effectiveNow = _effectiveNowFor(next);
    if (next.tier == UserTier.trial) {
      if (_isTrialExpired(next, effectiveNow)) {
        next = next.copyWith(tier: UserTier.free);
        changed = true;
      } else {
        final updatedTrips = next.trialTripsUsed + 1;
        next = next.copyWith(trialTripsUsed: updatedTrips);
        if (_isTrialExpired(next, effectiveNow)) {
          next = next.copyWith(tier: UserTier.free);
        }
        changed = true;
      }
    }

    if (changed) {
      _snapshot = next;
      await _repository.save(_snapshot);
      _safeNotifyListeners();
    }
  }

  /// Otorga acceso Pro (hook para futura integración con Google Play Billing).
  Future<void> grantPro({DateTime? syncedAt}) async {
    if (_isDisposed) return;
    final now = syncedAt ?? _clock();
    final updatedMaxSeen =
        (_snapshot.maxSeenTimestamp == null ||
            now.isAfter(_snapshot.maxSeenTimestamp!))
        ? now
        : _snapshot.maxSeenTimestamp;

    _snapshot = _snapshot.copyWith(
      tier: UserTier.pro,
      lastBillingSyncAt: now,
      maxSeenTimestamp: updatedMaxSeen,
    );

    await _repository.save(_snapshot);
    _safeNotifyListeners();
  }

  /// Otorga acceso Plus (preparado para futura suscripción Plus).
  Future<void> grantPlus({DateTime? syncedAt}) async {
    if (_isDisposed) return;
    final now = syncedAt ?? _clock();
    final updatedMaxSeen =
        (_snapshot.maxSeenTimestamp == null ||
            now.isAfter(_snapshot.maxSeenTimestamp!))
        ? now
        : _snapshot.maxSeenTimestamp;

    _snapshot = _snapshot.copyWith(
      tier: UserTier.plus,
      lastBillingSyncAt: now,
      maxSeenTimestamp: updatedMaxSeen,
    );

    await _repository.save(_snapshot);
    _safeNotifyListeners();
  }

  /// Revoca acceso Pro/Plus regresando al plan gratuito (hook para Play Billing).
  Future<void> revokeProToFree({DateTime? syncedAt}) async {
    if (_isDisposed) return;
    final now = syncedAt ?? _clock();
    final updatedMaxSeen =
        (_snapshot.maxSeenTimestamp == null ||
            now.isAfter(_snapshot.maxSeenTimestamp!))
        ? now
        : _snapshot.maxSeenTimestamp;

    _snapshot = _snapshot.copyWith(
      tier: UserTier.free,
      lastBillingSyncAt: now,
      maxSeenTimestamp: updatedMaxSeen,
    );

    await _repository.save(_snapshot);
    _safeNotifyListeners();
  }

  /// Define o elimina un feature flag explícito para [key].
  Future<void> setFeatureOverride(FeatureKey key, bool? enabled) async {
    if (_isDisposed) return;
    final updated = Map<FeatureKey, bool>.from(_snapshot.featureOverrides);
    if (enabled == null) {
      updated.remove(key);
    } else {
      updated[key] = enabled;
    }
    _snapshot = _snapshot.copyWith(featureOverrides: updated);
    await _repository.save(_snapshot);
    _safeNotifyListeners();
  }

  /// Aplica el estado de suscripción / prueba gratis de 7 días recibido desde la nube
  /// sin degradar nunca un plan Pro/Plus local ni re-extender un trial expirado.
  Future<bool> applyRemoteSubscription(RemoteSubscriptionStatus remote) async {
    if (_isDisposed) return false;
    final now = _clock();
    final plan = remote.plan.trim().toLowerCase();
    final isActive = remote.status.trim().toLowerCase() == 'active';

    if (isActive && plan == 'plus') {
      if (_snapshot.tier != UserTier.plus) {
        await grantPlus(syncedAt: now);
        return true;
      }
      return false;
    }

    if (isActive && plan == 'pro') {
      if (_snapshot.tier != UserTier.pro && _snapshot.tier != UserTier.plus) {
        await grantPro(syncedAt: now);
        return true;
      }
      return false;
    }

    if (plan == 'trial' || remote.trialStartedAt != null) {
      if (_snapshot.tier == UserTier.pro || _snapshot.tier == UserTier.plus) {
        return false;
      }
      final remoteStart = remote.trialStartedAt?.toLocal();
      final remoteEnd = (remote.trialExpiresAt ?? remote.expiresAt)?.toLocal();
      if (remoteStart == null && remoteEnd == null) return false;

      final mergedStart = _snapshot.trialStartedAt ?? remoteStart;
      final mergedEnd = _snapshot.trialExpiresAt ?? remoteEnd;
      final mergedTripsUsed = remote.trialTripsUsed > _snapshot.trialTripsUsed
          ? remote.trialTripsUsed
          : _snapshot.trialTripsUsed;
      final mergedTripsLimit = remote.trialTripsLimit > 0
          ? remote.trialTripsLimit
          : _snapshot.trialTripsLimit;

      var candidate = _snapshot.copyWith(
        tier: (isActive && plan == 'trial') ? UserTier.trial : _snapshot.tier,
        trialStartedAt: mergedStart,
        trialExpiresAt: mergedEnd,
        trialTripsUsed: mergedTripsUsed,
        trialTripsLimit: mergedTripsLimit,
        lastBillingSyncAt: now,
      );
      final effectiveNow = _effectiveNowFor(candidate);
      if (candidate.tier == UserTier.trial &&
          _isTrialExpired(candidate, effectiveNow)) {
        candidate = candidate.copyWith(tier: UserTier.free);
      }

      if (candidate != _snapshot) {
        _snapshot = candidate;
        await _repository.save(_snapshot);
        _safeNotifyListeners();
        return true;
      }
    }

    return false;
  }

  /// Evalúa si el usuario tiene acceso a [key] según overrides explícitos,
  /// el interruptor de Focus Group y su tier vigente.
  bool hasAccess(FeatureKey key) {
    final override = _snapshot.featureOverrides[key];
    if (override != null) return override;
    if (_focusGroupAllProAccess) return true;

    switch (_snapshot.tier) {
      case UserTier.free:
        return false;
      case UserTier.trial:
        return isTrialActive;
      case UserTier.pro:
      case UserTier.plus:
        return true;
    }
  }

  void _safeNotifyListeners() {
    if (!_isDisposed) {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    if (_isDisposed) return;
    _isDisposed = true;
    super.dispose();
  }
}
