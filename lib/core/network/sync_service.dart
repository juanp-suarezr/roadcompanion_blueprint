import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../app/state/app_settings_state.dart';
import '../../features/entitlements/domain/entities/user_tier.dart';
import '../../features/entitlements/domain/services/entitlement_service.dart';
import '../../features/fuel_tracker/domain/entities/fuel_log.dart';
import '../../features/fuel_tracker/domain/entities/odometer_anchor.dart';
import '../../features/fuel_tracker/domain/entities/trip_session.dart';
import '../../features/fuel_tracker/domain/services/fuel_analytics_service.dart';
import '../../features/fuel_tracker/domain/services/fuel_tracker_service.dart';
import '../../features/fuel_tracker/domain/services/trip_distance_tracker.dart';
import '../../features/maintenance/domain/entities/maintenance_reminder.dart';
import '../../features/maintenance/domain/entities/moto_profile.dart';
import '../../features/maintenance/domain/services/maintenance_service.dart';
import 'api_config.dart';
import 'auth_service.dart';
import 'device_identity_service.dart';
import 'estela_api_client.dart';

/// Resumen del resultado de una sincronización manual (`POST /api/sync/push` + `GET /api/sync/pull`).
class CloudSyncResult {
  final bool ok;
  final int pushedMotorcycles;
  final int pushedTrips;
  final int pushedFuelLogs;
  final int pushedReminders;
  final bool pushedSubscription;
  final int pulledMotorcycles;
  final int pulledTrips;
  final int pulledFuelLogs;
  final int pulledReminders;
  final bool pulledSubscription;
  final DateTime? syncedAt;
  final String message;

  const CloudSyncResult({
    required this.ok,
    this.pushedMotorcycles = 0,
    this.pushedTrips = 0,
    this.pushedFuelLogs = 0,
    this.pushedReminders = 0,
    this.pushedSubscription = false,
    this.pulledMotorcycles = 0,
    this.pulledTrips = 0,
    this.pulledFuelLogs = 0,
    this.pulledReminders = 0,
    this.pulledSubscription = false,
    this.syncedAt,
    required this.message,
  });

  int get totalSyncedItems =>
      pushedMotorcycles +
      pushedTrips +
      pushedFuelLogs +
      pushedReminders +
      pulledMotorcycles +
      pulledTrips +
      pulledFuelLogs +
      pulledReminders;
}

/// Estado discreto de sincronización para la tarjeta de Nube y respaldo en Ajustes.
enum SyncUiStatus {
  /// Sincronización activa en curso.
  syncing,

  /// Existen cambios locales pendientes esperando conexión o reintento automático.
  pendingConnection,

  /// Datos locales respaldados y sincronizados con el servidor.
  synced,

  /// Sin sesión en la nube o sin sincronización previa aún.
  offlineLocal,
}

/// Servicio local-first de estado remoto, caché de `app_config` y sincronización
/// idempotente (`POST /api/sync/push` y `GET /api/sync/pull`) con la API de Estela.
///
/// Nunca bloquea el arranque ni sobrescribe datos locales cuando no hay conexión.
class SyncService extends ChangeNotifier {
  static const String remoteStatusCacheKey = 'estela_remote_status_cache_v1';
  static const String lastSyncAtStorageKey = 'estela_last_sync_at_v1';
  static const String pendingSyncStorageKey = 'estela_pending_sync_v1';

  static SyncService? _instance;

  static SyncService get instance => _instance ??= SyncService();

  @visibleForTesting
  static void setMockInstance(SyncService? mock) {
    _instance = mock;
  }

  @visibleForTesting
  static void resetForTesting() {
    _instance?.dispose();
    _instance = null;
  }

  final EstelaApiClient _apiClient;
  final bool _ownsApiClient;
  final DeviceIdentityService _deviceIdentityService;
  final DateTime Function() _clock;
  final String _appVersion;

  SharedPreferences? _prefs;
  bool _prefsUnavailable = false;
  bool _initialized = false;
  bool _isDisposed = false;
  bool _isCheckingConnection = false;
  bool _isSyncing = false;
  bool _isServerReachable = false;
  bool _pendingResync = false;
  bool _hasPendingChanges = false;
  bool _suppressAutoSyncSchedule = false;
  bool _isAppInForeground = true;
  Timer? _autoSyncTimer;
  Timer? _connectivityRecoveryTimer;

  AppSettingsState? _autoSyncSettings;
  AuthService? _autoSyncAuth;
  TripDistanceTracker? _autoSyncTripTracker;
  FuelAnalyticsService? _autoSyncAnalytics;
  FuelTrackerService? _autoSyncFuel;
  MaintenanceService? _autoSyncMaintenance;
  EntitlementService? _autoSyncEntitlement;
  bool Function()? _isActiveRideProvider;
  Future<bool> Function()? _connectivityProbe;
  Duration _connectivityRecoveryInterval = const Duration(seconds: 30);

  String? _deviceUuid;
  DeviceStatusResponse? _lastRemoteStatus;
  DateTime? _lastSyncAt;
  DateTime? _lastDataSyncAt;
  String? _lastHealthMessage;
  String? _lastSyncSummary;
  String? _lastErrorDetail;

  SyncService({
    EstelaApiClient? apiClient,
    DeviceIdentityService? deviceIdentityService,
    SharedPreferences? prefs,
    DateTime Function()? clock,
    String appVersion = ApiConfig.appVersion,
  }) : _apiClient = apiClient ?? EstelaApiClient(),
       _ownsApiClient = apiClient == null,
       _deviceIdentityService =
           deviceIdentityService ?? DeviceIdentityService.instance,
       _prefs = prefs,
       _clock = clock ?? DateTime.now,
       _appVersion = appVersion;

  bool get isInitialized => _initialized;
  bool get isCheckingConnection => _isCheckingConnection;
  bool get isSyncing => _isSyncing;
  bool get isServerReachable => _isServerReachable;
  bool get hasPendingChanges => _hasPendingChanges;
  bool get isAutoSyncScheduled => _autoSyncTimer?.isActive ?? false;
  bool get hasPendingResync => _pendingResync;
  bool get isAutoSyncConfigured => _autoSyncSettings != null;

  String get hostDisplayName => _apiClient.hostDisplayName;
  String? get deviceUuid =>
      _deviceUuid ?? _deviceIdentityService.cachedDeviceUuid;
  String get shortDeviceId {
    final uuid = deviceUuid;
    if (uuid == null || uuid.isEmpty) return '--------';
    final clean = uuid.replaceAll('-', '');
    if (clean.length <= 8) return clean.toUpperCase();
    return clean.substring(clean.length - 8).toUpperCase();
  }

  DeviceStatusResponse? get lastRemoteStatus => _lastRemoteStatus;
  RemoteAppConfig? get cachedAppConfig => _lastRemoteStatus?.appConfig;
  RemoteSubscriptionStatus? get cachedSubscription =>
      _lastRemoteStatus?.subscription;
  DateTime? get lastSyncAt => _lastSyncAt;
  DateTime? get lastDataSyncAt => _lastDataSyncAt;

  /// Etiqueta legible para la UI de Ajustes.
  String get connectionStatusLabel => _isServerReachable
      ? 'Conectado a $hostDisplayName'
      : 'Sin conexión (modo local activo)';

  /// Estado discreto de sincronización para la UI (Sincronizado / Pendiente de conexión).
  SyncUiStatus get syncUiStatus {
    if (_isSyncing) return SyncUiStatus.syncing;
    if (_hasPendingChanges) return SyncUiStatus.pendingConnection;
    if (_lastDataSyncAt != null || _lastSyncAt != null) return SyncUiStatus.synced;
    return SyncUiStatus.offlineLocal;
  }

  /// Etiqueta corta de estado discreto de sincronización.
  String get discreteSyncStatusLabel {
    switch (syncUiStatus) {
      case SyncUiStatus.syncing:
        return 'Sincronizando...';
      case SyncUiStatus.pendingConnection:
        return 'Pendiente de conexión';
      case SyncUiStatus.synced:
        return 'Sincronizado';
      case SyncUiStatus.offlineLocal:
        return 'Modo local';
    }
  }

  bool get isConnectivityRecoveryActive =>
      _connectivityRecoveryTimer?.isActive ?? false;

  String? get lastHealthMessage => _lastHealthMessage;
  String? get lastSyncSummary => _lastSyncSummary;
  String? get lastErrorDetail => _lastErrorDetail ?? _apiClient.lastErrorDetail;
  int? get lastHttpStatusCode => _apiClient.lastHttpStatusCode;
  List<String> get recentNetworkErrors => _apiClient.recentErrors;

  /// Configura las referencias de dominio usadas por el auto-sync silencioso en segundo plano.
  void configureAutoSync({
    required AppSettingsState settings,
    AuthService? authService,
    TripDistanceTracker? tripTracker,
    FuelAnalyticsService? analyticsService,
    FuelTrackerService? fuelTrackerService,
    MaintenanceService? maintenanceService,
    EntitlementService? entitlementService,
    bool Function()? isActiveRideProvider,
    Future<bool> Function()? connectivityProbe,
    Duration connectivityRecoveryInterval = const Duration(seconds: 30),
  }) {
    _autoSyncSettings = settings;
    _autoSyncAuth = authService;
    _autoSyncTripTracker = tripTracker;
    _autoSyncAnalytics = analyticsService;
    _autoSyncFuel = fuelTrackerService;
    _autoSyncMaintenance = maintenanceService;
    _autoSyncEntitlement = entitlementService;
    _isActiveRideProvider = isActiveRideProvider;
    _connectivityProbe = connectivityProbe;
    _connectivityRecoveryInterval = connectivityRecoveryInterval;
  }

  /// Cancela cualquier temporizador pendiente de auto-sync o recuperación de red.
  void cancelPendingAutoSync() {
    _autoSyncTimer?.cancel();
    _autoSyncTimer = null;
    _connectivityRecoveryTimer?.cancel();
    _connectivityRecoveryTimer = null;
    _pendingResync = false;
  }

  /// Libera la configuración de auto-sync (p. ej. al desmontar `RoadCompanionApp`).
  void clearAutoSyncConfiguration() {
    cancelPendingAutoSync();
    _autoSyncSettings = null;
    _autoSyncAuth = null;
    _autoSyncTripTracker = null;
    _autoSyncAnalytics = null;
    _autoSyncFuel = null;
    _autoSyncMaintenance = null;
    _autoSyncEntitlement = null;
    _isActiveRideProvider = null;
    _connectivityProbe = null;
  }

  /// Informa si la aplicación está en primer plano para gestionar reintentos de red
  /// sin consumir batería en segundo plano.
  void setAppInForeground(bool inForeground) {
    _isAppInForeground = inForeground;
    if (!inForeground) {
      _connectivityRecoveryTimer?.cancel();
      _connectivityRecoveryTimer = null;
    } else if (_hasPendingChanges && !_isSyncing) {
      _startConnectivityRecoveryTimerIfNeeded();
    }
  }

  bool _hasAutoSyncAccount() {
    try {
      final auth = _autoSyncAuth ?? AuthService.instance;
      if (!auth.isInitialized) return false;
      return auth.isSignedIn;
    } catch (_) {
      return false;
    }
  }

  Future<String?> _resolveOrEnsureAutoSyncToken() async {
    final existing = _resolveAutoSyncToken();
    if (existing != null) return existing;
    try {
      final auth = _autoSyncAuth ?? AuthService.instance;
      if (!auth.isInitialized || !auth.isSignedIn) return null;
      final refreshed = await auth.ensureCloudToken();
      return (refreshed != null && refreshed.trim().isNotEmpty)
          ? refreshed.trim()
          : null;
    } catch (_) {
      return null;
    }
  }

  String? _resolveAutoSyncToken() {
    try {
      final auth = _autoSyncAuth ?? AuthService.instance;
      if (!auth.isInitialized) return null;
      final token = auth.bearerToken?.trim();
      return (token != null && token.isNotEmpty) ? token : null;
    } catch (_) {
      return null;
    }
  }

  bool _isActiveRideBlockingAutoSync() {
    try {
      return _isActiveRideProvider?.call() ?? false;
    } catch (_) {
      return false;
    }
  }

  /// Programa una sincronización silenciosa con debounce (~2.5 s) que agrupa múltiples
  /// cambios seguidos en una sola llamada a `syncGarageAndTrips()`.
  ///
  /// Persiste el indicador `pendingSync` para subir los cambios en cuanto vuelva la red.
  /// Nunca lanza excepciones ni bloquea la UI ni interrumpe navegación activa.
  void scheduleAutoSync({
    Duration delay = const Duration(milliseconds: 2500),
  }) {
    if (_isDisposed || _suppressAutoSyncSchedule) return;
    final wasPending = _hasPendingChanges;
    _hasPendingChanges = true;
    unawaited(_persistPendingSync(true));
    if (!wasPending) {
      _safeNotifyListeners();
    }

    if (_isSyncing) {
      _pendingResync = true;
      _autoSyncTimer?.cancel();
      _autoSyncTimer = null;
      return;
    }

    if (_autoSyncSettings == null || !_hasAutoSyncAccount()) {
      return;
    }

    _autoSyncTimer?.cancel();
    _autoSyncTimer = Timer(delay, () {
      _autoSyncTimer = null;
      unawaited(_executeAutoSyncSilently());
    });
  }

  /// Ejecuta una sincronización silenciosa al iniciar la app o volver de segundo plano
  /// (`AppLifecycleState.resumed`) si hay sesión Google activa.
  Future<CloudSyncResult?> triggerSyncIfStale({
    Duration minInterval = const Duration(minutes: 5),
    bool force = false,
  }) async {
    if (_isDisposed || _autoSyncSettings == null) return null;
    if (!_hasAutoSyncAccount()) return null;

    if (_isActiveRideBlockingAutoSync()) {
      _startConnectivityRecoveryTimerIfNeeded();
      return null;
    }

    final isStale =
        force ||
        _hasPendingChanges ||
        _lastDataSyncAt == null ||
        _clock().toUtc().difference(_lastDataSyncAt!.toUtc()) >= minInterval;
    if (!isStale) return null;

    if (_isSyncing) {
      _pendingResync = true;
      return null;
    }

    _autoSyncTimer?.cancel();
    _autoSyncTimer = null;
    return _executeAutoSyncSilently();
  }

  /// Intenta subir cambios pendientes cuando se detecta recuperación de conectividad.
  Future<CloudSyncResult?> retryPendingSyncOnConnectivityRecovery() async {
    if (_isDisposed || !_hasPendingChanges || _isSyncing) return null;
    if (_autoSyncSettings == null || !_hasAutoSyncAccount()) {
      return null;
    }
    if (_isActiveRideBlockingAutoSync()) return null;

    final hasNet = await _probeConnectivity();
    if (!hasNet || _isDisposed) return null;

    return _executeAutoSyncSilently();
  }

  Future<bool> _probeConnectivity() async {
    if (_connectivityProbe != null) {
      try {
        return await _connectivityProbe!();
      } catch (_) {
        return false;
      }
    }
    try {
      final result = await InternetAddress.lookup(
        hostDisplayName,
      ).timeout(const Duration(seconds: 2));
      return result.isNotEmpty && result.first.rawAddress.isNotEmpty;
    } catch (_) {
      return false;
    }
  }

  void _startConnectivityRecoveryTimerIfNeeded() {
    if (_isDisposed || !_isAppInForeground || !_hasPendingChanges) return;
    if (_autoSyncSettings == null || !_hasAutoSyncAccount()) return;
    if (_connectivityRecoveryTimer?.isActive ?? false) return;

    _connectivityRecoveryTimer = Timer.periodic(_connectivityRecoveryInterval, (
      _,
    ) {
      if (_isDisposed || !_hasPendingChanges || !_isAppInForeground) {
        _connectivityRecoveryTimer?.cancel();
        _connectivityRecoveryTimer = null;
        return;
      }
      unawaited(retryPendingSyncOnConnectivityRecovery());
    });
  }

  Future<CloudSyncResult?> _executeAutoSyncSilently() async {
    if (_isDisposed) return null;
    final settings = _autoSyncSettings;
    if (settings == null || !_hasAutoSyncAccount()) return null;
    if (_isActiveRideBlockingAutoSync()) {
      _startConnectivityRecoveryTimerIfNeeded();
      return null;
    }
    if (_isSyncing) {
      _pendingResync = true;
      return null;
    }

    final token = await _resolveOrEnsureAutoSyncToken();
    if (token == null || _isDisposed) {
      if (_hasPendingChanges) {
        _startConnectivityRecoveryTimerIfNeeded();
      }
      return null;
    }

    try {
      final tracker = _autoSyncTripTracker ?? TripDistanceTracker.instance;
      if (!tracker.isInitialized) {
        try {
          await tracker.initialize();
        } catch (_) {}
      }
      final result = await syncGarageAndTrips(
        bearerToken: token,
        settings: settings,
        tripTracker: tracker,
        analyticsService: _autoSyncAnalytics,
        fuelTrackerService: _autoSyncFuel,
        maintenanceService: _autoSyncMaintenance,
        entitlementService: _autoSyncEntitlement,
      );
      if (!result.ok && _hasPendingChanges) {
        _startConnectivityRecoveryTimerIfNeeded();
      }
      return result;
    } catch (e) {
      _lastErrorDetail = 'Auto-sync fallido (${e.runtimeType}): $e';
      if (_hasPendingChanges) {
        _startConnectivityRecoveryTimerIfNeeded();
      }
      return null;
    }
  }

  /// Limpia el historial en memoria de errores HTTP/red sin afectar datos persistidos.
  void clearErrorHistory() {
    _lastErrorDetail = null;
    _apiClient.clearErrorHistory();
    _safeNotifyListeners();
  }

  Future<SharedPreferences?> _resolvePrefs() async {
    if (_prefs != null) return _prefs;
    if (_prefsUnavailable) return null;
    try {
      _prefs = await SharedPreferences.getInstance();
      return _prefs;
    } catch (_) {
      _prefsUnavailable = true;
      return null;
    }
  }

  /// Carga `device_uuid` y el último caché local de `app_config` / estado remoto.
  /// Si [fetchRemoteStatus] es `true`, dispara `POST /api/device/status` en segundo
  /// plano sin bloquear el arranque.
  Future<void> initialize({bool fetchRemoteStatus = true}) async {
    if (_isDisposed) return;

    _deviceUuid = await _deviceIdentityService.getOrCreateDeviceUuid();
    await _loadLocalCache();

    _initialized = true;
    _safeNotifyListeners();

    if (fetchRemoteStatus && !_isDisposed) {
      unawaited(refreshDeviceStatus());
    }
  }

  /// Consulta `POST /api/device/status` en segundo plano y actualiza el caché local
  /// si el servidor responde `200 OK`. Ante falta de internet conserva el caché previo.
  Future<DeviceStatusResponse?> refreshDeviceStatus({
    String? bearerToken,
  }) async {
    if (_isDisposed) return null;

    final uuid =
        _deviceUuid ?? await _deviceIdentityService.getOrCreateDeviceUuid();
    _deviceUuid = uuid;

    final response = await _apiClient.fetchDeviceStatus(
      deviceUuid: uuid,
      appVersion: _appVersion,
      bearerToken: bearerToken,
    );
    if (_isDisposed) return null;

    if (response != null && response.ok) {
      _lastRemoteStatus = response;
      _lastSyncAt = _clock().toUtc();
      _isServerReachable = true;
      _lastErrorDetail = null;
      _lastHealthMessage = 'Conectado a $hostDisplayName';
      await _persistLocalCache();
      _safeNotifyListeners();
      return response;
    }

    _isServerReachable = false;
    _lastErrorDetail =
        _apiClient.lastErrorDetail ??
        'POST /api/device/status sin respuesta válida de $hostDisplayName';
    _safeNotifyListeners();
    return null;
  }

  /// Prueba conectividad real con `GET /api/health` para la sección de Ajustes.
  Future<bool> testConnection() async {
    if (_isDisposed) return false;
    _isCheckingConnection = true;
    _safeNotifyListeners();

    final health = await _apiClient.checkHealth();
    if (_isDisposed) return false;

    _isCheckingConnection = false;
    if (health != null && health.isHealthy) {
      _isServerReachable = true;
      _lastErrorDetail = null;
      _lastHealthMessage = 'Conectado a $hostDisplayName';
    } else {
      _isServerReachable = false;
      _lastErrorDetail =
          _apiClient.lastErrorDetail ??
          (health != null
              ? 'GET /api/health -> ok=${health.ok}, database=${health.database}'
              : 'GET /api/health sin respuesta de $hostDisplayName');
      _lastHealthMessage = 'Sin conexión (modo local activo)';
    }

    _safeNotifyListeners();
    return _isServerReachable;
  }

  /// Envía cambios locales en lote (`POST /api/sync/push`) cuando exista Bearer token.
  Future<SyncPushResponse?> pushLocalChanges({
    required String bearerToken,
    required Map<String, dynamic> payload,
  }) async {
    if (_isDisposed || _isSyncing || bearerToken.trim().isEmpty) return null;

    _isSyncing = true;
    _safeNotifyListeners();
    try {
      final uuid =
          _deviceUuid ?? await _deviceIdentityService.getOrCreateDeviceUuid();
      _deviceUuid = uuid;

      final enriched = <String, dynamic>{
        'device_uuid': uuid,
        ...payload,
      };
      final response = await _apiClient.syncPush(
        bearerToken: bearerToken,
        payload: enriched,
      );
      if (_isDisposed) return null;

      if (response != null && response.ok) {
        _isServerReachable = true;
        final nowUtc = _clock().toUtc();
        _lastSyncAt = nowUtc;
        _lastDataSyncAt = nowUtc;
        await _persistLastSyncAt();
      } else {
        _isServerReachable = false;
      }
      return response;
    } finally {
      _isSyncing = false;
      _safeNotifyListeners();
      if (_pendingResync &&
          !_isDisposed &&
          _autoSyncSettings != null &&
          _resolveAutoSyncToken() != null) {
        _pendingResync = false;
        unawaited(_executeAutoSyncSilently());
      } else {
        _pendingResync = false;
      }
    }
  }

  /// Descarga respaldo/cambios remotos (`GET /api/sync/pull`) usando Bearer token.
  Future<SyncPullResponse?> pullRemoteChanges({
    required String bearerToken,
    String? sinceIso,
  }) async {
    if (_isDisposed || _isSyncing || bearerToken.trim().isEmpty) return null;

    _isSyncing = true;
    _safeNotifyListeners();
    try {
      final response = await _apiClient.syncPull(
        bearerToken: bearerToken,
        sinceIso: sinceIso,
      );
      if (_isDisposed) return null;

      if (response != null && response.ok) {
        _isServerReachable = true;
        final nowUtc = _clock().toUtc();
        _lastSyncAt = nowUtc;
        _lastDataSyncAt = nowUtc;
        await _persistLastSyncAt();
      } else {
        _isServerReachable = false;
      }
      return response;
    } finally {
      _isSyncing = false;
      _safeNotifyListeners();
      if (_pendingResync &&
          !_isDisposed &&
          _autoSyncSettings != null &&
          _resolveAutoSyncToken() != null) {
        _pendingResync = false;
        unawaited(_executeAutoSyncSilently());
      } else {
        _pendingResync = false;
      }
    }
  }

  Map<String, dynamic>? _buildSubscriptionPayload(
    EntitlementService entitlement,
  ) {
    final snap = entitlement.snapshot;
    if (snap.tier == UserTier.free && snap.trialStartedAt == null) {
      return null;
    }
    final isTrialActive =
        snap.tier == UserTier.trial && entitlement.isTrialActive;
    final status = (snap.tier == UserTier.trial && !isTrialActive)
        ? 'expired'
        : 'active';
    final provider = (snap.tier == UserTier.pro || snap.tier == UserTier.plus)
        ? 'google_play'
        : 'offline_trial';
    return {
      'plan': snap.tier.name,
      'status': status,
      'provider': provider,
      'trial_started_at': snap.trialStartedAt?.toUtc().toIso8601String(),
      'trial_expires_at': snap.trialExpiresAt?.toUtc().toIso8601String(),
      'trial_trips_used': snap.trialTripsUsed,
      'trial_trips_limit': snap.trialTripsLimit,
      'expires_at': snap.tier == UserTier.trial
          ? snap.trialExpiresAt?.toUtc().toIso8601String()
          : null,
      'last_billing_sync_at': snap.lastBillingSyncAt?.toUtc().toIso8601String(),
    };
  }

  /// Sincroniza de forma ligera en segundo plano el estado de prueba gratis / Pro
  /// (por ejemplo, inmediatamente después de activar "Prueba gratis 7 días").
  Future<bool> pushSubscriptionSnapshot({
    required String bearerToken,
    EntitlementService? entitlementService,
  }) async {
    if (_isDisposed || bearerToken.trim().isEmpty) return false;
    final entitlement = entitlementService ?? EntitlementService.instance;
    if (!entitlement.isInitialized) {
      try {
        await entitlement.initialize();
      } catch (_) {}
    }
    final subPayload = _buildSubscriptionPayload(entitlement);
    if (subPayload == null) return false;
    final res = await pushLocalChanges(
      bearerToken: bearerToken,
      payload: {'subscription': subPayload},
    );
    return res != null && res.ok;
  }

  /// Ejecuta respaldo completo bidireccional (push local + pull de elementos faltantes)
  /// del garaje de motocicletas, odómetros, tanqueadas (incluidas rápidas de 2 campos),
  /// recordatorios de mantenimiento por moto, prueba gratis / suscripción Pro e historial
  /// de viajes GPS sin sobrescribir datos locales más recientes.
  Future<CloudSyncResult> syncGarageAndTrips({
    required String bearerToken,
    required AppSettingsState settings,
    required TripDistanceTracker tripTracker,
    FuelAnalyticsService? analyticsService,
    FuelTrackerService? fuelTrackerService,
    MaintenanceService? maintenanceService,
    EntitlementService? entitlementService,
  }) async {
    if (_isDisposed || _isSyncing || bearerToken.trim().isEmpty) {
      return const CloudSyncResult(
        ok: false,
        message: 'Inicia sesión con Google para sincronizar con la nube.',
      );
    }

    _isSyncing = true;
    _safeNotifyListeners();

    try {
      final uuid =
          _deviceUuid ?? await _deviceIdentityService.getOrCreateDeviceUuid();
      _deviceUuid = uuid;

      final analytics = analyticsService ?? FuelAnalyticsService.instance;
      if (!analytics.isInitialized) {
        try {
          await analytics.initialize();
        } catch (_) {}
      }
      final fuelService = fuelTrackerService ?? FuelTrackerService.instance;
      try {
        if (!fuelService.isInitialized) {
          await fuelService.initialize();
        } else {
          await fuelService.reloadFromRepository();
        }
      } catch (_) {}

      final maintService = maintenanceService ?? MaintenanceService.instance;
      try {
        if (!maintService.isInitialized) {
          await maintService.initialize();
        } else {
          await maintService.reloadFromRepository();
        }
      } catch (_) {}

      final entitlement = entitlementService ?? EntitlementService.instance;
      if (!entitlement.isInitialized) {
        try {
          await entitlement.initialize();
        } catch (_) {}
      }

      // Asegurar que los viajes locales estén siempre hidratados desde almacenamiento antes del push
      try {
        if (!tripTracker.isInitialized) {
          await tripTracker.initialize();
        } else {
          await tripTracker.refresh();
        }
      } catch (_) {}

      final nowIso = _clock().toUtc().toIso8601String();
      final activeId = settings.activeMotorcycleId;
      final localGarage = settings.garage;
      final localTrips = tripTracker.sessions;
      final localFuelLogs = fuelService.allLogsForSync;
      final localReminders = maintService.allReminders;
      final subscriptionPayload = _buildSubscriptionPayload(entitlement);

      final motorcyclesPayload = localGarage
          .map(
            (m) => {
              'local_uuid': m.id,
              'custom_name': m.displayName,
              'brand': m.brand,
              'brand_preset': m.brandPreset.wireValue,
              'model_name': m.modelName,
              'color': m.color,
              'model_year': m.modelYear,
              'plate_number': m.plate,
              'plate': m.plate,
              'odometer_km': m.odometerKm ??
                  (m.id == activeId ? analytics.odometerAnchor?.odometerKm : null),
              'has_first_service': m.hasFirstService,
              'first_service_km': m.firstServiceKm,
              'recurring_service_interval_km': m.recurringServiceIntervalKm,
              'chain_interval_km': m.chainIntervalKm,
              'paired_tripper_mac': m.tripperMacAddress,
              'is_primary': m.id == activeId,
              'client_updated_at': (m.updatedAt ?? _clock())
                  .toUtc()
                  .toIso8601String(),
            },
          )
          .toList(growable: false);

      final odometerAnchorsPayload = <Map<String, dynamic>>[];
      final localAnchor = analytics.odometerAnchor;
      for (final moto in localGarage) {
        final isUseActiveAnchor =
            moto.id == activeId &&
            localAnchor != null &&
            (moto.odometerKm == null ||
                (moto.odometerKm! - localAnchor.odometerKm).abs() < 0.01);
        if (isUseActiveAnchor) {
          final tsUtc = localAnchor.timestamp.toUtc();
          odometerAnchorsPayload.add({
            'local_uuid': 'odo_${moto.id}_${tsUtc.millisecondsSinceEpoch}',
            'motorcycle_local_uuid': moto.id,
            'odometer_km': localAnchor.odometerKm,
            'source': localAnchor.source.wireValue,
            'previous_estimated_km': localAnchor.previousEstimatedKm,
            'delta_km': localAnchor.deltaKm,
            'recorded_at': tsUtc.toIso8601String(),
            'client_updated_at': tsUtc.toIso8601String(),
          });
          continue;
        }
        final motoOdo = moto.odometerKm;
        if (motoOdo != null && motoOdo > 0) {
          final tsUtc = (moto.updatedAt ?? _clock()).toUtc();
          odometerAnchorsPayload.add({
            'local_uuid': 'odo_${moto.id}_${tsUtc.millisecondsSinceEpoch}',
            'motorcycle_local_uuid': moto.id,
            'odometer_km': motoOdo,
            'source': OdometerAnchorSource.initial.wireValue,
            'recorded_at': tsUtc.toIso8601String(),
            'client_updated_at': tsUtc.toIso8601String(),
          });
        }
      }

      final fuelLogsPayload = localFuelLogs
          .map(
            (f) => {
              'local_uuid': f.id,
              'motorcycle_local_uuid':
                  (f.motorcycleId != null && f.motorcycleId!.trim().isNotEmpty)
                  ? f.motorcycleId!.trim()
                  : activeId,
              'logged_at': f.timestamp.toUtc().toIso8601String(),
              'odometer_km': f.odometerKm,
              'volume_amount': f.volumeAmount,
              'volume_unit': f.volumeUnit,
              'total_cost': f.totalCost,
              'currency': f.currency,
              'is_full_tank': f.isFullTank,
              'station_name': f.stationName,
              'notes': f.notes,
              'client_updated_at': (f.updatedAt ?? f.timestamp)
                  .toUtc()
                  .toIso8601String(),
            },
          )
          .toList(growable: false);

      final remindersPayload = localReminders
          .map(
            (r) => {
              'local_uuid': r.id,
              'motorcycle_local_uuid': r.motorcycleId.trim().isNotEmpty
                  ? r.motorcycleId.trim()
                  : activeId,
              'title': r.title,
              'category': r.category,
              'type': r.category,
              'trigger_type': r.triggerType,
              'last_service_km': r.lastServiceKm,
              'interval_km': r.intervalKm,
              'next_due_km': r.nextDueKm,
              'target_odometer_km': r.nextDueKm,
              'next_override_due_km': r.nextOverrideDueKm,
              'recurring_interval_km': r.recurringIntervalKm,
              'purchase_date': r.purchaseDate?.toUtc().toIso8601String(),
              'next_due_date': r.nextDueDate?.toUtc().toIso8601String(),
              'due_date': r.nextDueDate?.toUtc().toIso8601String(),
              'plate_number': r.plate,
              'plate': r.plate,
              'notes': r.notes,
              'is_active': r.isActive,
              'client_updated_at': (r.updatedAt ?? _clock())
                  .toUtc()
                  .toIso8601String(),
            },
          )
          .toList(growable: false);

      final tripsPayload = localTrips
          .map(
            (t) {
              final safeDistance = t.distanceKm.isFinite && t.distanceKm >= 0
                  ? t.distanceKm
                  : 0.0;
              final safeSpeed =
                  t.estimatedAvgSpeedKmh.isFinite &&
                      t.estimatedAvgSpeedKmh >= 0
                  ? t.estimatedAvgSpeedKmh.clamp(0.0, 999.99)
                  : 0.0;
              final motoId =
                  (t.motorcycleId != null && t.motorcycleId!.trim().isNotEmpty)
                  ? t.motorcycleId!.trim()
                  : activeId;
              return {
                'local_uuid': t.id,
                'motorcycle_local_uuid': motoId,
                'started_at': t.startedAt.toUtc().toIso8601String(),
                'ended_at': t.endedAt?.toUtc().toIso8601String(),
                'distance_km': safeDistance,
                'duration_seconds': t.durationSeconds < 0
                    ? 0
                    : t.durationSeconds,
                'mode': t.mode.wireValue,
                'had_external_navigation': t.hadExternalNavigation,
                'point_count': t.pointCount < 0 ? 0 : t.pointCount,
                'estimated_avg_speed_kmh': safeSpeed,
                'odometer_start_km': t.odometerStartKm,
                'odometer_end_km': t.odometerEndKm,
                'title': t.title,
                'notes': t.notes,
                'navigation_app': t.navigationApp,
                'route_stops': t.routeStops,
                'incomplete_gps': t.incompleteGps,
                'client_updated_at': (t.updatedAt ?? t.endedAt ?? t.startedAt)
                    .toUtc()
                    .toIso8601String(),
              };
            },
          )
          .toList(growable: false);

      if (kDebugMode) {
        debugPrint(
          '[SyncService] PUSH -> viajes=${tripsPayload.length}, '
          'motos=${motorcyclesPayload.length}, '
          'tanqueadas=${fuelLogsPayload.length}, '
          'alertas=${remindersPayload.length}',
        );
      }

      final pushRes = await _apiClient.syncPush(
        bearerToken: bearerToken,
        payload: {
          'device_uuid': uuid,
          'motorcycles': motorcyclesPayload,
          if (odometerAnchorsPayload.isNotEmpty)
            'odometer_anchors': odometerAnchorsPayload,
          if (fuelLogsPayload.isNotEmpty) 'fuel_logs': fuelLogsPayload,
          if (remindersPayload.isNotEmpty)
            'maintenance_reminders': remindersPayload,
          'subscription': ?subscriptionPayload,
          'trip_sessions': tripsPayload,
        },
      );
      if (kDebugMode) {
        debugPrint(
          '[SyncService] PUSH resp -> HTTP=${_apiClient.lastHttpStatusCode}, '
          'ok=${pushRes?.ok}, '
          'viajesGuardados=${pushRes?.counts['trip_sessions']}, '
          'avisos=${pushRes?.warnings}, '
          'error=${_apiClient.lastErrorDetail}',
        );
      }
      if (_isDisposed) {
        return const CloudSyncResult(
          ok: false,
          message: 'Sincronización cancelada.',
        );
      }
      if (pushRes == null || !pushRes.ok) {
        _isServerReachable = false;
        _hasPendingChanges = true;
        unawaited(_persistPendingSync(true));
        _lastErrorDetail =
            _apiClient.lastErrorDetail ??
            'POST /api/sync/push falló sin detalle adicional';
        _lastSyncSummary =
            'No se pudo sincronizar con el servidor. Tus datos locales siguen seguros.';
        return CloudSyncResult(ok: false, message: _lastSyncSummary!);
      }

      final pushedMotos =
          pushRes.counts['motorcycles'] ?? motorcyclesPayload.length;
      final pushedTrips =
          pushRes.counts['trip_sessions'] ?? tripsPayload.length;
      final pushedFuel = pushRes.counts['fuel_logs'] ?? fuelLogsPayload.length;
      final pushedReminders =
          pushRes.counts['maintenance_reminders'] ?? remindersPayload.length;
      final pushedSub =
          (pushRes.counts['subscription'] ??
              (subscriptionPayload != null ? 1 : 0)) >
          0;

      // Descargar respaldo remoto y fusionar sin sobrescribir cambios locales más recientes
      var pulledMotos = 0;
      var pulledTrips = 0;
      var pulledFuel = 0;
      var pulledReminders = 0;
      var pulledSub = false;
      final pullRes = await _apiClient.syncPull(bearerToken: bearerToken);
      if (_isDisposed) {
        return const CloudSyncResult(
          ok: false,
          message: 'Sincronización cancelada.',
        );
      }

      if (pullRes != null && pullRes.ok) {
        _suppressAutoSyncSchedule = true;
        try {
        final localById = <String, MotoProfile>{
          for (final m in settings.garage) m.id: m,
        };
        final remoteMotos = pullRes.data['motorcycles'] ?? const [];
        for (final item in remoteMotos) {
          if (item['deleted_at'] != null) continue;
          final remoteId = (item['local_uuid'] as String? ?? '').trim();
          if (remoteId.isEmpty) continue;

          final remoteColor = (item['color'] as String?)?.trim();
          final rawYear = item['model_year'];
          final remoteYear = rawYear is num
              ? rawYear.toInt()
              : (rawYear is String ? int.tryParse(rawYear.trim()) : null);
          final remotePlate = MotoProfile.normalizePlate(
            (item['plate_number'] ?? item['plate']) as String?,
          );
          final rawOdo = item['odometer_km'];
          final remoteOdo = rawOdo is num
              ? rawOdo.toDouble()
              : (rawOdo is String ? double.tryParse(rawOdo.trim()) : null);
          final remoteMac = MotoProfile.normalizeMac(
            item['paired_tripper_mac'] as String?,
          );
          final remoteUpdatedRaw =
              (item['client_updated_at'] ?? item['updated_at']) as String?;
          final remoteUpdatedAt = remoteUpdatedRaw != null
              ? DateTime.tryParse(remoteUpdatedRaw.trim())?.toUtc()
              : null;

          final existing = localById[remoteId];
          if (existing != null) {
            // Nunca sobrescribir valores locales válidos con vacíos/antiguos del servidor;
            // solo complementar campos vacíos o aplicar cambios remotos estrictamente más recientes.
            final isRemoteNewer =
                remoteUpdatedAt != null &&
                (existing.updatedAt == null ||
                    remoteUpdatedAt.isAfter(existing.updatedAt!.toUtc()));
            final existingMac = MotoProfile.normalizeMac(
              existing.tripperMacAddress,
            );
            final mergedMac = isRemoteNewer
                ? (remoteMac ?? existingMac)
                : (existingMac ?? remoteMac);

            if (isRemoteNewer) {
              final mergedColor =
                  (remoteColor != null && remoteColor.isNotEmpty)
                  ? remoteColor
                  : existing.color;
              final mergedYear =
                  (remoteYear != null &&
                      remoteYear >= 1950 &&
                      remoteYear <= 2100)
                  ? remoteYear
                  : existing.modelYear;
              final mergedPlate = remotePlate ?? existing.plate;
              final mergedOdo =
                  (remoteOdo != null && remoteOdo.isFinite && remoteOdo > 0)
                  ? remoteOdo
                  : existing.odometerKm;
              if (mergedColor != existing.color ||
                  mergedYear != existing.modelYear ||
                  mergedPlate != existing.plate ||
                  mergedOdo != existing.odometerKm ||
                  mergedMac != existingMac) {
                final updated = existing.copyWith(
                  color: mergedColor,
                  modelYear: mergedYear,
                  plate: mergedPlate,
                  odometerKm: mergedOdo,
                  tripperMacAddress: mergedMac,
                  updatedAt: remoteUpdatedAt,
                );
                await settings.updateMotorcycle(updated);
                localById[remoteId] = updated;
              }
            } else if (existingMac == null && mergedMac != null) {
              final updated = existing.copyWith(
                tripperMacAddress: mergedMac,
              );
              await settings.updateMotorcycle(updated);
              localById[remoteId] = updated;
            }
            continue;
          }

          final preset = MotoBrandPreset.fromWireValue(
            item['brand_preset'] as String?,
          );
          final moto = MotoProfile(
            id: remoteId,
            nickname: (item['custom_name'] as String?)?.trim(),
            brandPreset: preset,
            brand: (item['brand'] as String?)?.trim(),
            modelName:
                (item['model_name'] as String?)?.trim().isNotEmpty == true
                ? (item['model_name'] as String).trim()
                : 'Motocicleta',
            color: (remoteColor != null && remoteColor.isNotEmpty)
                ? remoteColor
                : null,
            modelYear:
                (remoteYear != null && remoteYear >= 1950 && remoteYear <= 2100)
                ? remoteYear
                : null,
            plate: remotePlate,
            odometerKm:
                (remoteOdo != null && remoteOdo.isFinite && remoteOdo >= 0)
                ? remoteOdo
                : null,
            tripperMacAddress: MotoProfile.normalizeMac(
              item['paired_tripper_mac'] as String?,
            ),
            updatedAt: remoteUpdatedAt ?? DateTime.tryParse(nowIso),
            hasFirstService: item['has_first_service'] == true,
            firstServiceKm:
                (item['first_service_km'] as num?)?.toDouble() ?? 500.0,
            recurringServiceIntervalKm:
                (item['recurring_service_interval_km'] as num?)?.toDouble() ??
                5000.0,
            chainIntervalKm:
                (item['chain_interval_km'] as num?)?.toDouble() ?? 500.0,
          );
          await settings.addMotorcycle(moto, setActive: false);
          localById[remoteId] = moto;
          pulledMotos++;
        }

        // Fusionar ancla de odómetro remota solo si es estrictamente más reciente
        final remoteAnchors = pullRes.data['odometer_anchors'] ?? const [];
        OdometerAnchor? newestRemoteForActive;
        for (final item in remoteAnchors) {
          if (item['deleted_at'] != null) continue;
          final motoUuid = (item['motorcycle_local_uuid'] as String? ?? '')
              .trim();
          final odoVal = (item['odometer_km'] as num?)?.toDouble();
          if (odoVal == null || !odoVal.isFinite || odoVal <= 0) continue;
          final recRaw =
              (item['recorded_at'] ?? item['client_updated_at']) as String?;
          final recAt = recRaw != null
              ? DateTime.tryParse(recRaw.trim())?.toLocal()
              : null;
          if (recAt == null) continue;
          if (motoUuid.isNotEmpty && motoUuid != settings.activeMotorcycleId) {
            final targetMoto = localById[motoUuid];
            if (targetMoto != null &&
                (targetMoto.odometerKm == null || targetMoto.odometerKm == 0)) {
              final updatedMoto = targetMoto.copyWith(odometerKm: odoVal);
              await settings.updateMotorcycle(updatedMoto);
              localById[motoUuid] = updatedMoto;
            }
            continue;
          }
          final candidate = OdometerAnchor(
            odometerKm: odoVal,
            timestamp: recAt,
            source: OdometerAnchorSource.fromWireValue(
              item['source'] as String?,
            ),
            previousEstimatedKm: (item['previous_estimated_km'] as num?)
                ?.toDouble(),
            deltaKm: (item['delta_km'] as num?)?.toDouble(),
          );
          if (newestRemoteForActive == null ||
              candidate.timestamp.isAfter(newestRemoteForActive.timestamp)) {
            newestRemoteForActive = candidate;
          }
        }
        if (newestRemoteForActive != null) {
          final applied = await analytics.applyRemoteOdometerAnchor(
            newestRemoteForActive,
          );
          if (applied) {
            await settings.updateMotorcycleProfile(
              odometerKm: newestRemoteForActive.odometerKm,
            );
          }
        }

        // Fusionar tanqueadas remotas (incluidas tanqueadas rápidas con odómetro/volumen en 0)
        final remoteFuelLogs = pullRes.data['fuel_logs'] ?? const [];
        for (final item in remoteFuelLogs) {
          if (item['deleted_at'] != null) continue;
          final remoteId = (item['local_uuid'] as String? ?? '').trim();
          if (remoteId.isEmpty) continue;
          final parsed = FuelLog.fromJson(item);
          if (parsed.id.isEmpty) continue;
          final merged = await fuelService.mergeRemoteLog(parsed);
          if (merged) pulledFuel++;
        }

        // Fusionar recordatorios de mantenimiento remotos por motorcycle_id (LWW)
        final remoteReminders =
            pullRes.data['maintenance_reminders'] ?? const [];
        for (final item in remoteReminders) {
          if (item['deleted_at'] != null) continue;
          final remoteId = (item['local_uuid'] as String? ?? '').trim();
          if (remoteId.isEmpty) continue;
          final parsed = MaintenanceReminder.fromJson(item);
          if (parsed.id.isEmpty) continue;
          final merged = await maintService.mergeRemoteReminder(parsed);
          if (merged) pulledReminders++;
        }

        final remoteTrips = pullRes.data['trip_sessions'] ?? const [];
        for (final item in remoteTrips) {
          if (item['deleted_at'] != null) continue;
          final remoteId = (item['local_uuid'] as String? ?? '').trim();
          if (remoteId.isEmpty) continue;

          final startedAt =
              DateTime.tryParse((item['started_at'] as String? ?? '').trim()) ??
              _clock().toUtc();
          final endedRaw = (item['ended_at'] as String?)?.trim();
          final updatedRaw =
              (item['client_updated_at'] ?? item['updated_at']) as String?;
          final remoteUpdatedAt = updatedRaw != null
              ? DateTime.tryParse(updatedRaw.trim())?.toUtc()
              : null;
          final session = TripSession(
            id: remoteId,
            startedAt: startedAt.toLocal(),
            endedAt: endedRaw != null
                ? DateTime.tryParse(endedRaw)?.toLocal()
                : null,
            distanceKm: (item['distance_km'] as num?)?.toDouble() ?? 0.0,
            durationSeconds: (item['duration_seconds'] as num?)?.toInt() ?? 0,
            mode: TripRecordingMode.fromWireValue(item['mode'] as String?),
            hadExternalNavigation: item['had_external_navigation'] == true,
            pointCount: (item['point_count'] as num?)?.toInt() ?? 0,
            estimatedAvgSpeedKmh:
                (item['estimated_avg_speed_kmh'] as num?)?.toDouble() ?? 0.0,
            odometerStartKm: (item['odometer_start_km'] as num?)?.toDouble(),
            odometerEndKm: (item['odometer_end_km'] as num?)?.toDouble(),
            title: (item['title'] as String?)?.trim(),
            notes: (item['notes'] as String?)?.trim(),
            motorcycleId: (item['motorcycle_local_uuid'] as String?)?.trim(),
            motorcycleName: (item['motorcycle_name'] as String?)?.trim(),
            navigationApp: TripSession.normalizeNavigationApp(
              item['navigation_app']?.toString(),
            ),
            routeStops: TripSession.parseRouteStops(item['route_stops']),
            incompleteGps:
                item['incomplete_gps'] == true ||
                item['incomplete_gps'] == 1 ||
                item['incomplete_gps'] == '1',
            updatedAt: remoteUpdatedAt,
          );
          final merged = await tripTracker.mergeRemoteSession(session);
          if (merged) {
            pulledTrips++;
          }
        }
        if (pulledTrips > 0) {
          await tripTracker.refresh();
        }
        if (kDebugMode) {
          debugPrint(
            '[SyncService] PULL resp -> HTTP=${_apiClient.lastHttpStatusCode}, '
            'viajesRemotos=${remoteTrips.length}, viajesFusionados=$pulledTrips',
          );
        }

        // Fusionar estado de suscripción / prueba gratis de 7 días desde la nube
        if (pullRes.subscription != null) {
          pulledSub = await entitlement.applyRemoteSubscription(
            pullRes.subscription!,
          );
        }
        } finally {
          _suppressAutoSyncSchedule = false;
        }
      }

      final syncedAt = _clock().toUtc();
      _isServerReachable = true;
      _lastErrorDetail = pullRes == null || !pullRes.ok
          ? (_apiClient.lastErrorDetail ?? 'GET /api/sync/pull sin respuesta')
          : null;
      _lastSyncAt = syncedAt;
      _lastDataSyncAt = syncedAt;
      if (!_pendingResync) {
        _hasPendingChanges = false;
        _connectivityRecoveryTimer?.cancel();
        _connectivityRecoveryTimer = null;
        await _persistPendingSync(false);
      }
      await _persistLastSyncAt();

      final pushedSubLabel = pushedSub
          ? ', plan ${entitlement.currentTier.name}'
          : '';
      final warningsPart = pushRes.warnings.isNotEmpty
          ? ' · Avisos: ${pushRes.warnings.join("; ")}'
          : '';
      _lastSyncSummary =
          'Respaldados: $pushedMotos motos, $pushedTrips viajes, '
          '$pushedFuel tanqueadas, $pushedReminders alertas$pushedSubLabel · '
          'Recibidos: $pulledMotos motos, $pulledTrips viajes, '
          '$pulledFuel tanqueadas, $pulledReminders alertas$warningsPart.';

      return CloudSyncResult(
        ok: true,
        pushedMotorcycles: pushedMotos,
        pushedTrips: pushedTrips,
        pushedFuelLogs: pushedFuel,
        pushedReminders: pushedReminders,
        pushedSubscription: pushedSub,
        pulledMotorcycles: pulledMotos,
        pulledTrips: pulledTrips,
        pulledFuelLogs: pulledFuel,
        pulledReminders: pulledReminders,
        pulledSubscription: pulledSub,
        syncedAt: syncedAt,
        message: _lastSyncSummary!,
      );
    } catch (e) {
      _isServerReachable = false;
      _lastErrorDetail =
          _apiClient.lastErrorDetail ??
          'Excepción en syncGarageAndTrips -> ${e.runtimeType}: $e';
      _lastSyncSummary =
          'Error al sincronizar. Verifica tu conexión e intenta nuevamente.';
      return CloudSyncResult(ok: false, message: _lastSyncSummary!);
    } finally {
      _isSyncing = false;
      _safeNotifyListeners();
      if (_pendingResync &&
          !_isDisposed &&
          _autoSyncSettings != null &&
          _resolveAutoSyncToken() != null) {
        _pendingResync = false;
        unawaited(_executeAutoSyncSilently());
      } else {
        _pendingResync = false;
      }
    }
  }

  Future<void> _loadLocalCache() async {
    final prefs = await _resolvePrefs();
    if (prefs == null) return;

    final rawStatus = prefs.getString(remoteStatusCacheKey);
    if (rawStatus != null && rawStatus.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(rawStatus);
        if (decoded is Map<String, dynamic>) {
          _lastRemoteStatus = DeviceStatusResponse.fromJson(decoded);
        } else if (decoded is Map) {
          _lastRemoteStatus = DeviceStatusResponse.fromJson(
            Map<String, dynamic>.from(decoded),
          );
        }
      } catch (_) {}
    }

    final rawSync = prefs.getString(lastSyncAtStorageKey);
    if (rawSync != null && rawSync.trim().isNotEmpty) {
      _lastSyncAt = DateTime.tryParse(rawSync);
    }

    final savedPending = prefs.getBool(pendingSyncStorageKey);
    if (savedPending == true) {
      _hasPendingChanges = true;
    }
  }

  Future<void> _persistPendingSync(bool pending) async {
    final prefs = await _resolvePrefs();
    if (prefs == null) return;
    try {
      await prefs.setBool(pendingSyncStorageKey, pending);
    } catch (_) {}
  }

  Future<void> _persistLocalCache() async {
    final prefs = await _resolvePrefs();
    if (prefs == null) return;
    try {
      if (_lastRemoteStatus != null) {
        await prefs.setString(
          remoteStatusCacheKey,
          jsonEncode(_lastRemoteStatus!.toJson()),
        );
      }
      await _persistLastSyncAt();
    } catch (_) {}
  }

  Future<void> _persistLastSyncAt() async {
    final prefs = await _resolvePrefs();
    if (prefs == null || _lastSyncAt == null) return;
    try {
      await prefs.setString(
        lastSyncAtStorageKey,
        _lastSyncAt!.toUtc().toIso8601String(),
      );
    } catch (_) {}
  }

  void _safeNotifyListeners() {
    if (!_isDisposed) {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    if (_isDisposed) return;
    _isDisposed = true;
    cancelPendingAutoSync();
    if (_ownsApiClient) {
      _apiClient.dispose();
    }
    super.dispose();
  }
}
