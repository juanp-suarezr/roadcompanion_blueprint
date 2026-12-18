import '../entities/entitlement_snapshot.dart';

/// Contrato de persistencia local para el estado de entitlements del usuario.
abstract class EntitlementRepository {
  /// Carga la instantánea almacenada, o `null` si aún no existe registro persistido.
  Future<EntitlementSnapshot?> load();

  /// Persiste la instantánea actual de entitlements.
  Future<void> save(EntitlementSnapshot snapshot);

  /// Elimina el registro almacenado.
  Future<void> clear();
}
