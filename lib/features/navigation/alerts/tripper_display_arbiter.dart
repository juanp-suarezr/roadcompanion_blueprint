import 'dart:async';

import 'package:flutter/foundation.dart';

import '../domain/services/tripper_ble_service.dart';
import '../infrastructure/services/flutter_blue_plus_tripper_service.dart';
import 'tripper_alert_event.dart';
import 'tripper_alert_mappings.dart';

/// Estado operativo del árbitro de pantalla del Tripper Pod.
enum TripperDisplayMode {
  /// Sin navegación activa ni alertas (modo reloj / Standby).
  idleStandby,

  /// Navegación real activa sin alertas superpuestas.
  activeNavigation,

  /// Alerta temporal superpuesta sobre una navegación activa segura (>= umbral).
  alertOverlayDuringNavigation,

  /// Alerta temporal mostrada en modo Standby (al terminar vuelve al reloj).
  alertOverlayDuringStandby,
}

/// Firma para enviar una trama BLE directa de alerta o restauración sin reingresar al árbitro.
typedef TripperOverlayPacketSender = Future<bool> Function(
  Uint8List packet, {
  required String description,
});

/// Firma para devolver el Tripper Pod al reloj nativo al terminar una alerta en Standby.
typedef TripperStandbyExitCallback = Future<bool> Function();

/// Árbitro aislado y aditivo de prioridades para el display del Royal Enfield Tripper Pod.
///
/// Reglas de seguridad:
/// - Desactivado por defecto (`isEnabled == false`): actúa como bypass transparente.
/// - **Prioridad 1 — Maniobra crítica (`< 300 m`):** jamás se interrumpe; cancela
///   instantáneamente cualquier alerta activa si entra una maniobra crítica.
/// - **Prioridad 2 — Navegación normal (`>= 300 m`):** intercala alertas breves (3–5 s)
///   y restaura inmediatamente `lastNavPacket` al terminar.
/// - **Prioridad 3 — Modo Standby (sin ruta activa):** muestra la alerta 5–8 s y
///   devuelve limpiamente el Pod al reloj nativo (`stopNavigation`).
/// - Cualquier excepción interna se captura de forma silenciosa para no afectar la navegación.
class TripperDisplayArbiter extends ChangeNotifier {
  static TripperDisplayArbiter? _instance;

  static TripperDisplayArbiter get instance =>
      _instance ??= TripperDisplayArbiter();

  @visibleForTesting
  static void setMockInstance(TripperDisplayArbiter? mock) {
    _instance = mock;
  }

  @visibleForTesting
  static void resetForTesting() {
    _instance?.dispose();
    _instance = null;
  }

  final TripperBleService Function() _bleServiceResolver;
  final TripperOverlayPacketSender? _customOverlaySender;
  final TripperStandbyExitCallback? _customStandbyStopper;
  final DateTime Function() _clock;
  final int criticalManeuverThresholdMeters;
  final int roadHazardCriticalThresholdMeters;
  final Duration messageCooldown;
  final Duration roadHazardCooldown;
  final Duration pendingAlertTtl;

  bool _isEnabled = false;
  bool _isDisposed = false;
  bool _isInternalStandbyStop = false;

  // Caché en memoria del último estado real de navegación (Prioridad 1 / 2)
  Uint8List? _lastNavPacket;
  int? _lastNavDistanceMeters;
  String? _lastNavDescription;

  // Estado de alerta temporal actualmente en pantalla
  TripperAlertEvent? _activeAlert;
  Timer? _alertTimer;

  // Alerta retenida brevemente si llegó durante maniobra crítica (< 300 m)
  TripperAlertEvent? _pendingAlert;

  // Anti-spam y deduplicación
  DateTime? _lastPriorityMessageShownAt;
  DateTime? _lastRoadHazardShownAt;
  final Set<String> _shownWeatherZones = <String>{};

  // Indicador temporal de radar superior (byte [7] = 0x3C) sobre navegación activa
  DateTime? _radarIndicatorExpiresAt;
  int? _radarIndicatorDistanceMeters;

  // Diagnóstico ligero en memoria
  String? _lastDecisionSummary;

  TripperDisplayArbiter({
    TripperBleService? bleService,
    TripperOverlayPacketSender? overlaySender,
    TripperStandbyExitCallback? standbyStopper,
    DateTime Function()? clock,
    this.criticalManeuverThresholdMeters =
        TripperAlertMappings.defaultCriticalManeuverThresholdMeters,
    this.roadHazardCriticalThresholdMeters =
        TripperAlertMappings.defaultRoadHazardCriticalThresholdMeters,
    this.messageCooldown = TripperAlertMappings.defaultMessageCooldown,
    this.roadHazardCooldown = TripperAlertMappings.defaultRoadHazardCooldown,
    this.pendingAlertTtl = TripperAlertMappings.defaultPendingAlertTtl,
  }) : _bleServiceResolver =
           bleService != null
               ? (() => bleService)
               : (() => FlutterBluePlusTripperService()),
       _customOverlaySender = overlaySender,
       _customStandbyStopper = standbyStopper,
       _clock = clock ?? DateTime.now;

  bool get isEnabled => _isEnabled;
  bool get isAlertOverlayActive => _activeAlert != null;
  TripperAlertEvent? get activeAlert => _activeAlert;
  Uint8List? get lastNavPacket =>
      _lastNavPacket == null ? null : Uint8List.fromList(_lastNavPacket!);
  int? get lastNavDistanceMeters => _lastNavDistanceMeters;
  String? get lastDecisionSummary => _lastDecisionSummary;
  bool get isRadarIndicatorActive {
    final expiresAt = _radarIndicatorExpiresAt;
    return expiresAt != null && _clock().isBefore(expiresAt);
  }

  int? get radarIndicatorDistanceMeters =>
      isRadarIndicatorActive ? _radarIndicatorDistanceMeters : null;

  /// Activa la seta superior de radar (`0x3C` en byte `[7]`) sobre la trama de
  /// navegación activa sin reemplazar la flecha principal ni su distancia.
  Future<bool> activateRadarIndicator({
    int? radarDistanceMeters,
    Duration duration = const Duration(seconds: 12),
  }) async {
    try {
      if (_isDisposed || !_isEnabled) return false;
      final ble = _bleServiceResolver();
      if (!ble.currentState.isReadyForNavigation) return false;
      if (_lastNavPacket == null) {
        _lastDecisionSummary =
            'Radar detectado pero sin navegación activa en caché';
        return false;
      }

      _radarIndicatorExpiresAt = _clock().add(duration);
      _radarIndicatorDistanceMeters = radarDistanceMeters;

      final radarPacket = TripperAlertMappings.withRadarIndicator(
        _lastNavPacket!,
        radarDistanceMeters: radarDistanceMeters,
      );
      _lastNavPacket = radarPacket;

      if (_activeAlert != null) {
        _lastDecisionSummary =
            'Radar (0x3C) aplicado en caché de navegación activa';
        _safeNotify();
        return true;
      }

      final sent = await _sendOverlayPacket(
        radarPacket,
        description: 'NAV_WITH_RADAR_INDICATOR (0x3C)',
      );
      _lastDecisionSummary = sent
          ? 'Radar detectado: seta superior 0x3C encendida en navegación activa'
          : 'No se pudo transmitir indicador de radar (0x3C)';
      _safeNotify();
      return sent;
    } catch (_) {
      return false;
    }
  }

  TripperDisplayMode get currentMode {
    if (_activeAlert != null) {
      return _lastNavPacket != null
          ? TripperDisplayMode.alertOverlayDuringNavigation
          : TripperDisplayMode.alertOverlayDuringStandby;
    }
    return _lastNavPacket != null
        ? TripperDisplayMode.activeNavigation
        : TripperDisplayMode.idleStandby;
  }

  /// Activa o desactiva al instante el Feature Flag de alertas en el Tripper Pod.
  ///
  /// Al desactivar, cancela cualquier alerta en pantalla y restaura inmediatamente
  /// la navegación previa o el reloj nativo.
  Future<void> setEnabled(bool enabled) async {
    if (_isEnabled == enabled) return;
    _isEnabled = enabled;
    if (!enabled) {
      _pendingAlert = null;
      if (_activeAlert != null) {
        await _finishActiveAlert(reason: 'feature_flag_disabled');
      }
      _lastDecisionSummary = 'Alertas Tripper desactivadas (bypass activo)';
    } else {
      _lastDecisionSummary = 'Alertas Tripper activadas';
    }
    _safeNotify();
  }

  /// Hook no invasivo llamado justo antes de transmitir una trama real de navegación `0x10 0x11`.
  ///
  /// Retorna:
  /// - `true` si el servicio BLE debe transmitir esta trama inmediatamente (comportamiento normal).
  /// - `false` si hay una alerta temporal segura activa (`>= 300 m`) y el paquete quedó
  ///   guardado en caché para restaurarse al terminar la alerta.
  ///
  /// Ante cualquier error interno siempre retorna `true` (fallback seguro a navegación normal).
  bool onOutgoingNavigationPacket(
    List<int> bytes, {
    int? explicitDistanceMeters,
    String? description,
    bool isManualTest = false,
  }) {
    try {
      // Bypass total cuando el feature flag está desactivado
      if (!_isEnabled) {
        return true;
      }

      if (bytes.length != 20 || bytes[0] != 0x10 || bytes[1] != 0x11) {
        return true;
      }

      final packetCopy = Uint8List.fromList(bytes);
      final distance =
          explicitDistanceMeters ??
          TripperAlertMappings.decodeDistanceMetersFromNavPacket(packetCopy);

      // Siempre actualizar la caché del último estado real de navegación
      _lastNavPacket = packetCopy;
      _lastNavDistanceMeters = distance;
      _lastNavDescription = description;

      // Pruebas manuales de diagnóstico siempre tienen prioridad directa
      if (isManualTest) {
        if (_activeAlert != null) {
          _cancelAlertTimerOnly();
          _activeAlert = null;
          _lastDecisionSummary = 'Alerta cancelada por prueba manual BLE';
          _safeNotify();
        }
        return true;
      }

      final activeThreshold = _activeAlert?.type == TripperAlertType.roadHazard
          ? roadHazardCriticalThresholdMeters
          : criticalManeuverThresholdMeters;
      final isCritical = distance != null && distance < activeThreshold;

      // PRIORIDAD 1: Maniobra crítica -> cancela alerta activa y pasa directo
      if (isCritical) {
        if (_activeAlert != null) {
          _cancelAlertTimerOnly();
          final cancelledType = _activeAlert!.type.name;
          _activeAlert = null;
          _lastDecisionSummary =
              'Prioridad 1: alerta ($cancelledType) interrumpida por maniobra crítica ($distance m < $activeThreshold m)';
          _safeNotify();
        }
        return true;
      }

      // PRIORIDAD 2: Si una alerta temporal ya está en curso y el giro sigue lejos (>= 300 m),
      // conservamos el último paquete en caché sin pisar el overlay hasta que expire el timer.
      if (_activeAlert != null) {
        _lastDecisionSummary =
            'Caché nav actualizada (${distance ?? "?"} m) mientras se muestra ${_activeAlert!.type.name}';
        return false;
      }

      // Si salimos de una maniobra crítica y había una alerta reciente en espera (TTL),
      // permitir el paquete actual y despachar la alerta pendiente en microtask.
      if (_pendingAlert != null && !isCritical) {
        final pending = _pendingAlert!;
        _pendingAlert = null;
        final age = _clock().difference(pending.createdAt);
        if (age <= pendingAlertTtl) {
          Future<void>.microtask(() => handleAlert(pending));
        }
      }

      return true;
    } catch (_) {
      // Regla crítica de seguridad: fallback silencioso a navegación normal
      return true;
    }
  }

  /// Notifica que la navegación real finalizó o se limpió (`stopNavigation` / `clearActiveNavPacket`).
  void onNavigationStopped({bool fromDisconnect = false}) {
    try {
      // Evitar limpiar estado recursivamente cuando el propio árbitro cierra una alerta Standby
      if (_isInternalStandbyStop) return;

      _lastNavPacket = null;
      _lastNavDistanceMeters = null;
      _lastNavDescription = null;
      _pendingAlert = null;
      _radarIndicatorExpiresAt = null;
      _radarIndicatorDistanceMeters = null;

      if (fromDisconnect) {
        _cancelAlertTimerOnly();
        _activeAlert = null;
        _shownWeatherZones.clear();
      }
      _safeNotify();
    } catch (_) {}
  }

  /// Procesa una alerta entrante (llamada, mensaje prioritario o mal clima).
  ///
  /// Retorna `true` si la alerta fue aceptada y enviada al Tripper Pod.
  Future<bool> handleAlert(TripperAlertEvent event) async {
    try {
      if (_isDisposed || !_isEnabled) return false;

      // Manejo de cierre anticipado (ej. llamada contestada o colgada)
      if (event.isCleared) {
        if (_pendingAlert != null &&
            (_pendingAlert!.id == event.id ||
                _pendingAlert!.type == event.type)) {
          _pendingAlert = null;
        }
        if (_activeAlert != null &&
            (_activeAlert!.id == event.id ||
                _activeAlert!.type == event.type)) {
          await _finishActiveAlert(reason: 'alert_cleared_externally');
          return true;
        }
        return false;
      }

      final ble = _bleServiceResolver();
      if (!ble.currentState.isReadyForNavigation) {
        _lastDecisionSummary =
            'Alerta ${event.type.name} ignorada: Tripper BLE no listo (${ble.currentState.name})';
        return false;
      }

      final now = _clock();

      // Regla anti-spam de mensajes prioritarios (cooldown de 2 minutos)
      if (event.type == TripperAlertType.priorityMessage &&
          _lastPriorityMessageShownAt != null &&
          now.difference(_lastPriorityMessageShownAt!) < messageCooldown) {
        _lastDecisionSummary =
            'Mensaje prioritario descartado por cooldown (${messageCooldown.inSeconds}s)';
        return false;
      }

      // Regla anti-spam de accidentes/peligros en la vía (cooldown de 3 minutos)
      if (event.type == TripperAlertType.roadHazard &&
          _lastRoadHazardShownAt != null &&
          now.difference(_lastRoadHazardShownAt!) < roadHazardCooldown) {
        _lastDecisionSummary =
            'Alerta de accidente/peligro descartada por cooldown (${roadHazardCooldown.inSeconds}s)';
        return false;
      }

      // Regla de deduplicación de clima: 1 sola vez por zona/evento
      if (event.type == TripperAlertType.severeWeather) {
        final zoneKey = (event.zoneKey?.trim().isNotEmpty ?? false)
            ? event.zoneKey!.trim()
            : 'weather_${event.id}';
        if (_shownWeatherZones.contains(zoneKey)) {
          _lastDecisionSummary =
              'Alerta de clima ya mostrada para zona $zoneKey';
          return false;
        }
      }

      final hasActiveNav = _lastNavPacket != null;
      final navDist = _lastNavDistanceMeters;
      final effectiveThreshold = event.type == TripperAlertType.roadHazard
          ? roadHazardCriticalThresholdMeters
          : criticalManeuverThresholdMeters;

      // PRIORIDAD 1: Maniobra crítica (< 300 m, o < 150 m para accidente/peligro) -> bloquea alerta
      if (hasActiveNav && navDist != null && navDist < effectiveThreshold) {
        if (event.type != TripperAlertType.priorityMessage &&
            event.type != TripperAlertType.roadHazard) {
          _pendingAlert = event;
          _lastDecisionSummary =
              'Prioridad 1: alerta ${event.type.name} retenida brevemente (maniobra crítica a $navDist m)';
        } else {
          _lastDecisionSummary =
              'Prioridad 1: alerta ${event.type.name} omitida por maniobra inminente ($navDist m < $effectiveThreshold m)';
        }
        _safeNotify();
        return false;
      }

      // Si ya hay otra alerta en pantalla, solo reemplazar si la nueva tiene mayor prioridad
      if (_activeAlert != null &&
          event.type.alertPriority < _activeAlert!.type.alertPriority) {
        _lastDecisionSummary =
            'Alerta ${event.type.name} ignorada: alerta ${_activeAlert!.type.name} activa';
        return false;
      }

      // Construir trama de alerta con opcodes válidos de TripperProtocol
      final profile = TripperAlertMappings.profileFor(event.type);
      final alertPacket = TripperAlertMappings.buildAlertPacket(event.type);
      final duration = hasActiveNav
          ? profile.navigationDuration
          : profile.standbyDuration;

      final sent = await _sendOverlayPacket(
        alertPacket,
        description: 'ALERTA_OVERLAY_${profile.shortLabel}',
      );
      if (!sent) {
        _lastDecisionSummary =
            'No se pudo transmitir alerta ${event.type.name} por BLE';
        return false;
      }

      // Registrar estado activo y contadores anti-spam
      _cancelAlertTimerOnly();
      _activeAlert = event;
      if (event.type == TripperAlertType.priorityMessage) {
        _lastPriorityMessageShownAt = now;
      } else if (event.type == TripperAlertType.roadHazard) {
        _lastRoadHazardShownAt = now;
      } else if (event.type == TripperAlertType.severeWeather) {
        final zoneKey = (event.zoneKey?.trim().isNotEmpty ?? false)
            ? event.zoneKey!.trim()
            : 'weather_${event.id}';
        _shownWeatherZones.add(zoneKey);
      }

      _lastDecisionSummary = hasActiveNav
          ? 'Prioridad 2: ${profile.shortLabel} mostrada (${duration.inSeconds}s, nav a ${navDist ?? "?"} m)'
          : 'Prioridad 3 (Standby): ${profile.shortLabel} mostrada (${duration.inSeconds}s)';

      _alertTimer = Timer(duration, () {
        unawaited(_finishActiveAlert(reason: 'timer_expired'));
      });
      _safeNotify();
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<void> _finishActiveAlert({required String reason}) async {
    try {
      _cancelAlertTimerOnly();
      final finished = _activeAlert;
      _activeAlert = null;
      if (finished == null) return;

      final ble = _bleServiceResolver();
      if (!ble.currentState.isReadyForNavigation) {
        _safeNotify();
        return;
      }

      // PRIORIDAD 2: Restauración instantánea del último paquete de navegación guardado
      if (_lastNavPacket != null) {
        final cached = Uint8List.fromList(_lastNavPacket!);
        await _sendOverlayPacket(
          cached,
          description:
              'RESTORE_NAV_POST_ALERT (${_lastNavDescription ?? "cached"})',
        );
        _lastDecisionSummary =
            'Restaurada navegación (${_lastNavDistanceMeters ?? "?"} m) tras ${finished.type.name} ($reason)';
      } else {
        // PRIORIDAD 3 (Standby): Regresar limpiamente al reloj nativo
        await _exitStandbyToClock();
        _lastDecisionSummary =
            'Standby devuelto al reloj tras ${finished.type.name} ($reason)';
      }
      _safeNotify();
    } catch (_) {
      _activeAlert = null;
      _safeNotify();
    }
  }

  Future<bool> _sendOverlayPacket(
    Uint8List packet, {
    required String description,
  }) async {
    if (_customOverlaySender != null) {
      return _customOverlaySender(packet, description: description);
    }
    final ble = _bleServiceResolver();
    if (ble is FlutterBluePlusTripperService) {
      return ble.sendOverlayPacketDirect(packet, description: description);
    }
    return ble.sendRawPacket(packet);
  }

  Future<bool> _exitStandbyToClock() async {
    _isInternalStandbyStop = true;
    try {
      if (_customStandbyStopper != null) {
        return await _customStandbyStopper();
      }
      return await _bleServiceResolver().stopNavigation();
    } finally {
      _isInternalStandbyStop = false;
    }
  }

  void _cancelAlertTimerOnly() {
    _alertTimer?.cancel();
    _alertTimer = null;
  }

  /// Limpia memoria de cooldown/zonas (útil en pruebas o al reiniciar sesión).
  void resetRuntimeState() {
    _cancelAlertTimerOnly();
    _activeAlert = null;
    _pendingAlert = null;
    _lastNavPacket = null;
    _lastNavDistanceMeters = null;
    _lastNavDescription = null;
    _lastPriorityMessageShownAt = null;
    _lastRoadHazardShownAt = null;
    _radarIndicatorExpiresAt = null;
    _radarIndicatorDistanceMeters = null;
    _shownWeatherZones.clear();
    _lastDecisionSummary = null;
    _safeNotify();
  }

  void _safeNotify() {
    if (!_isDisposed) {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _isDisposed = true;
    _cancelAlertTimerOnly();
    super.dispose();
  }
}
