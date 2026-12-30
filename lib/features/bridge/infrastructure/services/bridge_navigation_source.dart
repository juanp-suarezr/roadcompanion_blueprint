import 'dart:async';
import 'package:flutter/foundation.dart';
import '../../../../core/services/persistent_diagnostic_log_store.dart';
import '../../../../domain/entities/maneuver_type.dart';
import '../../../navigation/domain/services/auto_navigation_source_arbiter.dart';
import '../../../navigation/domain/services/navigation_diagnostic_logger.dart';
import '../../domain/entities/bridge_instruction_status.dart';
import '../../domain/entities/bridge_navigation_instruction.dart';
import '../../domain/entities/bridge_source_type.dart';
import '../../domain/services/navigation_instruction_parser.dart';
import 'bridge_native_channel.dart';

/// Fuente reactiva de instrucciones de navegación para ESTELA Bridge.
///
/// Recibe eventos de notificaciones capturados por [BridgeNativeChannel],
/// gestiona la selección automática mediante [AutoNavigationSourceArbiter]
/// (o filtra por fuente específica si fue solicitada), rechaza eventos fuera de orden
/// o duplicados y emite modelos tipados [BridgeNavigationInstruction].
class BridgeNavigationSource {
  static BridgeNavigationSource? _instance;

  /// Obtiene o inicializa la instancia singleton compartida en toda la app.
  static BridgeNavigationSource get instance =>
      _instance ??= BridgeNavigationSource();

  /// Permite inyectar o limpiar un mock en pruebas unitarias.
  @visibleForTesting
  static void setMockInstance(BridgeNavigationSource? mock) {
    _instance = mock;
  }
  final BridgeNativeChannel _nativeChannel;
  final NavigationInstructionParser _parser;
  final Duration? staleDuration;
  final AutoNavigationSourceArbiter _arbiter;
  StreamSubscription<BridgeNotificationEvent>? _subscription;
  Timer? _stalenessTimer;
  final StreamController<BridgeNavigationInstruction> _instructionController =
      StreamController<BridgeNavigationInstruction>.broadcast();
  final StreamController<BridgeNotificationEvent> _rawEventsController =
      StreamController<BridgeNotificationEvent>.broadcast();
  final StreamController<BridgeSourceType> _sessionDetectedController =
      StreamController<BridgeSourceType>.broadcast();
  final StreamController<void> _sessionResetController =
      StreamController<void>.broadcast();

  BridgeNotificationEvent? _lastRawEvent;
  BridgeNavigationInstruction? _lastInstruction;
  DateTime? _lastEventTimestamp;
  BridgeSourceType? _allowedSource;
  bool _externalEnabled;
  bool _hasNoRecentUpdates = false;
  bool _sessionHandshakeEmitted = false;
  bool _realManeuverSeenInSession = false;
  String? _handshakeNotificationKey;

  BridgeNavigationSource({
    BridgeNativeChannel? nativeChannel,
    NavigationInstructionParser? parser,
    BridgeSourceType? allowedSource,
    bool externalEnabled = true,
    this.staleDuration,
    AutoNavigationSourceArbiter? arbiter,
  }) : _nativeChannel = nativeChannel ?? BridgeNativeChannel(),
       _parser = parser ?? const NavigationInstructionParser(),
       _allowedSource = allowedSource,
       _externalEnabled = externalEnabled,
       _arbiter =
           arbiter ??
           (staleDuration != null
               ? AutoNavigationSourceArbiter(stalenessTimeout: staleDuration)
               : AutoNavigationSourceArbiter.instance);

  /// Canal nativo de Android del que se alimenta la fuente.
  BridgeNativeChannel get nativeChannel => _nativeChannel;

  /// Flujo de eventos crudos observados desde el canal nativo (útil para diagnóstico y monitoreo).
  Stream<BridgeNotificationEvent> get rawEvents => _rawEventsController.stream;

  /// Último evento crudo recibido desde el canal nativo.
  BridgeNotificationEvent? get lastRawEvent => _lastRawEvent;

  /// Árbitro determinista de concurrencia y selección automática entre Waze y Maps.
  AutoNavigationSourceArbiter get arbiter => _arbiter;

  /// Flujo continuo de instrucciones parseadas y normalizadas.
  Stream<BridgeNavigationInstruction> get instructions =>
      _instructionController.stream;

  /// Emite una sola vez por sesión de navegación cuando Maps o Waze se detectan
  /// activos antes de recibir el primer giro real (para disparar handshake visual).
  Stream<BridgeSourceType> get navigationSessionDetected =>
      _sessionDetectedController.stream;

  /// Emite cuando la sesión externa se detiene o se elimina (`isRemoved=true`).
  Stream<void> get navigationSessionReset => _sessionResetController.stream;

  /// Indica si ya se emitió la detección de sesión activa para la ruta vigente.
  bool get hasEmittedSessionDetection => _sessionHandshakeEmitted;

  /// Última instrucción procesada y retenida en memoria.
  BridgeNavigationInstruction? get lastInstruction => _lastInstruction;

  /// Fuente externa permitida actualmente (`null` acepta Waze y Google Maps si [externalEnabled] es true).
  BridgeSourceType? get allowedSource => _allowedSource;

  /// Indica si la captura de fuentes externas está habilitada (false cuando se elige navegación interna).
  bool get externalEnabled => _externalEnabled;

  /// Marca diagnóstica que indica si la notificación activa lleva tiempo sin cambios de texto
  /// (no cancela ni detiene la navegación activa hacia el Tripper).
  bool get hasNoRecentUpdates => _hasNoRecentUpdates;

  /// Habilita o deshabilita por completo la recepción de notificaciones externas (ej. al elegir fuente interna).
  Future<void> setExternalEnabled(bool enabled) async {
    if (_externalEnabled == enabled) return;
    _externalEnabled = enabled;
    _arbiter.setInternalNavigationActive(!enabled);
    if (!enabled) {
      _stalenessTimer?.cancel();
      if (_lastInstruction != null && !_lastInstruction!.isStale) {
        final invalidated = _lastInstruction!.asStale(
          discardReason:
              'Fuente externa deshabilitada al pasar a navegación interna',
        );
        _lastInstruction = null;
        _lastEventTimestamp = null;
        if (!_instructionController.isClosed) {
          _instructionController.add(invalidated);
        }
      } else {
        _lastInstruction = null;
        _lastEventTimestamp = null;
      }
      await _nativeChannel.setSelectedSourcePackage('none');
    } else {
      final pkg = _allowedSource == BridgeSourceType.waze
          ? 'com.waze'
          : (_allowedSource == BridgeSourceType.googleMaps
                ? 'com.google.android.apps.maps'
                : 'all');
      await _nativeChannel.setSelectedSourcePackage(pkg);
    }
  }

  /// Cambia la fuente externa permitida e invalida de inmediato datos de otra fuente.
  Future<void> setAllowedSource(BridgeSourceType? source) async {
    _externalEnabled = true;
    _arbiter.setInternalNavigationActive(false);
    if (_allowedSource != source) {
      _allowedSource = source;
      _stalenessTimer?.cancel();
      if (_lastInstruction != null &&
          source != null &&
          _lastInstruction!.source != source) {
        final invalidated = _lastInstruction!.asStale(
          discardReason: 'Cambio de fuente externa a ${source.displayName}',
        );
        _lastInstruction = null;
        _lastEventTimestamp = null;
        if (!_instructionController.isClosed) {
          _instructionController.add(invalidated);
        }
      }
      final pkg = source == BridgeSourceType.waze
          ? 'com.waze'
          : (source == BridgeSourceType.googleMaps
                ? 'com.google.android.apps.maps'
                : 'all');
      await _nativeChannel.setSelectedSourcePackage(pkg);
    }
  }

  /// Invalida manualmente el estado actual (por ejemplo, al cambiar a navegación interna).
  void clearActiveInstruction() {
    _stalenessTimer?.cancel();
    _hasNoRecentUpdates = false;
    _sessionHandshakeEmitted = false;
    _realManeuverSeenInSession = false;
    _handshakeNotificationKey = null;
    if (!_sessionResetController.isClosed) {
      _sessionResetController.add(null);
    }
    _lastInstruction = null;
    _lastEventTimestamp = null;
    _arbiter.reset();
  }

  /// Inicia la escucha activa del canal nativo.
  void start() {
    _subscription?.cancel();
    NavigationDiagnosticLogger.logCorrelatedEvent(
      step: CorrelatedBridgeTraceStep.listenerStarted,
      eventId: 'bridge_source@${DateTime.now().millisecondsSinceEpoch}',
      source: 'BridgeNavigationSource',
      availableContent: 'allowedSource=${_allowedSource?.displayName ?? "AUTO"}',
      result: 'listener_started',
    );
    try {
      _subscription = _nativeChannel.notificationStream.listen(
        _handleEvent,
        onError: (error) {
          // En caso de error del canal, no bloquear la aplicación
        },
      );
    } catch (_) {
      // Tolerar ausencia de ServicesBinding en pruebas puras de dominio
    }
  }

  /// Detiene la escucha y libera recursos.
  void stop() {
    _stalenessTimer?.cancel();
    _hasNoRecentUpdates = false;
    _sessionHandshakeEmitted = false;
    _realManeuverSeenInSession = false;
    _handshakeNotificationKey = null;
    _subscription?.cancel();
    _subscription = null;
  }

  void dispose() {
    stop();
    _instructionController.close();
    _rawEventsController.close();
    _sessionDetectedController.close();
    _sessionResetController.close();
  }

  /// Procesa un evento directamente (útil para pruebas deterministas y canal nativo).
  void processNotificationEvent(BridgeNotificationEvent event) =>
      _handleEvent(event);

  void _handleEvent(BridgeNotificationEvent event) {
    _lastRawEvent = event;
    if (!_rawEventsController.isClosed) {
      _rawEventsController.add(event);
    }
    final eventId = event.correlationId;
    final srcLabel = event.source.packageName.isNotEmpty
        ? event.source.packageName
        : event.source.displayName;

    NavigationDiagnosticLogger.logCorrelatedEvent(
      step: CorrelatedBridgeTraceStep.externalInstructionReceived,
      eventId: eventId,
      source: srcLabel,
      availableContent:
          'key=${event.notificationKey ?? "n/a"}, cat=${event.notificationCategory ?? "n/a"}, removed=${event.isRemoved}, extras=${event.availableExtras}',
      result: event.isRemoved ? 'removed' : 'posted',
      timestamp: event.timestamp,
    );
    NavigationDiagnosticLogger.logCorrelatedEvent(
      step: CorrelatedBridgeTraceStep.notificationReceived,
      eventId: eventId,
      source: srcLabel,
      availableContent:
          'key=${event.notificationKey ?? "n/a"}, cat=${event.notificationCategory ?? "n/a"}, removed=${event.isRemoved}, extras=${event.availableExtras}',
      result: event.isRemoved ? 'removed' : 'posted',
      timestamp: event.timestamp,
    );

    // 0. Si la captura externa está deshabilitada (navegación interna activa), rechazar.
    if (!_externalEnabled) {
      final rejectMsg =
          'Modo interno activo: ignorando notificación externa de ${event.source.displayName}';
      NavigationDiagnosticLogger.logCorrelatedEvent(
        step: CorrelatedBridgeTraceStep.navPacketRejected,
        eventId: eventId,
        source: srcLabel,
        availableContent: 'title="${event.title ?? ""}"',
        result: 'filtered_out_internal_active',
        rejectionReason: rejectMsg,
        timestamp: event.timestamp,
      );
      NavigationDiagnosticLogger.logCorrelatedEvent(
        step: CorrelatedBridgeTraceStep.instructionRejected,
        eventId: eventId,
        source: srcLabel,
        availableContent: 'title="${event.title ?? ""}"',
        result: 'filtered_out',
        rejectionReason: rejectMsg,
        timestamp: event.timestamp,
      );
      NavigationDiagnosticLogger.logPipeline(
        stage: DiagnosticPipelineStage.l1AndroidEvent,
        source: event.source.displayName,
        summary:
            'DESCARTADO [FILTRO_FUENTE]: Modo interno activo, ignorando notificación externa de ${event.source.displayName}',
        timestamp: event.timestamp,
      );
      return;
    }

    // 1. Filtrar por la fuente seleccionada si se configuró una específica
    if (_allowedSource != null && event.source != _allowedSource) {
      NavigationDiagnosticLogger.logCorrelatedEvent(
        step: CorrelatedBridgeTraceStep.instructionRejected,
        eventId: eventId,
        source: srcLabel,
        availableContent: 'title="${event.title ?? ""}"',
        result: 'filtered_out',
        rejectionReason:
            'Fuente seleccionada es ${_allowedSource!.displayName}, ignorando evento de ${event.source.displayName}',
        timestamp: event.timestamp,
      );
      NavigationDiagnosticLogger.logPipeline(
        stage: DiagnosticPipelineStage.l1AndroidEvent,
        source: event.source.displayName,
        summary:
            'DESCARTADO [FILTRO_FUENTE]: Fuente seleccionada es ${_allowedSource!.displayName}, ignorando evento de ${event.source.displayName}',
        timestamp: event.timestamp,
      );
      return;
    }

    NavigationDiagnosticLogger.logPipeline(
      stage: DiagnosticPipelineStage.l1AndroidEvent,
      source: event.source.displayName,
      summary: event.isRemoved
          ? 'pkg=${event.source.packageName} | key=${event.notificationKey ?? "n/a"} | Notificación de navegación eliminada (isRemoved=true)'
          : 'pkg=${event.source.packageName} | key=${event.notificationKey ?? "n/a"} | cat=${event.notificationCategory ?? "n/a"} | title="${event.title ?? ""}" | text="${event.text ?? ""}" | sub="${event.subText ?? ""}" | extras=${event.availableExtras} | remoteViews=${event.remoteViewsTexts}',
      timestamp: event.timestamp,
    );

    // 2. Manejo de eliminación de notificación (fin o cancelación de ruta externa)
    if (event.isRemoved) {
      // En modo AUTO (_allowedSource == null), delegar al árbitro determinista para verificar
      // si la eliminación corresponde efectivamente a la notificación activa o si es un evento auxiliar.
      if (_allowedSource == null) {
        final dummyInstruction = BridgeNavigationInstruction(
          source: event.source,
          maneuverType: ManeuverType.unknown,
          rawText: '',
          receivedAt: event.timestamp,
          status: BridgeInstructionStatus.stale,
          notificationKey: event.notificationKey,
        );
        final arbiterResult = _arbiter.processInstruction(
          dummyInstruction,
          correlationId: eventId,
          notificationKey: event.notificationKey,
          isRemoved: true,
        );
        if (arbiterResult.shouldStopBleNavigation) {
          PersistentDiagnosticLogStore.instance.recordBridgeEvent(
            packageName: srcLabel,
            title: event.title,
            text: event.text,
            status: 'ignored',
            tripperDisposition: 'removed',
            detail: arbiterResult.reason,
            timestamp: event.timestamp,
          );
          _stalenessTimer?.cancel();
          _hasNoRecentUpdates = false;
          _sessionHandshakeEmitted = false;
          _realManeuverSeenInSession = false;
          _handshakeNotificationKey = null;
          final stale = arbiterResult.instruction ??
              _lastInstruction?.asStale(
                discardReason: arbiterResult.reason,
              );
          _lastInstruction = stale;
          _lastEventTimestamp = event.timestamp;
          if (!_instructionController.isClosed && stale != null) {
            _instructionController.add(stale);
          }
        } else if (_sessionHandshakeEmitted && !_realManeuverSeenInSession) {
          // Solo resetear el handshake si la notificación eliminada coincide con la que
          // lo disparó (evita re-disparos repetidos de 0x45 por cierre de notificaciones auxiliares).
          final isSameHandshakeKey =
              _handshakeNotificationKey == null ||
              event.notificationKey == null ||
              event.notificationKey == _handshakeNotificationKey;
          if (isSameHandshakeKey) {
            _sessionHandshakeEmitted = false;
            _handshakeNotificationKey = null;
            if (!_sessionResetController.isClosed) {
              _sessionResetController.add(null);
            }
          }
        }
        return;
      }

      // En modo manual o fuente específica: ignorar si no coincide la clave activa
      if (event.notificationKey != null &&
          _lastInstruction?.notificationKey != null &&
          event.notificationKey != _lastInstruction!.notificationKey) {
        NavigationDiagnosticLogger.logCorrelatedEvent(
          step: CorrelatedBridgeTraceStep.instructionRejected,
          eventId: eventId,
          source: srcLabel,
          availableContent: 'isRemoved=true (clave no principal)',
          result: 'ignored_auxiliary_removal',
          rejectionReason:
              'Notificación eliminada secundaria no afecta la instrucción activa',
          timestamp: event.timestamp,
        );
        return;
      }

      _stalenessTimer?.cancel();
      _hasNoRecentUpdates = false;
      _sessionHandshakeEmitted = false;
      _realManeuverSeenInSession = false;
      _handshakeNotificationKey = null;
      if (!_sessionResetController.isClosed) {
        _sessionResetController.add(null);
      }
      if (_lastInstruction == null) {
        NavigationDiagnosticLogger.logCorrelatedEvent(
          step: CorrelatedBridgeTraceStep.instructionRejected,
          eventId: eventId,
          source: srcLabel,
          availableContent: 'isRemoved=true (sin instrucción activa previa)',
          result: 'ignored_orphan_removal',
          rejectionReason:
              'Notificación retirada sin instrucción activa previa en la sesión',
          timestamp: event.timestamp,
        );
        return;
      }
      final stale = _lastInstruction!.asStale(
        discardReason: 'Notificación eliminada por el sistema o usuario',
      );
      _lastInstruction = stale;
      _lastEventTimestamp = event.timestamp;
      if (!_instructionController.isClosed) {
        _instructionController.add(stale);
      }
      return;
    }

    // 3. Rechazar estrictamente eventos fuera de orden temporal (anteriores al último evento o cancelación)
    if (_lastEventTimestamp != null &&
        event.timestamp.isBefore(_lastEventTimestamp!)) {
      NavigationDiagnosticLogger.logCorrelatedEvent(
        step: CorrelatedBridgeTraceStep.instructionRejected,
        eventId: eventId,
        source: srcLabel,
        availableContent: 'title="${event.title ?? ""}"',
        result: 'out_of_order',
        rejectionReason:
            'Evento tardío (${event.timestamp.toIso8601String()}) anterior al último evento (${_lastEventTimestamp!.toIso8601String()})',
        timestamp: event.timestamp,
      );
      NavigationDiagnosticLogger.logPipeline(
        stage: DiagnosticPipelineStage.l1AndroidEvent,
        source: event.source.displayName,
        summary:
            'DESCARTADO [ORDEN_TEMPORAL]: Evento tardío (${event.timestamp.toIso8601String()}) anterior al último evento/cancelación (${_lastEventTimestamp!.toIso8601String()})',
        timestamp: event.timestamp,
      );
      return;
    }

    if (event.isEmptyText) {
      NavigationDiagnosticLogger.logCorrelatedEvent(
        step: CorrelatedBridgeTraceStep.notificationTextEmpty,
        eventId: eventId,
        source: srcLabel,
        availableContent:
            'key=${event.notificationKey ?? "n/a"}, cat=${event.notificationCategory ?? "n/a"}, extras=${event.availableExtras}, remoteViews=${event.remoteViewsTexts}',
        result: 'empty_text',
        rejectionReason:
            'Notificación recibida sin campos de texto extraíbles en extras ni RemoteViews',
        timestamp: event.timestamp,
      );
    } else {
      NavigationDiagnosticLogger.logCorrelatedEvent(
        step: CorrelatedBridgeTraceStep.notificationExtracted,
        eventId: eventId,
        source: srcLabel,
        availableContent:
            'title="${event.title ?? ""}", text="${event.text ?? ""}", sub="${event.subText ?? ""}", extras=${event.availableExtras}, remoteViews=${event.remoteViewsTexts}',
        result: 'extracted',
        timestamp: event.timestamp,
      );
    }

    // 4. Enriquecer textos desde bigText / titleBig / tickerText cuando title/text
    // solo traigan el nombre genérico de la app (ej. Waze: title="Waze" | text="Waze")
    final effectiveTexts = _extractEffectiveFields(event);

    // Parsear usando el perfil específico de Waze o Google Maps
    final instruction = switch (event.source) {
      BridgeSourceType.waze => _parser.parseWaze(
        rawTitle: effectiveTexts.title,
        rawText: effectiveTexts.text,
        rawSubText: effectiveTexts.subText,
        receivedAt: event.timestamp,
        availableExtras: event.availableExtras,
        remoteViewsTexts: effectiveTexts.extraTexts,
        notificationKey: event.notificationKey,
        notificationCategory: event.notificationCategory,
      ),
      BridgeSourceType.googleMaps => _parser.parseGoogleMaps(
        rawTitle: effectiveTexts.title,
        rawText: effectiveTexts.text,
        rawSubText: effectiveTexts.subText,
        receivedAt: event.timestamp,
        availableExtras: event.availableExtras,
        remoteViewsTexts: effectiveTexts.extraTexts,
        notificationKey: event.notificationKey,
        notificationCategory: event.notificationCategory,
      ),
      _ => _parser.parse(
        rawTitle: effectiveTexts.title,
        rawText: effectiveTexts.text,
        rawSubText: effectiveTexts.subText,
        source: event.source,
        receivedAt: event.timestamp,
        availableExtras: event.availableExtras,
        remoteViewsTexts: effectiveTexts.extraTexts,
        notificationKey: event.notificationKey,
        notificationCategory: event.notificationCategory,
      ),
    };

    if (instruction.isCompatibleWithTripper) {
      _realManeuverSeenInSession = true;
    } else if (!_realManeuverSeenInSession &&
        !_sessionHandshakeEmitted &&
        _shouldEmitSessionHandshake(event, instruction)) {
      _sessionHandshakeEmitted = true;
      _handshakeNotificationKey = event.notificationKey;
      if (!_sessionDetectedController.isClosed) {
        _sessionDetectedController.add(event.source);
      }
    }

    NavigationDiagnosticLogger.logCorrelatedEvent(
      step: CorrelatedBridgeTraceStep.externalInstructionParsed,
      eventId: eventId,
      source: srcLabel,
      availableContent: 'raw="${instruction.rawText}"',
      result:
          'status=${instruction.status.name}, maneuver=${instruction.maneuverType.name}, dist=${instruction.distanceMeters ?? "null"}',
      rejectionReason: instruction.discardReason,
      timestamp: instruction.receivedAt,
    );
    NavigationDiagnosticLogger.logCorrelatedEvent(
      step: CorrelatedBridgeTraceStep.instructionParsed,
      eventId: eventId,
      source: srcLabel,
      availableContent: 'raw="${instruction.rawText}"',
      result:
          'status=${instruction.status.name}, maneuver=${instruction.maneuverType.name}, dist=${instruction.distanceMeters ?? "null"}',
      rejectionReason: instruction.discardReason,
      timestamp: instruction.receivedAt,
    );

    // 2. Manejo en modo AUTO: delegar concurrencia y arbitraje determinista a AutoNavigationSourceArbiter
    if (_allowedSource == null) {
      final arbiterResult = _arbiter.processInstruction(
        instruction,
        correlationId: eventId,
        notificationKey: event.notificationKey,
        isRemoved: event.isRemoved,
      );

      if (arbiterResult.action == AutoArbitrationAction.duplicate) {
        return;
      }

      if (arbiterResult.shouldTransmitToBle) {
        final acceptedInst = arbiterResult.instruction!;
        PersistentDiagnosticLogStore.instance.recordBridgeEvent(
          packageName: srcLabel,
          title: effectiveTexts.title ?? event.title,
          text: effectiveTexts.text ?? event.text,
          status: 'parsed',
          tripperDisposition: 'sent',
          detail:
              '${acceptedInst.maneuverType.name} ${acceptedInst.distanceMeters ?? 0}m',
          timestamp: event.timestamp,
        );
        NavigationDiagnosticLogger.logCorrelatedEvent(
          step: CorrelatedBridgeTraceStep.sourceArbiterSelected,
          eventId: eventId,
          source: srcLabel,
          availableContent: 'raw="${instruction.rawText}"',
          result: 'selected_${arbiterResult.action.name}',
          timestamp: event.timestamp,
        );
        _lastInstruction = arbiterResult.instruction;
        _lastEventTimestamp = event.timestamp;
        _scheduleStalenessExpiration(arbiterResult.instruction!);
        if (!_instructionController.isClosed) {
          NavigationDiagnosticLogger.logCorrelatedEvent(
            step: CorrelatedBridgeTraceStep.navigationInstructionPublished,
            eventId: eventId,
            source: srcLabel,
            availableContent: 'raw="${instruction.rawText}"',
            result: 'published_to_stream',
            timestamp: event.timestamp,
          );
          _instructionController.add(arbiterResult.instruction!);
        }
        return;
      }

      if (arbiterResult.shouldStopBleNavigation) {
        _stalenessTimer?.cancel();
        _lastInstruction = arbiterResult.instruction;
        _lastEventTimestamp = event.timestamp;
        if (!_instructionController.isClosed &&
            arbiterResult.instruction != null) {
          _instructionController.add(arbiterResult.instruction!);
        }
        return;
      }

      // Descarte por árbitro AUTO (incluir extras no vacías para diagnóstico rápido)
      PersistentDiagnosticLogStore.instance.recordBridgeEvent(
        packageName: srcLabel,
        title: effectiveTexts.title ?? event.title,
        text: effectiveTexts.text ?? event.text,
        status: instruction.status == BridgeInstructionStatus.unrecognized
            ? 'unrecognized'
            : 'ignored',
        tripperDisposition: 'rejected',
        availableExtras: event.availableExtras,
        detail: arbiterResult.reason,
        timestamp: event.timestamp,
      );
      NavigationDiagnosticLogger.logCorrelatedEvent(
        step: CorrelatedBridgeTraceStep.navPacketRejected,
        eventId: eventId,
        source: srcLabel,
        availableContent:
            'raw="${instruction.rawText}", extras=${event.availableExtras}',
        result: 'arbiter_action_${arbiterResult.action.name}',
        rejectionReason: arbiterResult.reason,
        timestamp: event.timestamp,
      );
      NavigationDiagnosticLogger.logPipeline(
        stage: DiagnosticPipelineStage.l2ParsedEvent,
        source: instruction.source.displayName,
        summary:
            'DESCARTADO [AUTO_SIN_MANIOBRA]: extras=${event.availableExtras} | raw="${instruction.rawText}" | status=${instruction.status.name} | razón=${arbiterResult.reason}',
        timestamp: event.timestamp,
      );

      return;
    }

    // 4.1 Si es una notificación de "En ejecución. Toca para abrir." o vacía y ya existe una maniobra válida activa,
    // registrar el descarte sin sobrescribir la maniobra activa.
    if ((instruction.isAppRunningNotification ||
            instruction.isEmptyNotification) &&
        _lastInstruction != null &&
        _lastInstruction!.isCompatibleWithTripper &&
        !_lastInstruction!.isStale) {
      PersistentDiagnosticLogStore.instance.recordBridgeEvent(
        packageName: srcLabel,
        title: effectiveTexts.title ?? event.title,
        text: effectiveTexts.text ?? event.text,
        status: 'ignored',
        tripperDisposition: 'rejected',
        availableExtras: event.availableExtras,
        detail: 'banner_preserves_active_maneuver',
        timestamp: instruction.receivedAt,
      );
      NavigationDiagnosticLogger.logCorrelatedEvent(
        step: CorrelatedBridgeTraceStep.instructionRejected,
        eventId: eventId,
        source: srcLabel,
        availableContent: 'raw="${instruction.rawText}"',
        result: 'ignored_preserves_active_maneuver',
        rejectionReason:
            'Notificación secundaria/banner ignorada para preservar maniobra activa vigente (${_lastInstruction!.maneuverType.name})',
        timestamp: instruction.receivedAt,
      );
      NavigationDiagnosticLogger.logPipeline(
        stage: DiagnosticPipelineStage.l2ParsedEvent,
        source: instruction.source.displayName,
        summary:
            'DESCARTADO [APP_RUNNING_BANNER]: "${instruction.rawText}" ignorado para preservar maniobra activa vigente (${_lastInstruction!.maneuverType.name})',
        timestamp: instruction.receivedAt,
      );
      return;
    }

    if (instruction.isCompatibleWithTripper) {
      PersistentDiagnosticLogStore.instance.recordBridgeEvent(
        packageName: srcLabel,
        title: effectiveTexts.title ?? event.title,
        text: effectiveTexts.text ?? event.text,
        status: 'parsed',
        tripperDisposition: 'sent',
        detail:
            '${instruction.maneuverType.name} ${instruction.distanceMeters ?? 0}m',
        timestamp: instruction.receivedAt,
      );
      NavigationDiagnosticLogger.logCorrelatedEvent(
        step: CorrelatedBridgeTraceStep.sourceArbiterSelected,
        eventId: eventId,
        source: srcLabel,
        availableContent: 'raw="${instruction.rawText}"',
        result: 'manual_source_selected',
        timestamp: instruction.receivedAt,
      );
      NavigationDiagnosticLogger.logCorrelatedEvent(
        step: CorrelatedBridgeTraceStep.instructionAccepted,
        eventId: eventId,
        source: srcLabel,
        availableContent: 'raw="${instruction.rawText}"',
        result:
            'maneuver=${instruction.maneuverType.name}, dist=${instruction.distanceMeters}m',
        timestamp: instruction.receivedAt,
      );
    } else {
      PersistentDiagnosticLogStore.instance.recordBridgeEvent(
        packageName: srcLabel,
        title: effectiveTexts.title ?? event.title,
        text: effectiveTexts.text ?? event.text,
        status: instruction.status == BridgeInstructionStatus.unrecognized
            ? 'unrecognized'
            : 'ignored',
        tripperDisposition: 'rejected',
        availableExtras: event.availableExtras,
        detail: instruction.discardReason ?? 'sin_maniobra_valida',
        timestamp: instruction.receivedAt,
      );
      NavigationDiagnosticLogger.logCorrelatedEvent(
        step: CorrelatedBridgeTraceStep.navPacketRejected,
        eventId: eventId,
        source: srcLabel,
        availableContent:
            'raw="${instruction.rawText}", extras=${event.availableExtras}',
        result: instruction.status.name,
        rejectionReason:
            instruction.discardReason ?? 'Sin maniobra giro a giro válida',
        timestamp: instruction.receivedAt,
      );
      NavigationDiagnosticLogger.logCorrelatedEvent(
        step: CorrelatedBridgeTraceStep.instructionRejected,
        eventId: eventId,
        source: srcLabel,
        availableContent:
            'raw="${instruction.rawText}", extras=${event.availableExtras}',
        result: instruction.status.name,
        rejectionReason:
            instruction.discardReason ?? 'Sin maniobra giro a giro válida',
        timestamp: instruction.receivedAt,
      );
    }

    // 5. Ignorar duplicados exactos consecutivos
    if (_lastInstruction != null &&
        !_lastInstruction!.isStale &&
        _lastInstruction!.source == instruction.source &&
        _lastInstruction!.rawText == instruction.rawText &&
        _lastInstruction!.maneuverType == instruction.maneuverType &&
        _lastInstruction!.distanceMeters == instruction.distanceMeters) {
      return;
    }

    _lastInstruction = instruction;
    _lastEventTimestamp = event.timestamp;

    NavigationDiagnosticLogger.logPipeline(
      stage: DiagnosticPipelineStage.l2ParsedEvent,
      source: instruction.source.displayName,
      summary: instruction.isAppRunningNotification
          ? 'CLASIFICADO [APP_ACTIVA_SIN_MANIOBRA]: "${instruction.rawText}" | extras=${event.availableExtras}'
          : (instruction.isCompatibleWithTripper
                ? 'CLASIFICADO [MANIOBRA_VALIDA]: maneuver=${instruction.maneuverType.name} | dist=${instruction.distanceMeters}m | via="${instruction.destinationStreet ?? ""}"'
                : 'DESCARTADO [SIN_MANIOBRA_VALIDA]: extras=${event.availableExtras} | raw="${instruction.rawText}" | status=${instruction.status.name} | razón=${instruction.discardReason ?? "incompleta"}'),
      timestamp: instruction.receivedAt,
    );

    _scheduleStalenessExpiration(instruction);
    if (!_instructionController.isClosed) {
      NavigationDiagnosticLogger.logCorrelatedEvent(
        step: CorrelatedBridgeTraceStep.navigationInstructionPublished,
        eventId: eventId,
        source: srcLabel,
        availableContent: 'raw="${instruction.rawText}"',
        result: 'published_to_stream',
        timestamp: event.timestamp,
      );
      _instructionController.add(instruction);
    }
  }

  void _scheduleStalenessExpiration(BridgeNavigationInstruction instruction) {
    _stalenessTimer?.cancel();
    _hasNoRecentUpdates = false;
    final timeout = staleDuration ?? const Duration(seconds: 45);
    _stalenessTimer = Timer(timeout, () {
      // Marca exclusivamente diagnóstica ("sin cambios recientes"):
      // en tramos rectos o detenciones en semáforo, Google Maps/Waze mantiene la
      // misma notificación sin cambiar de texto durante >45s. No debe marcarse
      // como STALE ni emitir CLEAR_NAV / stopNavigation hasta isRemoved == true.
      if (_lastInstruction == instruction && !_lastInstruction!.isStale) {
        _hasNoRecentUpdates = true;
        NavigationDiagnosticLogger.logPipeline(
          stage: DiagnosticPipelineStage.l2ParsedEvent,
          source: instruction.source.displayName,
          summary:
              'DIAGNÓSTICO [SIN_CAMBIOS_RECIENTES]: ${timeout.inSeconds}s sin cambios en la notificación activa; maniobra vigente conservada hasta isRemoved=true',
        );
      }
    });
  }

  static bool _isAppNameOnly(String? value) {
    if (value == null) return false;
    final clean = value.trim().toLowerCase();
    return clean == 'waze' ||
        clean == 'google maps' ||
        clean == 'maps' ||
        clean == 'com.waze' ||
        clean == 'com.google.android.apps.maps';
  }

  /// Determina si la notificación sin maniobra todavía representa una sesión
  /// activa de navegación (Google Maps o Waze) apta para el handshake visual `0x45`,
  /// excluyendo banners pasivos de segundo plano («En ejecución. Toca para abrir.»).
  bool _shouldEmitSessionHandshake(
    BridgeNotificationEvent event,
    BridgeNavigationInstruction instruction,
  ) {
    if (event.source != BridgeSourceType.googleMaps &&
        event.source != BridgeSourceType.waze) {
      return false;
    }
    if (event.isEmptyText) return false;
    if (event.notificationCategory?.toLowerCase() == 'navigation') {
      return true;
    }
    if (instruction.isAppRunningNotification) {
      final lower = instruction.rawText.toLowerCase();
      final isPassiveBackgroundBanner =
          lower.contains('en ejecución') ||
          lower.contains('en ejecucion') ||
          lower.contains('toca para abrir') ||
          lower.contains('toque para abrir') ||
          lower.contains('tap to open') ||
          lower.contains('touch to open') ||
          lower.contains('running.') ||
          lower.contains('running in background') ||
          lower.contains('volver a waze') ||
          lower.contains('return to waze');
      if (isPassiveBackgroundBanner) {
        return false;
      }
      // Si es una notificación ongoing en primer plano (ej. Waze activo sin giro aún), sí emitir handshake.
      return event.isOngoing;
    }
    return true;
  }

  /// Combina los campos alternativos (`bigText`, `titleBig`, `tickerText`, `remoteViewsTexts`)
  /// cuando `title`/`text` solo contienen el nombre de la app (caso frecuente en Waze).
  ({
    String? title,
    String? text,
    String? subText,
    List<String> extraTexts,
  })
  _extractEffectiveFields(BridgeNotificationEvent event) {
    String? title = event.title;
    String? text = event.text;
    final String? subText = event.subText;

    final extrasList = <String>[...event.remoteViewsTexts];

    void addIfUseful(String? candidate) {
      final clean = candidate?.trim();
      if (clean == null || clean.isEmpty || _isAppNameOnly(clean)) return;
      if (!extrasList.contains(clean)) {
        extrasList.add(clean);
      }
    }

    addIfUseful(event.titleBig);
    addIfUseful(event.bigText);
    addIfUseful(event.tickerText);

    if (title == null || title.trim().isEmpty || _isAppNameOnly(title)) {
      if (event.titleBig != null &&
          event.titleBig!.trim().isNotEmpty &&
          !_isAppNameOnly(event.titleBig)) {
        title = event.titleBig!.trim();
      } else if (extrasList.isNotEmpty) {
        title = extrasList.first;
      }
    }

    if (text == null || text.trim().isEmpty || _isAppNameOnly(text)) {
      if (event.bigText != null &&
          event.bigText!.trim().isNotEmpty &&
          !_isAppNameOnly(event.bigText)) {
        text = event.bigText!.trim();
      } else if (event.tickerText != null &&
          event.tickerText!.trim().isNotEmpty &&
          !_isAppNameOnly(event.tickerText)) {
        text = event.tickerText!.trim();
      } else if (event.titleBig != null &&
          event.titleBig!.trim().isNotEmpty &&
          !_isAppNameOnly(event.titleBig) &&
          event.titleBig!.trim() != title?.trim()) {
        text = event.titleBig!.trim();
      } else if (extrasList.isNotEmpty) {
        final fallback = extrasList.firstWhere(
          (t) => t != title?.trim(),
          orElse: () => extrasList.first,
        );
        text = fallback;
      }
    }

    return (
      title: title,
      text: text,
      subText: subText,
      extraTexts: List<String>.unmodifiable(extrasList),
    );
  }
}
