import 'dart:typed_data';

import '../domain/services/tripper_protocol.dart';
import 'tripper_alert_event.dart';

/// Perfil visual y temporal para mostrar una alerta en el Tripper Pod
/// utilizando únicamente opcodes y campos ya soportados por [TripperProtocol].
class TripperAlertDisplayProfile {
  final TripperAlertType type;

  /// Código de maniobra principal (Byte [2] de la trama 0x10 0x11).
  final int maneuverOpcode;

  /// Código numérico corto visualizado en el campo de distancia (Bytes [3..5]).
  /// Ej.: `111` -> "111 m" (Llamada), `222` -> "222 m" (Mensaje), `777` -> "777 m" (Clima).
  final int distanceCodeMeters;

  /// Intensidad / barras visuales / destello (Byte [6]; se añade +1 si nightMode).
  final int byte6Intensity;

  /// Seta secundaria superior (Byte [7], ej. 0x3C = radar/alerta, 0xFF = ninguna).
  final int nextManeuverOpcode;

  /// Duración de la alerta cuando hay navegación activa (> 300 m).
  final Duration navigationDuration;

  /// Duración de la alerta en modo Standby (Tripper conectado sin mapa activo).
  final Duration standbyDuration;

  /// Etiqueta corta legible para logs, diagnóstico y UI de pruebas.
  final String shortLabel;

  const TripperAlertDisplayProfile({
    required this.type,
    required this.maneuverOpcode,
    required this.distanceCodeMeters,
    required this.byte6Intensity,
    required this.nextManeuverOpcode,
    required this.navigationDuration,
    required this.standbyDuration,
    required this.shortLabel,
  });
}

/// Constantes centralizadas de alertas temporales en el Tripper Pod.
///
/// Todos los íconos, códigos numéricos, umbrales y tiempos están aquí para
/// facilitar el ajuste fino tras pruebas físicas en ruta real sin tocar
/// la lógica del árbitro ni el transporte BLE.
class TripperAlertMappings {
  TripperAlertMappings._();

  /// Umbral de maniobra crítica (Prioridad 1): por debajo de esta distancia
  /// jamás se interrumpe la indicación de navegación.
  static const int defaultCriticalManeuverThresholdMeters = 300;

  /// Enfriamiento mínimo entre mensajes prioritarios para evitar spam en ruta.
  static const Duration defaultMessageCooldown = Duration(minutes: 2);

  /// Tiempo máximo de espera breve si una alerta llega durante una maniobra crítica (< 300 m).
  static const Duration defaultPendingAlertTtl = Duration(seconds: 6);

  /// Intervalo de consulta de clima en segundo plano (solo con BLE conectado y flag activo).
  static const Duration defaultWeatherPollInterval = Duration(minutes: 12);

  /// Perfil para llamada entrante (`111 m` + 4 barras/destello + alerta superior).
  static const TripperAlertDisplayProfile incomingCall =
      TripperAlertDisplayProfile(
        type: TripperAlertType.incomingCall,
        maneuverOpcode: TripperProtocol.maneuverReRouting, // 0x1C
        distanceCodeMeters: 111,
        byte6Intensity: 0x50, // 4 barras + destello
        nextManeuverOpcode: TripperProtocol.nextManeuverRadar, // 0x3C
        navigationDuration: Duration(seconds: 5),
        standbyDuration: Duration(seconds: 7),
        shortLabel: 'Llamada (111 m)',
      );

  /// Perfil para mensaje prioritario (`222 m` + 3 barras, máximo 3 s en navegación).
  static const TripperAlertDisplayProfile priorityMessage =
      TripperAlertDisplayProfile(
        type: TripperAlertType.priorityMessage,
        maneuverOpcode: TripperProtocol.maneuverRouteStarted, // 0x45
        distanceCodeMeters: 222,
        byte6Intensity: 0x30, // 3 barras
        nextManeuverOpcode: TripperProtocol.nextManeuverNone, // 0xFF
        navigationDuration: Duration(seconds: 3),
        standbyDuration: Duration(seconds: 6),
        shortLabel: 'Mensaje (222 m)',
      );

  /// Perfil para alerta de mal clima (`777 m` + 4 barras fijas + alerta superior).
  static const TripperAlertDisplayProfile severeWeather =
      TripperAlertDisplayProfile(
        type: TripperAlertType.severeWeather,
        maneuverOpcode: TripperProtocol.maneuverDepart, // 0x3C
        distanceCodeMeters: 777,
        byte6Intensity: 0x40, // 4 barras sólidas
        nextManeuverOpcode: TripperProtocol.nextManeuverRadar, // 0x3C
        navigationDuration: Duration(seconds: 5),
        standbyDuration: Duration(seconds: 7),
        shortLabel: 'Clima adverso (777 m)',
      );

  /// Retorna el perfil configurado para un [TripperAlertType].
  static TripperAlertDisplayProfile profileFor(TripperAlertType type) {
    switch (type) {
      case TripperAlertType.incomingCall:
        return incomingCall;
      case TripperAlertType.priorityMessage:
        return priorityMessage;
      case TripperAlertType.severeWeather:
        return severeWeather;
    }
  }

  /// Construye la trama BLE de 20 bytes con CRC-16 válido para la alerta dada,
  /// reutilizando exclusivamente [TripperProtocol.buildNavPacket].
  static Uint8List buildAlertPacket(
    TripperAlertType type, {
    bool nightMode = false,
  }) {
    final profile = profileFor(type);
    final effectiveByte6 = (profile.byte6Intensity + (nightMode ? 1 : 0)) & 0xFF;
    return TripperProtocol.buildNavPacket(
      maneuver: profile.maneuverOpcode,
      distanceMeters: profile.distanceCodeMeters,
      nextManeuver: profile.nextManeuverOpcode,
      byte6: effectiveByte6,
      nightMode: nightMode,
    );
  }

  /// Decodifica la distancia en metros de una trama estándar de navegación `0x10 0x11` (20 bytes).
  ///
  /// Retorna `null` si el paquete no corresponde a una trama `0x10 0x11` estándar
  /// (por ejemplo, brújula `0x41` o tramas de control `0x50` / `0x03`).
  static int? decodeDistanceMetersFromNavPacket(List<int> bytes) {
    if (bytes.length != 20) return null;
    if (bytes[0] != 0x10 || bytes[1] != 0x11) return null;
    // La brújula (0x41) no representa distancia a una maniobra
    if (bytes[2] == 0x41) return null;

    final rawValue = ((bytes[3] & 0xFF) << 8) | (bytes[4] & 0xFF);
    final unit = bytes[5] & 0xFF;
    if (unit == 1) {
      return rawValue; // Metros exactos (0..999 m)
    }
    if (unit == 2) {
      return rawValue * 100; // Hectómetros (>= 1000 m)
    }
    return null;
  }
}
