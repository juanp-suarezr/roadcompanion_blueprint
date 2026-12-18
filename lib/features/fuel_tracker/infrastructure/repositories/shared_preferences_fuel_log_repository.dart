import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';

import '../../domain/entities/fuel_log.dart';
import '../../domain/repositories/fuel_log_repository.dart';

/// Implementación ligera offline de [FuelLogRepository] sobre `shared_preferences`.
///
/// Usa la clave `rc_fuel_logs_v1` y fallback seguro en memoria si [SharedPreferences]
/// no está disponible en el entorno de ejecución.
class SharedPreferencesFuelLogRepository implements FuelLogRepository {
  static const String storageKey = 'rc_fuel_logs_v1';

  static SharedPreferencesFuelLogRepository? _instance;

  static SharedPreferencesFuelLogRepository get instance =>
      _instance ??= SharedPreferencesFuelLogRepository();

  SharedPreferences? _prefs;
  final List<FuelLog> _memoryFallback = [];
  bool _useMemoryFallback = false;

  SharedPreferencesFuelLogRepository({SharedPreferences? prefs})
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
  Future<List<FuelLog>> loadAll() async {
    final prefs = await _resolvePrefs();
    if (prefs == null) {
      final sorted = List<FuelLog>.from(_memoryFallback)
        ..sort((a, b) => b.timestamp.compareTo(a.timestamp));
      return List<FuelLog>.unmodifiable(sorted);
    }

    final raw = prefs.getString(storageKey);
    if (raw == null || raw.trim().isEmpty) return const [];

    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];
      final logs = <FuelLog>[];
      for (final item in decoded) {
        if (item is Map<String, dynamic>) {
          final parsed = FuelLog.fromJson(item);
          if (parsed.id.isNotEmpty) logs.add(parsed);
        } else if (item is Map) {
          final parsed = FuelLog.fromJson(Map<String, dynamic>.from(item));
          if (parsed.id.isNotEmpty) logs.add(parsed);
        }
      }
      logs.sort((a, b) => b.timestamp.compareTo(a.timestamp));
      return List<FuelLog>.unmodifiable(logs);
    } catch (_) {
      return const [];
    }
  }

  @override
  Future<void> add(FuelLog log) async {
    final existing = List<FuelLog>.from(await loadAll());
    existing.removeWhere((item) => item.id == log.id);
    existing.add(log);
    existing.sort((a, b) => b.timestamp.compareTo(a.timestamp));
    await _persist(existing);
  }

  @override
  Future<void> delete(String id) async {
    final existing = List<FuelLog>.from(await loadAll());
    existing.removeWhere((item) => item.id == id);
    await _persist(existing);
  }

  @override
  Future<void> clear() async {
    await _persist(const []);
  }

  Future<void> _persist(List<FuelLog> logs) async {
    final prefs = await _resolvePrefs();
    if (prefs == null) {
      _memoryFallback
        ..clear()
        ..addAll(logs);
      return;
    }

    if (logs.isEmpty) {
      await prefs.remove(storageKey);
      return;
    }

    await prefs.setString(
      storageKey,
      jsonEncode(logs.map((e) => e.toJson()).toList()),
    );
  }
}
