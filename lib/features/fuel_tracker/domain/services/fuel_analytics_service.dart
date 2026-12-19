import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../entitlements/domain/entities/feature_key.dart';
import '../../../entitlements/domain/services/entitlement_service.dart';
import '../entities/fuel_log.dart';
import 'fuel_tracker_service.dart';
import 'trip_distance_tracker.dart';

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

  double _tankCapacityLiters;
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

  /// Carga la capacidad de tanque persistida si existe.
  Future<void> initialize() async {
    if (_isDisposed) return;
    try {
      _prefs ??= await SharedPreferences.getInstance();
      final saved = _prefs?.getDouble(tankCapacityStorageKey);
      if (saved != null && saved.isFinite && saved > 0.5 && saved <= 100.0) {
        _tankCapacityLiters = saved;
      }
    } catch (_) {
      // Tolerar ausencia de SharedPreferences en entornos headless/test
    }
    _initialized = true;
    _safeNotifyListeners();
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
    try {
      _prefs ??= await SharedPreferences.getInstance();
      await _prefs?.setDouble(tankCapacityStorageKey, _tankCapacityLiters);
    } catch (_) {}
    _safeNotifyListeners();
  }

  /// Suma de km de tramos registrados con `startedAt` posterior al último tanqueo
  /// (incluyendo el tramo activo en curso). Si no hay tanqueos, suma todos los tramos.
  double get tripsDistanceSinceLastFuelKm {
    final logs = _fuelTrackerService.allLogs;
    final DateTime? anchorTime = logs.isNotEmpty ? logs.first.timestamp : null;

    double extraKm = 0.0;
    for (final session in _tripDistanceTracker.sessions) {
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

  /// Odómetro estimado: anclado al último `FuelLog.odometerKm` + suma de `distanceKm`
  /// de tramos posteriores (incluyendo el tramo activo). Si no hay tanqueos, suma desde `0`.
  double get estimatedOdometerKm {
    final logs = _fuelTrackerService.allLogs;
    final baseKm = logs.isNotEmpty ? logs.first.odometerKm : 0.0;
    return baseKm + tripsDistanceSinceLastFuelKm;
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
      if (log.isFullTank) {
        latestFull = log;
        break;
      }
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
      if (!logs[i].isFullTank) {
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
        if (candidate.isFullTank) {
          olderFullIdx = j;
          break;
        }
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
