import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';

import '../../../../domain/entities/coordinates.dart';
import '../../../entitlements/domain/entities/feature_key.dart';
import '../../../entitlements/domain/services/entitlement_service.dart';
import '../../../navigation/domain/entities/tripper_connection_state.dart';
import '../../../navigation/infrastructure/services/flutter_blue_plus_tripper_service.dart';
import '../../../navigation/infrastructure/services/internal_navigation_session_manager.dart';
import '../../../navigation/infrastructure/services/navigation_instruction_bridge.dart';
import '../../infrastructure/repositories/shared_preferences_trip_session_repository.dart';
import '../../infrastructure/services/geolocator_trip_location_provider.dart';
import '../entities/trip_session.dart';
import '../repositories/trip_session_repository.dart';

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

/// Proveedor desacoplado de ubicación orientado a bajo consumo para [TripDistanceTracker].
abstract class TripLocationProvider {
  /// Comprueba si el GPS está activo y existe permiso concedido sin abrir diálogos.
  Future<bool> hasLocationAccess();

  /// Stream de ubicación de bajo consumo (`LocationAccuracy.balanced`, `distanceFilter: 35`).
  Stream<TripLocationSample> getPositionStream({int distanceFilterMeters = 35});
}

/// Servicio de registro automático de tramos (`trip_sessions`) ligado al enlace BLE
/// con el Tripper Pod (`RE_DISP`) y controlado por [FeatureKey.gpsTripTracking].
///
/// Características clave:
/// - **Solo lectura sobre BLE y puente externo**: nunca altera el protocolo GATT ni las notificaciones.
/// - **Modo Solo Tripper (`freeRide`)** por defecto al conectarse a `RE_DISP`.
/// - **Promoción automática a `guidedBridge`** si se detecta navegación externa activa (Maps/Waze)
///   sin reiniciar los kilómetros acumulados.
/// - **Periodo de gracia de 2 minutos** tras desconexión BLE para unir breves cortes sin partir el tramo.
/// - **Filtros anti-ruido**: descarta `accuracy > 50 m`, saltos `> 160 km/h`, desplazamientos `< 15 m`
///   y tramos finales menores a `50 m` (`0.05 km`).
/// - **Cero consumo en plan Gratis**: nunca abre el stream GPS si `FeatureKey.gpsTripTracking` es `false`.
class TripDistanceTracker extends ChangeNotifier {
  static const Duration defaultGraceDuration = Duration(minutes: 2);
  static const int defaultDistanceFilterMeters = 35;
  static const double maxAccuracyMeters = 50.0;
  static const double maxPlausibleSpeedKmh = 160.0;
  static const double minMovementMeters = 15.0;
  static const double minPersistableDistanceMeters = 50.0;

  static TripDistanceTracker? _instance;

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
  final bool Function()? _isExternalNavigationActiveProvider;
  final bool Function()? _isInternalNavigationActiveProvider;
  final Duration _graceDuration;
  final DateTime Function() _clock;

  StreamSubscription<TripperConnectionState>? _bleSubscription;
  StreamSubscription<bool>? _externalNavSubscription;
  StreamSubscription<TripLocationSample>? _positionSubscription;
  Timer? _graceTimer;

  List<TripSession> _sessions = const [];
  bool _initialized = false;
  bool _isDisposed = false;
  bool _startingTrip = false;
  bool _lastKnownBleReady = false;

  // Estado del tramo en curso
  bool _isRecording = false;
  bool _inGracePeriod = false;
  DateTime? _graceStartedAt;
  String? _activeTripId;
  DateTime? _activeTripStartedAt;
  double _accumulatedMeters = 0.0;
  int _pointCount = 0;
  TripLocationSample? _lastValidSample;
  TripRecordingMode _activeMode = TripRecordingMode.freeRide;
  bool _hadExternalNavigation = false;

  TripDistanceTracker({
    required TripSessionRepository repository,
    required EntitlementService entitlementService,
    required TripLocationProvider locationProvider,
    Stream<TripperConnectionState>? bleStateStream,
    TripperConnectionState Function()? currentBleStateProvider,
    Stream<bool>? externalNavigationActiveStream,
    bool Function()? isExternalNavigationActiveProvider,
    bool Function()? isInternalNavigationActiveProvider,
    Duration graceDuration = defaultGraceDuration,
    DateTime Function()? clock,
  }) : _repository = repository,
       _entitlementService = entitlementService,
       _locationProvider = locationProvider,
       _bleStateStream = bleStateStream,
       _currentBleStateProvider = currentBleStateProvider,
       _externalNavigationActiveStream = externalNavigationActiveStream,
       _isExternalNavigationActiveProvider = isExternalNavigationActiveProvider,
       _isInternalNavigationActiveProvider = isInternalNavigationActiveProvider,
       _graceDuration = graceDuration,
       _clock = clock ?? DateTime.now;

  EntitlementService get entitlementService => _entitlementService;
  TripSessionRepository get repository => _repository;
  bool get isInitialized => _initialized;
  bool get hasTrackingAccess =>
      _entitlementService.hasAccess(FeatureKey.gpsTripTracking);

  bool get isRecording => _isRecording;
  bool get isInGracePeriod => _inGracePeriod;
  double get activeDistanceKm => _accumulatedMeters / 1000.0;
  double get activeDistanceMeters => _accumulatedMeters;
  TripRecordingMode get activeMode => _activeMode;
  bool get activeHadExternalNavigation => _hadExternalNavigation;
  int get activePointCount => _pointCount;
  DateTime? get activeTripStartedAt => _activeTripStartedAt;
  List<TripSession> get sessions => List<TripSession>.unmodifiable(_sessions);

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
    }

    _sessions = await _repository.loadAll();
    if (_isDisposed) return;

    final currentState = _currentBleStateProvider?.call();
    if (currentState != null) {
      _onBleStateChanged(currentState);
    }

    notifyListeners();
  }

  /// Recarga el historial desde el repositorio.
  Future<void> refresh() async {
    if (_isDisposed) return;
    _sessions = await _repository.loadAll();
    if (!_isDisposed) notifyListeners();
  }

  /// Elimina un tramo guardado por [id].
  Future<void> deleteSession(String id) async {
    if (_isDisposed) return;
    await _repository.delete(id);
    _sessions = await _repository.loadAll();
    if (!_isDisposed) notifyListeners();
  }

  /// Promueve el tramo activo a modo [TripRecordingMode.guidedBridge] cuando
  /// se detecta navegación externa activa (Waze/Google Maps), sin reiniciar los km.
  void notifyExternalNavigationActive() {
    if (_isDisposed || !_isRecording) return;
    final changed =
        !_hadExternalNavigation || _activeMode != TripRecordingMode.guidedBridge;
    _hadExternalNavigation = true;
    _activeMode = TripRecordingMode.guidedBridge;
    if (changed) {
      notifyListeners();
    }
  }

  /// Marca el tramo activo como navegación interna de Estela si aún estaba en `freeRide`.
  void notifyInternalNavigationActive() {
    if (_isDisposed || !_isRecording) return;
    if (_activeMode == TripRecordingMode.freeRide) {
      _activeMode = TripRecordingMode.internalNav;
      notifyListeners();
    }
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
    final bleReady =
        _currentBleStateProvider?.call().isReadyForNavigation ??
        _lastKnownBleReady;
    if (bleReady && !_isRecording && !_startingTrip) {
      unawaited(_startNewTrip());
    } else {
      notifyListeners();
    }
  }

  void _onBleStateChanged(TripperConnectionState state) {
    if (_isDisposed) return;

    if (state.isReadyForNavigation) {
      _lastKnownBleReady = true;
      if (!hasTrackingAccess) {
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
        return;
      }

      unawaited(_startNewTrip());
      return;
    }

    if (state == TripperConnectionState.disconnected ||
        state == TripperConnectionState.idle ||
        state == TripperConnectionState.bluetoothDisabled ||
        state == TripperConnectionState.error) {
      _lastKnownBleReady = false;
      if (_isRecording && !_inGracePeriod) {
        _enterGracePeriod();
      }
    }
  }

  Future<void> _startNewTrip() async {
    if (_isDisposed || _startingTrip || _isRecording || !hasTrackingAccess) {
      return;
    }

    _startingTrip = true;
    try {
      final hasLocation = await _locationProvider.hasLocationAccess();
      if (_isDisposed ||
          !hasLocation ||
          !hasTrackingAccess ||
          !_lastKnownBleReady) {
        return;
      }

      final now = _clock();
      final extActive = _isExternalNavigationActiveProvider?.call() ?? false;
      final intActive = _isInternalNavigationActiveProvider?.call() ?? false;

      _isRecording = true;
      _inGracePeriod = false;
      _graceStartedAt = null;
      _activeTripId = 'trip_${now.millisecondsSinceEpoch}';
      _activeTripStartedAt = now;
      _accumulatedMeters = 0.0;
      _pointCount = 0;
      _lastValidSample = null;
      _hadExternalNavigation = extActive;
      _activeMode = extActive
          ? TripRecordingMode.guidedBridge
          : (intActive
                ? TripRecordingMode.internalNav
                : TripRecordingMode.freeRide);

      _subscribeLocationStream();
      notifyListeners();
    } catch (_) {
      // Tolerar fallos de plataforma sin afectar la sesión BLE
    } finally {
      _startingTrip = false;
    }
  }

  void _resumeFromGracePeriod() {
    _graceTimer?.cancel();
    _graceTimer = null;
    _inGracePeriod = false;
    _graceStartedAt = null;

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
    _positionSubscription?.cancel();
    _positionSubscription = null;

    _graceTimer?.cancel();
    _graceTimer = Timer(_graceDuration, () {
      unawaited(_finalizeActiveTrip());
    });
    notifyListeners();
  }

  void _subscribeLocationStream() {
    _positionSubscription?.cancel();
    _positionSubscription = _locationProvider
        .getPositionStream(distanceFilterMeters: defaultDistanceFilterMeters)
        .listen(_onLocationSample, onError: (_) {});
  }

  void _onLocationSample(TripLocationSample sample) {
    if (_isDisposed || !_isRecording || _inGracePeriod) return;

    // Validar coordenadas finitas en rango geográfico
    if (!sample.latitude.isFinite ||
        !sample.longitude.isFinite ||
        sample.latitude < -90.0 ||
        sample.latitude > 90.0 ||
        sample.longitude < -180.0 ||
        sample.longitude > 180.0) {
      return;
    }

    // Filtro 1: descartar muestras con baja precisión (> 50 m)
    if (!sample.accuracyMeters.isFinite ||
        sample.accuracyMeters > maxAccuracyMeters) {
      return;
    }

    final prev = _lastValidSample;
    if (prev == null) {
      _lastValidSample = sample;
      _pointCount = 1;
      notifyListeners();
      return;
    }

    final deltaMeters = Coordinates(
      prev.latitude,
      prev.longitude,
    ).distanceTo(Coordinates(sample.latitude, sample.longitude));

    // Filtro 2: descartar micro-ruido estacionario (< 15 m)
    if (deltaMeters < minMovementMeters) {
      return;
    }

    // Filtro 3: descartar saltos imposibles (> 160 km/h o marca temporal no creciente)
    final dtSeconds =
        sample.timestamp.difference(prev.timestamp).inMilliseconds / 1000.0;
    if (dtSeconds <= 0.0) {
      return;
    }
    final speedKmh = (deltaMeters / dtSeconds) * 3.6;
    if (speedKmh > maxPlausibleSpeedKmh) {
      return;
    }

    _accumulatedMeters += deltaMeters;
    _lastValidSample = sample;
    _pointCount += 1;
    notifyListeners();
  }

  Future<void> _finalizeActiveTrip() async {
    _graceTimer?.cancel();
    _graceTimer = null;
    await _positionSubscription?.cancel();
    _positionSubscription = null;

    final id = _activeTripId;
    final startedAt = _activeTripStartedAt;
    final endedAt = _graceStartedAt ?? _clock();
    final totalMeters = _accumulatedMeters;
    final pointCount = _pointCount;
    final mode = _activeMode;
    final hadExternalNav = _hadExternalNavigation;

    _isRecording = false;
    _inGracePeriod = false;
    _graceStartedAt = null;
    _activeTripId = null;
    _activeTripStartedAt = null;
    _accumulatedMeters = 0.0;
    _pointCount = 0;
    _lastValidSample = null;
    _activeMode = TripRecordingMode.freeRide;
    _hadExternalNavigation = false;

    // Descartar tramos vacíos o ruido menores a 50 m (0.05 km)
    if (id == null ||
        startedAt == null ||
        totalMeters < minPersistableDistanceMeters) {
      if (!_isDisposed) notifyListeners();
      return;
    }

    final distanceKm = totalMeters / 1000.0;
    final rawDurationSec = endedAt.difference(startedAt).inSeconds;
    final durationSeconds = math.max(1, rawDurationSec);
    final avgSpeedKmh = distanceKm / (durationSeconds / 3600.0);

    final session = TripSession(
      id: id,
      startedAt: startedAt,
      endedAt: endedAt,
      distanceKm: distanceKm,
      durationSeconds: durationSeconds,
      mode: mode,
      hadExternalNavigation: hadExternalNav,
      pointCount: pointCount,
      estimatedAvgSpeedKmh: avgSpeedKmh.isFinite ? avgSpeedKmh : 0.0,
    );

    await _repository.save(session);
    if (_isDisposed) return;

    _sessions = await _repository.loadAll();
    if (!_isDisposed) {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    if (_isDisposed) return;
    _isDisposed = true;
    _graceTimer?.cancel();
    _graceTimer = null;
    _positionSubscription?.cancel();
    _positionSubscription = null;
    _bleSubscription?.cancel();
    _bleSubscription = null;
    _externalNavSubscription?.cancel();
    _externalNavSubscription = null;
    if (_initialized) {
      _entitlementService.removeListener(_onEntitlementChanged);
    }
    super.dispose();
  }
}
