import 'dart:math';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Genera y persiste un identificador único UUID v4 (`estela_device_uuid`)
/// por instalación para consultas anónimas local-first y vinculación posterior.
class DeviceIdentityService {
  static const String storageKey = 'estela_device_uuid';

  static DeviceIdentityService? _instance;

  static DeviceIdentityService get instance =>
      _instance ??= DeviceIdentityService();

  @visibleForTesting
  static void setMockInstance(DeviceIdentityService? mock) {
    _instance = mock;
  }

  @visibleForTesting
  static void resetForTesting() {
    _instance = null;
  }

  SharedPreferences? _prefs;
  bool _prefsUnavailable = false;
  final Random _random;
  String? _cachedUuid;

  DeviceIdentityService({SharedPreferences? prefs, Random? random})
    : _prefs = prefs,
      _random = random ?? _createSecureRandom();

  String? get cachedDeviceUuid => _cachedUuid;

  /// Últimos 8 caracteres en mayúsculas del `device_uuid` para diagnóstico compacto.
  String get shortDeviceId {
    final uuid = _cachedUuid;
    if (uuid == null || uuid.isEmpty) return '--------';
    final clean = uuid.replaceAll('-', '');
    if (clean.length <= 8) return clean.toUpperCase();
    return clean.substring(clean.length - 8).toUpperCase();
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

  /// Devuelve el UUID v4 persistido o genera y guarda uno nuevo si es la primera vez.
  Future<String> getOrCreateDeviceUuid() async {
    if (_cachedUuid != null && _cachedUuid!.isNotEmpty) {
      return _cachedUuid!;
    }

    final prefs = await _resolvePrefs();
    final existing = prefs?.getString(storageKey)?.trim();
    if (existing != null && existing.isNotEmpty) {
      _cachedUuid = existing;
      return existing;
    }

    final generated = generateUuidV4(_random);
    _cachedUuid = generated;
    if (prefs != null) {
      try {
        await prefs.setString(storageKey, generated);
      } catch (_) {
        // Fallback en memoria si falla escritura local
      }
    }
    return generated;
  }

  /// Genera un UUID v4 estándar RFC 4122 (`xxxxxxxx-xxxx-4xxx-yxxx-xxxxxxxxxxxx`).
  @visibleForTesting
  static String generateUuidV4([Random? random]) {
    final rng = random ?? _createSecureRandom();
    final bytes = List<int>.generate(16, (_) => rng.nextInt(256));
    bytes[6] = (bytes[6] & 0x0f) | 0x40; // Versión 4
    bytes[8] = (bytes[8] & 0x3f) | 0x80; // Variante RFC 4122

    final hex = bytes
        .map((b) => b.toRadixString(16).padLeft(2, '0'))
        .join();
    return '${hex.substring(0, 8)}-'
        '${hex.substring(8, 12)}-'
        '${hex.substring(12, 16)}-'
        '${hex.substring(16, 20)}-'
        '${hex.substring(20, 32)}';
  }

  static Random _createSecureRandom() {
    try {
      return Random.secure();
    } catch (_) {
      return Random();
    }
  }
}
