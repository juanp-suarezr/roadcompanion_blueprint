import '../entities/paired_tripper_device.dart';

/// Contrato de persistencia local para dispositivos Tripper Pod emparejados (`paired_devices`).
abstract class PairedDeviceRepository {
  /// Retorna todos los dispositivos emparejados ordenados del más reciente al más antiguo.
  Future<List<PairedTripperDevice>> getAll();

  /// Retorna el dispositivo Tripper principal guardado o `null` si no existe ninguno.
  Future<PairedTripperDevice?> getPrimaryDevice();

  /// Guarda o actualiza un dispositivo emparejado.
  ///
  /// Si [device.isPrimary] es `true`, desmarca como principal a los demás registros.
  Future<void> saveDevice(PairedTripperDevice device);

  /// Elimina un dispositivo guardado por su [deviceId].
  Future<void> removeDevice(String deviceId);

  /// Elimina todos los dispositivos emparejados almacenados.
  Future<void> clear();
}
