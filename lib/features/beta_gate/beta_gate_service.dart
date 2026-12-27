import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'beta_gate_config.dart';

/// Motivo técnico de la decisión del Beta Gate.
enum BetaGateReason {
  /// Compilación no-beta (`isBetaBuild == false`): bypass total.
  notBetaBuild,

  /// Beta habilitada por respuesta fresca del servidor.
  activeRemote,

  /// Sin conexión o timeout, pero con caché válida (o sin bloqueo previo) y antes de `hardExpirationDate`.
  failOpenOffline,

  /// Se superó la fecha límite local `hardExpirationDate` (bloquea incluso sin internet).
  hardExpirationReached,

  /// El Kill Switch remoto (`beta_active == false`) desactivó la beta.
  remoteKillSwitch,

  /// El código de versión local es inferior al `min_version_code` exigido.
  versionObsolete,

  /// Se superó la `expiration_date` devuelta por el servidor.
  remoteExpirationReached,
}

/// Respuesta deserializada del endpoint `beta-status.php`.
class BetaGateRemoteStatus {
  final bool betaActive;
  final int minVersionCode;
  final DateTime? expirationDate;
  final String message;
  final String? actionUrl;

  const BetaGateRemoteStatus({
    required this.betaActive,
    required this.minVersionCode,
    this.expirationDate,
    required this.message,
    this.actionUrl,
  });

  Map<String, dynamic> toJson() => {
    'beta_active': betaActive,
    'min_version_code': minVersionCode,
    'expiration_date': expirationDate?.toIso8601String(),
    'message': message,
    'action_url': actionUrl,
  };

  factory BetaGateRemoteStatus.fromJson(Map<String, dynamic> json) {
    final rawActive = json['beta_active'];
    final bool active = rawActive is bool
        ? rawActive
        : (rawActive is num ? rawActive.toInt() == 1 : true);

    final rawMinVer = json['min_version_code'];
    final int minVer = rawMinVer is num
        ? rawMinVer.toInt()
        : (int.tryParse(rawMinVer?.toString() ?? '') ?? 1);

    final rawExp = json['expiration_date']?.toString().trim();
    final DateTime? parsedExp =
        (rawExp != null && rawExp.isNotEmpty) ? DateTime.tryParse(rawExp) : null;

    final rawMsg = json['message']?.toString().trim() ?? '';
    final rawUrl = json['action_url']?.toString().trim();

    return BetaGateRemoteStatus(
      betaActive: active,
      minVersionCode: minVer,
      expirationDate: parsedExp,
      message: rawMsg.isNotEmpty ? rawMsg : BetaGateConfig.defaultExpiredMessage,
      actionUrl: (rawUrl != null && rawUrl.isNotEmpty) ? rawUrl : null,
    );
  }
}

/// Resultado evaluado de acceso a la aplicación Beta.
class BetaGateDecision {
  final bool isAllowed;
  final BetaGateReason reason;
  final String message;
  final String? actionUrl;
  final bool fromCache;

  const BetaGateDecision({
    required this.isAllowed,
    required this.reason,
    required this.message,
    this.actionUrl,
    this.fromCache = false,
  });

  factory BetaGateDecision.allowed({
    required BetaGateReason reason,
    bool fromCache = false,
  }) => BetaGateDecision(
    isAllowed: true,
    reason: reason,
    message: '',
    fromCache: fromCache,
  );

  factory BetaGateDecision.blocked({
    required BetaGateReason reason,
    required String message,
    String? actionUrl,
    bool fromCache = false,
  }) => BetaGateDecision(
    isAllowed: false,
    reason: reason,
    message: message,
    actionUrl: actionUrl,
    fromCache: fromCache,
  );
}

/// Servicio aislado de control de expiración y Kill Switch para la Beta de REstelar.
///
/// Reglas de operación:
/// 1. Si `isBetaBuild == false`, siempre permite acceso inmediato.
/// 2. Si el reloj local supera `hardExpirationDate`, bloquea incluso sin internet.
/// 3. Si el endpoint responde HTTP 200 JSON válido, guarda caché en `SharedPreferences`
///    y evalúa `beta_active`, `min_version_code` y `expiration_date`.
/// 4. Si hay error de red / timeout / servidor caído, aplica **fail-open** usando la
///    última caché válida (sin bloquear al motero en zona sin cobertura mientras no venza
///    `hardExpirationDate`).
class BetaGateService {
  static const String cacheStorageKey = 'restelar_beta_gate_cache_v1';

  static BetaGateService? _instance;
  static BetaGateService get instance => _instance ??= BetaGateService();

  @visibleForTesting
  static void setMockInstance(BetaGateService? mock) {
    _instance = mock;
  }

  final bool isBetaBuild;
  final String betaStatusUrl;
  final DateTime hardExpirationDate;
  final int currentVersionCode;
  final Duration requestTimeout;
  final http.Client _httpClient;
  final bool _ownsHttpClient;
  final SharedPreferences? _injectedPrefs;
  final DateTime Function() _clock;

  BetaGateService({
    this.isBetaBuild = BetaGateConfig.isBetaBuild,
    this.betaStatusUrl = BetaGateConfig.betaStatusUrl,
    DateTime? hardExpirationDate,
    this.currentVersionCode = BetaGateConfig.currentVersionCode,
    this.requestTimeout = BetaGateConfig.requestTimeout,
    http.Client? httpClient,
    SharedPreferences? prefs,
    DateTime Function()? clock,
  }) : hardExpirationDate =
           hardExpirationDate ?? BetaGateConfig.hardExpirationDate,
       _httpClient = httpClient ?? http.Client(),
       _ownsHttpClient = httpClient == null,
       _injectedPrefs = prefs,
       _clock = clock ?? DateTime.now;

  /// Evalúa de forma síncrona el estado local inmediato (fecha dura local) antes
  /// de esperar red, evitando pantallas bloqueadas innecesariamente al abrir.
  BetaGateDecision evaluateLocalQuickCheck() {
    if (!isBetaBuild) {
      return BetaGateDecision.allowed(reason: BetaGateReason.notBetaBuild);
    }
    if (_clock().isAfter(hardExpirationDate)) {
      return BetaGateDecision.blocked(
        reason: BetaGateReason.hardExpirationReached,
        message: BetaGateConfig.defaultExpiredMessage,
      );
    }
    return BetaGateDecision.allowed(
      reason: BetaGateReason.failOpenOffline,
      fromCache: true,
    );
  }

  /// Ejecuta la validación completa (fecha local dura + consulta HTTP con timeout
  /// de 3 s + fallback a caché local).
  Future<BetaGateDecision> checkAccess() async {
    if (!isBetaBuild) {
      return BetaGateDecision.allowed(reason: BetaGateReason.notBetaBuild);
    }

    final now = _clock();
    final cached = await _loadCachedStatus();

    // 1. Respaldo offline duro: si pasó hardExpirationDate, bloquear siempre.
    if (now.isAfter(hardExpirationDate)) {
      return BetaGateDecision.blocked(
        reason: BetaGateReason.hardExpirationReached,
        message: cached?.message ?? BetaGateConfig.defaultExpiredMessage,
        actionUrl: cached?.actionUrl,
        fromCache: cached != null,
      );
    }

    // 2. Intentar consultar el endpoint remoto con timeout corto (3 s).
    final remote = await _fetchRemoteStatus();
    if (remote != null) {
      await _saveCachedStatus(remote);
      return _evaluateStatus(remote, now: now, fromCache: false);
    }

    // 3. Sin red / timeout: fail-open apoyado en la última caché válida.
    if (cached != null) {
      final cachedDecision = _evaluateStatus(cached, now: now, fromCache: true);
      if (!cachedDecision.isAllowed) {
        return cachedDecision;
      }
      return BetaGateDecision.allowed(
        reason: BetaGateReason.failOpenOffline,
        fromCache: true,
      );
    }

    // Si nunca hubo caché previa y no hay señal, permitir rodar mientras no venza hardExpirationDate.
    return BetaGateDecision.allowed(
      reason: BetaGateReason.failOpenOffline,
      fromCache: false,
    );
  }

  BetaGateDecision _evaluateStatus(
    BetaGateRemoteStatus status, {
    required DateTime now,
    required bool fromCache,
  }) {
    if (!status.betaActive) {
      return BetaGateDecision.blocked(
        reason: BetaGateReason.remoteKillSwitch,
        message: status.message,
        actionUrl: status.actionUrl,
        fromCache: fromCache,
      );
    }

    if (currentVersionCode < status.minVersionCode) {
      final msg = status.message.trim().isNotEmpty
          ? status.message
          : BetaGateConfig.defaultUpdateRequiredMessage;
      return BetaGateDecision.blocked(
        reason: BetaGateReason.versionObsolete,
        message: msg,
        actionUrl: status.actionUrl,
        fromCache: fromCache,
      );
    }

    if (status.expirationDate != null && now.isAfter(status.expirationDate!)) {
      return BetaGateDecision.blocked(
        reason: BetaGateReason.remoteExpirationReached,
        message: status.message,
        actionUrl: status.actionUrl,
        fromCache: fromCache,
      );
    }

    return BetaGateDecision.allowed(
      reason: fromCache
          ? BetaGateReason.failOpenOffline
          : BetaGateReason.activeRemote,
      fromCache: fromCache,
    );
  }

  Future<BetaGateRemoteStatus?> _fetchRemoteStatus() async {
    try {
      final uri = Uri.tryParse(betaStatusUrl.trim());
      if (uri == null ||
          !uri.hasScheme ||
          (uri.scheme != 'http' && uri.scheme != 'https')) {
        return null;
      }

      final response = await _httpClient
          .get(uri, headers: const {'Accept': 'application/json'})
          .timeout(requestTimeout);
      if (response.statusCode != 200) return null;

      final rawBody = utf8.decode(response.bodyBytes, allowMalformed: true);
      final decoded = jsonDecode(rawBody);
      if (decoded is! Map<String, dynamic>) return null;
      if (!decoded.containsKey('beta_active')) return null;

      return BetaGateRemoteStatus.fromJson(decoded);
    } catch (_) {
      return null;
    }
  }

  Future<SharedPreferences?> _resolvePrefs() async {
    if (_injectedPrefs != null) return _injectedPrefs;
    try {
      return await SharedPreferences.getInstance();
    } catch (_) {
      return null;
    }
  }

  Future<BetaGateRemoteStatus?> _loadCachedStatus() async {
    try {
      final prefs = await _resolvePrefs();
      final raw = prefs?.getString(cacheStorageKey);
      if (raw == null || raw.trim().isEmpty) return null;
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return null;
      return BetaGateRemoteStatus.fromJson(decoded);
    } catch (_) {
      return null;
    }
  }

  Future<void> _saveCachedStatus(BetaGateRemoteStatus status) async {
    try {
      final prefs = await _resolvePrefs();
      await prefs?.setString(cacheStorageKey, jsonEncode(status.toJson()));
    } catch (_) {}
  }

  void dispose() {
    if (_ownsHttpClient) {
      _httpClient.close();
    }
  }
}
