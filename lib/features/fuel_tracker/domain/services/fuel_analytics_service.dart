import 'dart:convert';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../../core/network/sync_service.dart';
import '../../../entitlements/domain/entities/feature_key.dart';
import '../../../entitlements/domain/services/entitlement_service.dart';
import '../entities/fuel_log.dart';
import '../entities/odometer_anchor.dart';
import '../entities/trip_session.dart';
import 'fuel_tracker_service.dart';
import 'trip_distance_tracker.dart';

/// Excepción lanzada cuando un ajuste manual intenta fijar un odómetro inferior
/// al estimado actual sin confirmación explícita (`allowDecrease: true`).
class OdometerDecreaseConfirmationRequiredException implements Exception {
  final double currentEstimatedKm;
  final double attemptedKm;

  const OdometerDecreaseConfirmationRequiredException({
    required this.currentEstimatedKm,
    required this.attemptedKm,
  });

  double get deltaKm => attemptedKm - currentEstimatedKm;

  String get message =>
      'El kilometraje ingresado (${attemptedKm.toStringAsFixed(1)} km) es menor al odómetro estimado actual (${currentEstimatedKm.toStringAsFixed(1)} km). Confirma si deseas reducirlo.';

  @override
  String toString() =>
      'OdometerDecreaseConfirmationRequiredException: $message';
}

class _FullTankPair {
  final double distanceKm;
  final double volumeUsed;
  final double totalCost;
  final String currency;

  const _FullTankPair({
    required this.distanceKm,
    required this.volumeUsed,
    required this.totalCost,
    required this.currency,
  });

  double get efficiency => distanceKm / volumeUsed;
}

/// Servicio de analítica de combustible, odómetro estimado y predicción de autonomía.
///
/// Combina los registros manuales de [FuelTrackerService] con los tramos automáticos
/// de [TripDistanceTracker] y respeta el entitlement [FeatureKey.fuelAnalytics].
class FuelAnalyticsService extends ChangeNotifier {
  static const String tankCapacityStorageKey = 'rc_tank_capacity_liters_v1';
  static const String odometerAnchorStorageKey = 'rc_odometer_anchor_v1';
  static const double defaultTankCapacityLiters = 15.0;
  static const double litersPerUsGallon = 3.785411784;
  static const double efficiencyDropAlertThreshold = 0.15;

  static FuelAnalyticsService? _instance;

  static FuelAnalyticsService get instance => _instance ??= FuelAnalyticsService(
    fuelTrackerService: FuelTrackerService.instance,
    tripDistanceTracker: TripDistanceTracker.instance,
    entitlementService: EntitlementService.instance,
  );

  @visibleForTesting
  static void setMockInstance(FuelAnalyticsService? mock) {
    _instance = mock;
  }

  @visibleForTesting
  static void resetForTesting() {
    _instance?.dispose();
    _instance = null;
  }

  final FuelTrackerService _fuelTrackerService;
  final TripDistanceTracker _tripDistanceTracker;
  final EntitlementService _entitlementService;
  final DateTime Function() _clock;
  SharedPreferences? _prefs;
  bool _prefsUnavailable = false;

  double _tankCapacityLiters;
  OdometerAnchor? _odometerAnchor;
  bool _initialized = false;
  bool _isDisposed = false;

  FuelAnalyticsService({
    required FuelTrackerService fuelTrackerService,
    required TripDistanceTracker tripDistanceTracker,
    EntitlementService? entitlementService,
    double tankCapacityLiters = defaultTankCapacityLiters,
    DateTime Function()? clock,
    SharedPreferences? prefs,
  }) : _fuelTrackerService = fuelTrackerService,
       _tripDistanceTracker = tripDistanceTracker,
       _entitlementService =
           entitlementService ?? fuelTrackerService.entitlementService,
       _tankCapacityLiters = tankCapacityLiters > 0
           ? tankCapacityLiters
           : defaultTankCapacityLiters,
       _clock = clock ?? DateTime.now,
       _prefs = prefs {
    _fuelTrackerService.addListener(_onDependencyChanged);
    _tripDistanceTracker.addListener(_onDependencyChanged);
    _entitlementService.addListener(_onDependencyChanged);
  }

  bool get isInitialized => _initialized;
  bool get hasAnalyticsAccess =>
      _entitlementService.hasAccess(FeatureKey.fuelAnalytics);

  /// Ancla manual o inicial de odómetro guardada (independiente de los tanqueos).
  OdometerAnchor? get odometerAnchor => _odometerAnchor;

  /// Capacidad de tanque configurada en litros (por defecto 15.0 L ≈ 3.96 gal).
  double get tankCapacityLiters => _tankCapacityLiters;

  /// Capacidad de tanque equivalente en galones US.
  double get tankCapacityGallons => _tankCapacityLiters / litersPerUsGallon;

  /// Unidad preferida según el registro de combustible más reciente (`gal` o `L`).
  String get preferredVolumeUnit {
    final logs = _fuelTrackerService.allLogs;
    if (logs.isEmpty) return FuelLog.unitGallons;
    return logs.first.volumeUnit == FuelLog.unitLiters
        ? FuelLog.unitLiters
        : FuelLog.unitGallons;
  }

  /// Moneda del último registro de combustible (por defecto `COP`).
  String get preferredCurrency {
    final logs = _fuelTrackerService.allLogs;
    if (logs.isEmpty) return FuelLog.defaultCurrency;
    return logs.first.currency;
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

  /// Carga la capacidad de tanque y el ancla de odómetro persistidos si existen.
  Future<void> initialize() async {
    if (_isDisposed) return;
    if (!_fuelTrackerService.isInitialized) {
      try {
        await _fuelTrackerService.initialize();
      } catch (_) {}
    }
    final prefs = await _resolvePrefs();
    if (prefs != null) {
      final saved = prefs.getDouble(tankCapacityStorageKey);
      if (saved != null && saved.isFinite && saved > 0.5 && saved <= 100.0) {
        _tankCapacityLiters = saved;
      }

      final rawAnchor = prefs.getString(odometerAnchorStorageKey);
      if (rawAnchor != null && rawAnchor.trim().isNotEmpty) {
        try {
          final decoded = jsonDecode(rawAnchor);
          if (decoded is Map<String, dynamic>) {
            _odometerAnchor = OdometerAnchor.fromJson(decoded);
          } else if (decoded is Map) {
            _odometerAnchor = OdometerAnchor.fromJson(
              Map<String, dynamic>.from(decoded),
            );
          }
        } catch (_) {}
      }
    }
    _initialized = true;
    _safeNotifyListeners();
  }

  /// Siembra el ancla local desde el `odometerKm` guardado en la motocicleta activa
  /// únicamente cuando todavía no existe un ancla persistida en `rc_odometer_anchor_v1`.
  Future<void> seedOdometerFromMotoIfEmpty(double? motoOdometerKm) async {
    if (_isDisposed ||
        _odometerAnchor != null ||
        motoOdometerKm == null ||
        !motoOdometerKm.isFinite ||
        motoOdometerKm <= 0) {
      return;
    }
    _odometerAnchor = OdometerAnchor(
      odometerKm: motoOdometerKm,
      timestamp: _clock(),
      source: OdometerAnchorSource.initial,
    );
    final prefs = await _resolvePrefs();
    if (prefs != null) {
      await prefs.setString(
        odometerAnchorStorageKey,
        jsonEncode(_odometerAnchor!.toJson()),
      );
    }
    _safeNotifyListeners();
  }

  /// Aplica un ancla descargada desde Cloud Sync únicamente si es estrictamente
  /// más reciente que el ancla local vigente (nunca sobrescribe cambios locales
  /// más recientes ni reduce con valores vacíos/cero).
  Future<bool> applyRemoteOdometerAnchor(OdometerAnchor remote) async {
    if (_isDisposed || !remote.odometerKm.isFinite || remote.odometerKm <= 0) {
      return false;
    }
    final local = _odometerAnchor;
    if (local != null && !remote.timestamp.isAfter(local.timestamp)) {
      return false;
    }
    _odometerAnchor = remote;
    final prefs = await _resolvePrefs();
    if (prefs != null) {
      await prefs.setString(
        odometerAnchorStorageKey,
        jsonEncode(remote.toJson()),
      );
    }
    _safeNotifyListeners();
    return true;
  }

  /// Actualiza la capacidad del tanque del vehículo en litros o galones.
  Future<void> setTankCapacity(
    double capacity, {
    String unit = FuelLog.unitLiters,
  }) async {
    if (_isDisposed || !capacity.isFinite || capacity <= 0) return;
    final liters = unit.trim().toUpperCase() == 'L'
        ? capacity
        : capacity * litersPerUsGallon;
    if (liters < 1.0 || liters > 100.0) return;

    _tankCapacityLiters = liters;
    final prefs = await _resolvePrefs();
    if (prefs != null) {
      await prefs.setDouble(tankCapacityStorageKey, _tankCapacityLiters);
    }
    _safeNotifyListeners();
  }

  /// Resuelve el ancla vigente tomando la más reciente entre el [OdometerAnchor]
  /// manual/inicial y el último [FuelLog] con odómetro registrado (> 0).
  ({double baseKm, DateTime? timestamp}) _resolveEffectiveAnchor() {
    final logs = _fuelTrackerService.allLogs;
    FuelLog? latestFuel;
    for (final log in logs) {
      if (log.odometerKm > 0) {
        latestFuel = log;
        break;
      }
    }
    final manualAnchor = _odometerAnchor;

    if (manualAnchor != null && latestFuel != null) {
      if (!manualAnchor.timestamp.isBefore(latestFuel.timestamp)) {
        return (
          baseKm: manualAnchor.odometerKm,
          timestamp: manualAnchor.timestamp,
        );
      }
      return (baseKm: latestFuel.odometerKm, timestamp: latestFuel.timestamp);
    }

    if (manualAnchor != null) {
      return (
        baseKm: manualAnchor.odometerKm,
        timestamp: manualAnchor.timestamp,
      );
    }

    if (latestFuel != null) {
      return (baseKm: latestFuel.odometerKm, timestamp: latestFuel.timestamp);
    }

    return (baseKm: 0.0, timestamp: null);
  }

  /// Ajusta manualmente el odómetro real del tablero sin crear un [FuelLog] falso
  /// ni alterar el promedio de consumo (`averageConsumption`).
  ///
  /// Si [realOdometerKm] es menor al [estimatedOdometerKm] actual y [allowDecrease]
  /// es `false`, lanza [OdometerDecreaseConfirmationRequiredException].
  Future<OdometerAnchor> adjustOdometer(
    double realOdometerKm, {
    bool allowDecrease = false,
    bool recordAdjustmentTrip = true,
  }) async {
    if (!realOdometerKm.isFinite || realOdometerKm < 0) {
      throw ArgumentError.value(
        realOdometerKm,
        'realOdometerKm',
        'El odómetro debe ser un número válido mayor o igual a 0.',
      );
    }

    final currentEstimated = estimatedOdometerKm;
    final deltaKm = realOdometerKm - currentEstimated;

    if (realOdometerKm < currentEstimated && !allowDecrease) {
      throw OdometerDecreaseConfirmationRequiredException(
        currentEstimatedKm: currentEstimated,
        attemptedKm: realOdometerKm,
      );
    }

    final now = _clock();
    final isInitial =
        _odometerAnchor == null &&
        _fuelTrackerService.allLogs.isEmpty &&
        _tripDistanceTracker.sessions.isEmpty &&
        !_tripDistanceTracker.isRecording;

    final anchor = OdometerAnchor(
      odometerKm: realOdometerKm,
      timestamp: now,
      source: isInitial
          ? OdometerAnchorSource.initial
          : OdometerAnchorSource.manualAdjust,
      previousEstimatedKm: currentEstimated,
      deltaKm: deltaKm,
    );

    _odometerAnchor = anchor;
    final prefs = await _resolvePrefs();
    if (prefs != null) {
      await prefs.setString(
        odometerAnchorStorageKey,
        jsonEncode(anchor.toJson()),
      );
    }

    // Registrar trazabilidad opcional en el historial de tramos sin afectar velocidad
    // promedio ni provocar doble conteo sobre el odómetro estimado.
    if (recordAdjustmentTrip && !isInitial && deltaKm > 0.0) {
      try {
        final adjustmentSession = TripSession(
          id: 'adj_${now.millisecondsSinceEpoch}',
          startedAt: now,
          endedAt: now,
          distanceKm: deltaKm,
          durationSeconds: 0,
          mode: TripRecordingMode.manualAdjustment,
          hadExternalNavigation: false,
          pointCount: 0,
          estimatedAvgSpeedKmh: 0.0,
          odometerStartKm: currentEstimated,
          odometerEndKm: realOdometerKm,
        );
        await _tripDistanceTracker.repository.save(adjustmentSession);
        await _tripDistanceTracker.refresh();
      } catch (_) {
        // No bloquear el ajuste de odómetro si falla el guardado de trazabilidad
      }
    }

    _safeNotifyListeners();
    SyncService.instance.scheduleAutoSync();
    return anchor;
  }

  /// Suma de km de tramos GPS con `startedAt` posterior al ancla vigente
  /// (más reciente entre `OdometerAnchor` y último `FuelLog`), excluyendo ajustes
  /// manuales y evitando doble conteo del checkpoint activo.
  double get tripsDistanceSinceLastFuelKm {
    final anchor = _resolveEffectiveAnchor();
    final anchorTime = anchor.timestamp;
    final activeId = _tripDistanceTracker.isRecording
        ? _tripDistanceTracker.activeTripId
        : null;

    double extraKm = 0.0;
    for (final session in _tripDistanceTracker.sessions) {
      if (session.mode == TripRecordingMode.manualAdjustment) continue;
      if (activeId != null && session.id == activeId) continue;
      if (anchorTime == null || session.startedAt.isAfter(anchorTime)) {
        extraKm += session.distanceKm;
      }
    }

    if (_tripDistanceTracker.isRecording) {
      final activeStart = _tripDistanceTracker.activeTripStartedAt;
      if (anchorTime == null ||
          (activeStart != null && activeStart.isAfter(anchorTime))) {
        extraKm += _tripDistanceTracker.activeDistanceKm;
      }
    }

    return extraKm;
  }

  /// Odómetro estimado: anclado al registro más reciente entre `OdometerAnchor`
  /// y el último `FuelLog`, sumando únicamente tramos GPS posteriores.
  double get estimatedOdometerKm {
    final anchor = _resolveEffectiveAnchor();
    return anchor.baseKm + tripsDistanceSinceLastFuelKm;
  }

  /// Promedio móvil real tanque-a-tanque de los últimos 3 pares completos (`isFullTank == true`).
  FuelConsumptionSummary? get averageConsumption {
    final targetUnit = preferredVolumeUnit;
    final pairs = _extractFullTankPairs(targetUnit: targetUnit);
    if (pairs.isEmpty) return null;

    final window = pairs.take(3).toList();
    double sumDist = 0.0;
    double sumVol = 0.0;
    for (final p in window) {
      sumDist += p.distanceKm;
      sumVol += p.volumeUsed;
    }
    if (sumDist <= 0 || sumVol <= 0) return null;

    return FuelConsumptionSummary(
      value: sumDist / sumVol,
      unitLabel: targetUnit == FuelLog.unitLiters ? 'km/L' : 'km/gal',
      distanceKm: sumDist,
      volumeUsed: sumVol,
    );
  }

  /// Costo promedio por kilómetro calculado sobre los últimos 3 pares completos.
  double? get costPerKm {
    final pairs = _extractFullTankPairs(targetUnit: preferredVolumeUnit);
    if (pairs.isEmpty) return null;

    final window = pairs.take(3).toList();
    double sumDist = 0.0;
    double sumCost = 0.0;
    for (final p in window) {
      sumDist += p.distanceKm;
      sumCost += p.totalCost;
    }
    if (sumDist <= 0) return null;
    return sumCost / sumDist;
  }

  /// Gasto total en combustible acumulado en el mes calendario actual.
  double get monthlySpend {
    final now = _clock();
    double total = 0.0;
    for (final log in _fuelTrackerService.allLogs) {
      if (log.timestamp.year == now.year && log.timestamp.month == now.month) {
        total += log.totalCost;
      }
    }
    return total;
  }

  /// Autonomía estimada restante (`tankCapacity - fuelUsedSinceLastFull`) en kilómetros.
  double? get estimatedRangeKm {
    final targetUnit = preferredVolumeUnit;
    final avg = averageConsumption ?? _fuelTrackerService.latestConsumption;
    if (avg == null || avg.value <= 0) return null;

    final logs = _fuelTrackerService.allLogs;
    FuelLog? latestFull;
    double addedPartialAfterFull = 0.0;

    for (final log in logs) {
      if (log.isFullTank && log.odometerKm > 0) {
        latestFull = log;
        break;
      }
      if (log.volumeAmount <= 0) continue;
      addedPartialAfterFull += _convertVolume(
        log.volumeAmount,
        fromUnit: log.volumeUnit,
        toUnit: targetUnit,
      );
    }

    if (latestFull == null) return null;

    final capacityInUnit = targetUnit == FuelLog.unitLiters
        ? _tankCapacityLiters
        : tankCapacityGallons;

    final kmSinceLastFull = math.max(
      0.0,
      estimatedOdometerKm - latestFull.odometerKm,
    );
    final fuelUsedSinceLastFull = kmSinceLastFull / avg.value;
    final fuelRemaining =
        (capacityInUnit - fuelUsedSinceLastFull + addedPartialAfterFull).clamp(
          0.0,
          capacityInUnit,
        );

    return fuelRemaining * avg.value;
  }

  /// `true` si el último consumo tanque-a-tanque cayó más de 15 % respecto al promedio
  /// de los hasta 3 pares completos anteriores.
  bool get hasEfficiencyDropAlert {
    final logs = _fuelTrackerService.allLogs;
    if (logs.isEmpty || !logs.first.isFullTank) return false;

    final pairs = _extractFullTankPairs(targetUnit: preferredVolumeUnit);
    if (pairs.length < 2) return false;

    final latestEfficiency = pairs.first.efficiency;
    final previousPairs = pairs.skip(1).take(3).toList();
    if (previousPairs.isEmpty) return false;

    double sumPrevDist = 0.0;
    double sumPrevVol = 0.0;
    for (final p in previousPairs) {
      sumPrevDist += p.distanceKm;
      sumPrevVol += p.volumeUsed;
    }
    if (sumPrevDist <= 0 || sumPrevVol <= 0) return false;

    final baselineEfficiency = sumPrevDist / sumPrevVol;
    if (baselineEfficiency <= 0) return false;

    final dropRatio =
        (baselineEfficiency - latestEfficiency) / baselineEfficiency;
    return dropRatio > efficiencyDropAlertThreshold;
  }

  List<_FullTankPair> _extractFullTankPairs({required String targetUnit}) {
    final logs = _fuelTrackerService.allLogs;
    if (logs.length < 2) return const [];

    final pairs = <_FullTankPair>[];
    int i = 0;

    while (i < logs.length - 1) {
      if (!logs[i].isFullTank ||
          logs[i].odometerKm <= 0 ||
          logs[i].volumeAmount <= 0) {
        i++;
        continue;
      }

      final newerFull = logs[i];
      double accVolume = _convertVolume(
        newerFull.volumeAmount,
        fromUnit: newerFull.volumeUnit,
        toUnit: targetUnit,
      );
      double accCost = newerFull.totalCost;

      int? olderFullIdx;
      for (int j = i + 1; j < logs.length; j++) {
        final candidate = logs[j];
        if (candidate.isFullTank && candidate.odometerKm > 0) {
          olderFullIdx = j;
          break;
        }
        if (candidate.volumeAmount <= 0) continue;
        accVolume += _convertVolume(
          candidate.volumeAmount,
          fromUnit: candidate.volumeUnit,
          toUnit: targetUnit,
        );
        accCost += candidate.totalCost;
      }

      if (olderFullIdx == null) break;

      final olderFull = logs[olderFullIdx];
      final deltaKm = newerFull.odometerKm - olderFull.odometerKm;
      if (deltaKm > 0 && accVolume > 0) {
        pairs.add(
          _FullTankPair(
            distanceKm: deltaKm,
            volumeUsed: accVolume,
            totalCost: accCost,
            currency: newerFull.currency,
          ),
        );
      }

      i = olderFullIdx;
    }

    return pairs;
  }

  double _convertVolume(
    double amount, {
    required String fromUnit,
    required String toUnit,
  }) {
    final normFrom = fromUnit.trim().toUpperCase() == 'L'
        ? FuelLog.unitLiters
        : FuelLog.unitGallons;
    final normTo = toUnit.trim().toUpperCase() == 'L'
        ? FuelLog.unitLiters
        : FuelLog.unitGallons;
    if (normFrom == normTo) return amount;
    if (normFrom == FuelLog.unitGallons && normTo == FuelLog.unitLiters) {
      return amount * litersPerUsGallon;
    }
    return amount / litersPerUsGallon;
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
    _fuelTrackerService.removeListener(_onDependencyChanged);
    _tripDistanceTracker.removeListener(_onDependencyChanged);
    _entitlementService.removeListener(_onDependencyChanged);
    super.dispose();
  }
}
