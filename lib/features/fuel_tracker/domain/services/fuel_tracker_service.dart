import 'package:flutter/foundation.dart';

import '../../../entitlements/domain/entities/feature_key.dart';
import '../../../entitlements/domain/services/entitlement_service.dart';
import '../../infrastructure/repositories/shared_preferences_fuel_log_repository.dart';
import '../entities/fuel_log.dart';
import '../repositories/fuel_log_repository.dart';

/// Excepción de validación cuando se intenta registrar un odómetro menor al último guardado
/// sin confirmar explícitamente un reinicio o cambio de tablero (`allowOdometerReset: true`).
class OdometerRegressionException implements Exception {
  final double previousOdometerKm;
  final double attemptedOdometerKm;

  const OdometerRegressionException({
    required this.previousOdometerKm,
    required this.attemptedOdometerKm,
  });

  String get message =>
      'El odómetro ingresado (${attemptedOdometerKm.toStringAsFixed(1)} km) es menor al último registro (${previousOdometerKm.toStringAsFixed(1)} km). Confirma si hubo reinicio o cambio de tablero.';

  @override
  String toString() => 'OdometerRegressionException: $message';
}

/// Servicio central de registro de combustible, cálculo de consumo tanque-a-tanque
/// y aplicación de límites de historial Gratis vs. Estela Pro.
class FuelTrackerService extends ChangeNotifier {
  static const int freeMaxVisibleLogs = 5;
  static const int freeMaxHistoryDays = 30;
  static const double _litersPerUsGallon = 3.785411784;

  static FuelTrackerService? _instance;

  static FuelTrackerService get instance => _instance ??= FuelTrackerService(
    repository: SharedPreferencesFuelLogRepository.instance,
    entitlementService: EntitlementService.instance,
  );

  @visibleForTesting
  static void setMockInstance(FuelTrackerService? mock) {
    _instance = mock;
  }

  @visibleForTesting
  static void resetForTesting() {
    _instance?.dispose();
    _instance = null;
  }

  final FuelLogRepository _repository;
  final EntitlementService _entitlementService;
  final DateTime Function() _clock;

  List<FuelLog> _logs = const [];
  bool _initialized = false;
  bool _isDisposed = false;

  FuelTrackerService({
    required FuelLogRepository repository,
    required EntitlementService entitlementService,
    DateTime Function()? clock,
  }) : _repository = repository,
       _entitlementService = entitlementService,
       _clock = clock ?? DateTime.now {
    _entitlementService.addListener(_onEntitlementChanged);
  }

  bool get isInitialized => _initialized;
  EntitlementService get entitlementService => _entitlementService;

  /// Todos los registros almacenados (ordenados del más reciente al más antiguo).
  List<FuelLog> get allLogs => List<FuelLog>.unmodifiable(_logs);

  /// Cantidad total de registros guardados.
  int get totalLogsCount => _logs.length;

  /// Último odómetro registrado o `null` si no hay tanqueadas.
  double? get latestOdometerKm =>
      _logs.isNotEmpty ? _logs.first.odometerKm : null;

  /// Indica si el usuario cuenta con historial ilimitado (Trial / Pro / Plus).
  bool get hasUnlimitedHistory =>
      _entitlementService.hasAccess(FeatureKey.unlimitedFuelHistory);

  /// Historial visible según el nivel de acceso del usuario:
  /// - Con `unlimitedFuelHistory`: todos los registros del más reciente al más antiguo.
  /// - En plan Gratis: solo registros de los últimos 30 días, máximo 5 registros.
  List<FuelLog> get visibleLogs {
    if (hasUnlimitedHistory) {
      return List<FuelLog>.unmodifiable(_logs);
    }

    final cutoff = _clock().subtract(const Duration(days: freeMaxHistoryDays));
    final recent = _logs
        .where((log) => !log.timestamp.isBefore(cutoff))
        .take(freeMaxVisibleLogs)
        .toList();
    return List<FuelLog>.unmodifiable(recent);
  }

  /// Cantidad de registros guardados en el dispositivo pero ocultos en el plan Gratis.
  int get hiddenLogsCount =>
      (_logs.length - visibleLogs.length).clamp(0, _logs.length);

  /// Calcula el último consumo real (`km/gal` o `km/L` según la unidad del registro
  /// más reciente) entre los dos tanqueos completos (`isFullTank == true`) más recientes.
  ///
  /// Retorna `null` si el registro más reciente es parcial, si no existen dos tanqueos
  /// completos o si el delta de odómetro es `<= 0`.
  FuelConsumptionSummary? get latestConsumption {
    if (_logs.length < 2) return null;

    final latest = _logs.first;
    if (!latest.isFullTank || latest.volumeAmount <= 0) {
      return null;
    }

    final targetUnit = latest.volumeUnit == FuelLog.unitLiters
        ? FuelLog.unitLiters
        : FuelLog.unitGallons;
    double accumulatedVolume = latest.volumeAmount;
    FuelLog? previousFull;

    for (int i = 1; i < _logs.length; i++) {
      final candidate = _logs[i];
      if (candidate.isFullTank) {
        previousFull = candidate;
        break;
      }
      // Acumular eventuales recargas parciales intermedias convertidas a la unidad objetivo
      accumulatedVolume += _convertVolume(
        candidate.volumeAmount,
        fromUnit: candidate.volumeUnit,
        toUnit: targetUnit,
      );
    }

    if (previousFull == null || accumulatedVolume <= 0) {
      return null;
    }

    final deltaKm = latest.odometerKm - previousFull.odometerKm;
    if (deltaKm <= 0) {
      return null;
    }

    final unitLabel = targetUnit == FuelLog.unitLiters ? 'km/L' : 'km/gal';
    return FuelConsumptionSummary(
      value: deltaKm / accumulatedVolume,
      unitLabel: unitLabel,
      distanceKm: deltaKm,
      volumeUsed: accumulatedVolume,
    );
  }

  /// Carga los registros desde [FuelLogRepository].
  Future<void> initialize() async {
    if (_isDisposed) return;
    final loaded = await _repository.loadAll();
    final sorted = List<FuelLog>.from(loaded)
      ..sort((a, b) => b.timestamp.compareTo(a.timestamp));
    _logs = List<FuelLog>.unmodifiable(sorted);
    _initialized = true;
    _safeNotifyListeners();
  }

  /// Registra una nueva tanqueada validando integridad básica y regresión de odómetro.
  ///
  /// Si [log.odometerKm] es menor al registro más reciente, lanza [OdometerRegressionException]
  /// a menos que [allowOdometerReset] sea `true`.
  Future<void> addLog(FuelLog log, {bool allowOdometerReset = false}) async {
    if (_isDisposed) return;
    if (!log.odometerKm.isFinite || log.odometerKm < 0) {
      throw ArgumentError.value(
        log.odometerKm,
        'odometerKm',
        'El odómetro debe ser un número válido mayor o igual a 0.',
      );
    }
    if (!log.volumeAmount.isFinite || log.volumeAmount <= 0) {
      throw ArgumentError.value(
        log.volumeAmount,
        'volumeAmount',
        'El volumen debe ser mayor a 0.',
      );
    }
    if (!log.totalCost.isFinite || log.totalCost < 0) {
      throw ArgumentError.value(
        log.totalCost,
        'totalCost',
        'El costo total no puede ser negativo.',
      );
    }

    if (_logs.isNotEmpty &&
        !allowOdometerReset &&
        log.odometerKm < _logs.first.odometerKm) {
      throw OdometerRegressionException(
        previousOdometerKm: _logs.first.odometerKm,
        attemptedOdometerKm: log.odometerKm,
      );
    }

    final normalizedUnit = log.volumeUnit.trim().toUpperCase() == 'L'
        ? FuelLog.unitLiters
        : FuelLog.unitGallons;
    final cleanLog = log.copyWith(
      volumeUnit: normalizedUnit,
      stationName: log.stationName?.trim().isEmpty == true
          ? null
          : log.stationName?.trim(),
      notes: log.notes?.trim().isEmpty == true ? null : log.notes?.trim(),
    );

    await _repository.add(cleanLog);
    final updated = List<FuelLog>.from(_logs)
      ..removeWhere((item) => item.id == cleanLog.id)
      ..add(cleanLog)
      ..sort((a, b) => b.timestamp.compareTo(a.timestamp));
    _logs = List<FuelLog>.unmodifiable(updated);
    _safeNotifyListeners();
  }

  /// Elimina una tanqueada por [id].
  Future<void> deleteLog(String id) async {
    if (_isDisposed) return;
    await _repository.delete(id);
    final updated = _logs.where((item) => item.id != id).toList();
    _logs = List<FuelLog>.unmodifiable(updated);
    _safeNotifyListeners();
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
      return amount * _litersPerUsGallon;
    }
    return amount / _litersPerUsGallon;
  }

  void _onEntitlementChanged() {
    _safeNotifyListeners();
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
    _entitlementService.removeListener(_onEntitlementChanged);
    super.dispose();
  }
}
