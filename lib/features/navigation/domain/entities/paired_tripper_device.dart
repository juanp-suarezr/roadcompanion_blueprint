import 'tripper_device.dart';

/// Representa un Royal Enfield Tripper Pod (`RE_DISP`) previamente emparejado
/// y persistido localmente para permitir reconexión rápida en un toque.
class PairedTripperDevice {
  /// Identificador único del periférico BLE (dirección MAC en Android o UUID en iOS).
  final String deviceId;

  /// Nombre visible del dispositivo (ej. `RE_DISP`).
  final String displayName;

  /// Indica si este dispositivo es el Tripper principal seleccionado por defecto.
  final bool isPrimary;

  /// Marca temporal de la última conexión BLE exitosa.
  final DateTime lastConnectedAt;

  /// Bandera de reconexión automática (por defecto `false` hasta activar entitlements Pro).
  final bool autoReconnectEnabled;

  const PairedTripperDevice({
    required this.deviceId,
    required this.displayName,
    required this.isPrimary,
    required this.lastConnectedAt,
    this.autoReconnectEnabled = false,
  });

  /// Convierte el registro persistido en un [TripperDevice] listo para conexión directa por ID.
  TripperDevice toTripperDevice() {
    final cleanName = displayName.trim().isNotEmpty
        ? displayName.trim()
        : 'RE_DISP';
    return TripperDevice.evaluate(
      id: deviceId.trim(),
      name: cleanName,
      rssi: 0,
    );
  }

  PairedTripperDevice copyWith({
    String? deviceId,
    String? displayName,
    bool? isPrimary,
    DateTime? lastConnectedAt,
    bool? autoReconnectEnabled,
  }) {
    return PairedTripperDevice(
      deviceId: deviceId ?? this.deviceId,
      displayName: displayName ?? this.displayName,
      isPrimary: isPrimary ?? this.isPrimary,
      lastConnectedAt: lastConnectedAt ?? this.lastConnectedAt,
      autoReconnectEnabled: autoReconnectEnabled ?? this.autoReconnectEnabled,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'deviceId': deviceId,
      'displayName': displayName,
      'isPrimary': isPrimary,
      'lastConnectedAt': lastConnectedAt.toIso8601String(),
      'autoReconnectEnabled': autoReconnectEnabled,
    };
  }

  factory PairedTripperDevice.fromJson(Map<String, dynamic> json) {
    final rawId = (json['deviceId'] as String? ?? '').trim();
    final rawName = (json['displayName'] as String? ?? '').trim();
    final rawDate = json['lastConnectedAt'] as String?;
    final parsedDate = rawDate != null
        ? DateTime.tryParse(rawDate) ?? DateTime.fromMillisecondsSinceEpoch(0)
        : DateTime.fromMillisecondsSinceEpoch(0);

    return PairedTripperDevice(
      deviceId: rawId,
      displayName: rawName.isNotEmpty ? rawName : 'RE_DISP',
      isPrimary: json['isPrimary'] as bool? ?? true,
      lastConnectedAt: parsedDate,
      autoReconnectEnabled: json['autoReconnectEnabled'] as bool? ?? false,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is PairedTripperDevice &&
        other.deviceId.toUpperCase() == deviceId.toUpperCase() &&
        other.displayName == displayName &&
        other.isPrimary == isPrimary &&
        other.lastConnectedAt.isAtSameMomentAs(lastConnectedAt) &&
        other.autoReconnectEnabled == autoReconnectEnabled;
  }

  @override
  int get hashCode => Object.hash(
    deviceId.toUpperCase(),
    displayName,
    isPrimary,
    lastConnectedAt.millisecondsSinceEpoch,
    autoReconnectEnabled,
  );

  @override
  String toString() =>
      'PairedTripperDevice(deviceId: $deviceId, displayName: $displayName, isPrimary: $isPrimary, lastConnectedAt: ${lastConnectedAt.toIso8601String()}, autoReconnectEnabled: $autoReconnectEnabled)';
}
