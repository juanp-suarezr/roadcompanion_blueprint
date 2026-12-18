import '../entities/fuel_log.dart';

/// Contrato de persistencia local para registros de tanqueadas (`fuel_logs`).
abstract class FuelLogRepository {
  /// Carga todos los registros ordenados del más reciente al más antiguo.
  Future<List<FuelLog>> loadAll();

  /// Agrega o reemplaza un registro de tanqueada.
  Future<void> add(FuelLog log);

  /// Elimina un registro por su [id].
  Future<void> delete(String id);

  /// Elimina todos los registros almacenados.
  Future<void> clear();
}
