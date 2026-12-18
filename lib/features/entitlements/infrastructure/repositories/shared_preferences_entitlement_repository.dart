import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';

import '../../domain/entities/entitlement_snapshot.dart';
import '../../domain/repositories/entitlement_repository.dart';

/// Implementación ligera offline de [EntitlementRepository] sobre `shared_preferences`.
///
/// Usa la clave `rc_entitlement_state_v1` y ofrece fallback seguro en memoria
/// si [SharedPreferences] no está disponible en el entorno de ejecución.
class SharedPreferencesEntitlementRepository implements EntitlementRepository {
  static const String storageKey = 'rc_entitlement_state_v1';

  static SharedPreferencesEntitlementRepository? _instance;

  static SharedPreferencesEntitlementRepository get instance =>
      _instance ??= SharedPreferencesEntitlementRepository();

  SharedPreferences? _prefs;
  EntitlementSnapshot? _memoryFallback;
  bool _useMemoryFallback = false;

  SharedPreferencesEntitlementRepository({SharedPreferences? prefs})
    : _prefs = prefs;

  Future<SharedPreferences?> _resolvePrefs() async {
    if (_prefs != null) return _prefs;
    if (_useMemoryFallback) return null;
    try {
      _prefs = await SharedPreferences.getInstance();
      return _prefs;
    } catch (_) {
      _useMemoryFallback = true;
      return null;
    }
  }

  @override
  Future<EntitlementSnapshot?> load() async {
    final prefs = await _resolvePrefs();
    if (prefs == null) return _memoryFallback;

    final raw = prefs.getString(storageKey);
    if (raw == null || raw.trim().isEmpty) return null;

    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) {
        return EntitlementSnapshot.fromJson(decoded);
      }
      if (decoded is Map) {
        return EntitlementSnapshot.fromJson(Map<String, dynamic>.from(decoded));
      }
      return null;
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> save(EntitlementSnapshot snapshot) async {
    final prefs = await _resolvePrefs();
    if (prefs == null) {
      _memoryFallback = snapshot;
      return;
    }
    await prefs.setString(storageKey, jsonEncode(snapshot.toJson()));
  }

  @override
  Future<void> clear() async {
    final prefs = await _resolvePrefs();
    if (prefs == null) {
      _memoryFallback = null;
      return;
    }
    await prefs.remove(storageKey);
  }
}
