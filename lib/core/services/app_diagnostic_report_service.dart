import 'dart:async';
import 'dart:io';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import '../../app/state/app_settings_state.dart';
import '../network/auth_service.dart';
import '../network/device_identity_service.dart';
import '../network/sync_service.dart';
import 'app_build_info_service.dart';
import 'persistent_diagnostic_log_store.dart';
import '../../features/entitlements/domain/services/entitlement_service.dart';
import '../../features/fuel_tracker/domain/services/trip_distance_tracker.dart';
import '../../features/navigation/domain/services/navigation_diagnostic_logger.dart';
import '../../features/navigation/domain/services/tripper_ble_service.dart';
import '../../features/navigation/infrastructure/services/flutter_blue_plus_tripper_service.dart';

/// Resultado de la exportación del reporte consolidado de diagnóstico de REstelar.
class DiagnosticReportExportResult {
  final String content;
  final String? savedFilePath;
  final bool copiedToClipboard;

  const DiagnosticReportExportResult({
    required this.content,
    required this.savedFilePath,
    required this.copiedToClipboard,
  });
}

/// Servicio centralizado que consolida todos los logs de diagnóstico de la app:
/// - Versión / build / dispositivo / garaje
/// - Cuenta Google y estado de sincronización en la nube
/// - GPS y seguimiento de viajes ([TripDistanceTracker])
/// - Mapa interno / externo y puente de notificaciones ([NavigationDiagnosticLogger])
/// - Conexión BLE del Tripper Pod ([TripperBleService])
class AppDiagnosticReportService {
  AppDiagnosticReportService._();

  /// Limpia el historial de errores HTTP/red recientes, avisos de Auth y logs
  /// de diagnóstico acumulados en memoria sin afectar datos locales (motos, viajes,
  /// combustible, mantenimiento) ni la sesión BLE.
  static void clearDiagnosticHistory({
    AuthService? authService,
    SyncService? syncService,
    bool clearNavigationLogs = true,
    bool clearPersistedLogs = true,
    PersistentDiagnosticLogStore? persistedLogStore,
  }) {
    final sync = syncService ?? SyncService.instance;
    final auth = authService ?? AuthService.instance;
    sync.clearErrorHistory();
    auth.clearLastError();
    if (clearNavigationLogs) {
      NavigationDiagnosticLogger.clearPipelineEntries();
    }
    if (clearPersistedLogs) {
      unawaited(
        (persistedLogStore ?? PersistentDiagnosticLogStore.instance).clearAll(),
      );
    }
  }

  /// Versión asíncrona que garantiza también el borrado en disco de los logs persistidos.
  static Future<void> clearAllDiagnosticHistory({
    AuthService? authService,
    SyncService? syncService,
    TripperBleService? bleService,
    bool clearNavigationLogs = true,
    PersistentDiagnosticLogStore? persistedLogStore,
  }) async {
    clearDiagnosticHistory(
      authService: authService,
      syncService: syncService,
      clearNavigationLogs: clearNavigationLogs,
      clearPersistedLogs: false,
    );
    bleService?.clearDiagnosticLogs();
    await (persistedLogStore ?? PersistentDiagnosticLogStore.instance)
        .clearAll();
  }

  static Future<String> buildFullReport({
    AppSettingsState? settings,
    AuthService? authService,
    SyncService? syncService,
    EntitlementService? entitlementService,
    TripDistanceTracker? tripTracker,
    TripperBleService? bleService,
    PersistentDiagnosticLogStore? persistedLogStore,
    AppBuildInfo? buildInfoOverride,
    DateTime? now,
  }) async {
    final timestamp = now ?? DateTime.now();
    final auth = authService ?? AuthService.instance;
    final sync = syncService ?? SyncService.instance;
    final entitlement = entitlementService ?? EntitlementService.instance;
    final tracker = tripTracker ?? TripDistanceTracker.instance;
    TripperBleService? ble = bleService;
    if (ble == null) {
      try {
        ble = FlutterBluePlusTripperService();
      } catch (_) {
        ble = null;
      }
    }

    AppBuildInfo? buildInfo = buildInfoOverride;
    if (buildInfo == null) {
      try {
        buildInfo = await AppBuildInfoService.getBuildInfo().timeout(
          const Duration(seconds: 2),
        );
      } catch (_) {}
    }

    final deviceId =
        sync.shortDeviceId.isNotEmpty
            ? sync.shortDeviceId
            : (DeviceIdentityService.instance.cachedDeviceUuid ?? 'N/D');

    final buffer = StringBuffer()
      ..writeln('==================================================')
      ..writeln('   REstelar · REPORTE GLOBAL DE DIAGNÓSTICO')
      ..writeln('==================================================')
      ..writeln('Fecha local: ${timestamp.toIso8601String()}')
      ..writeln('Build: ${buildInfo?.formatDisplay() ?? "Versión beta"}')
      ..writeln('Plataforma: ${Platform.operatingSystem} ${Platform.operatingSystemVersion}')
      ..writeln('Dispositivo (short UUID): $deviceId');

    if (settings != null) {
      final moto = settings.activeMotorcycle;
      buffer
        ..writeln('Tema visual: ${settings.themeMode.name}')
        ..writeln('Modo desarrollador: ${settings.developerModeEnabled}')
        ..writeln(
          'Moto activa: ${moto.displayName} (${moto.brand} ${moto.modelName}'
          '${moto.modelYear != null ? " · ${moto.modelYear}" : ""})'
          '${moto.hasTripperMac ? " | MAC Tripper: ${moto.tripperMacAddress}" : ""}',
        )
        ..writeln('Motos en garaje: ${settings.garage.length}');
    }

    final entSnap = entitlement.snapshot;
    final planSummary = entitlement.isTrialActive
        ? 'trial (activo · ${entitlement.trialDaysRemaining} días / ${entitlement.trialTripsRemaining} viajes restantes, vence ${entSnap.trialExpiresAt?.toIso8601String() ?? "N/D"})'
        : '${entSnap.tier.name}${entSnap.trialStartedAt != null ? " (trial usado desde ${entSnap.trialStartedAt!.toIso8601String()})" : ""}';

    buffer
      ..writeln('')
      ..writeln('--- CUENTA GOOGLE Y SINCRONIZACIÓN ---')
      ..writeln('Sesión iniciada: ${auth.isSignedIn}')
      ..writeln(
        'Usuario: ${auth.session != null ? "${auth.session!.displayName} <${auth.session!.email}>" : "Sin sesión (modo local)"}',
      )
      ..writeln('Plan / Trial: $planSummary')
      ..writeln('Token nube activo: ${auth.hasCloudToken}')
      ..writeln('Servidor alcanzable: ${sync.isServerReachable}')
      ..writeln('Estado sync: ${sync.connectionStatusLabel}')
      ..writeln('Última sync: ${sync.lastSyncAt?.toIso8601String() ?? "Nunca"}')
      ..writeln('Resumen sync: ${sync.lastSyncSummary ?? "N/D"}');
    if (!sync.isServerReachable || sync.lastErrorDetail != null) {
      buffer.writeln(
        'Último error HTTP/Red: ${sync.lastErrorDetail ?? "Sin detalle registrado (no se ha consultado el servidor)"}',
      );
    }
    if (sync.recentNetworkErrors.isNotEmpty) {
      buffer.writeln('Historial de errores HTTP/Red recientes:');
      for (final err in sync.recentNetworkErrors) {
        buffer.writeln('  • $err');
      }
    }
    if (auth.lastErrorMessage != null) {
      buffer.writeln('Último aviso Auth: ${auth.lastErrorMessage}');
    }

    buffer
      ..writeln('')
      ..writeln('--- GPS Y SEGUIMIENTO DE VIAJES ---')
      ..writeln('Grabando viaje: ${tracker.isRecording}')
      ..writeln('Modo activo: ${tracker.activeMode.displayLabel}')
      ..writeln(
        'Distancia activa: ${tracker.activeDistanceKm.toStringAsFixed(2)} km | '
        'Duración: ${tracker.activeDurationSeconds} s | '
        'Puntos: ${tracker.activePointCount}',
      )
      ..writeln(
        'Contadores GPS: recibidos=${tracker.receivedPointCount}, '
        'aceptados=${tracker.acceptedPointCount}, '
        'descPrecisión=${tracker.discardedByAccuracyCount}, '
        'descVelocidad=${tracker.discardedBySpeedCount}, '
        'descMovimiento=${tracker.discardedByMinMoveCount}, '
        'recuperaciones=${tracker.streamRecoveryCount}',
      )
      ..writeln(
        'Última precisión GPS: ${tracker.lastAccuracyMeters != null ? "±${tracker.lastAccuracyMeters!.toStringAsFixed(1)} m" : "N/D"}',
      )
      ..writeln('Estado tracker: ${tracker.statusMessage ?? "OK"}')
      ..writeln(
        'Último cierre de viaje: ${tracker.lastFinalizeOutcome ?? "N/D"}',
      )
      ..writeln('Total viajes guardados: ${tracker.sessions.length}');

    final trackerEvents = tracker.diagnosticEvents;
    if (trackerEvents.isNotEmpty) {
      buffer.writeln('Eventos recientes del tracker:');
      for (final ev in trackerEvents.reversed.take(10).toList().reversed) {
        buffer.writeln('  $ev');
      }
    }

    final recentTrips = tracker.sessions.take(5).toList();
    if (recentTrips.isNotEmpty) {
      buffer.writeln('Últimos viajes:');
      for (final t in recentTrips) {
        buffer.writeln(
          '  • ${t.startedAt.toIso8601String()} | ${t.displayTitle} | '
          '${t.distanceKm.toStringAsFixed(2)} km | ${t.durationSeconds}s | '
          '${t.pointCount} pts | ${t.mode.name}',
        );
      }
    }

    final pipelineEntries = NavigationDiagnosticLogger.getPipelineEntries();
    final correlatedEntries = NavigationDiagnosticLogger.getCorrelatedEntries();
    buffer
      ..writeln('')
      ..writeln('--- MAPA INTERNO / EXTERNO Y PUENTE (BRIDGE / OSRM) ---')
      ..writeln('Entradas pipeline: ${pipelineEntries.length}')
      ..writeln('Entradas correlacionadas: ${correlatedEntries.length}');
    for (final entry in pipelineEntries.reversed.take(40).toList().reversed) {
      buffer.writeln('  ${entry.format()}');
    }
    if (correlatedEntries.isNotEmpty) {
      buffer.writeln('Últimos eventos correlacionados:');
      for (final entry in correlatedEntries.reversed.take(30).toList().reversed) {
        final ts = entry.timestamp.toIso8601String().substring(11, 19);
        buffer.writeln(
          '  [$ts][${entry.step.code}][${entry.source}] ${entry.availableContent} -> ${entry.result}',
        );
      }
    }

    final bleReport = ble?.exportFullDiagnosticReport() ?? '';
    final bleLogs = ble?.diagnosticLogs ?? const <String>[];
    buffer
      ..writeln('')
      ..writeln('--- TRIPPER POD / BLE ---')
      ..writeln('Estado BLE actual: ${ble?.currentState.name ?? "no_inicializado"}')
      ..writeln(
        bleReport.trim().isNotEmpty
            ? bleReport.trim()
            : (bleLogs.isNotEmpty
                  ? bleLogs.join('\n')
                  : 'Sin eventos BLE registrados en esta sesión.'),
      );

    // Si algún búfer en memoria está vacío o recién reiniciado (<= 2 líneas de arranque),
    // anexar los logs persistidos en disco de la última sesión (máx. 24h).
    final bool isMemoryBufferEmptyOrFresh =
        pipelineEntries.isEmpty || bleLogs.length <= 2;
    if (isMemoryBufferEmptyOrFresh) {
      final store = persistedLogStore ?? PersistentDiagnosticLogStore.instance;
      final persistedSection = await store.formatPersistedSection(
        now: timestamp,
      );
      if (persistedSection.isNotEmpty) {
        buffer
          ..writeln('')
          ..writeln(persistedSection);
      }
    }

    return buffer.toString();
  }

  static Future<DiagnosticReportExportResult> exportAndCopy({
    AppSettingsState? settings,
    AuthService? authService,
    SyncService? syncService,
    TripDistanceTracker? tripTracker,
    TripperBleService? bleService,
    DateTime? now,
  }) async {
    final timestamp = now ?? DateTime.now();
    final content = await buildFullReport(
      settings: settings,
      authService: authService,
      syncService: syncService,
      tripTracker: tripTracker,
      bleService: bleService,
      now: timestamp,
    );

    bool copied = false;
    try {
      await Clipboard.setData(ClipboardData(text: content));
      copied = true;
    } catch (_) {
      copied = false;
    }

    String? savedPath;
    try {
      Directory? baseDir;
      try {
        baseDir = await getExternalStorageDirectory();
      } catch (_) {}
      baseDir ??= await getApplicationDocumentsDirectory();
      final diagDir = Directory('${baseDir.path}/restelar_diagnostics');
      if (!await diagDir.exists()) {
        await diagDir.create(recursive: true);
      }
      final stamp =
          '${timestamp.year}${timestamp.month.toString().padLeft(2, '0')}${timestamp.day.toString().padLeft(2, '0')}_'
          '${timestamp.hour.toString().padLeft(2, '0')}${timestamp.minute.toString().padLeft(2, '0')}${timestamp.second.toString().padLeft(2, '0')}';
      final file = File('${diagDir.path}/restelar_reporte_$stamp.txt');
      await file.writeAsString(content);
      savedPath = file.path;
    } catch (_) {
      savedPath = null;
    }

    return DiagnosticReportExportResult(
      content: content,
      savedFilePath: savedPath,
      copiedToClipboard: copied,
    );
  }
}
