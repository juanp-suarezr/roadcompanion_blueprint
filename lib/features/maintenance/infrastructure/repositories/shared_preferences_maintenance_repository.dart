import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';

import '../../domain/entities/maintenance_reminder.dart';
import '../../domain/repositories/maintenance_repository.dart';

/// Implementación ligera offline de [MaintenanceRepository] sobre `shared_preferences`.
///
/// Usa la clave `rc_maintenance_reminders_v1` y fallback seguro en memoria si [SharedPreferences]
/// no está disponible en el entorno de ejecución.
class SharedPreferencesMaintenanceRepository implements MaintenanceRepository {
  static const String storageKey = 'rc_maintenance_reminders_v1';

  static SharedPreferencesMaintenanceRepository? _instance;

  static SharedPreferencesMaintenanceRepository get instance =>
      _instance ??= SharedPreferencesMaintenanceRepository();

  SharedPreferences? _prefs;
  final List<MaintenanceReminder> _memoryFallback = [];
  bool _useMemoryFallback = false;

  SharedPreferencesMaintenanceRepository({SharedPreferences? prefs})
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
  Future<List<MaintenanceReminder>> loadAll() async {
    final prefs = await _resolvePrefs();
    if (prefs == null) {
      return List<MaintenanceReminder>.unmodifiable(_memoryFallback);
    }

    final raw = prefs.getString(storageKey);
    if (raw == null || raw.trim().isEmpty) return const [];

    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];
      final reminders = <MaintenanceReminder>[];
      for (final item in decoded) {
        if (item is Map<String, dynamic>) {
          final parsed = MaintenanceReminder.fromJson(item);
          if (parsed.id.isNotEmpty) reminders.add(parsed);
        } else if (item is Map) {
          final parsed = MaintenanceReminder.fromJson(
            Map<String, dynamic>.from(item),
          );
          if (parsed.id.isNotEmpty) reminders.add(parsed);
        }
      }
      return List<MaintenanceReminder>.unmodifiable(reminders);
    } catch (_) {
      return const [];
    }
  }

  @override
  Future<void> save(MaintenanceReminder reminder) async {
    final existing = List<MaintenanceReminder>.from(await loadAll());
    final idx = existing.indexWhere((item) => item.id == reminder.id);
    if (idx >= 0) {
      existing[idx] = reminder;
    } else {
      existing.add(reminder);
    }
    await _persist(existing);
  }

  @override
  Future<void> delete(String id) async {
    final existing = List<MaintenanceReminder>.from(await loadAll());
    existing.removeWhere((item) => item.id == id);
    await _persist(existing);
  }

  @override
  Future<void> clear() async {
    await _persist(const []);
  }

  Future<void> _persist(List<MaintenanceReminder> reminders) async {
    final prefs = await _resolvePrefs();
    if (prefs == null) {
      _memoryFallback
        ..clear()
        ..addAll(reminders);
      return;
    }

    if (reminders.isEmpty) {
      await prefs.remove(storageKey);
      return;
    }

    await prefs.setString(
      storageKey,
      jsonEncode(reminders.map((e) => e.toJson()).toList()),
    );
  }
}
