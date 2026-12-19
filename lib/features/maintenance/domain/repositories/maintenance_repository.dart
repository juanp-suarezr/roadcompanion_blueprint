import '../entities/maintenance_reminder.dart';

/// Repositorio desacoplado de recordatorios de mantenimiento.
abstract class MaintenanceRepository {
  /// Carga todos los recordatorios almacenados.
  Future<List<MaintenanceReminder>> loadAll();

  /// Guarda o actualiza un recordatorio.
  Future<void> save(MaintenanceReminder reminder);

  /// Elimina un recordatorio por su [id].
  Future<void> delete(String id);

  /// Elimina todos los recordatorios almacenados.
  Future<void> clear();
}
