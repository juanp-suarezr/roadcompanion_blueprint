import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Entrada individual persistida en el búfer corto de diagnóstico.
class PersistedDiagnosticEntry {
  final DateTime timestamp;
  final String message;

  const PersistedDiagnosticEntry({
    required this.timestamp,
    required this.message,
  });

  /// Formatea la marca de tiempo completa (`YYYY-MM-DD HH:mm:ss`) + mensaje.
  String formatLine() => '[${formatTimestamp(timestamp)}] $message';

  static String formatTimestamp(DateTime dt) {
    final local = dt.isUtc ? dt.toLocal() : dt;
    final y = local.year.toString().padLeft(4, '0');
    final mo = local.month.toString().padLeft(2, '0');
    final d = local.day.toString().padLeft(2, '0');
    final h = local.hour.toString().padLeft(2, '0');
    final mi = local.minute.toString().padLeft(2, '0');
    final s = local.second.toString().padLeft(2, '0');
    return '$y-$mo-$d $h:$mi:$s';
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'ts': timestamp.millisecondsSinceEpoch,
        'msg': message,
      };

  static PersistedDiagnosticEntry? fromJson(dynamic raw) {
    if (raw is! Map) return null;
    final ts = raw['ts'];
    final msg = raw['msg'];
    if (ts is! int || msg is! String || msg.isEmpty) return null;
    return PersistedDiagnosticEntry(
      timestamp: DateTime.fromMillisecondsSinceEpoch(ts),
      message: msg,
    );
  }
}

/// Snapshot inmutable de logs persistidos ya depurados por retención (24 h) y tope FIFO.
class PersistedDiagnosticSnapshot {
  final List<PersistedDiagnosticEntry> bleEntries;
  final List<PersistedDiagnosticEntry> bridgeEntries;

  const PersistedDiagnosticSnapshot({
    required this.bleEntries,
    required this.bridgeEntries,
  });

  bool get isEmpty => bleEntries.isEmpty && bridgeEntries.isEmpty;
  bool get isNotEmpty => !isEmpty;
}

/// Persistencia ligera y de corta retención para los logs clave de diagnóstico
/// de `TripperBleService` y `BridgeNavigationSource`.
///
/// Reglas estrictas:
/// - Retención máxima de **24 horas** (cualquier entrada más vieja se descarta).
/// - Tope FIFO estricto de **60 líneas** para `TripperBleService`.
/// - Tope FIFO estricto de **60 entradas** para `BridgeNavigationSource`.
/// - Cada línea se formatea con fecha y hora completa `YYYY-MM-DD HH:mm:ss`.
/// - Nunca lanza excepciones ni bloquea BLE ni notificaciones si falta storage.
class PersistentDiagnosticLogStore {
  static const String storageKey = 'restelar_persistent_diag_logs_v1';
  static const int maxBleEntries = 60;
  static const int maxBridgeEntries = 60;
  static const Duration maxRetention = Duration(hours: 24);
  static const String persistedSectionHeader =
      '--- ÚLTIMA SESIÓN PERSISTIDA (máx. 24h) ---';

  static PersistentDiagnosticLogStore _instance =
      PersistentDiagnosticLogStore._();

  static PersistentDiagnosticLogStore get instance => _instance;

  PersistentDiagnosticLogStore._({DateTime Function()? clock})
      : _clock = clock ?? DateTime.now;

  @visibleForTesting
  factory PersistentDiagnosticLogStore.forTesting({
    DateTime Function()? clock,
  }) => PersistentDiagnosticLogStore._(clock: clock);

  @visibleForTesting
  static void resetInstance({DateTime Function()? clock}) {
    _instance = PersistentDiagnosticLogStore._(clock: clock);
  }

  DateTime Function() _clock;
  final List<PersistedDiagnosticEntry> _bleEntries = [];
  final List<PersistedDiagnosticEntry> _bridgeEntries = [];

  bool _loadedFromDisk = false;
  bool _clearedExplicitly = false;
  Future<void>? _loadFuture;
  bool _flushQueued = false;
  Future<void>? _activeFlush;

  @visibleForTesting
  void setClockForTesting(DateTime Function() clock) {
    _clock = clock;
  }

  /// Carga y fusiona los logs persistidos en `SharedPreferences`, aplicando
  /// inmediatamente la poda de >24 h y el tope FIFO de 60/60.
  Future<void> ensureLoaded({DateTime? now}) async {
    if (_loadedFromDisk) {
      _pruneExpired(now ?? _clock());
      return;
    }
    _loadFuture ??= _loadFromDiskInternal(now);
    await _loadFuture;
  }

  Future<void> _loadFromDiskInternal(DateTime? nowOverride) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (_clearedExplicitly) {
        _loadedFromDisk = true;
        return;
      }
      final rawJson = prefs.getString(storageKey);
      final now = nowOverride ?? _clock();
      if (rawJson != null && rawJson.isNotEmpty) {
        final decoded = jsonDecode(rawJson);
        if (decoded is Map) {
          final diskBle = _parseEntryList(decoded['ble']);
          final diskBridge = _parseEntryList(decoded['bridge']);

          // Fusionar primero disco (previos) y luego memoria (recién capturados antes de cargar)
          final mergedBle = <PersistedDiagnosticEntry>[
            ...diskBle,
            ..._bleEntries,
          ];
          final mergedBridge = <PersistedDiagnosticEntry>[
            ...diskBridge,
            ..._bridgeEntries,
          ];

          _bleEntries
            ..clear()
            ..addAll(_pruneAndTrim(mergedBle, maxBleEntries, now));
          _bridgeEntries
            ..clear()
            ..addAll(_pruneAndTrim(mergedBridge, maxBridgeEntries, now));
        }
      } else {
        _pruneExpired(now);
      }
      _loadedFromDisk = true;
    } catch (_) {
      // Fallback seguro en entornos de test sin SharedPreferences inicializado
      _pruneExpired(nowOverride ?? _clock());
    } finally {
      _loadFuture = null;
    }
  }

  List<PersistedDiagnosticEntry> _parseEntryList(dynamic rawList) {
    if (rawList is! List) return const [];
    final out = <PersistedDiagnosticEntry>[];
    for (final item in rawList) {
      final parsed = PersistedDiagnosticEntry.fromJson(item);
      if (parsed != null) out.add(parsed);
    }
    return out;
  }

  List<PersistedDiagnosticEntry> _pruneAndTrim(
    List<PersistedDiagnosticEntry> list,
    int maxEntries,
    DateTime now,
  ) {
    final cutoff = now.subtract(maxRetention);
    final retained = list
        .where((e) => !e.timestamp.isBefore(cutoff))
        .toList();
    if (retained.length > maxEntries) {
      return retained.sublist(retained.length - maxEntries);
    }
    return retained;
  }

  void _pruneExpired(DateTime now) {
    final bleTrimmed = _pruneAndTrim(_bleEntries, maxBleEntries, now);
    _bleEntries
      ..clear()
      ..addAll(bleTrimmed);
    final bridgeTrimmed = _pruneAndTrim(_bridgeEntries, maxBridgeEntries, now);
    _bridgeEntries
      ..clear()
      ..addAll(bridgeTrimmed);
  }

  static String _sanitizeSnippet(String? raw, {int maxLen = 90}) {
    if (raw == null) return '';
    final compact = raw.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (compact.length <= maxLen) return compact;
    return '${compact.substring(0, maxLen)}…';
  }

  /// Registra un evento clave de `TripperBleService` (cambios de estado,
  /// desconexiones con código nativo, errores clave, tramas de navegación enviadas
  /// y `NAV_WRITE_SUCCESS`).
  void recordBleEvent(String message, {DateTime? timestamp}) {
    final clean = _sanitizeSnippet(message, maxLen: 220);
    if (clean.isEmpty) return;
    final ts = timestamp ?? _clock();
    _clearedExplicitly = false;
    _bleEntries.add(PersistedDiagnosticEntry(timestamp: ts, message: clean));
    _pruneExpired(_clock().isAfter(ts) ? _clock() : ts);
    _scheduleFlush();
  }

  /// Registra un evento clave de `BridgeNavigationSource` (Google Maps / Waze):
  /// `pkg`, `title`, `text`, estado (`parsed` / `unrecognized` / `ignored`),
  /// resultado hacia el Tripper (`sent` / `rejected` / `handshake_0x45` / `removed`)
  /// y llaves `extras` no vacías cuando fue `ignored` / `unrecognized`.
  void recordBridgeEvent({
    required String packageName,
    String? title,
    String? text,
    required String status,
    required String tripperDisposition,
    List<String> availableExtras = const [],
    String? detail,
    DateTime? timestamp,
  }) {
    final ts = timestamp ?? _clock();
    _clearedExplicitly = false;
    final cleanTitle = _sanitizeSnippet(title, maxLen: 60);
    final cleanText = _sanitizeSnippet(text, maxLen: 80);
    final cleanDetail = _sanitizeSnippet(detail, maxLen: 80);

    final sb = StringBuffer()
      ..write('pkg=$packageName')
      ..write(' | status=$status')
      ..write(' | tripper=$tripperDisposition')
      ..write(' | title="$cleanTitle"')
      ..write(' | text="$cleanText"');

    if ((status == 'ignored' || status == 'unrecognized') &&
        availableExtras.isNotEmpty) {
      sb.write(' | extras=${availableExtras.take(16).toList()}');
    }
    if (cleanDetail.isNotEmpty) {
      sb.write(' | detail=$cleanDetail');
    }

    _bridgeEntries.add(
      PersistedDiagnosticEntry(timestamp: ts, message: sb.toString()),
    );
    _pruneExpired(_clock().isAfter(ts) ? _clock() : ts);
    _scheduleFlush();
  }

  void _scheduleFlush() {
    if (_flushQueued) return;
    _flushQueued = true;
    scheduleMicrotask(() {
      _flushQueued = false;
      unawaited(flush());
    });
  }

  /// Fuerza el volcado inmediato a `SharedPreferences` (útil en tests o al cerrar).
  Future<void> flush({DateTime? now}) async {
    if (_activeFlush != null) {
      await _activeFlush;
    }
    final future = _flushOnce(now: now);
    _activeFlush = future;
    try {
      await future;
    } finally {
      if (identical(_activeFlush, future)) {
        _activeFlush = null;
      }
    }
  }

  Future<void> _flushOnce({DateTime? now}) async {
    if (!_loadedFromDisk && !_clearedExplicitly) {
      await ensureLoaded(now: now);
    }
    final effectiveNow = now ?? _clock();
    _pruneExpired(effectiveNow);
    await _writeToDiskInternal();
  }

  Future<void> _writeToDiskInternal() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final payload = jsonEncode(<String, dynamic>{
        'ble': _bleEntries.map((e) => e.toJson()).toList(),
        'bridge': _bridgeEntries.map((e) => e.toJson()).toList(),
      });
      await prefs.setString(storageKey, payload);
    } catch (_) {
      // Silencioso si no hay binding/storage disponible en entorno de test aislado
    }
  }

  /// Lee el snapshot vigente (recargando de disco si aún no se cargó y
  /// aplicando poda de >24 h + tope 60/60).
  Future<PersistedDiagnosticSnapshot> getSnapshot({DateTime? now}) async {
    await ensureLoaded(now: now);
    final effectiveNow = now ?? _clock();
    final prevBleLen = _bleEntries.length;
    final prevBridgeLen = _bridgeEntries.length;
    _pruneExpired(effectiveNow);
    if (_bleEntries.length != prevBleLen ||
        _bridgeEntries.length != prevBridgeLen) {
      unawaited(_writeToDiskInternal());
    }
    return PersistedDiagnosticSnapshot(
      bleEntries: List.unmodifiable(_bleEntries),
      bridgeEntries: List.unmodifiable(_bridgeEntries),
    );
  }

  /// Devuelve el bloque formateado para anexar al Reporte Global de Diagnóstico
  /// bajo `--- ÚLTIMA SESIÓN PERSISTIDA (máx. 24h) ---`.
  /// Retorna cadena vacía si no hay entradas vigentes (<24 h).
  Future<String> formatPersistedSection({DateTime? now}) async {
    final snap = await getSnapshot(now: now);
    if (snap.isEmpty) return '';

    final sb = StringBuffer()..writeln(persistedSectionHeader);
    if (snap.bleEntries.isNotEmpty) {
      sb.writeln(
        '[TripperBleService · ${snap.bleEntries.length}/$maxBleEntries líneas]',
      );
      for (final entry in snap.bleEntries) {
        sb.writeln('  ${entry.formatLine()}');
      }
    }
    if (snap.bridgeEntries.isNotEmpty) {
      sb.writeln(
        '[BridgeNavigationSource · ${snap.bridgeEntries.length}/$maxBridgeEntries entradas]',
      );
      for (final entry in snap.bridgeEntries) {
        sb.writeln('  ${entry.formatLine()}');
      }
    }
    return sb.toString().trimRight();
  }

  /// Borra por completo todos los logs persistidos en memoria y disco.
  Future<void> clearAll() async {
    _flushQueued = false;
    if (_activeFlush != null) {
      try {
        await _activeFlush;
      } catch (_) {}
      _activeFlush = null;
    }
    _clearedExplicitly = true;
    _loadedFromDisk = true;
    _bleEntries.clear();
    _bridgeEntries.clear();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(storageKey);
    } catch (_) {
      // Silencioso en entornos sin SharedPreferences
    }
  }
}
