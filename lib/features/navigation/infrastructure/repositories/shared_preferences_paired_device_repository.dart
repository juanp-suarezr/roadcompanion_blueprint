import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';

import '../../domain/entities/paired_tripper_device.dart';
import '../../domain/repositories/paired_device_repository.dart';

/// Implementación ligera de [PairedDeviceRepository] sobre `shared_preferences`.
///
/// Persiste el catálogo `paired_devices` como lista JSON bajo una clave dedicada,
/// con fallback seguro en memoria si [SharedPreferences] no está disponible.
class SharedPreferencesPairedDeviceRepository
    implements PairedDeviceRepository {
  static const String storageKey = 'rc_paired_devices_v1';

  static SharedPreferencesPairedDeviceRepository? _instance;

  static SharedPreferencesPairedDeviceRepository get instance =>
      _instance ??= SharedPreferencesPairedDeviceRepository();

  SharedPreferences? _prefs;
  final List<PairedTripperDevice> _memoryFallback = [];
  bool _useMemoryFallback = false;

  SharedPreferencesPairedDeviceRepository({SharedPreferences? prefs})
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
  Future<List<PairedTripperDevice>> getAll() async {
    final prefs = await _resolvePrefs();
    if (prefs == null) {
      return List<PairedTripperDevice>.unmodifiable(_memoryFallback);
    }

    final raw = prefs.getString(storageKey);
    if (raw == null || raw.trim().isEmpty) {
      return const [];
    }

    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];
      final devices = <PairedTripperDevice>[];
      for (final item in decoded) {
        if (item is Map<String, dynamic>) {
          final parsed = PairedTripperDevice.fromJson(item);
          if (parsed.deviceId.isNotEmpty) {
            devices.add(parsed);
          }
        } else if (item is Map) {
          final parsed = PairedTripperDevice.fromJson(
            Map<String, dynamic>.from(item),
          );
          if (parsed.deviceId.isNotEmpty) {
            devices.add(parsed);
          }
        }
      }
      devices.sort((a, b) => b.lastConnectedAt.compareTo(a.lastConnectedAt));
      return List<PairedTripperDevice>.unmodifiable(devices);
    } catch (_) {
      return const [];
    }
  }

  @override
  Future<PairedTripperDevice?> getPrimaryDevice() async {
    final all = await getAll();
    if (all.isEmpty) return null;
    for (final device in all) {
      if (device.isPrimary) return device;
    }
    return all.first;
  }

  @override
  Future<void> saveDevice(PairedTripperDevice device) async {
    final normalizedId = device.deviceId.trim();
    if (normalizedId.isEmpty) return;

    final existing = List<PairedTripperDevice>.from(await getAll());
    final updatedList = <PairedTripperDevice>[];
    var replaced = false;

    for (final item in existing) {
      if (item.deviceId.toUpperCase() == normalizedId.toUpperCase()) {
        updatedList.add(
          device.copyWith(
            deviceId: normalizedId,
            displayName: device.displayName.trim().isNotEmpty
                ? device.displayName.trim()
                : item.displayName,
          ),
        );
        replaced = true;
      } else {
        updatedList.add(
          device.isPrimary ? item.copyWith(isPrimary: false) : item,
        );
      }
    }

    if (!replaced) {
      updatedList.add(
        device.copyWith(
          deviceId: normalizedId,
          displayName: device.displayName.trim().isNotEmpty
              ? device.displayName.trim()
              : 'RE_DISP',
        ),
      );
    }

    updatedList.sort((a, b) => b.lastConnectedAt.compareTo(a.lastConnectedAt));
    await _persist(updatedList);
  }

  @override
  Future<void> removeDevice(String deviceId) async {
    final normalizedId = deviceId.trim().toUpperCase();
    if (normalizedId.isEmpty) return;

    final existing = List<PairedTripperDevice>.from(await getAll());
    existing.removeWhere((d) => d.deviceId.toUpperCase() == normalizedId);

    if (existing.isNotEmpty && !existing.any((d) => d.isPrimary)) {
      existing[0] = existing[0].copyWith(isPrimary: true);
    }

    await _persist(existing);
  }

  @override
  Future<void> clear() async {
    await _persist(const []);
  }

  Future<void> _persist(List<PairedTripperDevice> devices) async {
    final prefs = await _resolvePrefs();
    if (prefs == null) {
      _memoryFallback
        ..clear()
        ..addAll(devices);
      return;
    }

    if (devices.isEmpty) {
      await prefs.remove(storageKey);
      return;
    }

    final encoded = jsonEncode(devices.map((d) => d.toJson()).toList());
    await prefs.setString(storageKey, encoded);
  }
}
