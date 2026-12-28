import '../entities/tripper_device.dart';

/// Ordenamiento e identificación determinista de dispositivos BLE descubiertos
/// en la pantalla de búsqueda/conexión del Tripper Pod.
///
/// Prioridad de ordenamiento:
/// 1. El dispositivo cuya MAC coincide con la MAC guardada de la moto activa
///    (`activeMotorcycleTripperMac`, comparada sin distinguir mayúsculas ni separadores).
/// 2. Los demás candidatos a Tripper Pod (`isTripperCandidate == true`),
///    ordenados por intensidad de señal (`rssi` más alto/cercano primero).
/// 3. El resto de dispositivos Bluetooth no-Tripper, también ordenados por `rssi`
///    descendente.
class TripperDeviceSorter {
  TripperDeviceSorter._();

  /// Normaliza una MAC o identificador BLE eliminando separadores (`:`, `-`, espacios)
  /// y pasándolo a mayúsculas para comparaciones tolerantes.
  static String normalizeMacForComparison(String? raw) {
    if (raw == null) return '';
    return raw.trim().replaceAll(RegExp(r'[\s:\-]+'), '').toUpperCase();
  }

  /// Retorna `true` si [device.id] coincide con [savedTripperMac] tras normalizar.
  static bool matchesSavedMac(
    TripperDevice device,
    String? savedTripperMac,
  ) {
    final normalizedSaved = normalizeMacForComparison(savedTripperMac);
    if (normalizedSaved.isEmpty) return false;
    final normalizedDevice = normalizeMacForComparison(device.id);
    if (normalizedDevice.isEmpty) return false;
    return normalizedDevice == normalizedSaved;
  }

  /// Devuelve una copia ordenada de [devices] siguiendo la prioridad inteligente:
  /// Mi Tripper > Otros candidatos Tripper por RSSI > Otros dispositivos BLE por RSSI.
  static List<TripperDevice> sortDiscoveredDevices(
    List<TripperDevice> devices, {
    String? activeMotorcycleTripperMac,
  }) {
    final normalizedSaved = normalizeMacForComparison(
      activeMotorcycleTripperMac,
    );

    int priorityOf(TripperDevice device) {
      if (normalizedSaved.isNotEmpty &&
          normalizeMacForComparison(device.id) == normalizedSaved) {
        return 0;
      }
      if (device.isTripperCandidate) {
        return 1;
      }
      return 2;
    }

    final sorted = List<TripperDevice>.from(devices);
    sorted.sort((a, b) {
      final pA = priorityOf(a);
      final pB = priorityOf(b);
      if (pA != pB) return pA.compareTo(pB);

      // Mayor RSSI (más cercano a 0 dBm, ej. -52 > -78) primero
      final rssiCmp = b.rssi.compareTo(a.rssi);
      if (rssiCmp != 0) return rssiCmp;

      final nameCmp = a.name.toLowerCase().compareTo(b.name.toLowerCase());
      if (nameCmp != 0) return nameCmp;

      return a.id.toUpperCase().compareTo(b.id.toUpperCase());
    });
    return List<TripperDevice>.unmodifiable(sorted);
  }
}
