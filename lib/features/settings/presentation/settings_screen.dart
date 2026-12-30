import 'dart:async';
import 'package:flutter/material.dart';

import '../../../app/state/app_settings_state.dart';
import '../../../app/theme/app_adaptive_colors.dart';
import '../../../app/theme/app_colors.dart';
import '../../../app/theme/app_typography.dart';
import '../../../core/network/auth_service.dart';
import '../../../core/network/sync_service.dart';
import '../../../core/permissions/essential_permissions_service.dart';
import '../../../core/permissions/essential_permissions_sheet.dart';
import '../../../core/services/app_diagnostic_report_service.dart';
import '../../../core/widgets/estela_logo.dart';
import '../../../core/widgets/app_build_info_widget.dart';
import '../../../core/widgets/storm_badge.dart';
import '../../entitlements/domain/services/entitlement_service.dart';
import '../../fuel_tracker/domain/services/trip_distance_tracker.dart';

import '../../../features/navigation/domain/services/navigation_source.dart';
import '../../../features/navigation/domain/services/voice_navigation_service.dart';
import '../../../features/navigation/infrastructure/services/flutter_blue_plus_tripper_service.dart';
import '../../../features/navigation/infrastructure/services/flutter_tts_voice_navigation_service.dart';
import '../../../features/navigation/presentation/screens/tripper_diagnostic_screen.dart';
import '../../../features/navigation/presentation/widgets/tripper_signage_guide_sheet.dart';
import '../../bridge/infrastructure/services/bridge_native_channel.dart';
import '../../bridge/presentation/screens/bridge_diagnostic_screen.dart';

/// Pantalla de Ajustes de Road Companion.
///
/// Gestiona la selección de tema (Sistema / Claro / Oscuro), el perfil
/// personalizado de la motocicleta, indicaciones por voz TTS y el estado transparente de dispositivos externos.
class SettingsScreen extends StatefulWidget {
  final VoiceNavigationService? voiceService;
  final SyncService? syncService;
  final AuthService? authService;
  final TripDistanceTracker? tripTracker;
  final EssentialPermissionsService? permissionsService;

  const SettingsScreen({
    super.key,
    this.voiceService,
    this.syncService,
    this.authService,
    this.tripTracker,
    this.permissionsService,
  });

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen>
    with WidgetsBindingObserver {
  late final TextEditingController _brandController;
  late final TextEditingController _modelController;
  late final TextEditingController _customNameController;
  late final VoiceNavigationService _voiceService;
  late final SyncService _syncService;
  late final AuthService _authService;
  late final EssentialPermissionsService _permissionsService;
  bool _initialized = false;
  bool _isExportingReport = false;
  int _versionTapCount = 0;
  DateTime? _lastVersionTapAt;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _voiceService = widget.voiceService ?? FlutterTtsVoiceNavigationService();
    _voiceService.init().then((_) {
      if (mounted) setState(() {});
    });
    _syncService = widget.syncService ?? SyncService.instance;
    _authService = widget.authService ?? AuthService.instance;
    _permissionsService =
        widget.permissionsService ?? EssentialPermissionsService.instance;
    _syncService.addListener(_onSyncChanged);
    _authService.addListener(_onSyncChanged);
    _permissionsService.addListener(_onSyncChanged);
    unawaited(_permissionsService.refresh());
    if (!_syncService.isInitialized) {
      unawaited(_syncService.initialize(fetchRemoteStatus: false));
    }
    if (!_authService.isInitialized) {
      unawaited(_authService.initialize());
    } else if (!_authService.isSignedIn) {
      unawaited(_authService.tryRestoreSilentSession());
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(_permissionsService.refresh());
    }
  }

  void _onSyncChanged() {
    if (mounted) setState(() {});
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_initialized) {
      final settings = AppSettingsScope.of(context);
      _brandController = TextEditingController(text: settings.motorcycleBrand);
      _modelController = TextEditingController(text: settings.motorcycleModel);
      _customNameController = TextEditingController(
        text: settings.motorcycleCustomName,
      );
      unawaited(settings.syncTripperAlertsFromStorage());
      _initialized = true;
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _syncService.removeListener(_onSyncChanged);
    _authService.removeListener(_onSyncChanged);
    _permissionsService.removeListener(_onSyncChanged);
    _brandController.dispose();
    _modelController.dispose();
    _customNameController.dispose();
    if (widget.voiceService == null) {
      _voiceService.dispose();
    }
    super.dispose();
  }

  Future<void> _handleGoogleSignIn() async {
    final ok = await _authService.signInWithGoogle();
    if (!mounted) return;
    if (ok) {
      final token = _authService.bearerToken;
      if (token != null && token.isNotEmpty) {
        unawaited(_syncService.refreshDeviceStatus(bearerToken: token));
        if (_syncService.isAutoSyncConfigured) {
          unawaited(
            _syncService.triggerSyncIfStale(minInterval: Duration.zero),
          );
        }
      }
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Sesión iniciada como ${_authService.session?.email ?? ''}',
          ),
          backgroundColor: AppColors.deepBlue,
        ),
      );
    }
  }

  Future<void> _handleSyncNow() async {
    var token = _authService.bearerToken;
    if (token == null || token.isEmpty) {
      token = await _authService.ensureCloudToken();
    }
    if (!mounted) return;
    if (token == null || token.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Sin conexión con la nube para sincronizar ahora. Tus datos locales siguen guardados.',
          ),
          backgroundColor: AppColors.deepBlue,
        ),
      );
      return;
    }

    final settings = AppSettingsScope.read(context);
    final tracker = widget.tripTracker ?? TripDistanceTracker.instance;
    if (!tracker.isInitialized) {
      await tracker.initialize();
    }

    final result = await _syncService.syncGarageAndTrips(
      bearerToken: token,
      settings: settings,
      tripTracker: tracker,
    );
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(result.message),
        backgroundColor: AppColors.deepBlue,
      ),
    );
  }

  Future<void> _handleExportGlobalDiagnosticReport() async {
    if (_isExportingReport) return;
    setState(() => _isExportingReport = true);

    try {
      final settings = AppSettingsScope.read(context);
      final result = await AppDiagnosticReportService.exportAndCopy(
        settings: settings,
        authService: _authService,
        syncService: _syncService,
        tripTracker: widget.tripTracker ?? TripDistanceTracker.instance,
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            result.savedFilePath != null
                ? 'Reporte global guardado y copiado al portapapeles:\n${result.savedFilePath}'
                : 'Reporte global copiado al portapapeles. Listo para compartir con soporte.',
          ),
          backgroundColor: AppColors.deepBlue,
          duration: const Duration(seconds: 4),
        ),
      );
    } finally {
      if (mounted) {
        setState(() => _isExportingReport = false);
      }
    }
  }

  void _handleClearDiagnosticHistory() {
    AppDiagnosticReportService.clearDiagnosticHistory(
      authService: _authService,
      syncService: _syncService,
    );
    if (!mounted) return;
    setState(() {});
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text(
          'Historial de errores y logs de diagnóstico limpiado.',
        ),
        backgroundColor: AppColors.deepBlue,
      ),
    );
  }

  Future<void> _handleSignOut() async {
    await _authService.signOut();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text(
          'Sesión cerrada. Tus motos y viajes locales permanecen intactos.',
        ),
        backgroundColor: AppColors.deepBlue,
      ),
    );
  }

  String _formatSyncTimestamp(DateTime dt) {
    final local = dt.toLocal();
    final d = local.day.toString().padLeft(2, '0');
    final m = local.month.toString().padLeft(2, '0');
    final h = local.hour.toString().padLeft(2, '0');
    final min = local.minute.toString().padLeft(2, '0');
    return '$d/$m/${local.year} · $h:$min';
  }

  void _handleVersionTap(AppSettingsState settings) {
    final now = DateTime.now();
    if (_lastVersionTapAt != null &&
        now.difference(_lastVersionTapAt!) > const Duration(seconds: 3)) {
      _versionTapCount = 0;
    }
    _lastVersionTapAt = now;
    _versionTapCount++;

    if (settings.developerModeEnabled) {
      if (_versionTapCount >= 3) {
        _versionTapCount = 0;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('El Modo desarrollador ya está activo.'),
            backgroundColor: AppColors.deepBlue,
          ),
        );
      }
      return;
    }

    final remaining = 7 - _versionTapCount;
    if (remaining <= 0) {
      _versionTapCount = 0;
      settings.setDeveloperModeEnabled(true);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Modo desarrollador activado.'),
          backgroundColor: AppColors.deepBlue,
        ),
      );
    } else if (remaining <= 3) {
      ScaffoldMessenger.of(context).hideCurrentSnackBar();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Te ${remaining == 1 ? "falta 1 toque" : "faltan $remaining toques"} para activar el Modo desarrollador.',
          ),
          duration: const Duration(milliseconds: 900),
          backgroundColor: AppColors.deepBlue,
        ),
      );
    }
  }

  Future<void> _saveMotorcycleProfile() async {
    final settings = AppSettingsScope.read(context);
    await settings.updateMotorcycleProfile(
      brand: _brandController.text,
      model: _modelController.text,
      customName: _customNameController.text,
    );
    if (!mounted) return;

    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: const Row(
          children: [
            Icon(Icons.check_circle, color: Colors.white, size: 20.0),
            SizedBox(width: 10.0),
            Text('Perfil de motocicleta actualizado.'),
          ],
        ),
        backgroundColor: AppColors.deepBlue,
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(10.0),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final colors = context.adaptiveColors;
    final settings = AppSettingsScope.of(context);

    return Scaffold(
      appBar: AppBar(title: const Text('Ajustes')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.symmetric(horizontal: 20.0, vertical: 12.0),
          children: [
            // --- SECCIÓN 1: NUBE Y RESPALDO (CUENTA GOOGLE) ---
            _buildSectionHeader('NUBE Y RESPALDO', Icons.cloud_outlined),
            const SizedBox(height: 10.0),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16.0),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        const Expanded(
                          child: Text(
                            'Respaldo en la nube',
                            style: TextStyle(
                              fontSize: 15.5,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8.0),
                        StormBadge(
                          label: _syncService.isServerReachable
                              ? 'CONECTADO'
                              : 'MODO LOCAL',
                          variant: _syncService.isServerReachable
                              ? StormBadgeVariant.success
                              : StormBadgeVariant.neutral,
                        ),
                      ],
                    ),
                    const SizedBox(height: 8.0),
                    Text(
                      _syncService.isServerReachable
                          ? 'Conectado a la nube de REstelar'
                          : 'Modo local activo (sin conexión)',
                      style: TextStyle(
                        fontSize: 13.0,
                        fontWeight: FontWeight.w600,
                        color: _syncService.isServerReachable
                            ? const Color(0xFF4CD97B)
                            : (isDark
                                  ? AppColors.secondaryTextDark
                                  : AppColors.secondaryTextLight),
                      ),
                    ),
                    if (settings.developerModeEnabled) ...[
                      const SizedBox(height: 4.0),
                      Text(
                        'ID dispositivo: ${_syncService.shortDeviceId}',
                        style: TextStyle(
                          fontSize: 12.0,
                          color: isDark
                              ? AppColors.secondaryTextDark
                              : AppColors.secondaryTextLight,
                        ),
                      ),
                      const SizedBox(height: 10.0),
                      SizedBox(
                        width: double.infinity,
                        child: OutlinedButton.icon(
                          key: const Key(
                            'settings_test_server_connection_button',
                          ),
                          style: OutlinedButton.styleFrom(
                            foregroundColor: AppColors.cyanLuminous,
                            side: const BorderSide(
                              color: AppColors.cyanLuminous,
                            ),
                            padding: const EdgeInsets.symmetric(vertical: 11.0),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(10.0),
                            ),
                          ),
                          icon: Icon(
                            _syncService.isCheckingConnection
                                ? Icons.hourglass_top_rounded
                                : Icons.cloud_done_outlined,
                            size: 18.0,
                          ),
                          label: Text(
                            _syncService.isCheckingConnection
                                ? 'Probando conexión...'
                                : 'Probar conexión',
                            style: const TextStyle(fontWeight: FontWeight.bold),
                          ),
                          onPressed: _syncService.isCheckingConnection
                              ? null
                              : () => unawaited(_syncService.testConnection()),
                        ),
                      ),
                    ],
                    const Divider(height: 24.0),
                    if (!_authService.isSignedIn ||
                        _authService.session == null) ...[
                      Text(
                        'Inicia sesión opcionalmente con Google para respaldar tu garaje y viajes GPS en la nube y vincular tu perfil de ranking.',
                        style: TextStyle(
                          fontSize: 12.5,
                          color: colors.textSecondary,
                          height: 1.35,
                        ),
                      ),
                      if (_authService.lastErrorMessage != null) ...[
                        const SizedBox(height: 8.0),
                        Text(
                          _authService.lastErrorMessage!,
                          style: TextStyle(
                            fontSize: 12.0,
                            color: colors.danger,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                      const SizedBox(height: 12.0),
                      SizedBox(
                        width: double.infinity,
                        child: ElevatedButton.icon(
                          key: const Key('settings_google_signin_button'),
                          style: ElevatedButton.styleFrom(
                            minimumSize: const Size(0, 46),
                            backgroundColor: isDark
                                ? AppColors.cyanLuminous
                                : AppColors.surfaceNavy,
                            foregroundColor: isDark
                                ? const Color(0xFF0B1220)
                                : Colors.white,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(10.0),
                            ),
                          ),
                          icon: Icon(
                            _authService.isBusy
                                ? Icons.hourglass_top_rounded
                                : Icons.login_rounded,
                            size: 18.0,
                          ),
                          label: Text(
                            _authService.isBusy
                                ? 'Conectando con Google...'
                                : 'Continuar con Google',
                            style: const TextStyle(fontWeight: FontWeight.w800),
                          ),
                          onPressed: _authService.isBusy
                              ? null
                              : () => unawaited(_handleGoogleSignIn()),
                        ),
                      ),
                    ] else ...[
                      Row(
                        children: [
                          CircleAvatar(
                            radius: 18.0,
                            backgroundColor: colors.accent.withValues(
                              alpha: 0.16,
                            ),
                            foregroundImage:
                                _authService.session!.photoUrl != null
                                ? NetworkImage(_authService.session!.photoUrl!)
                                : null,
                            onForegroundImageError:
                                _authService.session!.photoUrl != null
                                ? (_, _) {}
                                : null,
                            child: Text(
                              _authService.session!.initials,
                              style: TextStyle(
                                color: colors.accent,
                                fontWeight: FontWeight.w800,
                                fontSize: 13.0,
                              ),
                            ),
                          ),
                          const SizedBox(width: 10.0),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  _authService.session!.displayName,
                                  style: TextStyle(
                                    fontSize: 14.0,
                                    fontWeight: FontWeight.w800,
                                    color: colors.textPrimary,
                                  ),
                                  overflow: TextOverflow.ellipsis,
                                ),
                                Text(
                                  _authService.session!.email,
                                  style: TextStyle(
                                    fontSize: 12.0,
                                    color: colors.textSecondary,
                                  ),
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                      if (!_authService.hasCloudToken) ...[
                        const SizedBox(height: 6.0),
                        Text(
                          'Cuenta Google activa en modo local. Pulsa "Sincronizar ahora" cuando tengas conexión para vincular con la nube.',
                          style: TextStyle(
                            fontSize: 11.5,
                            color: colors.gold,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                      const SizedBox(height: 8.0),
                      Row(
                        children: [
                          Container(
                            key: const Key('settings_discrete_sync_status_badge'),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 9.0,
                              vertical: 3.5,
                            ),
                            decoration: BoxDecoration(
                              color:
                                  (_syncService.syncUiStatus ==
                                              SyncUiStatus.synced
                                          ? colors.success
                                          : _syncService.syncUiStatus ==
                                                SyncUiStatus.pendingConnection
                                          ? colors.gold
                                          : colors.accent)
                                      .withValues(alpha: 0.14),
                              borderRadius: BorderRadius.circular(12.0),
                              border: Border.all(
                                color:
                                    (_syncService.syncUiStatus ==
                                                SyncUiStatus.synced
                                            ? colors.success
                                            : _syncService.syncUiStatus ==
                                                  SyncUiStatus.pendingConnection
                                            ? colors.gold
                                            : colors.accent)
                                        .withValues(alpha: 0.45),
                              ),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  _syncService.syncUiStatus ==
                                          SyncUiStatus.synced
                                      ? Icons.cloud_done_outlined
                                      : _syncService.syncUiStatus ==
                                            SyncUiStatus.pendingConnection
                                      ? Icons.cloud_off_outlined
                                      : Icons.sync_rounded,
                                  size: 13.0,
                                  color: _syncService.syncUiStatus ==
                                          SyncUiStatus.synced
                                      ? colors.success
                                      : _syncService.syncUiStatus ==
                                            SyncUiStatus.pendingConnection
                                      ? colors.gold
                                      : colors.accent,
                                ),
                                const SizedBox(width: 5.0),
                                Text(
                                  _syncService.discreteSyncStatusLabel,
                                  style: TextStyle(
                                    fontSize: 11.0,
                                    fontWeight: FontWeight.w700,
                                    color: _syncService.syncUiStatus ==
                                            SyncUiStatus.synced
                                        ? colors.success
                                        : _syncService.syncUiStatus ==
                                              SyncUiStatus.pendingConnection
                                        ? colors.gold
                                        : colors.accent,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          if (_syncService.lastSyncAt != null) ...[
                            const SizedBox(width: 8.0),
                            Expanded(
                              child: Text(
                                'Última sincronización: ${_formatSyncTimestamp(_syncService.lastSyncAt!)}',
                                style: TextStyle(
                                  fontSize: 11.5,
                                  color: colors.textSecondary,
                                ),
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ],
                        ],
                      ),
                      if (_syncService.lastSyncSummary != null) ...[
                        const SizedBox(height: 4.0),
                        Text(
                          _syncService.lastSyncSummary!,
                          style: TextStyle(
                            fontSize: 12.0,
                            color: colors.accent,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                      const SizedBox(height: 12.0),
                      Row(
                        children: [
                          Expanded(
                            child: ElevatedButton.icon(
                              key: const Key('settings_sync_now_button'),
                              style: ElevatedButton.styleFrom(
                                minimumSize: const Size(0, 44),
                                backgroundColor: isDark
                                    ? AppColors.cyanLuminous
                                    : AppColors.surfaceNavy,
                                foregroundColor: isDark
                                    ? const Color(0xFF0B1220)
                                    : Colors.white,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10.0,
                                  vertical: 10.0,
                                ),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(10.0),
                                ),
                              ),
                              icon: Icon(
                                _syncService.isSyncing
                                    ? Icons.hourglass_top_rounded
                                    : Icons.sync_rounded,
                                size: 17.0,
                              ),
                              label: Text(
                                _syncService.isSyncing
                                    ? 'Sincronizando...'
                                    : 'Sincronizar ahora',
                                style: const TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                              onPressed: _syncService.isSyncing
                                  ? null
                                  : () => unawaited(_handleSyncNow()),
                            ),
                          ),
                          const SizedBox(width: 8.0),
                          OutlinedButton.icon(
                            key: const Key('settings_sign_out_button'),
                            style: OutlinedButton.styleFrom(
                              minimumSize: const Size(0, 44),
                              foregroundColor: const Color(0xFFE05A6D),
                              side: const BorderSide(color: Color(0xFFE05A6D)),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10.0,
                                vertical: 10.0,
                              ),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(10.0),
                              ),
                            ),
                            icon: const Icon(Icons.logout_rounded, size: 17.0),
                            label: const Text(
                              'Cerrar sesión',
                              style: TextStyle(
                                fontSize: 12.0,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            onPressed: _authService.isBusy
                                ? null
                                : () => unawaited(_handleSignOut()),
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
            ),
            const SizedBox(height: 24.0),

            // --- SECCIÓN 2: APARIENCIA ---
            _buildSectionHeader('APARIENCIA', Icons.palette_outlined),
            const SizedBox(height: 10.0),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16.0),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Tema visual',
                      style: AppTypography.sectionTitle.copyWith(
                        fontSize: 16.0,
                        color: theme.colorScheme.onSurface,
                      ),
                    ),
                    const SizedBox(height: 4.0),
                    Text(
                      'Personaliza la paleta para optimizar el contraste de día o de noche.',
                      style: TextStyle(
                        fontSize: 13.0,
                        color: isDark
                            ? AppColors.secondaryTextDark
                            : AppColors.secondaryTextLight,
                      ),
                    ),
                    const SizedBox(height: 16.0),

                    // Selector Segmentado de Tema (sin salto de línea en Sistema)
                    SegmentedButton<ThemeMode>(
                      showSelectedIcon: false,
                      segments: const [
                        ButtonSegment<ThemeMode>(
                          value: ThemeMode.system,
                          label: Text(
                            'Sistema',
                            maxLines: 1,
                            softWrap: false,
                            style: TextStyle(fontSize: 12.5),
                          ),
                          icon: Icon(Icons.brightness_auto, size: 16.0),
                        ),
                        ButtonSegment<ThemeMode>(
                          value: ThemeMode.light,
                          label: Text(
                            'Claro',
                            maxLines: 1,
                            softWrap: false,
                            style: TextStyle(fontSize: 12.5),
                          ),
                          icon: Icon(Icons.light_mode, size: 16.0),
                        ),
                        ButtonSegment<ThemeMode>(
                          value: ThemeMode.dark,
                          label: Text(
                            'Oscuro',
                            maxLines: 1,
                            softWrap: false,
                            style: TextStyle(fontSize: 12.5),
                          ),
                          icon: Icon(Icons.dark_mode, size: 16.0),
                        ),
                      ],
                      selected: {settings.themeMode},
                      onSelectionChanged: (newSelection) {
                        settings.setThemeMode(newSelection.first);
                      },
                      style: ButtonStyle(
                        visualDensity: VisualDensity.compact,
                        padding: const WidgetStatePropertyAll(
                          EdgeInsets.symmetric(horizontal: 6.0, vertical: 10.0),
                        ),
                        shape: WidgetStatePropertyAll(
                          RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12.0),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 16.0),

                    // Vistas previas visuales compactas
                    Row(
                      children: [
                        Expanded(
                          child: _buildThemePreviewCard(
                            title: 'Día (Claro)',
                            bgColor: AppColors.lightBackground,
                            surfaceColor: Colors.white,
                            accentColor: AppColors.deepBlue,
                            textColor: AppColors.primaryTextLight,
                            isSelected: settings.themeMode == ThemeMode.light,
                            onTap: () => settings.setThemeMode(ThemeMode.light),
                          ),
                        ),
                        const SizedBox(width: 12.0),
                        Expanded(
                          child: _buildThemePreviewCard(
                            title: 'Noche (Oscuro)',
                            bgColor: AppColors.stormNavy,
                            surfaceColor: AppColors.darkSurface,
                            accentColor: AppColors.accentBlue,
                            textColor: AppColors.primaryTextDark,
                            isSelected: settings.themeMode == ThemeMode.dark,
                            onTap: () => settings.setThemeMode(ThemeMode.dark),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 24.0),

            // --- SECCIÓN 3: MOTOCICLETA ---
            _buildSectionHeader('MOTOCICLETA', Icons.two_wheeler),
            const SizedBox(height: 10.0),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16.0),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Perfil de tu máquina',
                      style: AppTypography.sectionTitle.copyWith(
                        fontSize: 16.0,
                        color: theme.colorScheme.onSurface,
                      ),
                    ),
                    const SizedBox(height: 4.0),
                    Text(
                      'Compatible con cualquier marca, modelo o personalización.',
                      style: TextStyle(
                        fontSize: 13.0,
                        color: isDark
                            ? AppColors.secondaryTextDark
                            : AppColors.secondaryTextLight,
                      ),
                    ),
                    const SizedBox(height: 16.0),

                    // Nombre personalizado
                    TextField(
                      controller: _customNameController,
                      decoration: const InputDecoration(
                        labelText: 'Nombre / Apodo de la moto',
                        hintText: 'Ej. Mi moto',
                        prefixIcon: Icon(Icons.badge_outlined),
                      ),
                    ),
                    const SizedBox(height: 12.0),

                    // Marca
                    TextField(
                      controller: _brandController,
                      decoration: const InputDecoration(
                        labelText: 'Marca',
                        hintText: 'Ej. Royal Enfield, Yamaha, Honda...',
                        prefixIcon: Icon(Icons.storefront_outlined),
                      ),
                    ),
                    const SizedBox(height: 12.0),

                    // Modelo
                    TextField(
                      controller: _modelController,
                      decoration: const InputDecoration(
                        labelText: 'Modelo',
                        hintText: 'Ej. Meteor 350, Himalayan, MT-03...',
                        prefixIcon: Icon(Icons.motorcycle_outlined),
                      ),
                    ),
                    const SizedBox(height: 16.0),

                    ElevatedButton.icon(
                      onPressed: _saveMotorcycleProfile,
                      icon: const Icon(Icons.save_outlined, size: 20.0),
                      label: const Text('Guardar perfil de motocicleta'),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 24.0),

            // --- SECCIÓN 4: VOZ Y NAVEGACIÓN (SOLO SILENCIAR / ACTIVAR) ---
            _buildSectionHeader(
              'VOZ Y NAVEGACIÓN',
              Icons.record_voice_over_outlined,
            ),
            const SizedBox(height: 10.0),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16.0),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        const Expanded(
                          child: Text(
                            'Indicaciones de voz',
                            style: TextStyle(
                              fontSize: 16.0,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8.0),
                        StormBadge(
                          label: _formatVoiceStatus(_voiceService.status),
                          variant: _getVoiceBadgeVariant(_voiceService.status),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8.0),
                    Text(
                      _voiceService.statusMessage ??
                          'Emite instrucciones por voz en español adaptadas para intercomunicadores de casco Bluetooth.',
                      style: TextStyle(
                        fontSize: 13.0,
                        color: isDark
                            ? AppColors.secondaryTextDark
                            : AppColors.secondaryTextLight,
                        height: 1.35,
                      ),
                    ),
                    const SizedBox(height: 14.0),
                    SizedBox(
                      width: double.infinity,
                      child: OutlinedButton.icon(
                        key: const Key('settings_voice_mute_toggle_button'),
                        style: OutlinedButton.styleFrom(
                          minimumSize: const Size(0, 44),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12.0,
                            vertical: 10.0,
                          ),
                        ),
                        onPressed: () {
                          setState(() {
                            _voiceService.toggleMute();
                          });
                        },
                        icon: Icon(
                          _voiceService.isMuted
                              ? Icons.volume_up_rounded
                              : Icons.volume_off_rounded,
                          size: 18.0,
                        ),
                        label: Text(
                          _voiceService.isMuted
                              ? 'Activar voz'
                              : 'Silenciar voz',
                        ),
                      ),
                    ),
                    const SizedBox(height: 12.0),
                    Container(
                      padding: const EdgeInsets.all(12.0),
                      decoration: BoxDecoration(
                        color: isDark
                            ? AppColors.darkSurfaceVariant
                            : AppColors.lightSurfaceVariant,
                        borderRadius: BorderRadius.circular(10.0),
                      ),
                      child: const Row(
                        children: [
                          Icon(
                            Icons.info_outline,
                            size: 18.0,
                            color: AppColors.cyanLuminous,
                          ),
                          SizedBox(width: 10.0),
                          Expanded(
                            child: Text(
                              'Para escuchar las instrucciones en tu intercomunicador, vincula tu casco por Bluetooth al teléfono y mantén el volumen multimedia activo.',
                              style: TextStyle(
                                fontSize: 12.0,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 24.0),

            // --- SECCIÓN 4B: PERMISOS ESENCIALES Y SEGUNDO PLANO ---
            _buildSectionHeader(
              'PERMISOS Y SEGUNDO PLANO',
              Icons.verified_user_outlined,
            ),
            const SizedBox(height: 10.0),
            Builder(
              builder: (context) {
                final snap = _permissionsService.snapshot;
                final relevant = _permissionsService.relevantPermissions;
                final totalCount = relevant.length;
                final pendingNames = relevant
                    .where((t) => !snap.isGranted(t))
                    .map((t) => t.title)
                    .toList();
                final pendingCount = pendingNames.length;
                final allReady = pendingCount == 0;
                final isIos = _permissionsService.isIosPlatform;
                return Card(
                  key: const Key('settings_permissions_card'),
                  child: Padding(
                    padding: const EdgeInsets.all(16.0),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                'Estado de permisos y segundo plano',
                                style: TextStyle(
                                  fontSize: 15.0,
                                  fontWeight: FontWeight.w700,
                                  color: theme.colorScheme.onSurface,
                                ),
                              ),
                            ),
                            const SizedBox(width: 8.0),
                            Container(
                              key: const Key('settings_permissions_status_badge'),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8.0,
                                vertical: 3.0,
                              ),
                              decoration: BoxDecoration(
                                color: (allReady
                                        ? colors.success
                                        : colors.gold)
                                    .withValues(alpha: 0.16),
                                borderRadius: BorderRadius.circular(8.0),
                              ),
                              child: Text(
                                allReady
                                    ? '$totalCount/$totalCount activos'
                                    : '$pendingCount ${pendingCount == 1 ? "pendiente" : "pendientes"}',
                                style: TextStyle(
                                  color: allReady
                                      ? colors.success
                                      : colors.gold,
                                  fontSize: 11.0,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 6.0),
                        Text(
                          allReady
                              ? (isIos
                                    ? 'Bluetooth y GPS listos. En iOS, la navegación hacia el Tripper funciona con el mapa interno de REstelar.'
                                    : 'Batería sin restricciones, Bluetooth, notificaciones y GPS listos para rodar.')
                              : 'Pendientes: ${pendingNames.join(" · ")}. Actívalos para evitar cortes en segundo plano.',
                          style: TextStyle(
                            fontSize: 12.5,
                            color: isDark
                                ? AppColors.secondaryTextDark
                                : AppColors.secondaryTextLight,
                            height: 1.35,
                          ),
                        ),
                        const SizedBox(height: 12.0),
                        OutlinedButton.icon(
                          key: const Key('settings_open_permissions_btn'),
                          style: OutlinedButton.styleFrom(
                            foregroundColor: AppColors.cyanLuminous,
                            side: BorderSide(
                              color: AppColors.cyanLuminous.withValues(
                                alpha: 0.65,
                              ),
                            ),
                            padding: const EdgeInsets.symmetric(vertical: 11.0),
                          ),
                          onPressed: () {
                            unawaited(
                              showEssentialPermissionsSheet(
                                context,
                                service: _permissionsService,
                                showSkipButton: false,
                              ),
                            );
                          },
                          icon: const Icon(
                            Icons.checklist_rounded,
                            size: 18.0,
                          ),
                          label: Text(
                            allReady
                                ? 'Ver estado de permisos'
                                : 'Revisar y activar permisos',
                            style: const TextStyle(
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
            const SizedBox(height: 24.0),

            // --- SECCIÓN 5: ALERTAS EN TRIPPER POD (BETA · FEATURE FLAG) ---
            _buildSectionHeader(
              'ALERTAS EN TRIPPER POD (BETA)',
              Icons.notifications_active_outlined,
            ),
            const SizedBox(height: 10.0),
            Card(
              key: const Key('settings_tripper_alerts_card'),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12.0,
                  vertical: 8.0,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SwitchListTile(
                      key: const Key('settings_tripper_alerts_switch'),
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 4.0,
                      ),
                      activeThumbColor: AppColors.cyanLuminous,
                      title: const Text(
                        'Alertas temporales en el Pod',
                        style: TextStyle(
                          fontSize: 15.5,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      subtitle: Text(
                        'Avisos breves en Pod: llamadas (111 m), mensajes (222 m), clima (777 m), accidentes/peligros (999 m, sin pisar giros < 150 m) y policía/radar (911 m).',
                        style: TextStyle(
                          fontSize: 12.5,
                          color: isDark
                              ? AppColors.secondaryTextDark
                              : AppColors.secondaryTextLight,
                          height: 1.35,
                        ),
                      ),
                      value: settings.enableTripperAlerts,
                      onChanged: (value) {
                        unawaited(settings.setEnableTripperAlerts(value));
                      },
                    ),
                    const Divider(height: 12),
                    InkWell(
                      key: const Key('settings_tripper_signage_guide_btn'),
                      borderRadius: BorderRadius.circular(10),
                      onTap: () => TripperSignageGuideSheet.show(context),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6.0,
                          vertical: 10.0,
                        ),
                        child: Row(
                          children: [
                            const Icon(
                              Icons.help_outline_rounded,
                              size: 19,
                              color: AppColors.cyanLuminous,
                            ),
                            const SizedBox(width: 10),
                            const Expanded(
                              child: Text(
                                '¿Qué significa cada símbolo en mi Tripper?',
                                style: TextStyle(
                                  fontSize: 13.5,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                            Icon(
                              Icons.chevron_right_rounded,
                              size: 20,
                              color: isDark
                                  ? AppColors.secondaryTextDark
                                  : AppColors.secondaryTextLight,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 24.0),

            if (settings.developerModeEnabled) ...[
              _buildSectionHeader(
                'MODO DESARROLLADOR',
                Icons.developer_mode_rounded,
              ),
              const SizedBox(height: 10.0),
              Card(
                key: const Key('settings_developer_mode_card'),
                child: Padding(
                  padding: const EdgeInsets.all(16.0),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const Text(
                        'Herramientas avanzadas de diagnóstico BLE, Bridge, fuente de navegación y simulación.',
                        style: TextStyle(
                          fontSize: 12.5,
                          color: AppColors.secondaryTextDark,
                        ),
                      ),
                      const SizedBox(height: 12.0),
                      Text(
                        'Navegador principal del viaje (override manual)',
                        style: TextStyle(
                          fontSize: 13.0,
                          fontWeight: FontWeight.w700,
                          color: theme.colorScheme.onSurface,
                        ),
                      ),
                      const SizedBox(height: 8.0),
                      Wrap(
                        spacing: 8.0,
                        runSpacing: 8.0,
                        children: SelectedNavigationSourceType.values.map((
                          src,
                        ) {
                          final isSelected =
                              settings.selectedNavigationSource == src;
                          return ChoiceChip(
                            key: ValueKey('settings_nav_source_${src.name}'),
                            label: Text(src.displayName),
                            selected: isSelected,
                            onSelected: (_) {
                              settings.setSelectedNavigationSource(src);
                              BridgeNativeChannel().setSelectedSourcePackage(
                                src.androidPackageName,
                              );
                            },
                          );
                        }).toList(),
                      ),
                      const Divider(height: 24.0),
                      OutlinedButton.icon(
                        key: const Key('settings_dev_ble_lab_button'),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: AppColors.cyanLuminous,
                          side: const BorderSide(color: AppColors.cyanLuminous),
                          padding: const EdgeInsets.symmetric(vertical: 11.0),
                        ),
                        icon: const Icon(Icons.science_outlined, size: 18.0),
                        label: const Text(
                          'Laboratorio BLE avanzado (Tripper Pod)',
                          style: TextStyle(fontWeight: FontWeight.bold),
                        ),
                        onPressed: () => Navigator.of(context).push(
                          MaterialPageRoute(
                            builder: (_) => TripperDiagnosticScreen(
                              bleService: FlutterBluePlusTripperService(),
                              voiceService: _voiceService,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(height: 10.0),
                      OutlinedButton.icon(
                        key: const Key('settings_dev_bridge_button'),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: AppColors.cyanLuminous,
                          side: const BorderSide(color: AppColors.cyanLuminous),
                          padding: const EdgeInsets.symmetric(vertical: 11.0),
                        ),
                        icon: const Icon(Icons.alt_route_rounded, size: 18.0),
                        label: const Text(
                          'Diagnóstico REstelar Bridge (Maps & Waze)',
                          style: TextStyle(fontWeight: FontWeight.bold),
                        ),
                        onPressed: () => Navigator.of(context).push(
                          MaterialPageRoute(
                            builder: (_) => const BridgeDiagnosticScreen(),
                          ),
                        ),
                      ),
                      const SizedBox(height: 10.0),
                      TextButton.icon(
                        key: const Key('settings_dev_disable_button'),
                        onPressed: () =>
                            settings.setDeveloperModeEnabled(false),
                        icon: const Icon(
                          Icons.visibility_off_outlined,
                          size: 17.0,
                          color: Color(0xFFE05A6D),
                        ),
                        label: const Text(
                          'Desactivar Modo desarrollador',
                          style: TextStyle(
                            color: Color(0xFFE05A6D),
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 24.0),
            ],

            // --- SECCIÓN 5: SOPORTE Y DIAGNÓSTICO GLOBAL ---
            _buildSectionHeader(
              'SOPORTE Y DIAGNÓSTICO',
              Icons.support_agent_rounded,
            ),
            const SizedBox(height: 10.0),
            Card(
              key: const Key('settings_support_diagnostic_card'),
              child: Padding(
                padding: const EdgeInsets.all(16.0),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Reporte global de diagnóstico',
                      style: AppTypography.sectionTitle.copyWith(
                        fontSize: 16.0,
                        color: theme.colorScheme.onSurface,
                      ),
                    ),
                    const SizedBox(height: 6.0),
                    Text(
                      'Consolida en un solo archivo (.txt + portapapeles) versión, cuenta/sync, GPS y viajes, mapa/puente y eventos del Tripper Pod para compartir con soporte.',
                      style: TextStyle(
                        fontSize: 12.5,
                        color: colors.textSecondary,
                        height: 1.35,
                      ),
                    ),
                    const SizedBox(height: 12.0),
                    SizedBox(
                      width: double.infinity,
                      child: OutlinedButton.icon(
                        key: const Key(
                          'settings_export_global_diagnostic_button',
                        ),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: colors.accent,
                          side: BorderSide(color: colors.accent),
                          minimumSize: const Size(0, 46),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(10.0),
                          ),
                        ),
                        icon: Icon(
                          _isExportingReport
                              ? Icons.hourglass_top_rounded
                              : Icons.ios_share_rounded,
                          size: 18.0,
                        ),
                        label: Text(
                          _isExportingReport
                              ? 'Generando reporte...'
                              : 'Exportar reporte de diagnóstico',
                          style: const TextStyle(fontWeight: FontWeight.w800),
                        ),
                        onPressed: _isExportingReport
                            ? null
                            : () => unawaited(
                                _handleExportGlobalDiagnosticReport(),
                              ),
                      ),
                    ),
                    const SizedBox(height: 8.0),
                    SizedBox(
                      width: double.infinity,
                      child: TextButton.icon(
                        key: const Key(
                          'settings_clear_diagnostic_errors_button',
                        ),
                        style: TextButton.styleFrom(
                          foregroundColor: colors.textSecondary,
                          minimumSize: const Size(0, 40),
                        ),
                        icon: const Icon(
                          Icons.cleaning_services_outlined,
                          size: 17.0,
                        ),
                        label: const Text(
                          'Limpiar historial de errores',
                          style: TextStyle(
                            fontWeight: FontWeight.w700,
                            fontSize: 13.0,
                          ),
                        ),
                        onPressed: _handleClearDiagnosticHistory,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 24.0),

            // --- SECCIÓN 6: INFORMACIÓN ---
            _buildSectionHeader('INFORMACIÓN', Icons.info_outline),
            const SizedBox(height: 10.0),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16.0),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    GestureDetector(
                      key: const Key('settings_version_tap_target'),
                      behavior: HitTestBehavior.opaque,
                      onTap: () => _handleVersionTap(settings),
                      child: Row(
                        children: [
                          const EstelaLogo(
                            size: 44.0,
                            variant: EstelaLogoVariant.emblem,
                          ),
                          const SizedBox(width: 14.0),
                          const Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'REstelar',
                                  style: TextStyle(
                                    fontSize: 17.0,
                                    fontWeight: FontWeight.w900,
                                    letterSpacing: 1.5,
                                  ),
                                ),
                                Text(
                                  'Versión 0.1.0 • Navegador complementario',
                                  style: TextStyle(
                                    fontSize: 12.0,
                                    color: AppColors.secondaryTextLight,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                SizedBox(height: 3.0),
                                AppBuildInfoWidget(
                                  textAlign: TextAlign.start,
                                  fontSize: 10.5,
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (EntitlementService.instance.isFocusGroupProActive) ...[
                      const SizedBox(height: 6.0),
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.workspace_premium_rounded,
                            size: 14.0,
                            color: colors.accent,
                          ),
                          const SizedBox(width: 5.0),
                          Flexible(
                            child: Text(
                              'Acceso Pro activo · Beta Focus Group',
                              style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w700,
                                color: colors.accent,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                    const SizedBox(height: 14.0),
                    Text(
                      'TU RUMBO. TU HISTORIA.\nDiseñada para acompañarte en cada kilómetro de carretera. Una aplicación sobria, elegante y confiable pensada por y para motociclistas.',
                      style: TextStyle(
                        fontSize: 13.0,
                        color: isDark
                            ? AppColors.secondaryTextDark
                            : AppColors.secondaryTextLight,
                        height: 1.35,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 30.0),
          ],
        ),
      ),
    );
  }

  Widget _buildSectionHeader(String title, IconData icon) {
    return Row(
      children: [
        Icon(icon, size: 16.0, color: AppColors.steelBlue),
        const SizedBox(width: 6.0),
        Text(
          title,
          style: const TextStyle(
            fontSize: 12.0,
            fontWeight: FontWeight.w800,
            letterSpacing: 1.2,
            color: AppColors.steelBlue,
          ),
        ),
      ],
    );
  }

  Widget _buildThemePreviewCard({
    required String title,
    required Color bgColor,
    required Color surfaceColor,
    required Color accentColor,
    required Color textColor,
    required bool isSelected,
    required VoidCallback onTap,
  }) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12.0),
      child: Container(
        padding: const EdgeInsets.all(12.0),
        decoration: BoxDecoration(
          color: bgColor,
          borderRadius: BorderRadius.circular(12.0),
          border: Border.all(
            color: isSelected ? accentColor : const Color(0xFF435A6D),
            width: isSelected ? 2.5 : 1.0,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    fontSize: 12.0,
                    fontWeight: FontWeight.w700,
                    color: textColor,
                  ),
                ),
                if (isSelected)
                  Icon(Icons.check_circle, size: 16.0, color: accentColor),
              ],
            ),
            const SizedBox(height: 8.0),
            Container(
              height: 24.0,
              decoration: BoxDecoration(
                color: surfaceColor,
                borderRadius: BorderRadius.circular(6.0),
              ),
              child: Row(
                children: [
                  Container(
                    width: 6.0,
                    decoration: BoxDecoration(
                      color: accentColor,
                      borderRadius: const BorderRadius.horizontal(
                        left: Radius.circular(6.0),
                      ),
                    ),
                  ),
                  const SizedBox(width: 6.0),
                  Container(
                    width: 32.0,
                    height: 5.0,
                    decoration: BoxDecoration(
                      color: textColor.withValues(alpha: 0.4),
                      borderRadius: BorderRadius.circular(2.0),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  String _formatVoiceStatus(VoiceServiceStatus status) {
    switch (status) {
      case VoiceServiceStatus.uninitialized:
        return 'INICIALIZANDO';
      case VoiceServiceStatus.initializing:
        return 'INICIALIZANDO';
      case VoiceServiceStatus.ready:
        return 'VOZ LISTA';
      case VoiceServiceStatus.muted:
        return 'SILENCIADA';
      case VoiceServiceStatus.error:
        return 'ERROR DE VOZ';
    }
  }

  StormBadgeVariant _getVoiceBadgeVariant(VoiceServiceStatus status) {
    switch (status) {
      case VoiceServiceStatus.ready:
        return StormBadgeVariant.success;
      case VoiceServiceStatus.muted:
        return StormBadgeVariant.neutral;
      case VoiceServiceStatus.initializing:
      case VoiceServiceStatus.uninitialized:
        return StormBadgeVariant.info;
      case VoiceServiceStatus.error:
        return StormBadgeVariant.warning;
    }
  }
}
