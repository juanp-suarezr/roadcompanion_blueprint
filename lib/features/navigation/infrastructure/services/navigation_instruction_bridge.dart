import 'dart:async';
import 'dart:typed_data';

import '../../../../domain/entities/maneuver_type.dart';
import '../../../bridge/domain/entities/bridge_instruction_status.dart';
import '../../../bridge/domain/entities/bridge_navigation_instruction.dart';
import '../../../bridge/domain/entities/bridge_source_type.dart';
import '../../../bridge/infrastructure/services/bridge_navigation_source.dart';
import '../../alerts/tripper_alert_event.dart';
import '../../alerts/tripper_display_arbiter.dart';
import '../../domain/entities/tripper_connection_state.dart';
import '../../domain/services/navigation_diagnostic_logger.dart';
import '../../domain/services/tripper_ble_service.dart';
import '../../domain/services/tripper_navigation_adapter.dart';
import '../../domain/services/tripper_protocol.dart';
import 'flutter_blue_plus_tripper_service.dart';

/// Evento de ciclo de vida del puente de navegación entre Waze/Maps y el Tripper Pod.
class NavigationBridgeEvent {
  final BridgeNavigationInstruction? instruction;
  final TripperNavAdaptationResult adaptationResult;
  final bool transmittedToTripper;
  final DateTime timestamp;
  final String? transmissionError;

  const NavigationBridgeEvent({
    required this.adaptationResult,
    required this.transmittedToTripper,
    required this.timestamp,
    this.instruction,
    this.transmissionError,
  });

  /// Resumen técnico legible para interfaces de diagnóstico.
  String toSummaryString() {
    if (transmittedToTripper) {
      return '[ENVIADO AL TRIPPER] ${adaptationResult.description}';
    }
    if (!adaptationResult.isSupported) {
      return '[NO COMPATIBLE] ${adaptationResult.description}';
    }
    return '[RETENIDO] Indicación válida pero Tripper Pod no autenticado en BLE.';
  }
}

/// Orquesta la recepción de notificaciones de Waze/Google Maps, su validación y
/// adaptación desacoplada hacia el transporte Bluetooth LE del Tripper Pod.
///
/// Arquitectura desacoplada:
/// NavigationNotificationListenerService -> BridgeNavigationSource -> NavigationInstructionBridge -> TripperNavigationAdapter -> TripperBleService
class NavigationInstructionBridge {
  static NavigationInstructionBridge? _instance;

  /// Obtiene o inicializa la instancia singleton compartida en toda la app.
  static NavigationInstructionBridge get instance =>
      _instance ??= NavigationInstructionBridge(
        navigationSource: BridgeNavigationSource.instance,
        bleService: FlutterBluePlusTripperService(),
      );

  /// Permite inyectar o limpiar un mock en pruebas unitarias.
  static void setMockInstance(NavigationInstructionBridge? mock) {
    _instance = mock;
  }

  /// Indica sin instanciar perezosamente si [bridge] corresponde al singleton global.
  static bool isGlobalInstance(NavigationInstructionBridge bridge) =>
      identical(_instance, bridge);
  /// Construye la trama breve de handshake visual (0x45 `maneuverRouteStarted`,
  /// distancia `0 m`, 1 barra baja sólida `0x10` sin destello, sin códigos de alerta).
  static Uint8List buildSessionHandshakePacket({bool nightMode = false}) {
    return TripperProtocol.buildNavPacket(
      maneuver: TripperProtocol.maneuverRouteStarted, // 0x45
      distanceMeters: 0, // Evita códigos de alertas (111, 222, 777, 999)
      nextManeuver: TripperProtocol.nextManeuverNone, // 0xFF
      byte6: (0x10 + (nightMode ? 1 : 0)) & 0xFF, // 1 barra baja sólida, sin destello
      nightMode: nightMode,
    );
  }

  final BridgeNavigationSource _navigationSource;
  final TripperNavigationAdapter _adapter;
  final TripperBleService _bleService;
  final TripperDisplayArbiter? _alertArbiter;
  final Duration sessionHandshakeDuration;
  final bool enableSessionStartHandshake;

  StreamSubscription<BridgeNavigationInstruction>? _sourceSubscription;
  StreamSubscription<BridgeSourceType>? _sessionDetectedSubscription;
  StreamSubscription<void>? _sessionResetSubscription;
  StreamSubscription? _bleStateSubscription;
  Timer? _handshakeClearTimer;
  final StreamController<NavigationBridgeEvent> _eventsController =
      StreamController<NavigationBridgeEvent>.broadcast();

  NavigationBridgeEvent? _lastEvent;
  bool _isActive = false;
  bool _handshakeSentForSession = false;
  bool _realManeuverSentInSession = false;

  NavigationInstructionBridge({
    required BridgeNavigationSource navigationSource,
    required TripperBleService bleService,
    TripperNavigationAdapter? adapter,
    TripperDisplayArbiter? alertArbiter,
    this.sessionHandshakeDuration = const Duration(milliseconds: 3500),
    this.enableSessionStartHandshake = true,
  }) : _navigationSource = navigationSource,
       _bleService = bleService,
       _adapter = adapter ?? const TripperNavigationAdapter(),
       _alertArbiter = alertArbiter;

  TripperDisplayArbiter get _effectiveAlertArbiter =>
      _alertArbiter ?? TripperDisplayArbiter.instance;

  bool get handshakeSentForCurrentSession => _handshakeSentForSession;

  /// Fuente de navegación externa asociada al puente.
  BridgeNavigationSource get navigationSource => _navigationSource;

  /// Servicio BLE del Tripper Pod asociado.
  TripperBleService get bleService => _bleService;

  /// Flujo continuo de eventos de adaptación y transmisión.
  Stream<NavigationBridgeEvent> get eventsStream => _eventsController.stream;
  Stream<NavigationBridgeEvent> get events => eventsStream;

  /// Último evento procesado por el puente.
  NavigationBridgeEvent? get lastEvent => _lastEvent;

  /// Última instrucción recibida desde la fuente.
  BridgeNavigationInstruction? get lastInstruction =>
      _navigationSource.lastInstruction;

  /// Indica si el puente está escuchando activamente notificaciones externas.
  bool get isActive => _isActive;
  bool get isListening => _isActive;

  /// Inicia la escucha reactiva del flujo de instrucciones externas y supervisión de estado BLE.
  void start() {
    if (_isActive) return;
    _isActive = true;
    _navigationSource.start();
    _sourceSubscription?.cancel();
    _sourceSubscription = _navigationSource.instructions.listen(
      _processIncomingInstruction,
      onError: (err) {
        // Fallos del canal no bloquean el puente
      },
    );
    _sessionDetectedSubscription?.cancel();
    _sessionDetectedSubscription = _navigationSource.navigationSessionDetected
        .listen(
          (source) {
            unawaited(_handleNavigationSessionDetected(source));
          },
          onError: (_) {},
        );
    _sessionResetSubscription?.cancel();
    _sessionResetSubscription = _navigationSource.navigationSessionReset.listen(
      (_) {
        _handshakeClearTimer?.cancel();
        _handshakeClearTimer = null;
        _handshakeSentForSession = false;
        _realManeuverSentInSession = false;
      },
      onError: (_) {},
    );

    // Reactividad ante conexión BLE: si se recibe una maniobra antes de completar
    // el handshake, retransmitir en cuanto BLE alcance estado listo; si se desconecta,
    // cancelar de inmediato cualquier timer pendiente del handshake visual 0x45.
    _bleStateSubscription?.cancel();
    _bleStateSubscription = _bleService.stateStream.listen((state) {
      if (state.isReadyForNavigation) {
        _checkAndRetransmitPending();
      } else if (state == TripperConnectionState.disconnected ||
          state == TripperConnectionState.error ||
          state == TripperConnectionState.idle) {
        _handshakeClearTimer?.cancel();
        _handshakeClearTimer = null;
      }
    });

    // Si el periférico ya está autenticado/listo al momento de iniciar la escucha:
    if (_bleService.currentState.isReadyForNavigation) {
      _checkAndRetransmitPending();
    }
  }

  void _checkAndRetransmitPending() {
    final pending = _navigationSource.lastInstruction;
    if (pending != null &&
        !pending.isStale &&
        pending.isCompatibleWithTripper &&
        (_lastEvent == null || !_lastEvent!.transmittedToTripper)) {
      _processIncomingInstruction(pending);
    }
  }

  /// Detiene la escucha y libera suscripciones activas.
  void stop() {
    _isActive = false;
    _handshakeClearTimer?.cancel();
    _handshakeClearTimer = null;
    _handshakeSentForSession = false;
    _realManeuverSentInSession = false;
    _sourceSubscription?.cancel();
    _sourceSubscription = null;
    _sessionDetectedSubscription?.cancel();
    _sessionDetectedSubscription = null;
    _sessionResetSubscription?.cancel();
    _sessionResetSubscription = null;
    _bleStateSubscription?.cancel();
    _bleStateSubscription = null;
    _navigationSource.stop();
  }

  /// Envía una única trama visual breve (`0x45`, 3–4 s) al detectar que Google Maps
  /// o Waze inició sesión con el Tripper Pod conectado, antes del primer giro real.
  Future<bool> _handleNavigationSessionDetected(BridgeSourceType source) async {
    if (!_isActive ||
        !enableSessionStartHandshake ||
        _handshakeSentForSession ||
        _realManeuverSentInSession) {
      return false;
    }
    if (!_bleService.currentState.isReadyForNavigation ||
        _bleService.isNavScreenActive) {
      return false;
    }

    _handshakeSentForSession = true;
    final packet = buildSessionHandshakePacket();
    final hex = TripperProtocol.toHexString(packet);

    NavigationDiagnosticLogger.logPipeline(
      stage: DiagnosticPipelineStage.l4BleTx,
      source: source.displayName,
      summary:
          '[SESSION-HANDSHAKE] Enviando confirmación visual única (0x45, 0 m, 1 barra sólida) | hex=$hex',
    );

    bool sent = false;
    try {
      if (_bleService is FlutterBluePlusTripperService) {
        sent = await _bleService.sendOverlayPacketDirect(
          packet,
          description: 'SESSION_HANDSHAKE_0x45 (${source.displayName})',
        );
      } else {
        sent = await _bleService.sendRawPacket(packet);
      }
    } catch (_) {
      sent = false;
    }

    if (!sent) {
      return false;
    }

    _handshakeClearTimer?.cancel();
    _handshakeClearTimer = Timer(sessionHandshakeDuration, () {
      _handshakeClearTimer = null;
      if (!_isActive || _realManeuverSentInSession) return;
      if (_bleService.currentState.isReadyForNavigation) {
        unawaited(_bleService.stopNavigation());
      }
    });
    return true;
  }

  void dispose() {
    stop();
    _eventsController.close();
  }

  /// Procesa una instrucción recibida desde Waze o Google Maps.
  Future<void> _processIncomingInstruction(
    BridgeNavigationInstruction instruction,
  ) async {
    final eventId =
        '${instruction.notificationKey ?? instruction.source.packageName}@${instruction.receivedAt.millisecondsSinceEpoch}';
    final srcLabel = instruction.source.packageName.isNotEmpty
        ? instruction.source.packageName
        : instruction.source.displayName;

    NavigationDiagnosticLogger.logCorrelatedEvent(
      step: CorrelatedBridgeTraceStep.tripperMappingStarted,
      eventId: eventId,
      source: srcLabel,
      availableContent: instruction.rawText,
      result: 'mapping_started',
      timestamp: instruction.receivedAt,
    );

    // Regla 3 de la máquina de estados: si la notificación se elimina o caduca,
    // cancelar la instrucción activa en el servicio BLE para no repetir maniobras obsoletas.
    if (instruction.status == BridgeInstructionStatus.stale) {
      _handshakeClearTimer?.cancel();
      _handshakeClearTimer = null;
      _handshakeSentForSession = false;
      _realManeuverSentInSession = false;
      _bleService.clearActiveNavPacket(
        reason:
            'Notificación externa eliminada o expirada (${instruction.source.displayName})',
      );
      if (_bleService.currentState.isReadyForNavigation) {
        await _bleService.stopNavigation();
      }
      NavigationDiagnosticLogger.logPipeline(
        stage: DiagnosticPipelineStage.l3InternalModel,
        source: instruction.source.displayName,
        summary: 'Instrucción marcada como STALE -> navegación BLE detenida',
      );
    }

    final bool includeRadarOnTurn =
        instruction.roadAlertKind == BridgeRoadAlertKind.radar ||
        _effectiveAlertArbiter.isRadarIndicatorActive;

    final adaptation = _adapter.adaptBridgeInstruction(
      instruction,
      nextManeuverCode: includeRadarOnTurn
          ? TripperProtocol.nextManeuverRadar
          : TripperProtocol.nextManeuverNone,
      nextDistanceMeters: includeRadarOnTurn
          ? (instruction.distanceMeters ?? -1)
          : -1,
    );
    NavigationDiagnosticLogger.logPipeline(
      stage: DiagnosticPipelineStage.l3InternalModel,
      source: instruction.source.displayName,
      summary: adaptation.description,
    );

    if (!adaptation.isSupported || adaptation.packet == null) {
      // Rescatar alertas viales de Waze/Maps (radar o accidente/peligro) sin pisar giros < 150 m
      if (instruction.roadAlertKind == BridgeRoadAlertKind.radar) {
        unawaited(
          _effectiveAlertArbiter.activateRadarIndicator(
            radarDistanceMeters: instruction.distanceMeters,
          ),
        );
      } else if (instruction.roadAlertKind ==
          BridgeRoadAlertKind.hazardOrAccident) {
        unawaited(
          _effectiveAlertArbiter.handleAlert(
            TripperAlertEvent(
              type: TripperAlertType.roadHazard,
              id: eventId,
              source: srcLabel,
              createdAt: instruction.receivedAt,
            ),
          ),
        );
      }

      NavigationDiagnosticLogger.logCorrelatedEvent(
        step: CorrelatedBridgeTraceStep.navPacketRejected,
        eventId: eventId,
        source: srcLabel,
        availableContent: instruction.rawText,
        result: 'mapping_incompatible',
        rejectionReason: adaptation.description,
        timestamp: instruction.receivedAt,
      );
      final event = NavigationBridgeEvent(
        instruction: instruction,
        adaptationResult: adaptation,
        transmittedToTripper: false,
        timestamp: DateTime.now(),
      );
      _lastEvent = event;
      if (!_eventsController.isClosed) {
        _eventsController.add(event);
      }
      return;
    }

    // Ya llegó una maniobra real con giro y distancia: cancelar cualquier timer
    // de handshake visual y evitar que vuelva a dispararse en esta sesión.
    _handshakeClearTimer?.cancel();
    _handshakeClearTimer = null;
    _realManeuverSentInSession = true;

    NavigationDiagnosticLogger.logCorrelatedEvent(
      step: CorrelatedBridgeTraceStep.tripperPacketBuilt,
      eventId: eventId,
      source: srcLabel,
      availableContent: adaptation.description,
      result: 'hex=${adaptation.hexString ?? "n/a"}',
      timestamp: instruction.receivedAt,
    );
    NavigationDiagnosticLogger.logCorrelatedEvent(
      step: CorrelatedBridgeTraceStep.instructionMapped,
      eventId: eventId,
      source: srcLabel,
      availableContent: adaptation.description,
      result: 'hex=${adaptation.hexString ?? "n/a"}',
      timestamp: instruction.receivedAt,
    );

    // Verificar si el Tripper Pod está en un estado BLE apto para recibir paquetes
    final isReady = _bleService.currentState.isReadyForNavigation;
    if (!isReady) {
      final rejectReason =
          'Tripper Pod no está en estado autenticado/listo (${_bleService.currentState.name})';
      NavigationDiagnosticLogger.logCorrelatedEvent(
        step: CorrelatedBridgeTraceStep.navPacketRejected,
        eventId: eventId,
        source: srcLabel,
        availableContent: 'hex=${adaptation.hexString ?? "n/a"}',
        result: 'ble_not_ready',
        rejectionReason: rejectReason,
      );
      NavigationDiagnosticLogger.logCorrelatedEvent(
        step: CorrelatedBridgeTraceStep.bleWriteFailed,
        eventId: eventId,
        source: srcLabel,
        availableContent: 'hex=${adaptation.hexString ?? "n/a"}',
        result: 'ble_not_ready',
        rejectionReason: rejectReason,
      );
      final event = NavigationBridgeEvent(
        instruction: instruction,
        adaptationResult: adaptation,
        transmittedToTripper: false,
        timestamp: DateTime.now(),
      );
      _lastEvent = event;
      if (!_eventsController.isClosed) {
        _eventsController.add(event);
      }
      return;
    }

    try {
      NavigationDiagnosticLogger.logCorrelatedEvent(
        step: CorrelatedBridgeTraceStep.bleWriteStarted,
        eventId: eventId,
        source: srcLabel,
        availableContent: 'hex=${adaptation.hexString ?? "n/a"}',
        result: 'writing_20_bytes',
      );
      if (_bleService is FlutterBluePlusTripperService) {
        _bleService.setNextCorrelationId(eventId);
      }
      final txSuccess = await _bleService.sendRawPacket(adaptation.packet!);
      if (txSuccess) {
        NavigationDiagnosticLogger.logCorrelatedEvent(
          step: CorrelatedBridgeTraceStep.bleWriteCompleted,
          eventId: eventId,
          source: srcLabel,
          availableContent: 'hex=${adaptation.hexString ?? "n/a"}',
          result: 'txSuccess=true',
        );
      } else {
        NavigationDiagnosticLogger.logCorrelatedEvent(
          step: CorrelatedBridgeTraceStep.navPacketRejected,
          eventId: eventId,
          source: srcLabel,
          availableContent: 'hex=${adaptation.hexString ?? "n/a"}',
          result: 'ble_tx_failed',
          rejectionReason: 'Fallo en escritura GATT nativa',
        );
        NavigationDiagnosticLogger.logCorrelatedEvent(
          step: CorrelatedBridgeTraceStep.bleWriteFailed,
          eventId: eventId,
          source: srcLabel,
          availableContent: 'hex=${adaptation.hexString ?? "n/a"}',
          result: 'txSuccess=false',
          rejectionReason: 'Fallo en escritura GATT nativa',
        );
      }
      NavigationDiagnosticLogger.logPipeline(
        stage: DiagnosticPipelineStage.l4BleTx,
        source: instruction.source.displayName,
        summary: 'txSuccess=$txSuccess | hex=${adaptation.hexString ?? "n/a"}',
      );
      if (txSuccess) {
        NavigationDiagnosticLogger.logPipeline(
          stage: DiagnosticPipelineStage.l5PhysicalObservation,
          source: 'Tripper Pod RE_DISP',
          summary:
              'Trama enviada (${adaptation.hexString}): requiere confirmación visual en hardware real',
        );
      }
      final event = NavigationBridgeEvent(
        instruction: instruction,
        adaptationResult: adaptation,
        transmittedToTripper: txSuccess,
        timestamp: DateTime.now(),
        transmissionError: txSuccess ? null : 'Fallo en escritura GATT nativa',
      );
      _lastEvent = event;
      if (!_eventsController.isClosed) {
        _eventsController.add(event);
      }
    } catch (e) {
      NavigationDiagnosticLogger.logCorrelatedEvent(
        step: CorrelatedBridgeTraceStep.navPacketRejected,
        eventId: eventId,
        source: srcLabel,
        availableContent: 'hex=${adaptation.hexString ?? "n/a"}',
        result: 'exception',
        rejectionReason: e.toString(),
      );
      NavigationDiagnosticLogger.logCorrelatedEvent(
        step: CorrelatedBridgeTraceStep.bleWriteFailed,
        eventId: eventId,
        source: srcLabel,
        availableContent: 'hex=${adaptation.hexString ?? "n/a"}',
        result: 'exception',
        rejectionReason: e.toString(),
      );
      final event = NavigationBridgeEvent(
        instruction: instruction,
        adaptationResult: adaptation,
        transmittedToTripper: false,
        timestamp: DateTime.now(),
        transmissionError: e.toString(),
      );
      _lastEvent = event;
      if (!_eventsController.isClosed) {
        _eventsController.add(event);
      }
    }
  }

  /// Permite transmitir una indicación de navegación generada internamente por REStelar.
  Future<bool> transmitNativeManeuver({
    required ManeuverType maneuverType,
    required int distanceMeters,
    int? roundaboutExit,
    int? totalDistanceMeters,
  }) async {
    final adaptation = _adapter.adaptNativeManeuver(
      maneuverType: maneuverType,
      distanceMeters: distanceMeters,
      roundaboutExit: roundaboutExit,
      totalDistanceMeters: totalDistanceMeters,
    );

    if (!adaptation.isSupported || adaptation.packet == null) {
      final event = NavigationBridgeEvent(
        adaptationResult: adaptation,
        transmittedToTripper: false,
        timestamp: DateTime.now(),
      );
      _lastEvent = event;
      _eventsController.add(event);
      return false;
    }

    if (!_bleService.currentState.isReadyForNavigation) {
      final event = NavigationBridgeEvent(
        adaptationResult: adaptation,
        transmittedToTripper: false,
        timestamp: DateTime.now(),
      );
      _lastEvent = event;
      _eventsController.add(event);
      return false;
    }

    try {
      final ok = await _bleService.sendRawPacket(adaptation.packet!);
      final event = NavigationBridgeEvent(
        adaptationResult: adaptation,
        transmittedToTripper: ok,
        timestamp: DateTime.now(),
      );
      _lastEvent = event;
      _eventsController.add(event);
      return ok;
    } catch (e) {
      final event = NavigationBridgeEvent(
        adaptationResult: adaptation,
        transmittedToTripper: false,
        timestamp: DateTime.now(),
        transmissionError: e.toString(),
      );
      _lastEvent = event;
      _eventsController.add(event);
      return false;
    }
  }
}
