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
/// ### Tabla oficial de códigos de alerta REstelar (Bytes `[2]`, `[3..5]`, `[6]`, `[7]`):
/// - **`111 m`** — Llamada entrante (`0x1C`, byte6 `0x50` 4 barras + destello, next `0x3C`).
/// - **`222 m`** — Mensaje prioritario (`0x45`, byte6 `0x30` 3 barras, next `0xFF`, cooldown 2 min).
/// - **`777 m`** — Lluvia fuerte / tormenta (`0x3C`, byte6 `0x40` 4 barras sólidas, next `0x3C`).
/// - **`999 m`** — Accidente / peligro en la vía (`0x1C`, byte6 `0x50` 4 barras + destello,
///   next `0x3C`, cooldown 3 min, jamás pisa giros `< 150 m`).
/// - **Radares Waze/Maps** — No interrumpen la flecha; encienden la seta superior
///   `TripperProtocol.nextManeuverRadar` (`0x3C` en byte `[7]`) sobre la trama activa.
///
/// Todos los íconos, códigos numéricos, umbrales y tiempos están aquí para
/// facilitar el ajuste fino tras pruebas físicas en ruta real sin tocar
/// la lógica del árbitro ni el transporte BLE.
class TripperAlertMappings {
  TripperAlertMappings._();

  /// Umbral de maniobra crítica (Prioridad 1): por debajo de esta distancia
  /// jamás se interrumpe la indicación de navegación por llamadas/mensajes/clima.
  static const int defaultCriticalManeuverThresholdMeters = 300;

  /// Umbral de maniobra inminente para alertas de accidente/peligro en la vía:
  /// jamás se pisa una maniobra de giro a menos de 150 m.
  static const int defaultRoadHazardCriticalThresholdMeters = 150;

  /// Enfriamiento mínimo entre mensajes prioritarios para evitar spam en ruta.
  static const Duration defaultMessageCooldown = Duration(minutes: 2);

  /// Enfriamiento mínimo entre alertas de accidente/peligro en la vía.
  static const Duration defaultRoadHazardCooldown = Duration(minutes: 3);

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

  /// Perfil para alerta de accidente o peligro en la vía (`999 m` + 4 barras + destello).
  ///
  /// Solo se emite cuando NO hay maniobra de giro inminente (`< 150 m`) y con cooldown de 3 min.
  static const TripperAlertDisplayProfile roadHazard =
      TripperAlertDisplayProfile(
        type: TripperAlertType.roadHazard,
        maneuverOpcode: TripperProtocol.maneuverReRouting, // 0x1C
        distanceCodeMeters: 999,
        byte6Intensity: 0x50, // 4 barras + destello
        nextManeuverOpcode: TripperProtocol.nextManeuverRadar, // 0x3C
        navigationDuration: Duration(seconds: 4),
        standbyDuration: Duration(seconds: 6),
        shortLabel: 'Accidente / Peligro (999 m)',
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
      case TripperAlertType.roadHazard:
        return roadHazard;
    }
  }

  /// Devuelve una copia de una trama de navegación `0x10 0x11` encendiendo la
  /// seta superior de radar (`0x3C` en byte `[7]`) y recalculando el CRC-16.
  static Uint8List withRadarIndicator(
    List<int> navPacket, {
    int? radarDistanceMeters,
  }) {
    if (navPacket.length != 20 || navPacket[0] != 0x10 || navPacket[1] != 0x11) {
      return Uint8List.fromList(navPacket);
    }
    final payload18 = List<int>.from(navPacket.sublist(0, 18));
    payload18[7] = TripperProtocol.nextManeuverRadar; // 0x3C
    if (radarDistanceMeters != null && radarDistanceMeters >= 0) {
      final clamped = radarDistanceMeters.clamp(0, 0xFFFE);
      payload18[8] = (clamped >> 8) & 0xFF;
      payload18[9] = clamped & 0xFF;
    }
    return TripperProtocol.withCrc(payload18);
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

  /// Construye una trama de prueba de 20 bytes con el indicador superior de
  /// Policía / Radar Waze (`Byte [7] = 0x3C`) y distancia clara para validación
  /// física en el Tripper Pod.
  static Uint8List buildRadarTestPacket({
    int distanceMeters = 555,
    int radarDistanceMeters = 333,
    bool nightMode = false,
  }) {
    final effectiveByte6 = (0x40 + (nightMode ? 1 : 0)) & 0xFF;
    return TripperProtocol.buildNavPacket(
      maneuver: TripperProtocol.maneuverStraight, // 0x09
      distanceMeters: distanceMeters,
      nextManeuver: TripperProtocol.nextManeuverRadar, // 0x3C
      nextDistanceMeters: radarDistanceMeters,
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
