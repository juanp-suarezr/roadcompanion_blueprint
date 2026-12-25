import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'api_config.dart';
import 'device_identity_service.dart';
import 'estela_api_client.dart';

/// Sesión autenticada persistida localmente tras validar Google Sign-In
/// contra `POST /api/auth/google`.
class EstelaUserSession {
  final int userId;
  final String email;
  final String displayName;
  final String? photoUrl;
  final String bearerToken;
  final DateTime signedInAt;

  const EstelaUserSession({
    required this.userId,
    required this.email,
    required this.displayName,
    this.photoUrl,
    required this.bearerToken,
    required this.signedInAt,
  });

  String get initials {
    final source = displayName.trim().isNotEmpty ? displayName.trim() : email;
    final parts = source.split(RegExp(r'\s+')).where((p) => p.isNotEmpty).toList();
    if (parts.isEmpty) return 'E';
    if (parts.length == 1) return parts.first.substring(0, 1).toUpperCase();
    return '${parts.first[0]}${parts[1][0]}'.toUpperCase();
  }

  bool get hasCloudToken => bearerToken.trim().isNotEmpty;

  Map<String, dynamic> toJson() => {
    'user_id': userId,
    'email': email,
    'display_name': displayName,
    if (photoUrl != null && photoUrl!.trim().isNotEmpty) 'photo_url': photoUrl,
    'bearer_token': bearerToken,
    'signed_in_at': signedInAt.toUtc().toIso8601String(),
  };

  factory EstelaUserSession.fromJson(Map<String, dynamic> json) {
    final rawToken = (json['bearer_token'] as String? ?? '').trim();
    final rawEmail = (json['email'] as String? ?? '').trim();
    final rawName = (json['display_name'] as String? ?? '').trim();
    final rawPhoto = (json['photo_url'] ?? json['avatar_url']) as String?;
    final signedInRaw = json['signed_in_at'] as String?;
    final rawId = json['user_id'] ?? json['id'];
    final parsedUserId = rawId is num
        ? rawId.toInt()
        : int.tryParse(rawId?.toString() ?? '') ?? 0;

    return EstelaUserSession(
      userId: parsedUserId,
      email: rawEmail,
      displayName: rawName.isNotEmpty ? rawName : rawEmail,
      photoUrl: (rawPhoto != null && rawPhoto.trim().isNotEmpty)
          ? rawPhoto.trim()
          : null,
      bearerToken: rawToken,
      signedInAt:
          (signedInRaw != null ? DateTime.tryParse(signedInRaw) : null) ??
          DateTime.now().toUtc(),
    );
  }
}

/// Resultado de autenticación obtenido del cliente nativo de Google Sign-In.
class GoogleSignInAccountResult {
  final String? idToken;
  final String email;
  final String? displayName;
  final String? photoUrl;

  const GoogleSignInAccountResult({
    this.idToken,
    required this.email,
    this.displayName,
    this.photoUrl,
  });
}

/// Contrato desacoplado para obtener un `idToken` de Google Sign-In.
abstract class GoogleSignInTokenProvider {
  /// Inicia el flujo interactivo de Google Sign-In y retorna el `idToken` OAuth,
  /// o `null` si el usuario canceló la selección de cuenta.
  Future<String?> requestIdToken({required String serverClientId});

  /// Cierra la sesión en el cliente nativo de Google Sign-In.
  Future<void> signOut();
}

/// Extensión opcional de [GoogleSignInTokenProvider] que además expone el
/// perfil básico devuelto por Google (`email`, `displayName`, `photoUrl`) y
/// restauración silenciosa (`signInSilently`).
abstract class GoogleSignInAccountProvider
    implements GoogleSignInTokenProvider {
  Future<GoogleSignInAccountResult?> requestAccount({
    required String serverClientId,
  });

  Future<GoogleSignInAccountResult?> restoreSilently({
    required String serverClientId,
  });
}

/// Implementación productiva sobre `google_sign_in`.
class DefaultGoogleSignInTokenProvider implements GoogleSignInAccountProvider {
  GoogleSignIn? _googleSignIn;

  GoogleSignIn _resolveClient(String serverClientId) {
    return _googleSignIn ??= GoogleSignIn(
      serverClientId: serverClientId.trim().isNotEmpty
          ? serverClientId.trim()
          : null,
      scopes: const ['email', 'profile'],
    );
  }

  Future<GoogleSignInAccountResult?> _extractAccountResult(
    GoogleSignInAccount? account,
  ) async {
    if (account == null) return null;
    String? token;
    try {
      final auth = await account.authentication;
      final raw = auth.idToken?.trim();
      if (raw != null && raw.isNotEmpty) {
        token = raw;
      }
    } catch (_) {
      token = null;
    }
    return GoogleSignInAccountResult(
      idToken: token,
      email: account.email.trim(),
      displayName: account.displayName?.trim(),
      photoUrl: account.photoUrl?.trim(),
    );
  }

  @override
  Future<GoogleSignInAccountResult?> requestAccount({
    required String serverClientId,
  }) async {
    final client = _resolveClient(serverClientId);
    final account = await client.signIn();
    return _extractAccountResult(account);
  }

  @override
  Future<GoogleSignInAccountResult?> restoreSilently({
    required String serverClientId,
  }) async {
    try {
      final client = _resolveClient(serverClientId);
      final account = await client.signInSilently();
      return await _extractAccountResult(account);
    } catch (_) {
      return null;
    }
  }

  @override
  Future<String?> requestIdToken({required String serverClientId}) async {
    final res = await requestAccount(serverClientId: serverClientId);
    return res?.idToken;
  }

  @override
  Future<void> signOut() async {
    try {
      await _googleSignIn?.signOut();
    } catch (_) {}
  }
}

/// Servicio opcional y local-first de autenticación con Google Sign-In.
///
/// - Nunca obliga a iniciar sesión para usar la app offline.
/// - Al autenticarse, intercambia el `idToken` en `POST /api/auth/google` y
///   guarda localmente el Bearer token y los datos básicos del usuario.
/// - `signOut()` limpia únicamente las credenciales locales sin borrar motos,
///   viajes, tanqueadas ni recordatorios.
class AuthService extends ChangeNotifier {
  static const String sessionStorageKey = 'estela_auth_session_v1';

  static AuthService? _instance;

  static AuthService get instance => _instance ??= AuthService();

  @visibleForTesting
  static void setMockInstance(AuthService? mock) {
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
  final GoogleSignInTokenProvider _tokenProvider;
  final String _serverClientId;
  final String _appVersion;
  final DateTime Function() _clock;

  SharedPreferences? _prefs;
  bool _prefsUnavailable = false;
  bool _initialized = false;
  bool _isDisposed = false;
  bool _isBusy = false;

  EstelaUserSession? _session;
  String? _lastErrorMessage;

  AuthService({
    EstelaApiClient? apiClient,
    DeviceIdentityService? deviceIdentityService,
    GoogleSignInTokenProvider? tokenProvider,
    SharedPreferences? prefs,
    String serverClientId = ApiConfig.googleWebClientId,
    String appVersion = ApiConfig.appVersion,
    DateTime Function()? clock,
  }) : _apiClient = apiClient ?? EstelaApiClient(),
       _ownsApiClient = apiClient == null,
       _deviceIdentityService =
           deviceIdentityService ?? DeviceIdentityService.instance,
       _tokenProvider = tokenProvider ?? DefaultGoogleSignInTokenProvider(),
       _prefs = prefs,
       _serverClientId = serverClientId,
       _appVersion = appVersion,
       _clock = clock ?? DateTime.now;

  bool get isInitialized => _initialized;
  bool get isBusy => _isBusy;
  bool get isSignedIn =>
      _session != null &&
      (_session!.bearerToken.trim().isNotEmpty ||
          _session!.email.trim().isNotEmpty);
  bool get hasCloudToken => _session?.hasCloudToken ?? false;
  EstelaUserSession? get session => _session;
  String? get bearerToken {
    final t = _session?.bearerToken.trim();
    return (t != null && t.isNotEmpty) ? t : null;
  }

  String? get lastErrorMessage => _lastErrorMessage;
  String get serverClientId => _serverClientId;

  /// Limpia el último aviso/error de autenticación en memoria sin cerrar sesión.
  void clearLastError() {
    _lastErrorMessage = null;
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

  /// Restaura la sesión local guardada en `SharedPreferences` sin bloquear el arranque.
  /// Si aún no hay sesión guardada, intenta restaurar silenciosamente la cuenta
  /// de Google activa en el dispositivo (si el proveedor lo soporta).
  Future<void> initialize() async {
    if (_isDisposed) return;

    final prefs = await _resolvePrefs();
    final raw = prefs?.getString(sessionStorageKey);
    if (raw != null && raw.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          final parsed = EstelaUserSession.fromJson(
            Map<String, dynamic>.from(decoded),
          );
          if (parsed.bearerToken.isNotEmpty || parsed.email.isNotEmpty) {
            _session = parsed;
          }
        }
      } catch (_) {}
    }

    _initialized = true;
    _safeNotifyListeners();

    if (_session == null && _tokenProvider is GoogleSignInAccountProvider) {
      unawaited(tryRestoreSilentSession());
    }
  }

  /// Intenta restaurar silenciosamente una cuenta Google ya autenticada en el
  /// dispositivo (sin abrir ningún diálogo interactivo).
  Future<bool> tryRestoreSilentSession() async {
    if (_isDisposed || _isBusy || isSignedIn) return isSignedIn;
    final provider = _tokenProvider;
    if (provider is! GoogleSignInAccountProvider) return false;

    try {
      final account = await provider.restoreSilently(
        serverClientId: _serverClientId,
      );
      if (_isDisposed || account == null || account.email.isEmpty) {
        return false;
      }
      return await _completeSessionFromAccount(account);
    } catch (_) {
      return false;
    }
  }

  /// Garantiza contar con un Bearer token válido del backend antes de sincronizar.
  /// Si la sesión estaba en modo local (autenticada en Google sin token nube aún),
  /// solicita un nuevo `idToken` silencioso y lo intercambia en `POST /api/auth/google`.
  Future<String?> ensureCloudToken() async {
    final existing = bearerToken;
    if (existing != null && existing.isNotEmpty) return existing;
    if (_isDisposed || _session == null) return null;

    final provider = _tokenProvider;
    if (provider is GoogleSignInAccountProvider) {
      final silent = await provider.restoreSilently(
        serverClientId: _serverClientId,
      );
      if (silent != null &&
          silent.idToken != null &&
          silent.idToken!.trim().isNotEmpty) {
        await _completeSessionFromAccount(silent);
        return bearerToken;
      }
    }
    return bearerToken;
  }

  Future<bool> _completeSessionFromAccount(
    GoogleSignInAccountResult account,
  ) async {
    final idToken = account.idToken?.trim();
    GoogleAuthResponse? authRes;

    if (idToken != null && idToken.isNotEmpty) {
      final deviceUuid = await _deviceIdentityService.getOrCreateDeviceUuid();
      if (_isDisposed) return false;
      authRes = await _apiClient.authWithGoogle(
        idToken: idToken,
        deviceUuid: deviceUuid,
        appVersion: _appVersion,
      );
      if (_isDisposed) return false;
    }

    if (authRes != null && authRes.ok && authRes.token.isNotEmpty) {
      final userMap = authRes.user;
      final rawId = userMap['id'];
      final userId = rawId is num
          ? rawId.toInt()
          : int.tryParse(rawId?.toString() ?? '') ?? 0;
      final serverEmail = (userMap['email'] as String? ?? '').trim();
      final serverName = (userMap['display_name'] as String? ?? '').trim();
      final serverPhoto = (userMap['avatar_url'] as String?)?.trim();

      final email = serverEmail.isNotEmpty ? serverEmail : account.email;
      final displayName = serverName.isNotEmpty
          ? serverName
          : ((account.displayName != null && account.displayName!.isNotEmpty)
                ? account.displayName!
                : email);
      final photoUrl = (serverPhoto != null && serverPhoto.isNotEmpty)
          ? serverPhoto
          : account.photoUrl;

      _session = EstelaUserSession(
        userId: userId,
        email: email,
        displayName: displayName,
        photoUrl: photoUrl,
        bearerToken: authRes.token,
        signedInAt: _clock().toUtc(),
      );
      _lastErrorMessage = null;
      await _persistSession();
      _safeNotifyListeners();
      return true;
    }

    // Modo local-first: Google autenticó correctamente la cuenta del usuario,
    // así que mostramos y persistimos su cuenta aunque el servidor esté temporalmente
    // sin conexión (el token de nube se renueva al sincronizar con internet).
    if (account.email.isNotEmpty) {
      final displayName =
          (account.displayName != null && account.displayName!.isNotEmpty)
          ? account.displayName!
          : account.email;
      _session = EstelaUserSession(
        userId: _session?.userId ?? 0,
        email: account.email,
        displayName: displayName,
        photoUrl: account.photoUrl,
        bearerToken: _session?.bearerToken ?? '',
        signedInAt: _clock().toUtc(),
      );
      _lastErrorMessage = null;
      await _persistSession();
      _safeNotifyListeners();
      return true;
    }

    _lastErrorMessage =
        'No se pudo validar tu cuenta en el servidor. Verifica tu conexión e intenta nuevamente.';
    _safeNotifyListeners();
    return false;
  }

  /// Ejecuta Google Sign-In interactivo, valida el `idToken` en `POST /api/auth/google`
  /// y persiste localmente el Bearer token y perfil básico del usuario.
  Future<bool> signInWithGoogle() async {
    if (_isDisposed || _isBusy) return false;

    _isBusy = true;
    _lastErrorMessage = null;
    _safeNotifyListeners();

    try {
      final provider = _tokenProvider;
      if (provider is GoogleSignInAccountProvider) {
        final account = await provider.requestAccount(
          serverClientId: _serverClientId,
        );
        if (_isDisposed) return false;
        if (account == null) {
          _lastErrorMessage = 'Inicio de sesión con Google cancelado.';
          return false;
        }
        return await _completeSessionFromAccount(account);
      }

      final idToken = await provider.requestIdToken(
        serverClientId: _serverClientId,
      );
      if (_isDisposed) return false;

      if (idToken == null || idToken.trim().isEmpty) {
        _lastErrorMessage = 'Inicio de sesión con Google cancelado.';
        return false;
      }

      final deviceUuid = await _deviceIdentityService.getOrCreateDeviceUuid();
      if (_isDisposed) return false;

      final authRes = await _apiClient.authWithGoogle(
        idToken: idToken,
        deviceUuid: deviceUuid,
        appVersion: _appVersion,
      );
      if (_isDisposed) return false;

      if (authRes == null || !authRes.ok || authRes.token.isEmpty) {
        _lastErrorMessage =
            'No se pudo validar tu cuenta en el servidor. Verifica tu conexión e intenta nuevamente.';
        return false;
      }

      final userMap = authRes.user;
      final rawId = userMap['id'];
      final userId = rawId is num
          ? rawId.toInt()
          : int.tryParse(rawId?.toString() ?? '') ?? 0;
      final email = (userMap['email'] as String? ?? '').trim();
      final displayName = (userMap['display_name'] as String? ?? '').trim();
      final photoUrl = (userMap['avatar_url'] as String?)?.trim();

      _session = EstelaUserSession(
        userId: userId,
        email: email,
        displayName: displayName.isNotEmpty ? displayName : email,
        photoUrl: (photoUrl != null && photoUrl.isNotEmpty) ? photoUrl : null,
        bearerToken: authRes.token,
        signedInAt: _clock().toUtc(),
      );
      _lastErrorMessage = null;
      await _persistSession();
      return true;
    } catch (_) {
      if (_isDisposed) return false;
      _lastErrorMessage =
          'Error al iniciar sesión con Google. Intenta de nuevo en unos momentos.';
      return false;
    } finally {
      _isBusy = false;
      _safeNotifyListeners();
    }
  }

  /// Cierra la sesión local sin borrar viajes, motos, tanqueadas ni recordatorios.
  Future<void> signOut() async {
    if (_isDisposed) return;

    _isBusy = true;
    _lastErrorMessage = null;
    _safeNotifyListeners();

    try {
      await _tokenProvider.signOut();
      _session = null;
      final prefs = await _resolvePrefs();
      await prefs?.remove(sessionStorageKey);
    } catch (_) {
      _session = null;
    } finally {
      _isBusy = false;
      _safeNotifyListeners();
    }
  }

  Future<void> _persistSession() async {
    final prefs = await _resolvePrefs();
    if (prefs == null || _session == null) return;
    try {
      await prefs.setString(
        sessionStorageKey,
        jsonEncode(_session!.toJson()),
      );
    } catch (_) {}
  }

  void _safeNotifyListeners() {
    if (!_isDisposed) notifyListeners();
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
