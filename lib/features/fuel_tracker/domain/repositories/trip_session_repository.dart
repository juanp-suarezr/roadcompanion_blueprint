import '../entities/trip_session.dart';

/// Repositorio desacoplado de tramos registrados automáticamente (`trip_sessions`).
abstract class TripSessionRepository {
  /// Carga todos los tramos persistidos ordenados del más reciente al más antiguo.
  Future<List<TripSession>> loadAll();

  /// Inserta o actualiza un tramo registrado.
  Future<void> save(TripSession session);

  /// Elimina un tramo por su [id].
  Future<void> delete(String id);

  /// Elimina todos los tramos almacenados.
  Future<void> clear();
}
