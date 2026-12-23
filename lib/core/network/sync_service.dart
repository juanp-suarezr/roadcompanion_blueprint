import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'api_config.dart';
import 'device_identity_service.dart';
import 'estela_api_client.dart';

/// Servicio local-first de estado remoto, caché de `app_config` y sincronización
/// idempotente (`POST /api/sync/push` y `GET /api/sync/pull`) con la API de Estela.
///
/// Nunca bloquea el arranque ni sobrescribe datos locales cuando no hay conexión.
class SyncService extends ChangeNotifier {
  static const String remoteStatusCacheKey = 'estela_remote_status_cache_v1';
  static const String lastSyncAtStorageKey = 'estela_last_sync_at_v1';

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

  String? _deviceUuid;
  DeviceStatusResponse? _lastRemoteStatus;
  DateTime? _lastSyncAt;
  String? _lastHealthMessage;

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

  /// Etiqueta legible para la UI de Ajustes.
  String get connectionStatusLabel => _isServerReachable
      ? 'Conectado a $hostDisplayName'
      : 'Sin conexión (modo local activo)';

  String? get lastHealthMessage => _lastHealthMessage;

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
      _lastHealthMessage = 'Conectado a $hostDisplayName';
      await _persistLocalCache();
      _safeNotifyListeners();
      return response;
    }

    _isServerReachable = false;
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
      _lastHealthMessage = 'Conectado a $hostDisplayName';
    } else {
      _isServerReachable = false;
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
        _lastSyncAt = _clock().toUtc();
        await _persistLastSyncAt();
      } else {
        _isServerReachable = false;
      }
      return response;
    } finally {
      _isSyncing = false;
      _safeNotifyListeners();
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
        _lastSyncAt = _clock().toUtc();
        await _persistLastSyncAt();
      } else {
        _isServerReachable = false;
      }
      return response;
    } finally {
      _isSyncing = false;
      _safeNotifyListeners();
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
    if (_ownsApiClient) {
      _apiClient.dispose();
    }
    super.dispose();
  }
}
