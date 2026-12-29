import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';

import '../../../../core/network/sync_service.dart';
import '../../../../domain/entities/coordinates.dart';
import '../../../bridge/domain/entities/bridge_source_type.dart';
import '../../../entitlements/domain/entities/feature_key.dart';
import '../../../entitlements/domain/services/entitlement_service.dart';
import '../../../navigation/domain/entities/tripper_connection_state.dart';
import '../../../navigation/infrastructure/services/flutter_blue_plus_tripper_service.dart';
import '../../../navigation/infrastructure/services/internal_navigation_session_manager.dart';
import '../../../navigation/infrastructure/services/navigation_instruction_bridge.dart';
import '../../../navigation/infrastructure/services/nominatim_geocoding_service.dart';
import '../../infrastructure/repositories/shared_preferences_trip_session_repository.dart';
import '../../infrastructure/services/geolocator_trip_location_provider.dart';
import '../entities/trip_session.dart';
import '../repositories/trip_session_repository.dart';

/// Estado de movimiento estimado a partir de las últimas muestras GPS aceptadas.
enum TripMotionState {
  /// Sin movimiento relevante o velocidad inferior a 12 km/h.
  paused,

  /// Desplazamiento estable en línea recta (`>= 12 km/h`).
  straight,

  /// Variación de rumbo sostenida hacia la izquierda (`>= 12 km/h`).
  turningLeft,

  /// Variación de rumbo sostenida hacia la derecha (`>= 12 km/h`).
  turningRight;

  String get displayLabel {
    switch (this) {
      case TripMotionState.paused:
        return 'Detenido / Pausa';
      case TripMotionState.straight:
        return 'Recto';
      case TripMotionState.turningLeft:
        return 'Giro izq.';
      case TripMotionState.turningRight:
        return 'Giro der.';
    }
  }
}

/// Muestra de ubicación minimalista para el rastreo automático de tramos.
class TripLocationSample {
  final double latitude;
  final double longitude;
  final double accuracyMeters;
  final DateTime timestamp;

  const TripLocationSample({
    required this.latitude,
    required this.longitude,
    required this.accuracyMeters,
    required this.timestamp,
  });
}

/// Snapshot inmutable de la motocicleta activa asociada a un viaje GPS.
class ActiveMotorcycleSnapshot {
  final String id;
  final String name;

  const ActiveMotorcycleSnapshot({required this.id, required this.name});
}

/// Proveedor desacoplado de ubicación para [TripDistanceTracker].
abstract class TripLocationProvider {
  /// Comprueba si el GPS está activo y existe permiso concedido sin abrir diálogos.
  Future<bool> hasLocationAccess();

  /// Stream de ubicación (`LocationAccuracy.high`, `distanceFilter: 15` m).
  Stream<TripLocationSample> getPositionStream({int distanceFilterMeters = 15});
}

/// Extensión opcional de [TripLocationProvider] para obtener una lectura puntual
/// de cierre/anclaje GPS (útil en modo `Solo Tripper` sin Maps en primer plano).
abstract class TripCurrentPositionProvider implements TripLocationProvider {
  Future<TripLocationSample?> getCurrentPositionSnapshot({
    Duration timeLimit = const Duration(seconds: 4),
  });
}

/// Servicio de registro automático de tramos (`trip_sessions`) ligado al enlace BLE
/// con el Tripper Pod (`RE_DISP`) y controlado por [FeatureKey.gpsTripTracking].
///
/// Características clave:
/// - **Solo lectura sobre BLE y puente externo**: nunca altera el protocolo GATT ni las notificaciones.
/// - **Modo Solo Tripper (`freeRide`)** por defecto al conectarse a `RE_DISP`.
/// - **Promoción automática a `guidedBridge`** si se detecta navegación externa activa (Maps/Waze)
///   sin reiniciar los kilómetros acumulados.
/// - **Periodo de gracia de 2 minutos** tras desconexión BLE con persistencia defensiva inmediata
///   (checkpoint) para no perder tramos si Android detiene el proceso antes de vencer la gracia.
/// - **Recuperación automática de stream GPS**: re-suscripción tras errores/cierre (`onError`/`onDone`)
///   y watchdog anti-congelamiento si pasan `>= 45 s` sin muestras en segundo plano.
/// - **Filtros anti-ruido**: descarta `accuracy > 65 m`, saltos `> 160 km/h`, desplazamientos `< 10 m`
///   y tramos finales menores a `50 m` (`0.05 km`), con re-anclaje seguro si un punto inicial
///   erróneo provoca 3 rechazos consecutivos por velocidad con señal de alta precisión.
/// - **Cero consumo en plan Gratis**: nunca abre el stream GPS si `FeatureKey.gpsTripTracking` es `false`.
class TripDistanceTracker extends ChangeNotifier {
  static const Duration defaultGraceDuration = Duration(minutes: 2);
  static const Duration defaultWatchdogInterval = Duration(seconds: 20);
  static const Duration defaultStreamStallThreshold = Duration(seconds: 35);
  static const Duration defaultStreamRecoveryRetryDelay = Duration(seconds: 5);
  static const int defaultDistanceFilterMeters = 15;
  static const double maxAccuracyMeters = 65.0;
  static const double maxPlausibleSpeedKmh = 160.0;
  static const double minMovementMeters = 10.0;
  static const double minPersistableDistanceMeters = 50.0;
  static const int minIncompleteGpsPersistSeconds = 300;
  static const double checkpointDistanceStepMeters = 250.0;
  static const Duration checkpointInterval = Duration(seconds: 15);
  static const double minHeadingMotionSpeedKmh = 12.0;
  static const double turningHeadingThresholdDegrees = 18.0;
  static const int consecutiveSpeedRejectsToReanchor = 3;
  static const double reanchorMaxAccuracyMeters = 35.0;

  static TripDistanceTracker? _instance;

  static String _bridgeSourceToNavApp(BridgeSourceType source) {
    switch (source) {
      case BridgeSourceType.googleMaps:
        return TripSession.navAppGoogleMaps;
      case BridgeSourceType.waze:
        return TripSession.navAppWaze;
      case BridgeSourceType.simulation:
      case BridgeSourceType.unknown:
        return TripSession.navAppNone;
    }
  }

  static Future<String?> _defaultReverseGeocodeStop(
    double lat,
    double lng,
  ) async {
    try {
      final geocoder = NominatimGeocodingService(
        requestTimeout: const Duration(seconds: 4),
        minRequestInterval: const Duration(milliseconds: 500),
      );
      final dest = await geocoder
          .reverseGeocode(Coordinates(lat, lng))
          .timeout(const Duration(seconds: 5));
      if (dest == null) return null;
      final title = dest.title.trim();
      if (title.isNotEmpty && !title.startsWith('Coordenadas:')) {
        return title;
      }
      final sub = dest.subtitle.trim();
      if (sub.isNotEmpty) {
        return sub.split(',').first.trim();
      }
      return null;
    } catch (_) {
      return null;
    }
  }

  static TripDistanceTracker get instance {
    if (_instance == null) {
      final ble = FlutterBluePlusTripperService();
      final bridge = NavigationInstructionBridge.instance;
      _instance = TripDistanceTracker(
        repository: SharedPreferencesTripSessionRepository.instance,
        entitlementService: EntitlementService.instance,
        locationProvider: const GeolocatorTripLocationProvider(),
        bleStateStream: ble.stateStream,
        currentBleStateProvider: () => ble.currentState,
        externalNavigationActiveStream: bridge.eventsStream.map((event) {
          final instr = event.instruction;
          return instr != null &&
              instr.isRecognized &&
              !instr.isAppRunningNotification &&
              !instr.isEmptyNotification &&
              !instr.isStale;
        }),
        navigationAppStream: bridge.eventsStream.map((event) {
          final instr = event.instruction;
          if (instr == null ||
              !instr.isRecognized ||
              instr.isAppRunningNotification ||
              instr.isEmptyNotification ||
              instr.isStale) {
            return TripSession.navAppNone;
          }
          return _bridgeSourceToNavApp(instr.source);
        }),
        currentNavigationAppProvider: () {
          final instr = bridge.lastInstruction;
          if (instr != null &&
              instr.isRecognized &&
              !instr.isAppRunningNotification &&
              !instr.isEmptyNotification &&
              !instr.isStale) {
            final app = _bridgeSourceToNavApp(instr.source);
            if (app != TripSession.navAppNone) return app;
          }
          if (InternalNavigationSessionManager.instance.isNavigating) {
            return TripSession.navAppInternalMap;
          }
          return TripSession.navAppNone;
        },
        activeDestinationLabelProvider: () {
          final instr = bridge.lastInstruction;
          final bridgeDest = instr?.destinationStreet?.trim();
          if (bridgeDest != null && bridgeDest.isNotEmpty) {
            return bridgeDest;
          }
          final internalName =
              InternalNavigationSessionManager.instance.activeRoute?.summary
                  .trim();
          if (internalName != null && internalName.isNotEmpty) {
            return internalName;
          }
          return null;
        },
        reverseGeocodeStopProvider: _defaultReverseGeocodeStop,
        isExternalNavigationActiveProvider: () {
          final instr = bridge.lastInstruction;
          return instr != null &&
              instr.isRecognized &&
              !instr.isAppRunningNotification &&
              !instr.isEmptyNotification &&
              !instr.isStale;
        },
        isInternalNavigationActiveProvider: () =>
            InternalNavigationSessionManager.instance.isNavigating,
      );
    }
    return _instance!;
  }

  @visibleForTesting
  static void setMockInstance(TripDistanceTracker? mock) {
    _instance = mock;
  }

  @visibleForTesting
  static void resetForTesting() {
    _instance?.dispose();
    _instance = null;
  }

  final TripSessionRepository _repository;
  final EntitlementService _entitlementService;
  final TripLocationProvider _locationProvider;
  final Stream<TripperConnectionState>? _bleStateStream;
  final TripperConnectionState Function()? _currentBleStateProvider;
  final Stream<bool>? _externalNavigationActiveStream;
  final Stream<String>? _navigationAppStream;
  final String? Function()? _currentNavigationAppProvider;
  final String? Function()? _activeDestinationLabelProvider;
  final Future<String?> Function(double lat, double lng)?
      _reverseGeocodeStopProvider;
  final bool Function()? _isExternalNavigationActiveProvider;
  final bool Function()? _isInternalNavigationActiveProvider;
  ActiveMotorcycleSnapshot? Function()? _activeMotorcycleProvider;
  final Duration _graceDuration;
  final Duration _watchdogInterval;
  final Duration _streamStallThreshold;
  final Duration _streamRecoveryRetryDelay;
  final DateTime Function() _clock;

  StreamSubscription<TripperConnectionState>? _bleSubscription;
  StreamSubscription<bool>? _externalNavSubscription;
  StreamSubscription<String>? _navigationAppSubscription;
  StreamSubscription<TripLocationSample>? _positionSubscription;
  Timer? _graceTimer;
  Timer? _watchdogTimer;
  Timer? _recoveryRetryTimer;

  List<TripSession> _sessions = const [];
  bool _initialized = false;
  bool _isDisposed = false;
  bool _startingTrip = false;
  bool _finalizingTrip = false;
  bool _lastKnownBleReady = false;

  // Estado del tramo en curso
  bool _isRecording = false;
  bool _inGracePeriod = false;
  bool _isManualTrip = false;
  DateTime? _graceStartedAt;
  String? _activeTripId;
  DateTime? _activeTripStartedAt;
  double _accumulatedMeters = 0.0;
  int _pointCount = 0;
  TripLocationSample? _firstValidSample;
  TripLocationSample? _lastValidSample;
  TripRecordingMode _activeMode = TripRecordingMode.freeRide;
  bool _hadExternalNavigation = false;
  String _activeNavigationApp = TripSession.navAppNone;
  String? _capturedDestinationLabel;
  String? _activeMotorcycleId;
  String? _activeMotorcycleName;

  // Checkpoint defensivo en curso
  double _lastCheckpointMeters = 0.0;
  DateTime? _lastCheckpointAt;
  bool _checkpointInFlight = false;
  bool _checkpointPending = false;
  DateTime? _pendingCheckpointEndedAt;

  // Diagnóstico en memoria (conservado al cierre para inspección post-ruta)
  String? _statusMessage;
  int _receivedPointCount = 0;
  int _acceptedPointCount = 0;
  int _discardedByAccuracyCount = 0;
  int _discardedBySpeedCount = 0;
  int _discardedByMinMoveCount = 0;
  int _streamRecoveryCount = 0;
  int _watchdogSnapshotCount = 0;
  bool _watchdogPollInFlight = false;
  int _consecutiveSpeedRejects = 0;
  DateTime? _lastSampleReceivedAt;
  double? _lastAccuracyMeters;
  double _currentSpeedKmh = 0.0;
  double? _lastBearingDegrees;
  TripMotionState _motionState = TripMotionState.paused;
  String? _lastFinalizeOutcome;
  final List<String> _diagnosticEvents = <String>[];
  static const int _maxDiagnosticEvents = 25;

  TripDistanceTracker({
    required TripSessionRepository repository,
    required EntitlementService entitlementService,
    required TripLocationProvider locationProvider,
    Stream<TripperConnectionState>? bleStateStream,
    TripperConnectionState Function()? currentBleStateProvider,
    Stream<bool>? externalNavigationActiveStream,
    Stream<String>? navigationAppStream,
    String? Function()? currentNavigationAppProvider,
    String? Function()? activeDestinationLabelProvider,
    Future<String?> Function(double lat, double lng)? reverseGeocodeStopProvider,
    bool Function()? isExternalNavigationActiveProvider,
    bool Function()? isInternalNavigationActiveProvider,
    ActiveMotorcycleSnapshot? Function()? activeMotorcycleProvider,
    Duration graceDuration = defaultGraceDuration,
    Duration watchdogInterval = defaultWatchdogInterval,
    Duration streamStallThreshold = defaultStreamStallThreshold,
    Duration streamRecoveryRetryDelay = defaultStreamRecoveryRetryDelay,
    DateTime Function()? clock,
  }) : _repository = repository,
       _entitlementService = entitlementService,
       _locationProvider = locationProvider,
       _bleStateStream = bleStateStream,
       _currentBleStateProvider = currentBleStateProvider,
       _externalNavigationActiveStream = externalNavigationActiveStream,
       _navigationAppStream = navigationAppStream,
       _currentNavigationAppProvider = currentNavigationAppProvider,
       _activeDestinationLabelProvider = activeDestinationLabelProvider,
       _reverseGeocodeStopProvider = reverseGeocodeStopProvider,
       _isExternalNavigationActiveProvider = isExternalNavigationActiveProvider,
       _isInternalNavigationActiveProvider = isInternalNavigationActiveProvider,
       _activeMotorcycleProvider = activeMotorcycleProvider,
       _graceDuration = graceDuration,
       _watchdogInterval = watchdogInterval,
       _streamStallThreshold = streamStallThreshold,
       _streamRecoveryRetryDelay = streamRecoveryRetryDelay,
       _clock = clock ?? DateTime.now;

  EntitlementService get entitlementService => _entitlementService;
  TripSessionRepository get repository => _repository;
  bool get isInitialized => _initialized;
  bool get hasTrackingAccess =>
      _entitlementService.hasAccess(FeatureKey.gpsTripTracking);

  bool get isRecording => _isRecording;
  bool get isInGracePeriod => _inGracePeriod;
  bool get isManualTrip => _isManualTrip;

  /// Indica si el Tripper Pod BLE se encuentra conectado y listo para navegación.
  bool get isTripperConnected =>
      _currentBleStateProvider != null
      ? _currentBleStateProvider.call().isReadyForNavigation
      : _lastKnownBleReady;

  /// `true` cuando el tramo en curso se inició y mantiene automáticamente
  /// gracias a la conexión BLE del Tripper Pod (flujo cero-toques).
  bool get isAutoRecordingWithTripper =>
      _isRecording && !_inGracePeriod && isTripperConnected && !_isManualTrip;
  String? get activeTripId => _activeTripId;
  String? get activeMotorcycleId => _activeMotorcycleId;
  String? get activeMotorcycleName => _activeMotorcycleName;
  double get activeDistanceKm => _accumulatedMeters / 1000.0;
  double get activeDistanceMeters => _accumulatedMeters;
  TripRecordingMode get activeMode => _activeMode;
  String get activeNavigationApp => _activeNavigationApp;
  bool get activeHadExternalNavigation => _hadExternalNavigation;
  int get activePointCount => _pointCount;
  DateTime? get activeTripStartedAt => _activeTripStartedAt;
  List<TripSession> get sessions => List<TripSession>.unmodifiable(_sessions);

  // Getters de diagnóstico en solo lectura
  String? get statusMessage => _statusMessage;
  String? get lastFinalizeOutcome => _lastFinalizeOutcome;
  List<String> get diagnosticEvents => List<String>.unmodifiable(_diagnosticEvents);

  /// Limpia únicamente el historial en memoria de eventos de diagnóstico de viajes.
  void clearDiagnosticEvents() {
    _diagnosticEvents.clear();
    _lastFinalizeOutcome = null;
  }
  int get receivedPointCount => _receivedPointCount;
  int get acceptedPointCount => _acceptedPointCount;
  int get discardedByAccuracyCount => _discardedByAccuracyCount;
  int get discardedBySpeedCount => _discardedBySpeedCount;
  int get discardedByMinMoveCount => _discardedByMinMoveCount;
  int get streamRecoveryCount => _streamRecoveryCount;
  int get watchdogSnapshotCount => _watchdogSnapshotCount;
  double? get lastAccuracyMeters => _lastAccuracyMeters;
  double get currentSpeedKmh =>
      (_isRecording && !_inGracePeriod) ? _currentSpeedKmh : 0.0;
  double? get currentHeadingDegrees => _lastBearingDegrees;
  TripMotionState get motionState => (_isRecording && !_inGracePeriod)
      ? _motionState
      : TripMotionState.paused;
  int get activeDurationSeconds {
    if (!_isRecording || _activeTripStartedAt == null) return 0;
    final refEnd = _graceStartedAt ?? _clock();
    return math.max(0, refEnd.difference(_activeTripStartedAt!).inSeconds);
  }

  /// Inicializa la carga del historial y las suscripciones de solo lectura sobre BLE y puente.
  Future<void> initialize() async {
    if (_isDisposed) return;

    if (!_initialized) {
      _initialized = true;
      _entitlementService.addListener(_onEntitlementChanged);

      _bleSubscription = _bleStateStream?.listen(
        _onBleStateChanged,
        onError: (_) {},
      );
      _externalNavSubscription = _externalNavigationActiveStream?.listen((
        isActive,
      ) {
        if (isActive) {
          notifyExternalNavigationActive();
        }
      }, onError: (_) {});
      _navigationAppSubscription = _navigationAppStream?.listen((rawApp) {
        final normalized = TripSession.normalizeNavigationApp(rawApp);
        if (normalized != TripSession.navAppNone) {
          notifyNavigationApp(
            normalized,
            destinationLabel: _activeDestinationLabelProvider?.call(),
          );
        }
      }, onError: (_) {});
    }

    _sessions = await _repository.loadAll();
    if (_isDisposed) return;

    final currentState = _currentBleStateProvider?.call();
    if (currentState != null) {
      _onBleStateChanged(currentState);
    }

    notifyListeners();
  }

  /// Configura el proveedor que resuelve la motocicleta activa del garaje al iniciar un viaje.
  void setActiveMotorcycleProvider(
    ActiveMotorcycleSnapshot? Function()? provider,
  ) {
    _activeMotorcycleProvider = provider;
  }

  /// Actualiza la motocicleta asociada al viaje en curso (ej. tras auto-identificar
  /// un Tripper Pod por MAC al conectarse BLE).
  void updateActiveTripMotorcycle(String id, String name) {
    if (_isDisposed || !_isRecording) return;
    final cleanId = id.trim();
    final cleanName = name.trim();
    if (cleanId.isEmpty) return;
    if (_activeMotorcycleId == cleanId && _activeMotorcycleName == cleanName) {
      return;
    }
    _activeMotorcycleId = cleanId;
    _activeMotorcycleName = cleanName.isNotEmpty ? cleanName : null;
    notifyListeners();
  }

  /// Recarga el historial desde el repositorio.
  Future<void> refresh() async {
    if (_isDisposed) return;
    _sessions = await _repository.loadAll();
    if (!_isDisposed) notifyListeners();
  }

  /// Inicia manualmente un tramo GPS (sin depender de conexión BLE al Tripper Pod)
  /// para usuarios con acceso a [FeatureKey.gpsTripTracking].
  ///
  /// Reutiliza exactamente la misma lógica de filtros anti-ruido, checkpoints y
  /// `foregroundNotificationConfig`. Si ya existe un tramo en curso, lo mantiene sin duplicarlo.
  Future<bool> startManualTrip({bool allowCockpitFreeQuota = false}) async {
    if (_isDisposed || (!hasTrackingAccess && !allowCockpitFreeQuota)) {
      return false;
    }

    if (_isRecording) {
      _isManualTrip = true;
      if (_inGracePeriod) {
        _resumeFromGracePeriod();
      } else {
        notifyListeners();
      }
      return true;
    }

    return _startNewTrip(
      isManual: true,
      allowCockpitFreeQuota: allowCockpitFreeQuota,
    );
  }

  /// Finaliza y persiste inmediatamente el tramo activo (manual o automático),
  /// cancelando cualquier ventana de gracia pendiente y liberando el stream GPS.
  ///
  /// Antes de cerrar, intenta capturar un punto GPS de cierre si el stream no
  /// recibió muestras recientes (común en modo `Solo Tripper` con pantalla apagada).
  Future<TripSession?> stopManualTrip() async {
    if (_isDisposed || _finalizingTrip || (!_isRecording && !_inGracePeriod)) {
      if (!_isDisposed && !_finalizingTrip) {
        _recordFinalizeOutcome(
          '[DESCARTADO] motivo=sin_tramo_activo al pulsar Finalizar viaje',
        );
      }
      return null;
    }

    if (_isRecording &&
        !_inGracePeriod &&
        _locationProvider is TripCurrentPositionProvider) {
      await _captureClosingFixIfNeeded();
    }

    return _finalizeActiveTrip();
  }

  /// Actualiza los detalles editables de un viaje guardado conservando su [id]:
  /// título, notas, distancia en km y paradas (`routeStops`).
  ///
  /// Al editar [distanceKm] conserva la duración real registrada, recalcula la
  /// velocidad promedio estimada, limpia `incompleteGps` si `distanceKm > 0`
  /// y dispara `SyncService.instance.scheduleAutoSync()`.
  Future<TripSession?> updateSessionDetails(
    String id, {
    String? title,
    String? notes,
    double? distanceKm,
    List<String>? routeStops,
  }) async {
    if (_isDisposed) return null;
    TripSession? existing;
    for (final s in _sessions) {
      if (s.id == id) {
        existing = s;
        break;
      }
    }
    if (existing == null) return null;

    final cleanTitle = title?.trim();
    final cleanNotes = notes?.trim();
    final double resolvedDistance =
        (distanceKm != null && distanceKm.isFinite && distanceKm >= 0)
        ? distanceKm
        : existing.distanceKm;
    final double resolvedAvgSpeed = distanceKm != null
        ? (existing.durationSeconds > 0
              ? resolvedDistance / (existing.durationSeconds / 3600.0)
              : 0.0)
        : existing.estimatedAvgSpeedKmh;
    final bool resolvedIncompleteGps =
        (distanceKm != null && resolvedDistance > 0)
        ? false
        : existing.incompleteGps;
    final List<String> resolvedStops = routeStops != null
        ? TripSession.sanitizeRouteStops(routeStops)
        : existing.routeStops;

    final updated = existing.copyWith(
      title: (cleanTitle != null && cleanTitle.isNotEmpty) ? cleanTitle : null,
      clearTitle: title != null && (cleanTitle == null || cleanTitle.isEmpty),
      notes: (cleanNotes != null && cleanNotes.isNotEmpty) ? cleanNotes : null,
      clearNotes: notes != null && (cleanNotes == null || cleanNotes.isEmpty),
      distanceKm: resolvedDistance,
      estimatedAvgSpeedKmh: resolvedAvgSpeed.isFinite ? resolvedAvgSpeed : 0.0,
      incompleteGps: resolvedIncompleteGps,
      routeStops: resolvedStops,
      updatedAt: _clock().toUtc(),
    );

    await _repository.save(updated);
    if (_isDisposed) return updated;
    _sessions = await _repository.loadAll();
    if (!_isDisposed) notifyListeners();
    SyncService.instance.scheduleAutoSync();
    return updated;
  }

  /// Fusiona un viaje recibido desde la nube (`GET /api/sync/pull`) sin sobrescribir
  /// ni borrar viajes locales más recientes o pendientes de subir.
  ///
  /// Retorna `true` si el viaje fue insertado o actualizado localmente.
  Future<bool> mergeRemoteSession(TripSession remote) async {
    if (_isDisposed || remote.id.trim().isEmpty) return false;

    TripSession? existing;
    for (final s in _sessions) {
      if (s.id == remote.id) {
        existing = s;
        break;
      }
    }

    if (existing == null) {
      await _repository.save(remote);
      return true;
    }

    final localStamp = (existing.updatedAt ?? existing.endedAt ?? existing.startedAt)
        .toUtc();
    final remoteStamp = (remote.updatedAt ?? remote.endedAt ?? remote.startedAt)
        .toUtc();

    final isRemoteStrictlyNewer = remoteStamp.isAfter(localStamp);
    final fillsMissingMetadata =
        ((existing.title == null || existing.title!.trim().isEmpty) &&
            remote.title != null &&
            remote.title!.trim().isNotEmpty) ||
        ((existing.notes == null || existing.notes!.trim().isEmpty) &&
            remote.notes != null &&
            remote.notes!.trim().isNotEmpty) ||
        (existing.navigationApp == TripSession.navAppNone &&
            remote.navigationApp != TripSession.navAppNone) ||
        (existing.routeStops.isEmpty && remote.routeStops.isNotEmpty);

    if (!isRemoteStrictlyNewer && !fillsMissingMetadata) {
      return false;
    }

    final mergedNavApp = isRemoteStrictlyNewer
        ? (remote.navigationApp != TripSession.navAppNone
              ? remote.navigationApp
              : existing.navigationApp)
        : (existing.navigationApp != TripSession.navAppNone
              ? existing.navigationApp
              : remote.navigationApp);
    final mergedStops = isRemoteStrictlyNewer
        ? (remote.routeStops.isNotEmpty
              ? remote.routeStops
              : existing.routeStops)
        : (existing.routeStops.isNotEmpty
              ? existing.routeStops
              : remote.routeStops);

    final merged = isRemoteStrictlyNewer
        ? existing.copyWith(
            startedAt: remote.startedAt,
            endedAt: remote.endedAt ?? existing.endedAt,
            distanceKm: remote.distanceKm > 0
                ? remote.distanceKm
                : existing.distanceKm,
            durationSeconds: remote.durationSeconds > 0
                ? remote.durationSeconds
                : existing.durationSeconds,
            mode: remote.mode,
            hadExternalNavigation: remote.hadExternalNavigation,
            pointCount: remote.pointCount > 0
                ? remote.pointCount
                : existing.pointCount,
            estimatedAvgSpeedKmh: remote.estimatedAvgSpeedKmh > 0
                ? remote.estimatedAvgSpeedKmh
                : existing.estimatedAvgSpeedKmh,
            odometerStartKm: remote.odometerStartKm ?? existing.odometerStartKm,
            odometerEndKm: remote.odometerEndKm ?? existing.odometerEndKm,
            title: remote.title,
            clearTitle: remote.title == null || remote.title!.trim().isEmpty,
            notes: remote.notes,
            clearNotes: remote.notes == null || remote.notes!.trim().isEmpty,
            motorcycleId: remote.motorcycleId ?? existing.motorcycleId,
            motorcycleName: remote.motorcycleName ?? existing.motorcycleName,
            incompleteGps: remote.distanceKm > 0
                ? false
                : (remote.incompleteGps || existing.incompleteGps),
            navigationApp: mergedNavApp,
            routeStops: mergedStops,
            updatedAt: remoteStamp,
          )
        : existing.copyWith(
            title: (existing.title == null || existing.title!.trim().isEmpty)
                ? remote.title
                : existing.title,
            notes: (existing.notes == null || existing.notes!.trim().isEmpty)
                ? remote.notes
                : existing.notes,
            navigationApp: mergedNavApp,
            routeStops: mergedStops,
          );

    await _repository.save(merged);
    return true;
  }

  /// Elimina un tramo guardado por [id].
  Future<void> deleteSession(String id) async {
    if (_isDisposed) return;
    await _repository.delete(id);
    _sessions = await _repository.loadAll();
    if (!_isDisposed) notifyListeners();
    SyncService.instance.scheduleAutoSync();
  }

  /// Registra la aplicación de navegación activa (`google_maps`, `waze`, `internal_map`)
  /// de forma persistente para toda la sesión: nunca se sobrescribe a `none` aunque el
  /// usuario cancele la ruta antes de llegar al destino.
  void notifyNavigationApp(String rawApp, {String? destinationLabel}) {
    if (_isDisposed || !_isRecording) return;
    final normalized = TripSession.normalizeNavigationApp(rawApp);
    if (normalized == TripSession.navAppNone) return;

    var changed = false;
    final cleanDest = destinationLabel?.trim();
    if (cleanDest != null && cleanDest.isNotEmpty) {
      _capturedDestinationLabel = cleanDest;
    }

    final isExternalApp =
        normalized == TripSession.navAppGoogleMaps ||
        normalized == TripSession.navAppWaze;
    if (isExternalApp) {
      if (_activeNavigationApp != normalized) {
        _activeNavigationApp = normalized;
        changed = true;
      }
      if (!_hadExternalNavigation ||
          _activeMode != TripRecordingMode.guidedBridge) {
        _hadExternalNavigation = true;
        _activeMode = TripRecordingMode.guidedBridge;
        changed = true;
      }
    } else if (normalized == TripSession.navAppInternalMap) {
      if (_activeNavigationApp == TripSession.navAppNone) {
        _activeNavigationApp = TripSession.navAppInternalMap;
        changed = true;
      }
      if (_activeMode == TripRecordingMode.freeRide) {
        _activeMode = TripRecordingMode.internalNav;
        changed = true;
      }
    }

    if (changed) {
      if (_lastCheckpointAt != null &&
          _accumulatedMeters >= minPersistableDistanceMeters) {
        unawaited(_persistCheckpoint());
      }
      notifyListeners();
    }
  }

  /// Promueve el tramo activo a modo [TripRecordingMode.guidedBridge] cuando
  /// se detecta navegación externa activa (Waze/Google Maps), sin reiniciar los km.
  void notifyExternalNavigationActive({
    String? navigationApp,
    String? destinationLabel,
  }) {
    if (_isDisposed || !_isRecording) return;
    final resolvedApp = TripSession.normalizeNavigationApp(
      navigationApp ?? _currentNavigationAppProvider?.call(),
    );
    final resolvedDest =
        destinationLabel ?? _activeDestinationLabelProvider?.call();
    if (resolvedApp == TripSession.navAppGoogleMaps ||
        resolvedApp == TripSession.navAppWaze) {
      notifyNavigationApp(resolvedApp, destinationLabel: resolvedDest);
      return;
    }

    final cleanDest = resolvedDest?.trim();
    if (cleanDest != null && cleanDest.isNotEmpty) {
      _capturedDestinationLabel = cleanDest;
    }
    final changed =
        !_hadExternalNavigation || _activeMode != TripRecordingMode.guidedBridge;
    _hadExternalNavigation = true;
    _activeMode = TripRecordingMode.guidedBridge;
    if (changed) {
      if (_lastCheckpointAt != null &&
          _accumulatedMeters >= minPersistableDistanceMeters) {
        unawaited(_persistCheckpoint());
      }
      notifyListeners();
    }
  }

  /// Marca el tramo activo como navegación interna de Estela si aún estaba en `freeRide`.
  void notifyInternalNavigationActive({String? destinationLabel}) {
    if (_isDisposed || !_isRecording) return;
    notifyNavigationApp(
      TripSession.navAppInternalMap,
      destinationLabel:
          destinationLabel ?? _activeDestinationLabelProvider?.call(),
    );
  }

  void _onEntitlementChanged() {
    if (_isDisposed) return;

    if (!hasTrackingAccess) {
      // Si se revoca el acceso (ej. expiró Trial), detener GPS de inmediato sin consumo residual.
      if (_isRecording || _inGracePeriod) {
        unawaited(_finalizeActiveTrip());
      } else {
        notifyListeners();
      }
      return;
    }

    // Si acaba de habilitarse Trial/Pro y ya había un enlace BLE operativo, iniciar tramo.
    final bleReady = isTripperConnected;
    if (bleReady && !_isRecording && !_startingTrip) {
      _lastKnownBleReady = true;
      unawaited(_startNewTrip());
    } else {
      notifyListeners();
    }
  }

  void _onBleStateChanged(TripperConnectionState state) {
    if (_isDisposed) return;

    if (state.isReadyForNavigation) {
      final wasBleReady = _lastKnownBleReady;
      _lastKnownBleReady = true;
      if (!hasTrackingAccess) {
        if (!wasBleReady) notifyListeners();
        return;
      }

      if (_inGracePeriod) {
        _resumeFromGracePeriod();
        return;
      }

      if (_isRecording) {
        if (_isExternalNavigationActiveProvider?.call() ?? false) {
          notifyExternalNavigationActive();
        }
        if (!wasBleReady) notifyListeners();
        return;
      }

      unawaited(_startNewTrip());
      return;
    }

    if (state == TripperConnectionState.disconnected ||
        state == TripperConnectionState.idle ||
        state == TripperConnectionState.bluetoothDisabled ||
        state == TripperConnectionState.error) {
      final wasBleReady = _lastKnownBleReady;
      _lastKnownBleReady = false;
      // Si el usuario inició el tramo manualmente, conserva el control hasta pulsar "Finalizar tramo".
      if (_isRecording && !_inGracePeriod && !_isManualTrip) {
        _enterGracePeriod();
      } else if (wasBleReady) {
        notifyListeners();
      }
    }
  }

  Future<bool> _startNewTrip({
    bool isManual = false,
    bool allowCockpitFreeQuota = false,
  }) async {
    final canTrack = hasTrackingAccess || (isManual && allowCockpitFreeQuota);
    if (_isDisposed || _startingTrip || _isRecording || !canTrack) {
      return false;
    }

    _startingTrip = true;
    try {
      final hasLocation = await _locationProvider.hasLocationAccess();
      final stillAllowed =
          hasTrackingAccess || (isManual && allowCockpitFreeQuota);
      if (_isDisposed ||
          !stillAllowed ||
          (!isManual && !_lastKnownBleReady)) {
        return false;
      }
      if (!hasLocation) {
        _statusMessage =
            'GPS apagado o permiso de ubicación pendiente para registrar tramos.';
        notifyListeners();
        return false;
      }

      final now = _clock();
      final extActive = _isExternalNavigationActiveProvider?.call() ?? false;
      final intActive = _isInternalNavigationActiveProvider?.call() ?? false;
      final detectedNavApp = TripSession.normalizeNavigationApp(
        _currentNavigationAppProvider?.call(),
      );
      final initialNavApp = detectedNavApp != TripSession.navAppNone
          ? detectedNavApp
          : (intActive
                ? TripSession.navAppInternalMap
                : TripSession.navAppNone);
      final isExternalNavApp =
          initialNavApp == TripSession.navAppGoogleMaps ||
          initialNavApp == TripSession.navAppWaze;

      _isRecording = true;
      _inGracePeriod = false;
      _isManualTrip = isManual;
      _graceStartedAt = null;
      _activeTripId = 'trip_${now.millisecondsSinceEpoch}';
      _activeTripStartedAt = now;
      _accumulatedMeters = 0.0;
      _pointCount = 0;
      _firstValidSample = null;
      _lastValidSample = null;
      _hadExternalNavigation = extActive || isExternalNavApp;
      _activeNavigationApp = initialNavApp;
      final initialDest = _activeDestinationLabelProvider?.call()?.trim();
      _capturedDestinationLabel =
          (initialDest != null && initialDest.isNotEmpty) ? initialDest : null;
      final activeMoto = _activeMotorcycleProvider?.call();
      _activeMotorcycleId = activeMoto?.id;
      _activeMotorcycleName = activeMoto?.name;
      _activeMode = (extActive || isExternalNavApp)
          ? TripRecordingMode.guidedBridge
          : (intActive
                ? TripRecordingMode.internalNav
                : TripRecordingMode.freeRide);

      _lastCheckpointMeters = 0.0;
      _lastCheckpointAt = null;
      _receivedPointCount = 0;
      _acceptedPointCount = 0;
      _discardedByAccuracyCount = 0;
      _discardedBySpeedCount = 0;
      _discardedByMinMoveCount = 0;
      _streamRecoveryCount = 0;
      _watchdogSnapshotCount = 0;
      _watchdogPollInFlight = false;
      _consecutiveSpeedRejects = 0;
      _lastSampleReceivedAt = now;
      _lastAccuracyMeters = null;
      _currentSpeedKmh = 0.0;
      _lastBearingDegrees = null;
      _motionState = TripMotionState.paused;
      _statusMessage = 'Escuchando GPS (filtro $defaultDistanceFilterMeters m)';

      _logDiagnostic(
        'Inicio tramo $_activeTripId (modo=${_activeMode.wireValue}, manual=$isManual, filter=${defaultDistanceFilterMeters}m)',
      );
      _subscribeLocationStream();
      unawaited(_captureInitialAnchorFix());
      notifyListeners();
      return true;
    } catch (e) {
      _statusMessage = 'Error al iniciar captura GPS: $e';
      if (!_isDisposed) notifyListeners();
      return false;
    } finally {
      _startingTrip = false;
    }
  }

  void _resumeFromGracePeriod() {
    _graceTimer?.cancel();
    _graceTimer = null;
    _inGracePeriod = false;
    _graceStartedAt = null;
    _statusMessage = 'Reanudado tras reconexión BLE';

    if (_isExternalNavigationActiveProvider?.call() ?? false) {
      _hadExternalNavigation = true;
      _activeMode = TripRecordingMode.guidedBridge;
    }

    _subscribeLocationStream();
    notifyListeners();
  }

  void _enterGracePeriod() {
    _inGracePeriod = true;
    _graceStartedAt = _clock();
    _currentSpeedKmh = 0.0;
    _motionState = TripMotionState.paused;
    _statusMessage = 'En pausa (esperando reconexión BLE)';
    _stopStreamWatchdog();
    _positionSubscription?.cancel();
    _positionSubscription = null;

    // Persistencia defensiva inmediata al desconectar BLE para evitar pérdida
    // si Android detiene el proceso durante la ventana de gracia de 2 min.
    if (_accumulatedMeters >= minPersistableDistanceMeters) {
      unawaited(_persistCheckpoint(endedAt: _graceStartedAt));
    }

    _graceTimer?.cancel();
    _graceTimer = Timer(_graceDuration, () {
      unawaited(_finalizeActiveTrip());
    });
    notifyListeners();
  }

  void _subscribeLocationStream() {
    _recoveryRetryTimer?.cancel();
    _recoveryRetryTimer = null;
    _positionSubscription?.cancel();
    _lastSampleReceivedAt = _clock();
    _startStreamWatchdog();
    _positionSubscription = _locationProvider
        .getPositionStream(distanceFilterMeters: defaultDistanceFilterMeters)
        .listen(
          _onLocationSample,
          onError: (Object error) {
            if (_isDisposed || !_isRecording || _inGracePeriod) return;
            _statusMessage = 'Error en stream GPS · reintentando...';
            _logDiagnostic('Error en stream GPS: $error -> programando re-suscripción');
            _scheduleStreamRecovery(reason: 'error');
            notifyListeners();
          },
          onDone: () {
            if (_isDisposed || !_isRecording || _inGracePeriod) return;
            _statusMessage = 'Stream GPS cerrado · re-suscribiendo...';
            _logDiagnostic('Stream GPS cerrado inesperadamente -> programando re-suscripción');
            _scheduleStreamRecovery(reason: 'done');
            notifyListeners();
          },
          cancelOnError: false,
        );
  }

  void _startStreamWatchdog() {
    _watchdogTimer?.cancel();
    if (_watchdogInterval <= Duration.zero) return;
    _watchdogTimer = Timer.periodic(_watchdogInterval, (_) {
      if (_isDisposed || !_isRecording || _inGracePeriod) return;
      final lastAt = _lastSampleReceivedAt;
      if (lastAt == null) return;
      final silence = _clock().difference(lastAt);
      if (silence >= _streamStallThreshold) {
        _streamRecoveryCount += 1;
        _statusMessage =
            'Sin señal GPS (${silence.inSeconds}s) · despertando GNSS...';
        _logDiagnostic(
          'Watchdog detectó silencio GPS de ${silence.inSeconds}s (recup #$_streamRecoveryCount) -> polling GNSS + re-suscribiendo',
        );
        _subscribeLocationStream();
        unawaited(_pollWatchdogSnapshot());
        notifyListeners();
      }
    });
  }

  /// Polling activo de respaldo disparado por el watchdog cuando el stream GPS
  /// queda silenciado (ej. pantalla apagada en Samsung/Android Doze).
  /// Fuerza al chip GNSS a entregar un fix real actual e ignora caché obsoleta.
  Future<void> _pollWatchdogSnapshot() async {
    if (_isDisposed || !_isRecording || _inGracePeriod || _watchdogPollInFlight) {
      return;
    }
    final provider = _locationProvider;
    if (provider is! TripCurrentPositionProvider) return;

    _watchdogPollInFlight = true;
    try {
      final fix = await provider.getCurrentPositionSnapshot(
        timeLimit: const Duration(seconds: 6),
      );
      if (_isDisposed || !_isRecording || _inGracePeriod || fix == null) {
        return;
      }

      // Evitar procesar una lectura vieja de getLastKnownPosition() anterior al último punto válido
      final prev = _lastValidSample;
      if (prev != null && !fix.timestamp.isAfter(prev.timestamp)) {
        return;
      }

      final beforeAccepted = _acceptedPointCount;
      _onLocationSample(fix);
      if (_acceptedPointCount > beforeAccepted) {
        _watchdogSnapshotCount += 1;
        _logDiagnostic(
          'Watchdog rescató punto GNSS puntual (#$_watchdogSnapshotCount, acc=${fix.accuracyMeters.toStringAsFixed(0)}m, dist=${activeDistanceKm.toStringAsFixed(2)}km)',
        );
      }
    } catch (e) {
      _logDiagnostic('Watchdog polling GNSS sin fix disponible: $e');
    } finally {
      _watchdogPollInFlight = false;
    }
  }

  void _stopStreamWatchdog() {
    _watchdogTimer?.cancel();
    _watchdogTimer = null;
    _recoveryRetryTimer?.cancel();
    _recoveryRetryTimer = null;
  }

  void _scheduleStreamRecovery({required String reason}) {
    if (_isDisposed || !_isRecording || _inGracePeriod) return;
    if (_recoveryRetryTimer?.isActive ?? false) return;
    _recoveryRetryTimer = Timer(_streamRecoveryRetryDelay, () {
      if (_isDisposed || !_isRecording || _inGracePeriod) return;
      _streamRecoveryCount += 1;
      _logDiagnostic(
        'Ejecutando recuperación de stream GPS (motivo=$reason, recup #$_streamRecoveryCount)',
      );
      _subscribeLocationStream();
      notifyListeners();
    });
  }

  void _logDiagnostic(String message) {
    final ts = _clock().toIso8601String();
    final line = '[$ts] $message';
    _diagnosticEvents.add(line);
    if (_diagnosticEvents.length > _maxDiagnosticEvents) {
      _diagnosticEvents.removeAt(0);
    }
    debugPrint('[TripTracker] $message');
  }

  void _recordFinalizeOutcome(String outcome) {
    _lastFinalizeOutcome = outcome;
    _logDiagnostic(outcome);
  }

  Future<void> _captureInitialAnchorFix() async {
    if (_isDisposed || !_isRecording || _inGracePeriod) return;
    if (_lastValidSample != null) return;
    final provider = _locationProvider;
    if (provider is! TripCurrentPositionProvider) return;
    try {
      final fix = await provider.getCurrentPositionSnapshot(
        timeLimit: const Duration(seconds: 4),
      );
      if (fix != null && _isRecording && !_inGracePeriod && _lastValidSample == null) {
        _onLocationSample(fix);
      }
    } catch (_) {}
  }

  Future<void> _captureClosingFixIfNeeded() async {
    if (_isDisposed || !_isRecording || _inGracePeriod) return;
    final provider = _locationProvider;
    if (provider is! TripCurrentPositionProvider) return;

    final lastAt = _lastSampleReceivedAt;
    final staleStream =
        lastAt == null || _clock().difference(lastAt).inSeconds >= 4;
    final needsClosingFix =
        _accumulatedMeters < minPersistableDistanceMeters || staleStream;
    if (!needsClosingFix) return;

    try {
      final fix = await provider.getCurrentPositionSnapshot(
        timeLimit: const Duration(seconds: 4),
      );
      if (fix != null && _isRecording && !_inGracePeriod) {
        _onLocationSample(fix, isClosingFix: true);
      }
    } catch (e) {
      _logDiagnostic('Fix GPS de cierre no disponible: $e');
    }
  }

  void _onLocationSample(
    TripLocationSample sample, {
    bool isClosingFix = false,
  }) {
    if (_isDisposed || !_isRecording || _inGracePeriod) return;

    _receivedPointCount += 1;
    _lastSampleReceivedAt = _clock();
    if (sample.accuracyMeters.isFinite && sample.accuracyMeters >= 0.0) {
      _lastAccuracyMeters = sample.accuracyMeters;
    }

    // Validar coordenadas finitas en rango geográfico
    if (!sample.latitude.isFinite ||
        !sample.longitude.isFinite ||
        sample.latitude < -90.0 ||
        sample.latitude > 90.0 ||
        sample.longitude < -180.0 ||
        sample.longitude > 180.0) {
      notifyListeners();
      return;
    }

    // Filtro 1: descartar muestras con baja precisión (> 65 m; hasta 100 m en fix de cierre)
    final effectiveMaxAccuracy = isClosingFix ? 100.0 : maxAccuracyMeters;
    if (!sample.accuracyMeters.isFinite ||
        sample.accuracyMeters > effectiveMaxAccuracy) {
      _discardedByAccuracyCount += 1;
      notifyListeners();
      return;
    }

    final prev = _lastValidSample;
    if (prev == null) {
      _firstValidSample = sample;
      _lastValidSample = sample;
      _pointCount = 1;
      _acceptedPointCount += 1;
      _consecutiveSpeedRejects = 0;
      _statusMessage = null;
      notifyListeners();
      return;
    }

    final deltaMeters = Coordinates(
      prev.latitude,
      prev.longitude,
    ).distanceTo(Coordinates(sample.latitude, sample.longitude));

    // Filtro 2: descartar micro-ruido estacionario (< 10 m)
    if (deltaMeters < minMovementMeters) {
      _discardedByMinMoveCount += 1;
      _consecutiveSpeedRejects = 0;
      _currentSpeedKmh = 0.0;
      _motionState = TripMotionState.paused;
      notifyListeners();
      return;
    }

    // Filtro 3: descartar saltos imposibles (> 160 km/h o marca temporal no creciente)
    final dtSeconds =
        sample.timestamp.difference(prev.timestamp).inMilliseconds / 1000.0;
    if (dtSeconds <= 0.0) {
      _discardedBySpeedCount += 1;
      notifyListeners();
      return;
    }
    final speedKmh = (deltaMeters / dtSeconds) * 3.6;
    if (speedKmh > maxPlausibleSpeedKmh) {
      _discardedBySpeedCount += 1;
      // Si el punto ancla previo fue un salto en frío y llegan 3 muestras
      // consecutivas de alta precisión rechazadas por velocidad, re-anclar
      // sin sumar la distancia del salto para no congelar el resto del viaje.
      if (sample.accuracyMeters <= reanchorMaxAccuracyMeters) {
        _consecutiveSpeedRejects += 1;
        if (_consecutiveSpeedRejects >= consecutiveSpeedRejectsToReanchor) {
          _lastValidSample = sample;
          _consecutiveSpeedRejects = 0;
          _logDiagnostic(
            'Re-anclaje GPS tras $consecutiveSpeedRejectsToReanchor rechazos consecutivos por velocidad (acc=${sample.accuracyMeters.toStringAsFixed(0)}m)',
          );
        }
      }
      notifyListeners();
      return;
    }

    _consecutiveSpeedRejects = 0;
    _accumulatedMeters += deltaMeters;
    _currentSpeedKmh = speedKmh;

    final newBearing = Coordinates(
      prev.latitude,
      prev.longitude,
    ).bearingTo(Coordinates(sample.latitude, sample.longitude));

    if (speedKmh < minHeadingMotionSpeedKmh) {
      _motionState = TripMotionState.paused;
    } else if (_lastBearingDegrees != null) {
      final headingDelta =
          ((newBearing - _lastBearingDegrees! + 540.0) % 360.0) - 180.0;
      if (headingDelta >= turningHeadingThresholdDegrees) {
        _motionState = TripMotionState.turningRight;
      } else if (headingDelta <= -turningHeadingThresholdDegrees) {
        _motionState = TripMotionState.turningLeft;
      } else {
        _motionState = TripMotionState.straight;
      }
    } else {
      _motionState = TripMotionState.straight;
    }
    _lastBearingDegrees = newBearing;

    _lastValidSample = sample;
    _pointCount += 1;
    _acceptedPointCount += 1;
    _statusMessage = null;

    // Checkpoint defensivo periódico (cada 250 m o cada 15 s con puntos válidos)
    if (_accumulatedMeters >= minPersistableDistanceMeters) {
      final deltaSinceCheckpoint = _accumulatedMeters - _lastCheckpointMeters;
      final elapsedSinceCheckpoint = _lastCheckpointAt != null
          ? sample.timestamp.difference(_lastCheckpointAt!)
          : checkpointInterval;
      if (_lastCheckpointAt == null ||
          deltaSinceCheckpoint >= checkpointDistanceStepMeters ||
          elapsedSinceCheckpoint >= checkpointInterval) {
        unawaited(_persistCheckpoint(endedAt: sample.timestamp));
      }
    }

    notifyListeners();
  }

  TripSession? _buildSessionSnapshot({
    required String? id,
    required DateTime? startedAt,
    required DateTime endedAt,
    required double totalMeters,
    required int pointCount,
    required TripRecordingMode mode,
    required bool hadExternalNav,
    String navigationApp = TripSession.navAppNone,
    List<String> routeStops = const [],
    String? motorcycleId,
    String? motorcycleName,
    bool allowIncompleteGps = false,
  }) {
    if (id == null || startedAt == null) {
      return null;
    }

    final rawDurationSec = math.max(0, endedAt.difference(startedAt).inSeconds);
    final hasEnoughDistance = totalMeters >= minPersistableDistanceMeters;
    final isIncompleteLongTrip =
        !hasEnoughDistance &&
        allowIncompleteGps &&
        rawDurationSec >= minIncompleteGpsPersistSeconds;

    if (!hasEnoughDistance && !isIncompleteLongTrip) {
      return null;
    }

    final distanceKm = hasEnoughDistance ? (totalMeters / 1000.0) : 0.0;
    final durationSeconds = math.max(1, rawDurationSec);
    final avgSpeedKmh = hasEnoughDistance
        ? (distanceKm / (durationSeconds / 3600.0))
        : 0.0;

    return TripSession(
      id: id,
      startedAt: startedAt,
      endedAt: endedAt,
      distanceKm: distanceKm,
      durationSeconds: durationSeconds,
      mode: mode,
      hadExternalNavigation: hadExternalNav,
      pointCount: pointCount,
      estimatedAvgSpeedKmh: avgSpeedKmh.isFinite ? avgSpeedKmh : 0.0,
      motorcycleId: motorcycleId,
      motorcycleName: motorcycleName,
      receivedPointCount: _receivedPointCount,
      discardedByAccuracyCount: _discardedByAccuracyCount,
      discardedBySpeedCount: _discardedBySpeedCount,
      discardedByMinMoveCount: _discardedByMinMoveCount,
      streamRecoveryCount: _streamRecoveryCount,
      incompleteGps: isIncompleteLongTrip,
      navigationApp: navigationApp,
      routeStops: routeStops,
      updatedAt: endedAt.toUtc(),
    );
  }

  Future<void> _persistCheckpoint({DateTime? endedAt}) async {
    if (_isDisposed || !_isRecording) return;
    if (_checkpointInFlight) {
      _checkpointPending = true;
      _pendingCheckpointEndedAt = endedAt;
      return;
    }

    final effectiveEnd = endedAt ?? _clock();
    final session = _buildSessionSnapshot(
      id: _activeTripId,
      startedAt: _activeTripStartedAt,
      endedAt: effectiveEnd,
      totalMeters: _accumulatedMeters,
      pointCount: _pointCount,
      mode: _activeMode,
      hadExternalNav: _hadExternalNavigation,
      navigationApp: _activeNavigationApp,
      motorcycleId: _activeMotorcycleId,
      motorcycleName: _activeMotorcycleName,
    );
    if (session == null) return;

    _checkpointInFlight = true;
    try {
      await _repository.save(session);
      if (_isDisposed) return;
      _lastCheckpointMeters = _accumulatedMeters;
      _lastCheckpointAt = effectiveEnd;
      _sessions = await _repository.loadAll();
      if (!_isDisposed) {
        notifyListeners();
      }
    } catch (_) {
      // No interrumpir la captura GPS si falla un checkpoint intermedio
    } finally {
      _checkpointInFlight = false;
      if (_checkpointPending && !_isDisposed && _isRecording) {
        _checkpointPending = false;
        final nextEnd = _pendingCheckpointEndedAt;
        _pendingCheckpointEndedAt = null;
        unawaited(_persistCheckpoint(endedAt: nextEnd));
      }
    }
  }

  Future<TripSession?> _finalizeActiveTrip() async {
    if (_finalizingTrip) return null;
    _finalizingTrip = true;
    try {
      _graceTimer?.cancel();
      _graceTimer = null;
      _stopStreamWatchdog();
      final sub = _positionSubscription;
      _positionSubscription = null;

      final id = _activeTripId;
      final startedAt = _activeTripStartedAt;
      final endedAt = _graceStartedAt ?? _clock();
      final totalMeters = _accumulatedMeters;
      final pointCount = _pointCount;
      final mode = _activeMode;
      final hadExternalNav = _hadExternalNavigation;
      final navigationApp = _activeNavigationApp;
      final capturedDestLabel = _capturedDestinationLabel;
      final firstSample = _firstValidSample;
      final lastSample = _lastValidSample;
      final motoId = _activeMotorcycleId;
      final motoName = _activeMotorcycleName;
      final received = _receivedPointCount;
      final discAcc = _discardedByAccuracyCount;
      final discSpeed = _discardedBySpeedCount;
      final discMove = _discardedByMinMoveCount;
      final recup = _streamRecoveryCount;

      _isRecording = false;
      _inGracePeriod = false;
      _isManualTrip = false;
      _graceStartedAt = null;
      _activeTripId = null;
      _activeTripStartedAt = null;
      _accumulatedMeters = 0.0;
      _pointCount = 0;
      _firstValidSample = null;
      _lastValidSample = null;
      _activeMode = TripRecordingMode.freeRide;
      _hadExternalNavigation = false;
      _activeNavigationApp = TripSession.navAppNone;
      _capturedDestinationLabel = null;
      _activeMotorcycleId = null;
      _activeMotorcycleName = null;
      _lastCheckpointMeters = 0.0;
      _lastCheckpointAt = null;
      _checkpointPending = false;
      _pendingCheckpointEndedAt = null;
      _consecutiveSpeedRejects = 0;
      _lastSampleReceivedAt = null;
      _currentSpeedKmh = 0.0;
      _lastBearingDegrees = null;
      _motionState = TripMotionState.paused;

      if (!_isDisposed) {
        notifyListeners();
      }

      if (sub != null) {
        unawaited(sub.cancel().catchError((_) {}));
      }

      final session = _buildSessionSnapshot(
        id: id,
        startedAt: startedAt,
        endedAt: endedAt,
        totalMeters: totalMeters,
        pointCount: pointCount,
        mode: mode,
        hadExternalNav: hadExternalNav,
        navigationApp: navigationApp,
        motorcycleId: motoId,
        motorcycleName: motoName,
        allowIncompleteGps: true,
      );

      // Descartar únicamente tramos cortos (< 5 min) sin segmento válido (< 50 m)
      if (session == null) {
        final durSec = startedAt != null
            ? math.max(0, endedAt.difference(startedAt).inSeconds)
            : 0;
        final String reason;
        if (id == null || startedAt == null) {
          reason = 'sin_sesion_activa';
        } else if (received == 0) {
          reason = 'sin_puntos_gps (0 muestras recibidas)';
        } else if (pointCount <= 1) {
          reason =
              'sin_segmento_valido (aceptados=$pointCount, rec=$received, descPrec=$discAcc, descVel=$discSpeed, descMov=$discMove)';
        } else {
          reason =
              'distancia_menor_umbral (${totalMeters.toStringAsFixed(0)}m < ${minPersistableDistanceMeters.toStringAsFixed(0)}m)';
        }
        _statusMessage = 'Viaje no guardado: $reason';
        _recordFinalizeOutcome(
          '[DESCARTADO] id=${id ?? "null"} | modo=${mode.wireValue} | dur=${durSec}s | '
          'dist=${totalMeters.toStringAsFixed(0)}m | motivo=$reason | '
          'rec=$received ok=$pointCount desc(prec=$discAcc, vel=$discSpeed, mov=$discMove) recup=$recup',
        );
        if (!_isDisposed) notifyListeners();
        return null;
      }

      try {
        await _repository.save(session);
      } catch (e) {
        _statusMessage = 'Error guardando viaje en BD local: $e';
        _recordFinalizeOutcome(
          '[DESCARTADO] id=${session.id} | modo=${mode.wireValue} | '
          'dist=${session.distanceKm.toStringAsFixed(2)}km | motivo=error_persistencia ($e)',
        );
        if (!_isDisposed) notifyListeners();
        return null;
      }

      if (_isDisposed) return session;

      _sessions = await _repository.loadAll();
      _statusMessage = session.incompleteGps
          ? 'Viaje guardado con GPS incompleto (0.00 km · puedes editar los km manualmente).'
          : null;
      final tag = session.incompleteGps ? '[GUARDADO][GPS_INCOMPLETO]' : '[GUARDADO]';
      _recordFinalizeOutcome(
        '$tag id=${session.id} | modo=${mode.wireValue} | nav=$navigationApp | '
        'dist=${session.distanceKm.toStringAsFixed(2)}km | dur=${session.durationSeconds}s | '
        'pts=$pointCount | rec=$received desc(prec=$discAcc, vel=$discSpeed, mov=$discMove) recup=$recup',
      );
      if (!_isDisposed) {
        notifyListeners();
      }
      SyncService.instance.scheduleAutoSync();

      // Enriquecer paradas origen/destino en segundo plano sin bloquear el guardado offline
      if (_reverseGeocodeStopProvider != null &&
          (firstSample != null || capturedDestLabel != null)) {
        unawaited(
          _enrichSessionStopsAsync(
            sessionId: session.id,
            originSample: firstSample,
            destinationSample: lastSample,
            knownDestinationLabel: capturedDestLabel,
          ),
        );
      }
      return session;
    } finally {
      _finalizingTrip = false;
    }
  }

  /// Resuelve de forma asíncrona (no bloqueante) nombres cortos de origen y destino
  /// al finalizar un viaje, sin retrasar el guardado offline ni sobrescribir ediciones.
  Future<void> _enrichSessionStopsAsync({
    required String sessionId,
    required TripLocationSample? originSample,
    required TripLocationSample? destinationSample,
    String? knownDestinationLabel,
  }) async {
    final resolver = _reverseGeocodeStopProvider;
    if (_isDisposed || resolver == null) return;

    try {
      String? originName;
      if (originSample != null) {
        originName = (await resolver(
          originSample.latitude,
          originSample.longitude,
        ))?.trim();
      }

      String? destName = knownDestinationLabel?.trim();
      if ((destName == null || destName.isEmpty) &&
          destinationSample != null &&
          (originSample == null ||
              Coordinates(originSample.latitude, originSample.longitude)
                      .distanceTo(
                        Coordinates(
                          destinationSample.latitude,
                          destinationSample.longitude,
                        ),
                      ) >=
                  minPersistableDistanceMeters)) {
        destName = (await resolver(
          destinationSample.latitude,
          destinationSample.longitude,
        ))?.trim();
      }

      final stops = <String>[];
      if (originName != null && originName.isNotEmpty) {
        stops.add(originName);
      }
      if (destName != null &&
          destName.isNotEmpty &&
          (stops.isEmpty ||
              stops.last.toLowerCase() != destName.toLowerCase())) {
        stops.add(destName);
      }
      if (stops.length < 2 || _isDisposed) return;

      // Releer la sesión más reciente para no pisar ediciones manuales del usuario
      final latestAll = await _repository.loadAll();
      TripSession? current;
      for (final s in latestAll) {
        if (s.id == sessionId) {
          current = s;
          break;
        }
      }
      if (current == null || current.routeStops.isNotEmpty || _isDisposed) {
        return;
      }

      final enriched = current.copyWith(
        routeStops: stops,
        updatedAt: _clock().toUtc(),
      );
      await _repository.save(enriched);
      if (_isDisposed) return;
      _sessions = await _repository.loadAll();
      if (!_isDisposed) notifyListeners();
      SyncService.instance.scheduleAutoSync();
    } catch (_) {
      // Sin red o timeout: conservar el viaje intacto sin errores visibles
    }
  }

  @override
  void dispose() {
    if (_isDisposed) return;
    _isDisposed = true;
    _graceTimer?.cancel();
    _graceTimer = null;
    _stopStreamWatchdog();
    _positionSubscription?.cancel();
    _positionSubscription = null;
    _bleSubscription?.cancel();
    _bleSubscription = null;
    _externalNavSubscription?.cancel();
    _externalNavSubscription = null;
    _navigationAppSubscription?.cancel();
    _navigationAppSubscription = null;
    if (_initialized) {
      _entitlementService.removeListener(_onEntitlementChanged);
    }
    super.dispose();
  }
}
