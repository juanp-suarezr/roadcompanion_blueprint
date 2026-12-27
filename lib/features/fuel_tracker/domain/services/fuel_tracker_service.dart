import 'package:flutter/foundation.dart';

import '../../../../core/network/sync_service.dart';
import '../../../entitlements/domain/services/entitlement_service.dart';
import '../../../maintenance/domain/entities/moto_profile.dart';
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
  String? _activeMotorcycleId;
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
  String? get activeMotorcycleId => _activeMotorcycleId;

  /// Define la motocicleta activa para filtrar tanqueadas y cálculos por moto.
  void setActiveMotorcycleId(String? motorcycleId) {
    final normalized = motorcycleId?.trim();
    final next = (normalized != null && normalized.isNotEmpty)
        ? normalized
        : null;
    if (_activeMotorcycleId == next) return;
    _activeMotorcycleId = next;
    _safeNotifyListeners();
  }

  bool _belongsToActiveMoto(FuelLog log) {
    final activeId = _activeMotorcycleId;
    if (activeId == null) return true;
    final logMotoId = log.motorcycleId?.trim();
    if (logMotoId == null || logMotoId.isEmpty) {
      return activeId == MotoProfile.defaultPrimaryId;
    }
    return logMotoId == activeId;
  }

  /// Todos los registros almacenados de TODAS las motos del garaje (para Cloud Sync).
  List<FuelLog> get allLogsForSync => List<FuelLog>.unmodifiable(_logs);

  /// Registros filtrados por la motocicleta activa (o todos si no hay filtro activo).
  List<FuelLog> get allLogs =>
      List<FuelLog>.unmodifiable(_logs.where(_belongsToActiveMoto));

  /// Registros filtrados explícitamente para una motocicleta específica.
  List<FuelLog> logsForMotorcycle(String motorcycleId) {
    final target = motorcycleId.trim();
    return List<FuelLog>.unmodifiable(
      _logs.where((log) {
        final logMotoId = log.motorcycleId?.trim();
        if (logMotoId == null || logMotoId.isEmpty) {
          return target == MotoProfile.defaultPrimaryId;
        }
        return logMotoId == target;
      }),
    );
  }

  /// Cantidad total de registros guardados para la motocicleta activa.
  int get totalLogsCount => allLogs.length;

  /// Último odómetro registrado (> 0) de la motocicleta activa, o `null` si no existe.
  double? get latestOdometerKm => _latestOdometerFor(_activeMotorcycleId);

  double? _latestOdometerFor(String? motorcycleId) {
    final list = motorcycleId == null ? _logs : logsForMotorcycle(motorcycleId);
    for (final log in list) {
      if (log.odometerKm > 0) return log.odometerKm;
    }
    return null;
  }

  /// El historial básico de tanqueadas es ilimitado para todos los planes (Gratis y Pro).
  bool get hasUnlimitedHistory => true;

  /// Historial visible de tanqueadas de la motocicleta activa ordenado del más reciente al más antiguo.
  List<FuelLog> get visibleLogs => allLogs;

  /// Cantidad de registros ocultos (siempre 0 al ofrecer tanqueos ilimitados en Gratis y Pro).
  int get hiddenLogsCount => 0;

  /// Calcula el último consumo real (`km/gal` o `km/L` según la unidad del registro
  /// más reciente) entre los dos tanqueos completos (`isFullTank == true`) más recientes.
  ///
  /// Retorna `null` si el registro más reciente es parcial, si no existen dos tanqueos
  /// completos o si el delta de odómetro es `<= 0`.
  FuelConsumptionSummary? get latestConsumption {
    final scopedLogs = allLogs;
    if (scopedLogs.length < 2) return null;

    final latest = scopedLogs.first;
    if (!latest.isFullTank || latest.volumeAmount <= 0 || latest.odometerKm <= 0) {
      return null;
    }

    final targetUnit = latest.volumeUnit == FuelLog.unitLiters
        ? FuelLog.unitLiters
        : FuelLog.unitGallons;
    double accumulatedVolume = latest.volumeAmount;
    FuelLog? previousFull;

    for (int i = 1; i < scopedLogs.length; i++) {
      final candidate = scopedLogs[i];
      if (candidate.isFullTank && candidate.odometerKm > 0) {
        previousFull = candidate;
        break;
      }
      if (candidate.volumeAmount <= 0) continue;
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

  /// Recarga la lista de tanqueadas desde el repositorio local manteniendo
  /// el filtro de motocicleta activa (útil antes de Cloud Sync).
  Future<void> reloadFromRepository() async {
    await initialize();
  }

  /// Registra una nueva tanqueada validando integridad básica y regresión de odómetro.
  ///
  /// Si [log.odometerKm] es menor al registro más reciente, lanza [OdometerRegressionException]
  /// a menos que [allowOdometerReset] sea `true`.
  Future<void> addLog(
    FuelLog log, {
    bool allowOdometerReset = false,
    bool fromSync = false,
  }) async {
    if (_isDisposed) return;
    if (!log.odometerKm.isFinite || log.odometerKm < 0) {
      throw ArgumentError.value(
        log.odometerKm,
        'odometerKm',
        'El odómetro debe ser un número válido mayor o igual a 0.',
      );
    }
    if (!log.volumeAmount.isFinite || log.volumeAmount < 0) {
      throw ArgumentError.value(
        log.volumeAmount,
        'volumeAmount',
        'El volumen debe ser un número válido mayor o igual a 0.',
      );
    }
    if (!log.totalCost.isFinite || log.totalCost < 0) {
      throw ArgumentError.value(
        log.totalCost,
        'totalCost',
        'El costo total no puede ser negativo.',
      );
    }

    final targetMotoId = log.motorcycleId?.trim().isNotEmpty == true
        ? log.motorcycleId!.trim()
        : _activeMotorcycleId;
    final previousOdo = _latestOdometerFor(targetMotoId);
    if (log.odometerKm > 0 &&
        previousOdo != null &&
        !allowOdometerReset &&
        log.odometerKm < previousOdo) {
      throw OdometerRegressionException(
        previousOdometerKm: previousOdo,
        attemptedOdometerKm: log.odometerKm,
      );
    }

    final normalizedUnit = log.volumeUnit.trim().toUpperCase() == 'L'
        ? FuelLog.unitLiters
        : FuelLog.unitGallons;
    final cleanLog = log.copyWith(
      motorcycleId: targetMotoId,
      volumeUnit: normalizedUnit,
      stationName: log.stationName?.trim().isEmpty == true
          ? null
          : log.stationName?.trim(),
      notes: log.notes?.trim().isEmpty == true ? null : log.notes?.trim(),
      updatedAt: log.updatedAt ?? _clock().toUtc(),
    );

    await _repository.add(cleanLog);
    final updated = List<FuelLog>.from(_logs)
      ..removeWhere((item) => item.id == cleanLog.id)
      ..add(cleanLog)
      ..sort((a, b) => b.timestamp.compareTo(a.timestamp));
    _logs = List<FuelLog>.unmodifiable(updated);
    _safeNotifyListeners();
    if (!fromSync) {
      SyncService.instance.scheduleAutoSync();
    }
  }

  /// Fusiona una tanqueada descargada desde Cloud Sync (acepta tanqueadas rápidas
  /// con odómetro/volumen en 0 y respeta `motorcycleId` y LWW `updatedAt`).
  Future<bool> mergeRemoteLog(FuelLog remote) async {
    if (_isDisposed || remote.id.trim().isEmpty) return false;
    FuelLog? existing;
    for (final item in _logs) {
      if (item.id == remote.id) {
        existing = item;
        break;
      }
    }
    if (existing != null) {
      final remoteAt = remote.updatedAt?.toUtc();
      final localAt = existing.updatedAt?.toUtc();
      if (localAt != null && (remoteAt == null || !remoteAt.isAfter(localAt))) {
        return false;
      }
    }
    await addLog(remote, allowOdometerReset: true, fromSync: true);
    return true;
  }

  /// Actualiza una tanqueada existente conservando su [FuelLog.id] (sin duplicarla),
  /// recalcula consumo/autonomía al notificar listeners y dispara auto-sync a Hostinger.
  Future<void> updateLog(FuelLog log) async {
    if (_isDisposed) return;

    final existingIdx = _logs.indexWhere((item) => item.id == log.id);
    if (existingIdx < 0) {
      throw StateError('No se encontró la tanqueada con id "${log.id}".');
    }

    if (!log.odometerKm.isFinite || log.odometerKm < 0) {
      throw ArgumentError.value(
        log.odometerKm,
        'odometerKm',
        'El odómetro debe ser un número válido mayor o igual a 0.',
      );
    }
    if (!log.volumeAmount.isFinite || log.volumeAmount < 0) {
      throw ArgumentError.value(
        log.volumeAmount,
        'volumeAmount',
        'El volumen debe ser un número válido mayor o igual a 0.',
      );
    }
    if (!log.totalCost.isFinite || log.totalCost < 0) {
      throw ArgumentError.value(
        log.totalCost,
        'totalCost',
        'El costo total no puede ser negativo.',
      );
    }

    final existing = _logs[existingIdx];
    final targetMotoId = log.motorcycleId?.trim().isNotEmpty == true
        ? log.motorcycleId!.trim()
        : (existing.motorcycleId ?? _activeMotorcycleId);
    final normalizedUnit = log.volumeUnit.trim().toUpperCase() == 'L'
        ? FuelLog.unitLiters
        : FuelLog.unitGallons;

    final cleanLog = log.copyWith(
      id: existing.id,
      motorcycleId: targetMotoId,
      volumeUnit: normalizedUnit,
      stationName: log.stationName?.trim().isEmpty == true
          ? null
          : log.stationName?.trim(),
      notes: log.notes?.trim().isEmpty == true ? null : log.notes?.trim(),
      updatedAt: _clock().toUtc(),
    );

    await _repository.add(cleanLog);
    final updated = List<FuelLog>.from(_logs)
      ..[existingIdx] = cleanLog
      ..sort((a, b) => b.timestamp.compareTo(a.timestamp));
    _logs = List<FuelLog>.unmodifiable(updated);
    _safeNotifyListeners();
    SyncService.instance.scheduleAutoSync();
  }

  /// Elimina una tanqueada por [id].
  Future<void> deleteLog(String id) async {
    if (_isDisposed) return;
    await _repository.delete(id);
    final updated = _logs.where((item) => item.id != id).toList();
    _logs = List<FuelLog>.unmodifiable(updated);
    _safeNotifyListeners();
    SyncService.instance.scheduleAutoSync();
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
