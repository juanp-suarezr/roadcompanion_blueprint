import 'dart:async';
import 'dart:convert';
import 'package:http/http.dart' as http;

import 'api_config.dart';

/// Respuesta de `GET /api/health`.
class HealthCheckResponse {
  final bool ok;
  final String service;
  final String version;
  final String env;
  final String database;
  final DateTime? serverTimeUtc;

  const HealthCheckResponse({
    required this.ok,
    required this.service,
    required this.version,
    required this.env,
    required this.database,
    this.serverTimeUtc,
  });

  bool get isHealthy => ok && database == 'connected';

  factory HealthCheckResponse.fromJson(Map<String, dynamic> json) {
    return HealthCheckResponse(
      ok: json['ok'] == true,
      service: (json['service'] as String? ?? 'estela-api').trim(),
      version: (json['version'] as String? ?? '').trim(),
      env: (json['env'] as String? ?? '').trim(),
      database: (json['database'] as String? ?? '').trim(),
      serverTimeUtc: _parseIsoDate(json['server_time_utc']),
    );
  }
}

/// Configuración remota pública entregada en `app_config` por `POST /api/device/status`.
class RemoteAppConfig {
  final bool adsEnabledFree;
  final bool adsEnabledPro;
  final String minAppVersion;
  final String latestAppVersion;
  final bool forceUpdate;
  final String betaMessage;
  final bool betaBannerEnabled;
  final int trialDays;
  final int trialTripsLimit;
  final bool placesV2Enabled;

  const RemoteAppConfig({
    this.adsEnabledFree = true,
    this.adsEnabledPro = false,
    this.minAppVersion = '1.0.0',
    this.latestAppVersion = '1.0.0',
    this.forceUpdate = false,
    this.betaMessage = '',
    this.betaBannerEnabled = false,
    this.trialDays = 7,
    this.trialTripsLimit = 7,
    this.placesV2Enabled = false,
  });

  Map<String, dynamic> toJson() => {
    'ads_enabled_free': adsEnabledFree,
    'ads_enabled_pro': adsEnabledPro,
    'min_app_version': minAppVersion,
    'latest_app_version': latestAppVersion,
    'force_update': forceUpdate,
    'beta_message': betaMessage,
    'beta_banner_enabled': betaBannerEnabled,
    'trial_days': trialDays,
    'trial_trips_limit': trialTripsLimit,
    'places_v2_enabled': placesV2Enabled,
  };

  factory RemoteAppConfig.fromJson(Map<String, dynamic> json) {
    return RemoteAppConfig(
      adsEnabledFree: _asBool(json['ads_enabled_free'], defaultValue: true),
      adsEnabledPro: _asBool(json['ads_enabled_pro'], defaultValue: false),
      minAppVersion: (json['min_app_version'] as String? ?? '1.0.0').trim(),
      latestAppVersion: (json['latest_app_version'] as String? ?? '1.0.0')
          .trim(),
      forceUpdate: _asBool(json['force_update'], defaultValue: false),
      betaMessage: (json['beta_message'] as String? ?? '').trim(),
      betaBannerEnabled: _asBool(
        json['beta_banner_enabled'],
        defaultValue: false,
      ),
      trialDays: (json['trial_days'] as num?)?.toInt() ?? 7,
      trialTripsLimit: (json['trial_trips_limit'] as num?)?.toInt() ?? 7,
      placesV2Enabled: _asBool(json['places_v2_enabled'], defaultValue: false),
    );
  }
}

/// Estado remoto de suscripción entregado por el servidor (`subscription`).
class RemoteSubscriptionStatus {
  final String plan;
  final String status;
  final String provider;
  final String? productId;
  final DateTime? expiresAt;
  final DateTime? trialStartedAt;
  final DateTime? trialExpiresAt;
  final int trialTripsUsed;
  final int trialTripsLimit;
  final Map<String, bool> featureOverrides;
  final bool? explicitIsPro;

  const RemoteSubscriptionStatus({
    this.plan = 'free',
    this.status = 'active',
    this.provider = 'offline_trial',
    this.productId,
    this.expiresAt,
    this.trialStartedAt,
    this.trialExpiresAt,
    this.trialTripsUsed = 0,
    this.trialTripsLimit = 7,
    this.featureOverrides = const {},
    this.explicitIsPro,
  });

  bool get isPro {
    if (explicitIsPro != null) return explicitIsPro!;
    return status == 'active' &&
        (plan == 'pro' || plan == 'plus' || plan == 'trial');
  }

  Map<String, dynamic> toJson() => {
    'plan': plan,
    'status': status,
    'provider': provider,
    'product_id': productId,
    'expires_at': expiresAt?.toUtc().toIso8601String(),
    'trial_started_at': trialStartedAt?.toUtc().toIso8601String(),
    'trial_expires_at': trialExpiresAt?.toUtc().toIso8601String(),
    'trial_trips_used': trialTripsUsed,
    'trial_trips_limit': trialTripsLimit,
    'is_pro': isPro,
    'feature_overrides': featureOverrides,
  };

  factory RemoteSubscriptionStatus.fromJson(Map<String, dynamic> json) {
    final overrides = <String, bool>{};
    final rawOverrides = json['feature_overrides'];
    if (rawOverrides is Map) {
      for (final entry in rawOverrides.entries) {
        if (entry.value is bool) {
          overrides[entry.key.toString()] = entry.value as bool;
        }
      }
    }

    return RemoteSubscriptionStatus(
      plan: (json['plan'] as String? ?? 'free').trim(),
      status: (json['status'] as String? ?? 'active').trim(),
      provider: (json['provider'] as String? ?? 'offline_trial').trim(),
      productId: json['product_id'] as String?,
      expiresAt: _parseIsoDate(json['expires_at']),
      trialStartedAt: _parseIsoDate(json['trial_started_at']),
      trialExpiresAt: _parseIsoDate(json['trial_expires_at']),
      trialTripsUsed: (json['trial_trips_used'] as num?)?.toInt() ?? 0,
      trialTripsLimit: (json['trial_trips_limit'] as num?)?.toInt() ?? 7,
      featureOverrides: Map<String, bool>.unmodifiable(overrides),
      explicitIsPro: json['is_pro'] is bool ? json['is_pro'] as bool : null,
    );
  }
}

/// Respuesta completa de `POST /api/device/status`.
class DeviceStatusResponse {
  final bool ok;
  final DateTime? serverTimeUtc;
  final String deviceUuid;
  final int? linkedUserId;
  final RemoteSubscriptionStatus subscription;
  final bool adsEnabled;
  final RemoteAppConfig appConfig;
  final bool updateRequired;

  const DeviceStatusResponse({
    required this.ok,
    this.serverTimeUtc,
    required this.deviceUuid,
    this.linkedUserId,
    required this.subscription,
    required this.adsEnabled,
    required this.appConfig,
    this.updateRequired = false,
  });

  Map<String, dynamic> toJson() => {
    'ok': ok,
    'server_time_utc': serverTimeUtc?.toUtc().toIso8601String(),
    'device': {
      'device_uuid': deviceUuid,
      'linked_user_id': linkedUserId,
    },
    'subscription': subscription.toJson(),
    'ads': {'enabled': adsEnabled},
    'app_config': appConfig.toJson(),
    'update_required': updateRequired,
  };

  factory DeviceStatusResponse.fromJson(Map<String, dynamic> json) {
    final deviceMap = json['device'] is Map
        ? Map<String, dynamic>.from(json['device'] as Map)
        : const <String, dynamic>{};
    final subMap = json['subscription'] is Map
        ? Map<String, dynamic>.from(json['subscription'] as Map)
        : const <String, dynamic>{};
    final adsMap = json['ads'] is Map
        ? Map<String, dynamic>.from(json['ads'] as Map)
        : const <String, dynamic>{};
    final cfgMap = json['app_config'] is Map
        ? Map<String, dynamic>.from(json['app_config'] as Map)
        : const <String, dynamic>{};

    return DeviceStatusResponse(
      ok: json['ok'] == true,
      serverTimeUtc: _parseIsoDate(json['server_time_utc']),
      deviceUuid: (deviceMap['device_uuid'] as String? ?? '').trim(),
      linkedUserId: (deviceMap['linked_user_id'] as num?)?.toInt(),
      subscription: RemoteSubscriptionStatus.fromJson(subMap),
      adsEnabled: _asBool(adsMap['enabled'], defaultValue: true),
      appConfig: RemoteAppConfig.fromJson(cfgMap),
      updateRequired: _asBool(json['update_required'], defaultValue: false),
    );
  }
}

/// Respuesta de `POST /api/auth/google` (preparada para integración de Google Sign-In).
class GoogleAuthResponse {
  final bool ok;
  final String token;
  final String tokenType;
  final int expiresIn;
  final Map<String, dynamic> user;
  final RemoteSubscriptionStatus subscription;
  final bool adsEnabled;

  const GoogleAuthResponse({
    required this.ok,
    required this.token,
    this.tokenType = 'Bearer',
    this.expiresIn = 0,
    this.user = const {},
    required this.subscription,
    this.adsEnabled = false,
  });

  factory GoogleAuthResponse.fromJson(Map<String, dynamic> json) {
    final userMap = json['user'] is Map
        ? Map<String, dynamic>.from(json['user'] as Map)
        : const <String, dynamic>{};
    final subMap = json['subscription'] is Map
        ? Map<String, dynamic>.from(json['subscription'] as Map)
        : const <String, dynamic>{};
    final adsMap = json['ads'] is Map
        ? Map<String, dynamic>.from(json['ads'] as Map)
        : const <String, dynamic>{};

    return GoogleAuthResponse(
      ok: json['ok'] == true,
      token: (json['token'] as String? ?? '').trim(),
      tokenType: (json['token_type'] as String? ?? 'Bearer').trim(),
      expiresIn: (json['expires_in'] as num?)?.toInt() ?? 0,
      user: Map<String, dynamic>.unmodifiable(userMap),
      subscription: RemoteSubscriptionStatus.fromJson(subMap),
      adsEnabled: _asBool(adsMap['enabled'], defaultValue: false),
    );
  }
}

/// Respuesta de `POST /api/sync/push`.
class SyncPushResponse {
  final bool ok;
  final DateTime? serverTimeUtc;
  final Map<String, int> counts;
  final List<String> warnings;

  const SyncPushResponse({
    required this.ok,
    this.serverTimeUtc,
    this.counts = const {},
    this.warnings = const [],
  });

  factory SyncPushResponse.fromJson(Map<String, dynamic> json) {
    final counts = <String, int>{};
    if (json['counts'] is Map) {
      for (final entry in (json['counts'] as Map).entries) {
        if (entry.value is num) {
          counts[entry.key.toString()] = (entry.value as num).toInt();
        }
      }
    }
    final warnings = <String>[];
    if (json['warnings'] is List) {
      for (final item in (json['warnings'] as List)) {
        warnings.add(item.toString());
      }
    }
    return SyncPushResponse(
      ok: json['ok'] == true,
      serverTimeUtc: _parseIsoDate(json['server_time_utc']),
      counts: Map<String, int>.unmodifiable(counts),
      warnings: List<String>.unmodifiable(warnings),
    );
  }
}

/// Respuesta de `GET /api/sync/pull`.
class SyncPullResponse {
  final bool ok;
  final DateTime? serverTimeUtc;
  final DateTime? since;
  final RemoteSubscriptionStatus? subscription;
  final Map<String, List<Map<String, dynamic>>> data;

  const SyncPullResponse({
    required this.ok,
    this.serverTimeUtc,
    this.since,
    this.subscription,
    this.data = const {},
  });

  factory SyncPullResponse.fromJson(Map<String, dynamic> json) {
    final parsedData = <String, List<Map<String, dynamic>>>{};
    if (json['data'] is Map) {
      for (final entry in (json['data'] as Map).entries) {
        if (entry.value is List) {
          parsedData[entry.key.toString()] = (entry.value as List)
              .whereType<Map>()
              .map((e) => Map<String, dynamic>.from(e))
              .toList(growable: false);
        }
      }
    }
    RemoteSubscriptionStatus? subscription;
    if (json['subscription'] is Map) {
      subscription = RemoteSubscriptionStatus.fromJson(
        Map<String, dynamic>.from(json['subscription'] as Map),
      );
    }
    return SyncPullResponse(
      ok: json['ok'] == true,
      serverTimeUtc: _parseIsoDate(json['server_time_utc']),
      since: _parseIsoDate(json['since']),
      subscription: subscription,
      data: Map<String, List<Map<String, dynamic>>>.unmodifiable(parsedData),
    );
  }
}

/// Negocio o aliado comunitario del directorio (`GET /api/places`).
class DirectoryPlace {
  final int id;
  final String? slug;
  final String name;
  final String category;
  final String? description;
  final String? address;
  final String? city;
  final String? department;
  final String? departmentCode;
  final String? municipalityCode;
  final String countryCode;
  final double? latitude;
  final double? longitude;
  final double? distanceKm;
  final String? phone;
  final String? whatsapp;
  final String? websiteUrl;
  final String? instagramHandle;
  final String? openingHours;
  final bool isRoyalEnfieldSpecialist;
  final bool isVerifiedAlly;
  final String allyTier;
  final String? benefitSummary;
  final double ratingAvg;
  final int ratingCount;

  const DirectoryPlace({
    required this.id,
    this.slug,
    required this.name,
    required this.category,
    this.description,
    this.address,
    this.city,
    this.department,
    this.departmentCode,
    this.municipalityCode,
    this.countryCode = 'CO',
    this.latitude,
    this.longitude,
    this.distanceKm,
    this.phone,
    this.whatsapp,
    this.websiteUrl,
    this.instagramHandle,
    this.openingHours,
    this.isRoyalEnfieldSpecialist = false,
    this.isVerifiedAlly = false,
    this.allyTier = 'community',
    this.benefitSummary,
    this.ratingAvg = 0.0,
    this.ratingCount = 0,
  });

  bool get hasPhone => phone != null && phone!.trim().isNotEmpty;

  String? get cleanedWhatsAppDigits {
    final raw = (whatsapp?.trim().isNotEmpty == true ? whatsapp : phone)?.trim();
    if (raw == null || raw.isEmpty) return null;
    final digits = raw.replaceAll(RegExp(r'[^0-9]'), '');
    if (digits.isEmpty) return null;
    if (digits.length == 10 && countryCode.toUpperCase() == 'CO') {
      return '57$digits';
    }
    return digits;
  }

  bool get hasWhatsApp => cleanedWhatsAppDigits != null;

  bool get isMapWebsite {
    final url = websiteUrl?.toLowerCase() ?? '';
    return url.contains('maps.app.goo.gl') ||
        url.contains('google.com/maps') ||
        url.contains('goo.gl/maps');
  }

  /// URL directa de mapa (URL de Google Maps guardada o generada desde lat/lng).
  String? get mapUrl {
    if (isMapWebsite) return websiteUrl!.trim();
    if (latitude != null && longitude != null) {
      return 'https://www.google.com/maps/search/?api=1&query=$latitude,$longitude';
    }
    return null;
  }

  bool get hasMapUrl => mapUrl != null;

  /// URL web informativa (cuando `websiteUrl` no es un enlace de mapa).
  String? get infoWebsiteUrl {
    final url = websiteUrl?.trim();
    if (url == null || url.isEmpty || isMapWebsite) return null;
    return url;
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'slug': slug,
    'name': name,
    'category': category,
    'description': description,
    'address': address,
    'city': city,
    'department': department,
    'department_code': departmentCode,
    'municipality_code': municipalityCode,
    'country_code': countryCode,
    'latitude': latitude,
    'longitude': longitude,
    'distance_km': distanceKm,
    'phone': phone,
    'whatsapp': whatsapp,
    'website_url': websiteUrl,
    'instagram_handle': instagramHandle,
    'opening_hours': openingHours,
    'is_royal_enfield_specialist': isRoyalEnfieldSpecialist,
    'is_verified_ally': isVerifiedAlly,
    'ally_tier': allyTier,
    'benefit_summary': benefitSummary,
    'rating_avg': ratingAvg,
    'rating_count': ratingCount,
  };

  factory DirectoryPlace.fromJson(Map<String, dynamic> json) {
    return DirectoryPlace(
      id: (json['id'] as num?)?.toInt() ?? 0,
      slug: (json['slug'] as String?)?.trim(),
      name: (json['name'] as String? ?? '').trim(),
      category: (json['category'] as String? ?? 'taller').trim().toLowerCase(),
      description: (json['description'] as String?)?.trim(),
      address: (json['address'] as String?)?.trim(),
      city: (json['city'] as String?)?.trim(),
      department: (json['department'] as String?)?.trim(),
      departmentCode: _trimOrNull(json['department_code']),
      municipalityCode: _trimOrNull(json['municipality_code']),
      countryCode: (json['country_code'] as String? ?? 'CO').trim(),
      latitude: (json['latitude'] as num?)?.toDouble(),
      longitude: (json['longitude'] as num?)?.toDouble(),
      distanceKm: (json['distance_km'] as num?)?.toDouble(),
      phone: (json['phone'] as String?)?.trim(),
      whatsapp: (json['whatsapp'] as String?)?.trim(),
      websiteUrl: (json['website_url'] as String?)?.trim(),
      instagramHandle: (json['instagram_handle'] as String?)?.trim(),
      openingHours: (json['opening_hours'] as String?)?.trim(),
      isRoyalEnfieldSpecialist: _asBool(
        json['is_royal_enfield_specialist'],
        defaultValue: false,
      ),
      isVerifiedAlly: _asBool(json['is_verified_ally'], defaultValue: false),
      allyTier: (json['ally_tier'] as String? ?? 'community').trim(),
      benefitSummary: (json['benefit_summary'] as String?)?.trim(),
      ratingAvg: (json['rating_avg'] as num?)?.toDouble() ?? 0.0,
      ratingCount: (json['rating_count'] as num?)?.toInt() ?? 0,
    );
  }
}

/// Respuesta de `GET /api/places`.
class PlacesDirectoryResponse {
  final bool ok;
  final int count;
  final List<String> cities;
  final List<DirectoryPlace> places;

  const PlacesDirectoryResponse({
    required this.ok,
    required this.count,
    this.cities = const [],
    this.places = const [],
  });

  factory PlacesDirectoryResponse.fromJson(Map<String, dynamic> json) {
    final rawPlaces = json['places'];
    final places = rawPlaces is List
        ? rawPlaces
              .whereType<Map>()
              .map((e) => DirectoryPlace.fromJson(Map<String, dynamic>.from(e)))
              .toList(growable: false)
        : const <DirectoryPlace>[];

    final rawCities = json['cities'];
    final cities = rawCities is List
        ? rawCities
              .map((e) => e.toString().trim())
              .where((s) => s.isNotEmpty)
              .toList(growable: false)
        : const <String>[];

    return PlacesDirectoryResponse(
      ok: json['ok'] == true,
      count: (json['count'] as num?)?.toInt() ?? places.length,
      cities: List<String>.unmodifiable(cities),
      places: List<DirectoryPlace>.unmodifiable(places),
    );
  }
}

/// Departamento oficial del catálogo DIVIPOLA (`GET /api/divipola/departments`).
class DivipolaDepartment {
  final String code;
  final String name;
  final String slug;
  final int placesCount;

  const DivipolaDepartment({
    required this.code,
    required this.name,
    required this.slug,
    this.placesCount = 0,
  });

  Map<String, dynamic> toJson() => {
    'code': code,
    'name': name,
    'slug': slug,
    'places_count': placesCount,
  };

  factory DivipolaDepartment.fromJson(Map<String, dynamic> json) {
    return DivipolaDepartment(
      code: (json['code']?.toString() ?? '').trim(),
      name: (json['name'] as String? ?? '').trim(),
      slug: (json['slug'] as String? ?? '').trim().toLowerCase(),
      placesCount: (json['places_count'] as num?)?.toInt() ?? 0,
    );
  }
}

/// Municipio oficial del catálogo DIVIPOLA (`GET /api/divipola/municipalities`).
class DivipolaMunicipality {
  final String code;
  final String departmentCode;
  final String name;
  final String slug;
  final int placesCount;

  const DivipolaMunicipality({
    required this.code,
    required this.departmentCode,
    required this.name,
    required this.slug,
    this.placesCount = 0,
  });

  Map<String, dynamic> toJson() => {
    'code': code,
    'department_code': departmentCode,
    'name': name,
    'slug': slug,
    'places_count': placesCount,
  };

  factory DivipolaMunicipality.fromJson(Map<String, dynamic> json) {
    return DivipolaMunicipality(
      code: (json['code']?.toString() ?? '').trim(),
      departmentCode: (json['department_code']?.toString() ?? '').trim(),
      name: (json['name'] as String? ?? '').trim(),
      slug: (json['slug'] as String? ?? '').trim().toLowerCase(),
      placesCount: (json['places_count'] as num?)?.toInt() ?? 0,
    );
  }
}

/// Marca de motocicleta del catálogo remoto/local (`GET /api/brands`, `POST /api/brands`).
class MotorcycleBrand {
  final int id;
  final String name;
  final String slug;
  final bool isVerified;

  const MotorcycleBrand({
    this.id = 0,
    required this.name,
    required this.slug,
    this.isVerified = false,
  });

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'slug': slug,
    'is_verified': isVerified,
  };

  factory MotorcycleBrand.fromJson(Map<String, dynamic> json) {
    return MotorcycleBrand(
      id: (json['id'] as num?)?.toInt() ?? 0,
      name: (json['name'] as String? ?? '').trim(),
      slug: (json['slug'] as String? ?? '').trim().toLowerCase(),
      isVerified: _asBool(json['is_verified'], defaultValue: false),
    );
  }
}

/// Cliente HTTP tolerante a fallos para la API REST de Estela.
///
/// Todos los métodos aplican timeouts cortos y capturan errores de red, TLS,
/// timeout o formato JSON retornando `null` en lugar de propagar excepciones a la UI.
class EstelaApiClient {
  static const int _maxRecentErrors = 5;

  final http.Client _httpClient;
  final bool _ownsClient;
  final String baseUrl;
  final Duration timeout;
  final Duration syncPushTimeout;

  String? _lastErrorDetail;
  int? _lastHttpStatusCode;
  String? _lastEndpoint;
  DateTime? _lastErrorAt;
  final List<String> _recentErrors = <String>[];

  EstelaApiClient({
    http.Client? httpClient,
    String? baseUrl,
    this.timeout = ApiConfig.defaultTimeout,
    Duration? syncPushTimeout,
  }) : _httpClient = httpClient ?? http.Client(),
       _ownsClient = httpClient == null,
       baseUrl = (baseUrl ?? ApiConfig.baseUrl).trim(),
       syncPushTimeout =
           syncPushTimeout ??
           (timeout == ApiConfig.defaultTimeout
               ? ApiConfig.syncPushTimeout
               : timeout);

  String get hostDisplayName => ApiConfig.hostFromUrl(baseUrl);

  /// Detalle técnico exacto del último error HTTP o de red (para diagnóstico).
  String? get lastErrorDetail => _lastErrorDetail;

  /// Último código HTTP recibido (o `null` si falló antes de recibir respuesta).
  int? get lastHttpStatusCode => _lastHttpStatusCode;

  /// Último endpoint invocado (ej. `POST /api/sync/push`).
  String? get lastEndpoint => _lastEndpoint;

  /// Marca temporal UTC del último error de red/HTTP.
  DateTime? get lastErrorAt => _lastErrorAt;

  /// Historial corto (hasta 5) de errores recientes de red/HTTP con timestamp UTC.
  List<String> get recentErrors => List<String>.unmodifiable(_recentErrors);

  /// Limpia todo el historial en memoria de errores HTTP/red registrados.
  void clearErrorHistory() {
    _lastErrorDetail = null;
    _lastHttpStatusCode = null;
    _lastEndpoint = null;
    _lastErrorAt = null;
    _recentErrors.clear();
  }

  void _recordError(String detail, {int? statusCode}) {
    final now = DateTime.now().toUtc();
    _lastHttpStatusCode = statusCode;
    _lastErrorDetail = detail;
    _lastErrorAt = now;
    final stamp = now.toIso8601String();
    _recentErrors.add('[$stamp] $detail');
    if (_recentErrors.length > _maxRecentErrors) {
      _recentErrors.removeAt(0);
    }
  }

  void _clearLastError({int? statusCode}) {
    _lastHttpStatusCode = statusCode;
    _lastErrorDetail = null;
  }

  String _compactSnippet(String raw, {int maxChars = 240}) {
    final singleLine = raw.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (singleLine.length <= maxChars) return singleLine;
    return '${singleLine.substring(0, maxChars)}…';
  }

  /// Verifica disponibilidad del servidor y conexión MySQL (`GET /api/health`).
  Future<HealthCheckResponse?> checkHealth() async {
    final json = await _getJson('/api/health');
    if (json == null) return null;
    try {
      return HealthCheckResponse.fromJson(json);
    } catch (_) {
      return null;
    }
  }

  /// Consulta `app_config`, anuncios y suscripción vigente para un `device_uuid`
  /// (`POST /api/device/status`), incluso sin sesión iniciada.
  Future<DeviceStatusResponse?> fetchDeviceStatus({
    required String deviceUuid,
    required String appVersion,
    String platform = 'android',
    String? osVersion,
    String? deviceModel,
    String? bearerToken,
  }) async {
    final payload = <String, dynamic>{
      'device_uuid': deviceUuid,
      'platform': platform,
      'app_version': appVersion,
      if (osVersion != null && osVersion.isNotEmpty) 'os_version': osVersion,
      if (deviceModel != null && deviceModel.isNotEmpty)
        'device_model': deviceModel,
    };

    final json = await _postJson(
      '/api/device/status',
      payload,
      bearerToken: bearerToken,
    );
    if (json == null) return null;
    try {
      return DeviceStatusResponse.fromJson(json);
    } catch (_) {
      return null;
    }
  }

  /// Intercambia un `id_token` de Google Sign-In por un Bearer token de Estela
  /// vinculando `device_uuid` (`POST /api/auth/google`). Preparado para Tarea 5.
  Future<GoogleAuthResponse?> authWithGoogle({
    required String idToken,
    required String deviceUuid,
    String platform = 'android',
    String appVersion = ApiConfig.appVersion,
    String? osVersion,
    String? deviceModel,
  }) async {
    final payload = <String, dynamic>{
      'id_token': idToken,
      'device_uuid': deviceUuid,
      'platform': platform,
      'app_version': appVersion,
      if (osVersion != null && osVersion.isNotEmpty) 'os_version': osVersion,
      if (deviceModel != null && deviceModel.isNotEmpty)
        'device_model': deviceModel,
    };

    final json = await _postJson('/api/auth/google', payload);
    if (json == null) return null;
    try {
      return GoogleAuthResponse.fromJson(json);
    } catch (_) {
      return null;
    }
  }

  /// Envía cambios locales en lote con upsert idempotente por `local_uuid`
  /// (`POST /api/sync/push`).
  Future<SyncPushResponse?> syncPush({
    required String bearerToken,
    required Map<String, dynamic> payload,
  }) async {
    if (bearerToken.trim().isEmpty) return null;
    final json = await _postJson(
      '/api/sync/push',
      payload,
      bearerToken: bearerToken,
      requestTimeout: syncPushTimeout,
    );
    if (json == null) return null;
    try {
      return SyncPushResponse.fromJson(json);
    } catch (_) {
      return null;
    }
  }

  /// Descarga cambios remotos desde [sinceIso] o respaldo completo si se omite
  /// (`GET /api/sync/pull`).
  Future<SyncPullResponse?> syncPull({
    required String bearerToken,
    String? sinceIso,
  }) async {
    if (bearerToken.trim().isEmpty) return null;
    final query = (sinceIso != null && sinceIso.trim().isNotEmpty)
        ? {'since': sinceIso.trim()}
        : null;
    final json = await _getJson(
      '/api/sync/pull',
      queryParameters: query,
      bearerToken: bearerToken,
    );
    if (json == null) return null;
    try {
      return SyncPullResponse.fromJson(json);
    } catch (_) {
      return null;
    }
  }

  /// Consulta el directorio de negocios y aliados (`GET /api/places`) con filtros
  /// opcionales por departamento/municipio DIVIPOLA, ciudad, categoría, texto `q`
  /// o coordenadas `lat`/`lng`.
  Future<PlacesDirectoryResponse?> fetchPlaces({
    String? departmentCode,
    String? municipalityCode,
    String? city,
    String? category,
    String? query,
    double? lat,
    double? lng,
    double? radiusKm,
    bool onlyRoyalEnfield = false,
    int limit = 100,
  }) async {
    final params = <String, String>{
      'limit': limit.clamp(1, 200).toString(),
      if (departmentCode != null && departmentCode.trim().isNotEmpty)
        'department_code': departmentCode.trim(),
      if (municipalityCode != null && municipalityCode.trim().isNotEmpty)
        'municipality_code': municipalityCode.trim(),
      if (city != null && city.trim().isNotEmpty) 'city': city.trim(),
      if (category != null && category.trim().isNotEmpty)
        'category': category.trim().toLowerCase(),
      if (query != null && query.trim().isNotEmpty) 'q': query.trim(),
      if (lat != null && lng != null) ...{
        'lat': lat.toString(),
        'lng': lng.toString(),
        if (radiusKm != null) 'radius_km': radiusKm.toString(),
      },
      if (onlyRoyalEnfield) 'only_re': '1',
    };

    final json = await _getJson('/api/places', queryParameters: params);
    if (json == null) return null;
    try {
      return PlacesDirectoryResponse.fromJson(json);
    } catch (_) {
      return null;
    }
  }

  /// Obtiene el catálogo de departamentos DIVIPOLA (`GET /api/divipola/departments`).
  Future<List<DivipolaDepartment>?> fetchDepartments({
    bool onlyWithPlaces = false,
  }) async {
    final params = onlyWithPlaces ? const {'only_with_places': '1'} : null;
    final json = await _getJson(
      '/api/divipola/departments',
      queryParameters: params,
    );
    if (json == null || json['ok'] != true) return null;
    final rawList = json['departments'];
    if (rawList is! List) return null;
    try {
      return rawList
          .whereType<Map>()
          .map(
            (e) => DivipolaDepartment.fromJson(Map<String, dynamic>.from(e)),
          )
          .where((d) => d.code.isNotEmpty && d.name.isNotEmpty)
          .toList(growable: false);
    } catch (_) {
      return null;
    }
  }

  /// Obtiene el catálogo de municipios DIVIPOLA (`GET /api/divipola/municipalities`).
  Future<List<DivipolaMunicipality>?> fetchMunicipalities({
    String? departmentCode,
    bool onlyWithPlaces = false,
  }) async {
    final params = <String, String>{
      if (departmentCode != null && departmentCode.trim().isNotEmpty)
        'department_code': departmentCode.trim(),
      if (onlyWithPlaces) 'only_with_places': '1',
    };
    final json = await _getJson(
      '/api/divipola/municipalities',
      queryParameters: params.isEmpty ? null : params,
    );
    if (json == null || json['ok'] != true) return null;
    final rawList = json['municipalities'];
    if (rawList is! List) return null;
    try {
      return rawList
          .whereType<Map>()
          .map(
            (e) => DivipolaMunicipality.fromJson(Map<String, dynamic>.from(e)),
          )
          .where(
            (m) =>
                m.code.isNotEmpty &&
                m.departmentCode.isNotEmpty &&
                m.name.isNotEmpty,
          )
          .toList(growable: false);
    } catch (_) {
      return null;
    }
  }

  /// Obtiene la lista ordenada de marcas de motocicletas (`GET /api/brands`).
  Future<List<MotorcycleBrand>?> fetchBrands() async {
    final json = await _getJson('/api/brands');
    if (json == null || json['ok'] != true) return null;
    final rawList = json['brands'];
    if (rawList is! List) return null;
    try {
      return rawList
          .whereType<Map>()
          .map((e) => MotorcycleBrand.fromJson(Map<String, dynamic>.from(e)))
          .where((b) => b.name.isNotEmpty)
          .toList(growable: false);
    } catch (_) {
      return null;
    }
  }

  /// Registra una nueva marca en el catálogo compartido de forma idempotente (`POST /api/brands`).
  Future<MotorcycleBrand?> createBrand(String name) async {
    final clean = name.trim();
    if (clean.length < 2) return null;
    final json = await _postJson('/api/brands', {'name': clean});
    if (json == null || json['ok'] != true) return null;
    final rawBrand = json['brand'];
    if (rawBrand is! Map) return null;
    try {
      final brand = MotorcycleBrand.fromJson(
        Map<String, dynamic>.from(rawBrand),
      );
      return brand.name.isNotEmpty ? brand : null;
    } catch (_) {
      return null;
    }
  }

  Future<Map<String, dynamic>?> _getJson(
    String path, {
    Map<String, String>? queryParameters,
    String? bearerToken,
  }) async {
    final endpoint = 'GET $path';
    _lastEndpoint = endpoint;
    try {
      final uri = ApiConfig.endpoint(
        path,
        base: baseUrl,
        queryParameters: queryParameters,
      );
      final response = await _httpClient
          .get(uri, headers: _buildHeaders(bearerToken: bearerToken))
          .timeout(timeout);
      return _decodeSuccessBody(response, endpoint: endpoint);
    } catch (e) {
      _recordError('$endpoint -> ${e.runtimeType}: ${_compactSnippet(e.toString())}');
      return null;
    }
  }

  Future<Map<String, dynamic>?> _postJson(
    String path,
    Map<String, dynamic> body, {
    String? bearerToken,
    Duration? requestTimeout,
  }) async {
    final endpoint = 'POST $path';
    _lastEndpoint = endpoint;
    try {
      final uri = ApiConfig.endpoint(path, base: baseUrl);
      final response = await _httpClient
          .post(
            uri,
            headers: _buildHeaders(
              bearerToken: bearerToken,
              includeContentType: true,
            ),
            body: jsonEncode(body),
          )
          .timeout(requestTimeout ?? timeout);
      return _decodeSuccessBody(response, endpoint: endpoint);
    } catch (e) {
      _recordError('$endpoint -> ${e.runtimeType}: ${_compactSnippet(e.toString())}');
      return null;
    }
  }

  Map<String, String> _buildHeaders({
    String? bearerToken,
    bool includeContentType = false,
  }) {
    final headers = <String, String>{
      'Accept': 'application/json',
      if (includeContentType) 'Content-Type': 'application/json; charset=utf-8',
    };
    if (bearerToken != null && bearerToken.trim().isNotEmpty) {
      headers['Authorization'] = 'Bearer ${bearerToken.trim()}';
    }
    return headers;
  }

  Map<String, dynamic>? _decodeSuccessBody(
    http.Response response, {
    required String endpoint,
  }) {
    final decodedBody = response.bodyBytes.isNotEmpty
        ? utf8.decode(response.bodyBytes, allowMalformed: true)
        : '';
    if (response.statusCode < 200 || response.statusCode >= 300) {
      final snippet = _compactSnippet(decodedBody);
      _recordError(
        '$endpoint -> HTTP ${response.statusCode}${snippet.isNotEmpty ? ": $snippet" : ""}',
        statusCode: response.statusCode,
      );
      return null;
    }
    if (decodedBody.trim().isEmpty) {
      _recordError(
        '$endpoint -> HTTP ${response.statusCode} (cuerpo vacío)',
        statusCode: response.statusCode,
      );
      return null;
    }
    try {
      final decoded = jsonDecode(decodedBody);
      if (decoded is Map<String, dynamic>) {
        if (decoded['ok'] == false) {
          final err = _compactSnippet(
            (decoded['error'] ?? decoded['message'] ?? decodedBody).toString(),
          );
          _recordError(
            '$endpoint -> HTTP ${response.statusCode} ok=false: $err',
            statusCode: response.statusCode,
          );
        } else {
          _clearLastError(statusCode: response.statusCode);
        }
        return decoded;
      }
      if (decoded is Map) {
        _clearLastError(statusCode: response.statusCode);
        return Map<String, dynamic>.from(decoded);
      }
      _recordError(
        '$endpoint -> HTTP ${response.statusCode} (JSON inesperado)',
        statusCode: response.statusCode,
      );
      return null;
    } catch (e) {
      _recordError(
        '$endpoint -> HTTP ${response.statusCode} JSON inválido (${e.runtimeType}): ${_compactSnippet(decodedBody, maxChars: 140)}',
        statusCode: response.statusCode,
      );
      return null;
    }
  }

  void dispose() {
    if (_ownsClient) {
      _httpClient.close();
    }
  }
}

DateTime? _parseIsoDate(dynamic raw) {
  if (raw is! String || raw.trim().isEmpty) return null;
  return DateTime.tryParse(raw.trim());
}

String? _trimOrNull(dynamic raw) {
  if (raw == null) return null;
  final str = raw.toString().trim();
  return str.isEmpty ? null : str;
}

bool _asBool(dynamic raw, {required bool defaultValue}) {
  if (raw is bool) return raw;
  if (raw is num) return raw != 0;
  if (raw is String) {
    final norm = raw.trim().toLowerCase();
    if (norm == '1' || norm == 'true' || norm == 'yes') return true;
    if (norm == '0' || norm == 'false' || norm == 'no') return false;
  }
  return defaultValue;
}
