import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../app/state/app_settings_state.dart';
import '../../features/fuel_tracker/domain/entities/trip_session.dart';
import '../../features/fuel_tracker/domain/services/trip_distance_tracker.dart';
import '../../features/maintenance/domain/entities/moto_profile.dart';
import 'api_config.dart';
import 'device_identity_service.dart';
import 'estela_api_client.dart';

/// Resumen del resultado de una sincronización manual (`POST /api/sync/push` + `GET /api/sync/pull`).
class CloudSyncResult {
  final bool ok;
  final int pushedMotorcycles;
  final int pushedTrips;
  final int pulledMotorcycles;
  final int pulledTrips;
  final DateTime? syncedAt;
  final String message;

  const CloudSyncResult({
    required this.ok,
    this.pushedMotorcycles = 0,
    this.pushedTrips = 0,
    this.pulledMotorcycles = 0,
    this.pulledTrips = 0,
    this.syncedAt,
    required this.message,
  });

  int get totalSyncedItems =>
      pushedMotorcycles + pushedTrips + pulledMotorcycles + pulledTrips;
}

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
  String? _lastSyncSummary;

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
  String? get lastSyncSummary => _lastSyncSummary;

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

  /// Ejecuta respaldo completo bidireccional (push local + pull de elementos faltantes)
  /// del garaje de motocicletas y el historial de viajes GPS sin sobrescribir datos
  /// locales más recientes.
  Future<CloudSyncResult> syncGarageAndTrips({
    required String bearerToken,
    required AppSettingsState settings,
    required TripDistanceTracker tripTracker,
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

      final nowIso = _clock().toUtc().toIso8601String();
      final activeId = settings.activeMotorcycleId;
      final localGarage = settings.garage;
      final localTrips = tripTracker.sessions;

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
              'has_first_service': m.hasFirstService,
              'first_service_km': m.firstServiceKm,
              'recurring_service_interval_km': m.recurringServiceIntervalKm,
              'chain_interval_km': m.chainIntervalKm,
              'paired_tripper_mac': m.tripperMacAddress,
              'is_primary': m.id == activeId,
              'client_updated_at': nowIso,
            },
          )
          .toList(growable: false);

      final tripsPayload = localTrips
          .map(
            (t) => {
              'local_uuid': t.id,
              'motorcycle_local_uuid': t.motorcycleId ?? activeId,
              'started_at': t.startedAt.toUtc().toIso8601String(),
              'ended_at': t.endedAt?.toUtc().toIso8601String(),
              'distance_km': t.distanceKm,
              'duration_seconds': t.durationSeconds,
              'mode': t.mode.wireValue,
              'had_external_navigation': t.hadExternalNavigation,
              'point_count': t.pointCount,
              'estimated_avg_speed_kmh': t.estimatedAvgSpeedKmh,
              'odometer_start_km': t.odometerStartKm,
              'odometer_end_km': t.odometerEndKm,
              'title': t.title,
              'notes': t.notes,
              'client_updated_at': (t.endedAt ?? t.startedAt)
                  .toUtc()
                  .toIso8601String(),
            },
          )
          .toList(growable: false);

      final pushRes = await _apiClient.syncPush(
        bearerToken: bearerToken,
        payload: {
          'device_uuid': uuid,
          'motorcycles': motorcyclesPayload,
          'trip_sessions': tripsPayload,
        },
      );
      if (_isDisposed) {
        return const CloudSyncResult(ok: false, message: 'Sincronización cancelada.');
      }
      if (pushRes == null || !pushRes.ok) {
        _isServerReachable = false;
        _lastSyncSummary =
            'No se pudo sincronizar con el servidor. Tus datos locales siguen seguros.';
        return CloudSyncResult(ok: false, message: _lastSyncSummary!);
      }

      final pushedMotos =
          pushRes.counts['motorcycles'] ?? motorcyclesPayload.length;
      final pushedTrips =
          pushRes.counts['trip_sessions'] ?? tripsPayload.length;

      // Descargar respaldo remoto y fusionar únicamente registros ausentes localmente
      var pulledMotos = 0;
      var pulledTrips = 0;
      final pullRes = await _apiClient.syncPull(bearerToken: bearerToken);
      if (_isDisposed) {
        return const CloudSyncResult(ok: false, message: 'Sincronización cancelada.');
      }

      if (pullRes != null && pullRes.ok) {
        final existingMotoIds = settings.garage.map((m) => m.id).toSet();
        final remoteMotos = pullRes.data['motorcycles'] ?? const [];
        for (final item in remoteMotos) {
          if (item['deleted_at'] != null) continue;
          final remoteId = (item['local_uuid'] as String? ?? '').trim();
          if (remoteId.isEmpty || existingMotoIds.contains(remoteId)) continue;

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
            color: (item['color'] as String?)?.trim(),
            modelYear: (item['model_year'] as num?)?.toInt(),
            tripperMacAddress: MotoProfile.normalizeMac(
              item['paired_tripper_mac'] as String?,
            ),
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
          existingMotoIds.add(remoteId);
          pulledMotos++;
        }

        final existingTripIds = tripTracker.sessions.map((t) => t.id).toSet();
        final remoteTrips = pullRes.data['trip_sessions'] ?? const [];
        for (final item in remoteTrips) {
          if (item['deleted_at'] != null) continue;
          final remoteId = (item['local_uuid'] as String? ?? '').trim();
          if (remoteId.isEmpty || existingTripIds.contains(remoteId)) continue;

          final startedAt =
              DateTime.tryParse((item['started_at'] as String? ?? '').trim()) ??
              _clock().toUtc();
          final endedRaw = (item['ended_at'] as String?)?.trim();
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
          );
          await tripTracker.repository.save(session);
          existingTripIds.add(remoteId);
          pulledTrips++;
        }
        if (pulledTrips > 0) {
          await tripTracker.refresh();
        }
      }

      final syncedAt = _clock().toUtc();
      _isServerReachable = true;
      _lastSyncAt = syncedAt;
      await _persistLastSyncAt();

      final restoredPart = (pulledMotos > 0 || pulledTrips > 0)
          ? ' · Restaurados: $pulledMotos motos, $pulledTrips viajes'
          : '';
      _lastSyncSummary =
          'Respaldados: $pushedMotos motos, $pushedTrips viajes$restoredPart.';

      return CloudSyncResult(
        ok: true,
        pushedMotorcycles: pushedMotos,
        pushedTrips: pushedTrips,
        pulledMotorcycles: pulledMotos,
        pulledTrips: pulledTrips,
        syncedAt: syncedAt,
        message: _lastSyncSummary!,
      );
    } catch (_) {
      _isServerReachable = false;
      _lastSyncSummary =
          'Error al sincronizar. Verifica tu conexión e intenta nuevamente.';
      return CloudSyncResult(ok: false, message: _lastSyncSummary!);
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
