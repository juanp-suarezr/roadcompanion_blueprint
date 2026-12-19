import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';

import '../../domain/entities/trip_session.dart';
import '../../domain/repositories/trip_session_repository.dart';

/// Implementación ligera offline de [TripSessionRepository] sobre `shared_preferences`.
///
/// Usa la clave `rc_trip_sessions_v1` y fallback seguro en memoria si [SharedPreferences]
/// no está disponible en el entorno de ejecución.
class SharedPreferencesTripSessionRepository implements TripSessionRepository {
  static const String storageKey = 'rc_trip_sessions_v1';

  static SharedPreferencesTripSessionRepository? _instance;

  static SharedPreferencesTripSessionRepository get instance =>
      _instance ??= SharedPreferencesTripSessionRepository();

  SharedPreferences? _prefs;
  final List<TripSession> _memoryFallback = [];
  bool _useMemoryFallback = false;

  SharedPreferencesTripSessionRepository({SharedPreferences? prefs})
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
  Future<List<TripSession>> loadAll() async {
    final prefs = await _resolvePrefs();
    if (prefs == null) {
      final sorted = List<TripSession>.from(_memoryFallback)
        ..sort((a, b) => b.startedAt.compareTo(a.startedAt));
      return List<TripSession>.unmodifiable(sorted);
    }

    final raw = prefs.getString(storageKey);
    if (raw == null || raw.trim().isEmpty) return const [];

    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];
      final sessions = <TripSession>[];
      for (final item in decoded) {
        if (item is Map<String, dynamic>) {
          final parsed = TripSession.fromJson(item);
          if (parsed.id.isNotEmpty) sessions.add(parsed);
        } else if (item is Map) {
          final parsed = TripSession.fromJson(Map<String, dynamic>.from(item));
          if (parsed.id.isNotEmpty) sessions.add(parsed);
        }
      }
      sessions.sort((a, b) => b.startedAt.compareTo(a.startedAt));
      return List<TripSession>.unmodifiable(sessions);
    } catch (_) {
      return const [];
    }
  }

  @override
  Future<void> save(TripSession session) async {
    final existing = List<TripSession>.from(await loadAll());
    existing.removeWhere((item) => item.id == session.id);
    existing.add(session);
    existing.sort((a, b) => b.startedAt.compareTo(a.startedAt));
    await _persist(existing);
  }

  @override
  Future<void> delete(String id) async {
    final existing = List<TripSession>.from(await loadAll());
    existing.removeWhere((item) => item.id == id);
    await _persist(existing);
  }

  @override
  Future<void> clear() async {
    await _persist(const []);
  }

  Future<void> _persist(List<TripSession> sessions) async {
    final prefs = await _resolvePrefs();
    if (prefs == null) {
      _memoryFallback
        ..clear()
        ..addAll(sessions);
      return;
    }

    if (sessions.isEmpty) {
      await prefs.remove(storageKey);
      return;
    }

    await prefs.setString(
      storageKey,
      jsonEncode(sessions.map((e) => e.toJson()).toList()),
    );
  }
}
