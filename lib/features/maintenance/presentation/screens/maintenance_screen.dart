import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../../app/state/app_settings_state.dart';
import '../../../../app/theme/app_colors.dart';
import '../../../../app/theme/app_adaptive_colors.dart';
import '../../../../app/theme/app_typography.dart';
import '../../../entitlements/domain/services/billing_sync_controller.dart';
import '../../../entitlements/presentation/screens/estela_pro_paywall_screen.dart';
import '../../../settings/presentation/motorcycle_screen.dart';
import '../../../settings/presentation/widgets/active_motorcycle_bar.dart';
import '../../domain/entities/maintenance_reminder.dart';
import '../../domain/entities/moto_profile.dart';
import '../../domain/services/maintenance_service.dart';

/// Pantalla de recordatorios de mantenimiento por kilometraje y fecha (`maintenance`).
class MaintenanceScreen extends StatefulWidget {
  static const String runtUrl =
      'https://portalpublico.runt.gov.co/#/consulta-vehiculo/consulta/consulta-ciudadana';
  static const String simitUrl =
      'https://www.fcm.org.co/simit/#/home-public';

  final MaintenanceService? maintenanceService;
  final BillingSyncController? billingController;
  final Future<bool> Function(String url)? urlOpener;

  const MaintenanceScreen({
    super.key,
    this.maintenanceService,
    this.billingController,
    this.urlOpener,
  });

  @override
  State<MaintenanceScreen> createState() => _MaintenanceScreenState();
}

class _MaintenanceScreenState extends State<MaintenanceScreen> {
  static const MethodChannel _controlChannel = MethodChannel(
    'es.estela/bridge_controls',
  );

  AppAdaptiveColors get _c => AppAdaptiveColors.of(context);
  late final MaintenanceService _service;
  bool _showFreeLimitBanner = false;
  String? _syncedSettingsMotoId;

  @override
  void initState() {
    super.initState();
    _service = widget.maintenanceService ?? MaintenanceService.instance;
    _service.addListener(_onServiceChanged);
    unawaited(_bootstrap());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final settings = AppSettingsScope.maybeOf(context);
    if (settings != null &&
        (settings.activeMotorcycle.id != _syncedSettingsMotoId ||
            _service.motoProfile != settings.activeMotorcycle)) {
      _syncedSettingsMotoId = settings.activeMotorcycle.id;
      unawaited(_service.updateMotoProfile(settings.activeMotorcycle));
    }
  }

  Future<void> _bootstrap() async {
    if (!_service.entitlementService.isInitialized) {
      await _service.entitlementService.initialize();
    }
    if (!_service.isInitialized) {
      await _service.initialize();
    }
    if (!mounted) return;
    final settings = AppSettingsScope.maybeRead(context);
    if (settings != null && _service.motoProfile != settings.activeMotorcycle) {
      _syncedSettingsMotoId = settings.activeMotorcycle.id;
      await _service.updateMotoProfile(settings.activeMotorcycle);
    }
  }

  void _onServiceChanged() {
    if (mounted) {
      if (_service.canAddActiveReminder && _showFreeLimitBanner) {
        _showFreeLimitBanner = false;
      }
      setState(() {});
    }
  }

  @override
  void dispose() {
    _service.removeListener(_onServiceChanged);
    super.dispose();
  }

  void _openPaywall() {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => EstelaProPaywallScreen(
          entitlementService: _service.entitlementService,
          billingController: widget.billingController,
        ),
      ),
    );
  }

  String? _resolveActivePlate(AppSettingsState? settings) {
    final fromSettings = MotoProfile.normalizePlate(settings?.motorcyclePlate);
    if (fromSettings != null) return fromSettings;
    final fromProfile = MotoProfile.normalizePlate(_service.motoProfile.plate);
    if (fromProfile != null) return fromProfile;
    for (final r in _service.reminders) {
      final fromReminder = MotoProfile.normalizePlate(r.plate);
      if (fromReminder != null) return fromReminder;
    }
    return null;
  }

  Future<void> _syncPlateToMotorcycle(String? normalizedPlate) async {
    if (normalizedPlate == null || !MotoProfile.isValidPlate(normalizedPlate)) {
      return;
    }
    final settings = AppSettingsScope.maybeRead(context);
    if (settings != null) {
      await settings.updateMotorcycleProfile(plate: normalizedPlate);
      await _service.updateMotoProfile(settings.activeMotorcycle);
    } else {
      await _service.updateMotoProfile(
        _service.motoProfile.copyWith(plate: normalizedPlate),
      );
    }
  }

  Future<void> _openOfficialPortal({
    required String portalName,
    required String url,
  }) async {
    final settings = AppSettingsScope.maybeRead(context);
    final plate = _resolveActivePlate(settings);
    if (plate != null) {
      try {
        await Clipboard.setData(ClipboardData(text: plate));
      } catch (_) {}
    }

    bool opened = false;
    try {
      if (widget.urlOpener != null) {
        opened = await widget.urlOpener!(url);
      } else {
        final result = await _controlChannel.invokeMethod<bool>('launchUrl', {
          'url': url,
        });
        opened = result ?? false;
      }
    } catch (_) {
      opened = false;
    }

    if (!mounted) return;
    if (opened && plate != null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Placa $plate copiada al portapapeles. Abriendo $portalName...'),
          backgroundColor: AppColors.deepBlue,
        ),
      );
    } else if (!opened) {
      if (plate == null) {
        try {
          await Clipboard.setData(ClipboardData(text: url));
        } catch (_) {}
      }
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            plate != null
                ? 'No se pudo abrir $portalName. Placa $plate copiada al portapapeles.'
                : 'No se pudo abrir $portalName. Enlace copiado: $url',
          ),
          backgroundColor: AppColors.deepBlue,
        ),
      );
    }
  }

  Future<void> _onTemplateTap(MaintenanceTemplate template) async {
    if (template == MaintenanceTemplate.soat) {
      final settings = AppSettingsScope.maybeRead(context);
      if (settings != null &&
          _service.motoProfile.id != settings.activeMotorcycle.id) {
        await _service.updateMotoProfile(settings.activeMotorcycle);
      }
      if (!mounted) return;
      MaintenanceReminder? existingSoat;
      for (final r in _service.reminders) {
        if (r.isActive &&
            (r.title.toLowerCase().contains('soat') ||
                r.category == MaintenanceReminder.categoryDocs)) {
          existingSoat = r;
          break;
        }
      }
      await _openSoatReminderSheet(existingReminder: existingSoat);
      return;
    }

    try {
      final settings = AppSettingsScope.maybeRead(context);
      if (settings != null &&
          _service.motoProfile.id != settings.activeMotorcycle.id) {
        await _service.updateMotoProfile(settings.activeMotorcycle);
      }
      await _service.addTemplate(template);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Recordatorio "${template.title}" agregado.'),
          backgroundColor: AppColors.deepBlue,
        ),
      );
    } on FreeMaintenanceLimitException {
      if (!mounted) return;
      setState(() => _showFreeLimitBanner = true);
    }
  }

  Future<void> _openSoatReminderSheet({
    MaintenanceReminder? existingReminder,
  }) async {
    if (existingReminder == null && !_service.canAddActiveReminder) {
      setState(() => _showFreeLimitBanner = true);
      return;
    }

    final settings = AppSettingsScope.maybeRead(context);
    final initialPlate =
        MotoProfile.normalizePlate(existingReminder?.plate) ??
        _resolveActivePlate(settings);

    final result = await showModalBottomSheet<({bool saved, String? plate})>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _SoatReminderSheet(
        service: _service,
        existingReminder: existingReminder,
        initialPlate: initialPlate,
      ),
    );

    if (result != null && result.saved && mounted) {
      if (result.plate != null) {
        await _syncPlateToMotorcycle(result.plate);
      }
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            existingReminder != null
                ? 'SOAT actualizado correctamente.'
                : 'Recordatorio "SOAT" guardado.',
          ),
          backgroundColor: AppColors.deepBlue,
        ),
      );
    }
  }

  Future<void> _openEditReminderSheet(MaintenanceEvaluation eval) async {
    final reminder = eval.reminder;
    final isSoatOrDateDoc =
        reminder.title.toLowerCase().contains('soat') ||
        (reminder.category == MaintenanceReminder.categoryDocs &&
            reminder.triggerType == MaintenanceReminder.triggerDate);

    if (isSoatOrDateDoc) {
      await _openSoatReminderSheet(existingReminder: reminder);
      return;
    }

    final updated = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _CreateMaintenanceSheet(
        service: _service,
        existingReminder: reminder,
      ),
    );

    if (updated == true && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Recordatorio "${reminder.title}" actualizado.'),
          backgroundColor: AppColors.deepBlue,
        ),
      );
    }
  }

  Future<void> _openCreateReminderSheet() async {
    if (!_service.canAddActiveReminder) {
      setState(() => _showFreeLimitBanner = true);
      return;
    }

    final created = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _CreateMaintenanceSheet(service: _service),
    );

    if (created == true && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Recordatorio de mantenimiento guardado.'),
          backgroundColor: AppColors.deepBlue,
        ),
      );
    }
  }

  void _openMotorcycleScreen() {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => MotorcycleScreen(
          analyticsService: _service.analyticsService,
          maintenanceService: _service,
        ),
      ),
    );
  }

  Future<void> _completeReminder(MaintenanceEvaluation eval) async {
    await _service.completeReminder(eval.reminder.id);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          'Servicio "${eval.reminder.title}" marcado como completado.',
        ),
        backgroundColor: AppColors.deepBlue,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final settings = AppSettingsScope.maybeOf(context);
    final evaluations = _service.evaluations;
    final odoKm = _service.currentEstimatedOdometerKm;
    final activeCount = _service.activeRemindersCount;
    final hasUnlimited = _service.hasUnlimitedReminders;
    final atFreeLimit = !hasUnlimited && !_service.canAddActiveReminder;

    return Scaffold(
      backgroundColor: _c.pageBg,
      appBar: AppBar(
        backgroundColor: _c.appBarBg,
        foregroundColor: _c.appBarFg,
        elevation: 0,
        title: const Text(
          'Mantenimiento',
          style: TextStyle(fontWeight: FontWeight.w800),
        ),
      ),
      floatingActionButton: FloatingActionButton.extended(
        backgroundColor: _c.accent,
        foregroundColor: _c.onAccent,
        icon: const Icon(Icons.add_task_rounded),
        label: const Text(
          'Nuevo recordatorio',
          style: TextStyle(fontWeight: FontWeight.w800),
        ),
        onPressed: _openCreateReminderSheet,
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 108),
          children: [
            if (settings != null) ...[
              ActiveMotorcycleBar(
                settings: settings,
                maintenanceService: _service,
                barKey: const Key('maintenance_active_moto_bar'),
              ),
              const SizedBox(height: 12),
            ],
            _buildOdometerHeaderCard(
              odometerKm: odoKm,
              activeCount: activeCount,
              hasUnlimited: hasUnlimited,
            ),
            if (settings == null) ...[
              const SizedBox(height: 12),
              _buildMotoProfileCard(_service.motoProfile),
            ],
            if (_showFreeLimitBanner || atFreeLimit) ...[
              const SizedBox(height: 14),
              _buildFreeLimitBanner(),
            ],
            const SizedBox(height: 18),
            Text(
              'ATAJOS RÁPIDOS (1 TOQUE)',
              style: AppTypography.badgeLabel.copyWith(
                color: _c.textSecondary,
                letterSpacing: 1.1,
              ),
            ),
            const SizedBox(height: 10),
            _buildQuickTemplatesGrid(),
            const SizedBox(height: 16),
            _buildOfficialPortalsCard(settings),
            const SizedBox(height: 20),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  'RECORDATORIOS ACTIVOS',
                  style: AppTypography.badgeLabel.copyWith(
                    color: _c.textSecondary,
                    letterSpacing: 1.1,
                  ),
                ),
                Text(
                  hasUnlimited
                      ? 'Ilimitados (Pro)'
                      : 'Gratis: $activeCount / ${MaintenanceService.freeMaxActiveReminders}',
                  style: TextStyle(
                    color: _c.accent,
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            if (evaluations.isEmpty)
              _buildEmptyState()
            else
              for (final eval in evaluations) ...[
                _buildReminderCard(eval),
                const SizedBox(height: 10),
              ],
          ],
        ),
      ),
    );
  }

  Widget _buildOdometerHeaderCard({
    required double odometerKm,
    required int activeCount,
    required bool hasUnlimited,
  }) {
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: _c.headerGradient,
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: _c.accent.withValues(alpha: 0.4),
          width: 1.2,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Expanded(
                child: Text(
                  'ODÓMETRO ESTIMADO ACTUAL',
                  style: AppTypography.badgeLabel.copyWith(
                    color: _c.accent,
                    letterSpacing: 1.1,
                  ),
                ),
              ),
              InkWell(
                onTap: _openMotorcycleScreen,
                borderRadius: BorderRadius.circular(8),
                child: Padding(
                  padding: EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        'Motocicleta',
                        style: TextStyle(
                          color: _c.textSecondary,
                          fontSize: 11.5,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      SizedBox(width: 2),
                      Icon(
                        Icons.chevron_right_rounded,
                        color: _c.textSecondary,
                        size: 16,
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            '${odometerKm.toStringAsFixed(1)} km',
            style: TextStyle(
              color: _c.textPrimary,
              fontSize: 28,
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            hasUnlimited
                ? '$activeCount recordatorios monitoreados con tu último tanqueo + tramos registrados.'
                : 'Plan Gratis: hasta ${MaintenanceService.freeMaxActiveReminders} recordatorios activos ($activeCount en uso).',
            style: TextStyle(
              color: _c.textSecondary,
              fontSize: 12,
              height: 1.3,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildMotoProfileCard(MotoProfile profile) {
    final label =
        '${profile.brandPreset.displayLabel} ${profile.modelName} · Rev. ${profile.recurringServiceIntervalKm.toStringAsFixed(0)} km';

    return InkWell(
      onTap: _openMotorcycleScreen,
      borderRadius: BorderRadius.circular(12),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: _c.cardBg,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: _c.border),
        ),
        child: Row(
          children: [
            Icon(
              Icons.two_wheeler_rounded,
              color: _c.accent,
              size: 18,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                label,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: _c.textSecondary,
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            const SizedBox(width: 6),
            Text(
              'Cambiar en Motocicleta',
              style: TextStyle(
                color: _c.accent,
                fontSize: 11,
                fontWeight: FontWeight.w700,
              ),
            ),
            Icon(
              Icons.chevron_right_rounded,
              color: _c.accent,
              size: 16,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildQuickTemplatesGrid() {
    final templates = MaintenanceTemplate.values;
    final rows = <Widget>[];
    for (int i = 0; i < templates.length; i += 2) {
      final first = templates[i];
      final second = i + 1 < templates.length ? templates[i + 1] : null;
      if (i > 0) rows.add(const SizedBox(height: 8));
      rows.add(
        Row(
          children: [
            Expanded(child: _buildTemplateButton(first)),
            const SizedBox(width: 8),
            Expanded(
              child: second != null
                  ? _buildTemplateButton(second)
                  : const SizedBox.shrink(),
            ),
          ],
        ),
      );
    }
    return Column(children: rows);
  }

  Widget _buildTemplateButton(MaintenanceTemplate template) {
    return Material(
      color: _c.cardBg,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: _c.accent.withValues(alpha: 0.4)),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => _onTemplateTap(template),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 11),
          child: Row(
            children: [
              Icon(
                _iconForTemplate(template),
                size: 17,
                color: _c.accent,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  template.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: _c.textPrimary,
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildOfficialPortalsCard(AppSettingsState? settings) {
    final plate = _resolveActivePlate(settings);

    return Container(
      key: const Key('maintenance_official_portals_card'),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: _c.cardBg,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: _c.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.verified_user_outlined, color: _c.accent, size: 17),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  'CONSULTAS OFICIALES (RUNT / SIMIT)',
                  style: AppTypography.badgeLabel.copyWith(
                    color: _c.accent,
                    letterSpacing: 1.0,
                  ),
                ),
              ),
              if (plate != null)
                Container(
                  key: const Key('maintenance_active_plate_badge'),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: _c.gold.withValues(alpha: 0.16),
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(
                      color: _c.gold.withValues(alpha: 0.5),
                    ),
                  ),
                  child: Text(
                    plate,
                    style: TextStyle(
                      color: _c.gold,
                      fontSize: 11,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 0.8,
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            plate != null
                ? 'Al pulsar un botón se copiará tu placa ($plate) al portapapeles y se abrirá el portal oficial.'
                : 'Registra tu placa en Motocicleta o al configurar tu SOAT para copiarla automáticamente al abrir el portal.',
            style: TextStyle(
              color: _c.textSecondary,
              fontSize: 11.5,
              height: 1.3,
            ),
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  key: const Key('maintenance_runt_button'),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: _c.accent,
                    side: BorderSide(
                      color: _c.accent.withValues(alpha: 0.55),
                    ),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 10,
                    ),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                  ),
                  icon: const Icon(Icons.open_in_new_rounded, size: 15),
                  label: const Text(
                    'Consultar en RUNT',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontWeight: FontWeight.w800, fontSize: 11.5),
                  ),
                  onPressed: () => unawaited(
                    _openOfficialPortal(
                      portalName: 'RUNT',
                      url: MaintenanceScreen.runtUrl,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: OutlinedButton.icon(
                  key: const Key('maintenance_simit_button'),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: _c.gold,
                    side: BorderSide(
                      color: _c.gold.withValues(alpha: 0.55),
                    ),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 10,
                    ),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                  ),
                  icon: const Icon(Icons.gavel_rounded, size: 15),
                  label: const Text(
                    'Consultar multas (SIMIT)',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontWeight: FontWeight.w800, fontSize: 11.5),
                  ),
                  onPressed: () => unawaited(
                    _openOfficialPortal(
                      portalName: 'SIMIT',
                      url: MaintenanceScreen.simitUrl,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildFreeLimitBanner() {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppColors.electricBlue.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: _c.accent.withValues(alpha: 0.45),
        ),
      ),
      child: Row(
        children: [
          Icon(
            Icons.workspace_premium_rounded,
            color: _c.accent,
            size: 22,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              'El plan Gratis incluye hasta 2 recordatorios activos. Activa REstellar Pro para agregar mantenimientos ilimitados.',
              style: TextStyle(
                color: _c.textPrimary,
                fontSize: 12,
                height: 1.35,
              ),
            ),
          ),
          const SizedBox(width: 8),
          TextButton(
            style: TextButton.styleFrom(
              foregroundColor: _c.accent,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            ),
            onPressed: _openPaywall,
            child: const Text(
              'REstellar Pro',
              style: TextStyle(fontWeight: FontWeight.w800, fontSize: 12.5),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildEmptyState() {
    return Container(
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        color: _c.cardBg,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: _c.border),
      ),
      child: Column(
        children: [
          Icon(
            Icons.build_circle_outlined,
            color: _c.accent,
            size: 36,
          ),
          SizedBox(height: 10),
          Text(
            'Sin recordatorios de mantenimiento',
            style: TextStyle(
              color: _c.textPrimary,
              fontSize: 15,
              fontWeight: FontWeight.w700,
            ),
          ),
          SizedBox(height: 6),
          Text(
            'Usa un atajo rápido (Revisión 500 km, Aceite, Cadena (revisar/lubricar) o SOAT) o pulsa "Nuevo recordatorio".',
            textAlign: TextAlign.center,
            style: TextStyle(
              color: _c.textSecondary,
              fontSize: 12.5,
              height: 1.35,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildReminderCard(MaintenanceEvaluation eval) {
    final statusColor = _colorForStatus(eval.status);
    final reminder = eval.reminder;

    final detailParts = <String>[];
    if (eval.remainingKm != null) {
      final remKm = eval.remainingKm!;
      detailParts.add(
        remKm <= 0
            ? 'Pasado por ${remKm.abs().toStringAsFixed(0)} km'
            : 'Faltan ${remKm.toStringAsFixed(0)} km (meta ${reminder.effectiveNextDueKm?.toStringAsFixed(0) ?? "—"} km)',
      );
    }
    if (eval.remainingDays != null) {
      final remDays = eval.remainingDays!;
      final dueDate = reminder.nextDueDate;
      final dueLabel = dueDate != null
          ? ' (${dueDate.day.toString().padLeft(2, "0")}/${dueDate.month.toString().padLeft(2, "0")}/${dueDate.year})'
          : '';
      detailParts.add(
        remDays < 0
            ? 'Vencido hace ${remDays.abs()} días$dueLabel'
            : (remDays == 0
                  ? 'Vence hoy$dueLabel'
                  : 'Faltan $remDays días$dueLabel'),
      );
    }
    final plateLabel = MotoProfile.normalizePlate(reminder.plate);

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: _c.cardBg,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: statusColor.withValues(alpha: 0.45)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      reminder.title,
                      style: TextStyle(
                        color: _c.textPrimary,
                        fontSize: 14.5,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      plateLabel != null
                          ? '${reminder.categoryLabel} · Placa $plateLabel'
                          : reminder.categoryLabel,
                      style: TextStyle(
                        color: _c.textMuted,
                        fontSize: 11.5,
                      ),
                    ),
                  ],
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: statusColor.withValues(alpha: 0.16),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  eval.status.displayLabel,
                  style: TextStyle(
                    color: statusColor,
                    fontSize: 10.5,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: LinearProgressIndicator(
              value: eval.progress.clamp(0.0, 1.0),
              minHeight: 6,
              backgroundColor: _c.pageBg,
              valueColor: AlwaysStoppedAnimation<Color>(statusColor),
            ),
          ),
          const SizedBox(height: 8),
          Text(
            detailParts.isNotEmpty
                ? detailParts.join(' · ')
                : 'Seguimiento activo',
            style: TextStyle(color: _c.textSecondary, fontSize: 12),
          ),
          if (reminder.notes != null && reminder.notes!.trim().isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              reminder.notes!,
              style: TextStyle(
                color: _c.textMuted,
                fontSize: 11.5,
                height: 1.3,
              ),
            ),
          ],
          const SizedBox(height: 10),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              IconButton(
                key: ValueKey('edit_reminder_${reminder.id}'),
                tooltip: 'Editar recordatorio',
                visualDensity: VisualDensity.compact,
                icon: Icon(
                  Icons.edit_outlined,
                  color: _c.textSecondary,
                  size: 18,
                ),
                onPressed: () => unawaited(_openEditReminderSheet(eval)),
              ),
              const SizedBox(width: 2),
              TextButton.icon(
                style: TextButton.styleFrom(
                  foregroundColor: _c.accent,
                  visualDensity: VisualDensity.compact,
                ),
                icon: const Icon(Icons.check_circle_outline_rounded, size: 17),
                label: const Text(
                  'Completar',
                  style: TextStyle(fontWeight: FontWeight.w700, fontSize: 12),
                ),
                onPressed: () => _completeReminder(eval),
              ),
              const SizedBox(width: 4),
              IconButton(
                tooltip: 'Eliminar recordatorio',
                visualDensity: VisualDensity.compact,
                icon: Icon(
                  Icons.delete_outline_rounded,
                  color: _c.textMuted,
                  size: 18,
                ),
                onPressed: () => _service.deleteReminder(reminder.id),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Color _colorForStatus(MaintenanceStatus status) {
    switch (status) {
      case MaintenanceStatus.ok:
        return _c.success;
      case MaintenanceStatus.upcoming:
        return _c.gold;
      case MaintenanceStatus.overdue:
        return _c.danger;
    }
  }

  IconData _iconForTemplate(MaintenanceTemplate template) {
    switch (template) {
      case MaintenanceTemplate.service500Km:
        return Icons.handyman_rounded;
      case MaintenanceTemplate.oilChange:
        return Icons.oil_barrel_outlined;
      case MaintenanceTemplate.chainTension:
        return Icons.settings_suggest_rounded;
      case MaintenanceTemplate.soat:
        return Icons.description_outlined;
    }
  }
}

enum _SoatDateInputMode { purchaseDate, expiryDate }

class _SoatReminderSheet extends StatefulWidget {
  final MaintenanceService service;
  final MaintenanceReminder? existingReminder;
  final String? initialPlate;

  const _SoatReminderSheet({
    required this.service,
    this.existingReminder,
    this.initialPlate,
  });

  @override
  State<_SoatReminderSheet> createState() => _SoatReminderSheetState();
}

class _SoatReminderSheetState extends State<_SoatReminderSheet> {
  AppAdaptiveColors get _c => AppAdaptiveColors.of(context);
  late final TextEditingController _titleCtrl;
  late final TextEditingController _plateCtrl;
  late _SoatDateInputMode _mode;
  late DateTime _selectedDate;
  String? _error;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    final existing = widget.existingReminder;
    final now = DateTime.now();
    _titleCtrl = TextEditingController(text: existing?.title ?? 'SOAT');
    _plateCtrl = TextEditingController(
      text: widget.initialPlate ?? existing?.plate ?? '',
    );
    if (existing?.purchaseDate != null) {
      _mode = _SoatDateInputMode.purchaseDate;
      _selectedDate = existing!.purchaseDate!;
    } else if (existing?.nextDueDate != null) {
      _mode = _SoatDateInputMode.expiryDate;
      _selectedDate = existing!.nextDueDate!;
    } else {
      _mode = _SoatDateInputMode.purchaseDate;
      _selectedDate = DateTime(now.year, now.month, now.day);
    }
  }

  @override
  void dispose() {
    _titleCtrl.dispose();
    _plateCtrl.dispose();
    super.dispose();
  }

  DateTime get _computedExpiryDate {
    final base = DateTime(
      _selectedDate.year,
      _selectedDate.month,
      _selectedDate.day,
    );
    if (_mode == _SoatDateInputMode.purchaseDate) {
      return DateTime(base.year + 1, base.month, base.day);
    }
    return base;
  }

  int get _remainingDays {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    return _computedExpiryDate.difference(today).inDays;
  }

  String _formatDate(DateTime date) {
    return '${date.day.toString().padLeft(2, "0")}/${date.month.toString().padLeft(2, "0")}/${date.year}';
  }

  void _switchMode(_SoatDateInputMode nextMode) {
    if (_mode == nextMode) return;
    setState(() {
      final currentExpiry = _computedExpiryDate;
      _mode = nextMode;
      if (nextMode == _SoatDateInputMode.expiryDate) {
        _selectedDate = currentExpiry;
      } else {
        _selectedDate = DateTime(
          currentExpiry.year - 1,
          currentExpiry.month,
          currentExpiry.day,
        );
      }
    });
  }

  Future<void> _pickDate() async {
    final now = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: _selectedDate,
      firstDate: DateTime(now.year - 5, 1, 1),
      lastDate: DateTime(now.year + 5, 12, 31),
    );
    if (picked != null && mounted) {
      setState(() => _selectedDate = picked);
    }
  }

  Future<void> _submit() async {
    final title = _titleCtrl.text.trim().isEmpty
        ? 'SOAT'
        : _titleCtrl.text.trim();
    final normalizedPlate = MotoProfile.normalizePlate(_plateCtrl.text);

    if (normalizedPlate != null && !MotoProfile.isValidPlate(normalizedPlate)) {
      setState(
        () => _error = 'Formato de placa inválido (usa ABC12D o ABC123).',
      );
      return;
    }

    setState(() {
      _saving = true;
      _error = null;
    });

    try {
      final existing = widget.existingReminder;
      final nowUtc = DateTime.now().toUtc();
      final computedPurchaseDate = _mode == _SoatDateInputMode.purchaseDate
          ? DateTime(_selectedDate.year, _selectedDate.month, _selectedDate.day)
          : DateTime(
              _computedExpiryDate.year - 1,
              _computedExpiryDate.month,
              _computedExpiryDate.day,
            );
      final targetMotoId =
          existing?.motorcycleId ?? widget.service.activeMotorcycleId;
      final reminder = existing != null
          ? existing.copyWith(
              motorcycleId: targetMotoId,
              title: title,
              category: MaintenanceReminder.categoryDocs,
              triggerType: MaintenanceReminder.triggerDate,
              purchaseDate: computedPurchaseDate,
              nextDueDate: _computedExpiryDate,
              plate: normalizedPlate,
              clearPlate: normalizedPlate == null,
              updatedAt: nowUtc,
            )
          : MaintenanceReminder(
              id: 'maint_soat_${DateTime.now().millisecondsSinceEpoch}',
              motorcycleId: targetMotoId,
              title: title,
              category: MaintenanceReminder.categoryDocs,
              triggerType: MaintenanceReminder.triggerDate,
              purchaseDate: computedPurchaseDate,
              nextDueDate: _computedExpiryDate,
              plate: normalizedPlate,
              updatedAt: nowUtc,
            );

      await widget.service.addReminder(reminder);
      if (mounted) {
        Navigator.of(context).pop((saved: true, plate: normalizedPlate));
      }
    } on FreeMaintenanceLimitException catch (e) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = e.message;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = 'No se pudo guardar: $e';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;
    final remDays = _remainingDays;
    final expiryStr = _formatDate(_computedExpiryDate);
    final remainingText = remDays < 0
        ? 'Vencido hace ${remDays.abs()} días'
        : (remDays == 0 ? 'Vence hoy' : 'Faltan $remDays días');
    final statusColor = remDays <= 0
        ? _c.danger
        : (remDays <= MaintenanceService.upcomingDaysThreshold
              ? _c.gold
              : _c.success);

    return Container(
      padding: EdgeInsets.fromLTRB(20, 18, 20, 20 + bottomInset),
      decoration: BoxDecoration(
        color: _c.cardBg,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
        border: Border(top: BorderSide(color: _c.borderStrong)),
      ),
      child: Material(
        type: MaterialType.transparency,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                widget.existingReminder != null
                    ? 'Editar recordatorio de SOAT'
                    : 'Configurar SOAT',
                style: TextStyle(
                  color: _c.textPrimary,
                  fontSize: 17,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                key: const Key('soat_title_field'),
                controller: _titleCtrl,
                style: TextStyle(color: _c.textPrimary),
                decoration: InputDecoration(
                  labelText: 'Documento / Recordatorio',
                  labelStyle: TextStyle(color: _c.textSecondary),
                ),
              ),
              const SizedBox(height: 12),
              Text(
                '¿Qué fecha prefieres ingresar?',
                style: TextStyle(
                  color: _c.textSecondary,
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  ChoiceChip(
                    key: const Key('soat_mode_purchase'),
                    label: const Text('Fecha de compra (+1 año)'),
                    selected: _mode == _SoatDateInputMode.purchaseDate,
                    onSelected: (_) =>
                        _switchMode(_SoatDateInputMode.purchaseDate),
                  ),
                  ChoiceChip(
                    key: const Key('soat_mode_expiry'),
                    label: const Text('Fecha de vencimiento'),
                    selected: _mode == _SoatDateInputMode.expiryDate,
                    onSelected: (_) =>
                        _switchMode(_SoatDateInputMode.expiryDate),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              OutlinedButton.icon(
                key: const Key('soat_date_picker_button'),
                style: OutlinedButton.styleFrom(
                  foregroundColor: _c.textPrimary,
                  side: BorderSide(color: _c.borderStrong),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 12,
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
                onPressed: _pickDate,
                icon: Icon(
                  Icons.calendar_today_rounded,
                  size: 17,
                  color: _c.accent,
                ),
                label: Text(
                  _mode == _SoatDateInputMode.purchaseDate
                      ? 'Fecha de compra: ${_formatDate(_selectedDate)}'
                      : 'Fecha de vencimiento: ${_formatDate(_selectedDate)}',
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
              ),
              const SizedBox(height: 10),
              Container(
                key: const Key('soat_recalculated_summary'),
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 10,
                ),
                decoration: BoxDecoration(
                  color: statusColor.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: statusColor.withValues(alpha: 0.45),
                  ),
                ),
                child: Row(
                  children: [
                    Icon(
                      Icons.event_available_rounded,
                      size: 18,
                      color: statusColor,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Vence el $expiryStr · $remainingText',
                        style: TextStyle(
                          color: _c.textPrimary,
                          fontSize: 12.5,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                key: const Key('soat_plate_field'),
                controller: _plateCtrl,
                textCapitalization: TextCapitalization.characters,
                style: TextStyle(color: _c.textPrimary),
                onChanged: (_) {
                  if (_error != null) setState(() => _error = null);
                },
                decoration: InputDecoration(
                  labelText: 'Placa (opcional)',
                  hintText: 'Ej. ABC12D o ABC123',
                  labelStyle: TextStyle(color: _c.textSecondary),
                  hintStyle: TextStyle(color: _c.textMuted),
                ),
              ),
              if (_error != null) ...[
                const SizedBox(height: 10),
                Text(
                  _error!,
                  style: TextStyle(color: _c.danger, fontSize: 12),
                ),
              ],
              const SizedBox(height: 16),
              ElevatedButton(
                key: const Key('soat_save_button'),
                style: ElevatedButton.styleFrom(
                  backgroundColor: _c.accent,
                  foregroundColor: _c.onAccent,
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
                onPressed: _saving ? null : _submit,
                child: Text(
                  widget.existingReminder != null
                      ? 'Actualizar SOAT'
                      : 'Guardar SOAT',
                  style: const TextStyle(fontWeight: FontWeight.w800),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _CreateMaintenanceSheet extends StatefulWidget {
  final MaintenanceService service;
  final MaintenanceReminder? existingReminder;

  const _CreateMaintenanceSheet({
    required this.service,
    this.existingReminder,
  });

  @override
  State<_CreateMaintenanceSheet> createState() =>
      _CreateMaintenanceSheetState();
}

class _CreateMaintenanceSheetState extends State<_CreateMaintenanceSheet> {
  AppAdaptiveColors get _c => AppAdaptiveColors.of(context);
  late final TextEditingController _titleCtrl;
  late final TextEditingController _intervalKmCtrl;
  late String _category;
  late String _triggerType;
  late DateTime _selectedDate;
  String? _error;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    final existing = widget.existingReminder;
    _titleCtrl = TextEditingController(text: existing?.title ?? '');
    _intervalKmCtrl = TextEditingController(
      text: (existing?.intervalKm ?? 3000).toStringAsFixed(0),
    );
    _category = existing?.category ?? MaintenanceReminder.categoryService;
    _triggerType = existing?.triggerType ?? MaintenanceReminder.triggerKm;
    _selectedDate =
        existing?.nextDueDate ?? DateTime.now().add(const Duration(days: 180));
  }

  @override
  void dispose() {
    _titleCtrl.dispose();
    _intervalKmCtrl.dispose();
    super.dispose();
  }

  Future<void> _pickDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _selectedDate,
      firstDate: DateTime.now().subtract(const Duration(days: 365 * 5)),
      lastDate: DateTime.now().add(const Duration(days: 3650)),
    );
    if (picked != null && mounted) {
      setState(() => _selectedDate = picked);
    }
  }

  Future<void> _submit() async {
    final title = _titleCtrl.text.trim();
    if (title.isEmpty) {
      setState(() => _error = 'Ingresa un título para el recordatorio.');
      return;
    }

    final usesKm =
        _triggerType == MaintenanceReminder.triggerKm ||
        _triggerType == MaintenanceReminder.triggerBoth;
    final usesDate =
        _triggerType == MaintenanceReminder.triggerDate ||
        _triggerType == MaintenanceReminder.triggerBoth;

    double? intervalKm;
    double? nextDueKm;
    final currentOdo = widget.service.currentEstimatedOdometerKm;

    if (usesKm) {
      intervalKm = double.tryParse(
        _intervalKmCtrl.text.trim().replaceAll(',', '.'),
      );
      if (intervalKm == null || intervalKm <= 0) {
        setState(() => _error = 'Ingresa un intervalo válido en kilómetros.');
        return;
      }
      final baseKm = widget.existingReminder?.lastServiceKm ?? currentOdo;
      nextDueKm = baseKm + intervalKm;
    }

    setState(() {
      _saving = true;
      _error = null;
    });

    try {
      final existing = widget.existingReminder;
      final nowUtc = DateTime.now().toUtc();
      final targetMotoId =
          existing?.motorcycleId ?? widget.service.activeMotorcycleId;
      final reminder = existing != null
          ? existing.copyWith(
              motorcycleId: targetMotoId,
              title: title,
              category: _category,
              triggerType: _triggerType,
              lastServiceKm: usesKm
                  ? (existing.lastServiceKm ?? currentOdo)
                  : null,
              clearLastServiceKm: !usesKm,
              intervalKm: usesKm ? intervalKm : null,
              clearIntervalKm: !usesKm,
              nextDueKm: usesKm ? nextDueKm : null,
              clearNextDueKm: !usesKm,
              nextDueDate: usesDate ? _selectedDate : null,
              clearNextDueDate: !usesDate,
              updatedAt: nowUtc,
            )
          : MaintenanceReminder(
              id: 'maint_${DateTime.now().millisecondsSinceEpoch}',
              motorcycleId: targetMotoId,
              title: title,
              category: _category,
              triggerType: _triggerType,
              lastServiceKm: usesKm ? currentOdo : null,
              intervalKm: intervalKm,
              nextDueKm: nextDueKm,
              nextDueDate: usesDate ? _selectedDate : null,
              updatedAt: nowUtc,
            );
      await widget.service.addReminder(reminder);
      if (mounted) Navigator.of(context).pop(true);
    } on FreeMaintenanceLimitException catch (e) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = e.message;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = 'No se pudo guardar: $e';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;
    final usesKm =
        _triggerType == MaintenanceReminder.triggerKm ||
        _triggerType == MaintenanceReminder.triggerBoth;
    final usesDate =
        _triggerType == MaintenanceReminder.triggerDate ||
        _triggerType == MaintenanceReminder.triggerBoth;
    final isEditing = widget.existingReminder != null;

    return Container(
      padding: EdgeInsets.fromLTRB(20, 18, 20, 20 + bottomInset),
      decoration: BoxDecoration(
        color: _c.cardBg,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
      ),
      child: Material(
        type: MaterialType.transparency,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                isEditing
                    ? 'Editar recordatorio de mantenimiento'
                    : 'Nuevo recordatorio de mantenimiento',
                style: TextStyle(
                  color: _c.textPrimary,
                  fontSize: 17,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 14),
              TextField(
                controller: _titleCtrl,
                style: TextStyle(color: _c.textPrimary),
                decoration: InputDecoration(
                  labelText: 'Título (ej. Cambio de aceite, Pastillas)',
                  labelStyle: TextStyle(color: _c.textSecondary),
                ),
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: MaintenanceReminder.allCategories.map((cat) {
                  final selected = _category == cat;
                  return ChoiceChip(
                    label: Text(MaintenanceReminder.labelForCategory(cat)),
                    selected: selected,
                    onSelected: (_) => setState(() => _category = cat),
                  );
                }).toList(),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  ChoiceChip(
                    label: const Text('Por km'),
                    selected: _triggerType == MaintenanceReminder.triggerKm,
                    onSelected: (_) => setState(
                      () => _triggerType = MaintenanceReminder.triggerKm,
                    ),
                  ),
                  const SizedBox(width: 8),
                  ChoiceChip(
                    label: const Text('Por fecha'),
                    selected: _triggerType == MaintenanceReminder.triggerDate,
                    onSelected: (_) => setState(
                      () => _triggerType = MaintenanceReminder.triggerDate,
                    ),
                  ),
                  const SizedBox(width: 8),
                  ChoiceChip(
                    label: const Text('Ambos'),
                    selected: _triggerType == MaintenanceReminder.triggerBoth,
                    onSelected: (_) => setState(
                      () => _triggerType = MaintenanceReminder.triggerBoth,
                    ),
                  ),
                ],
              ),
              if (usesKm) ...[
                const SizedBox(height: 12),
                TextField(
                  controller: _intervalKmCtrl,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  style: TextStyle(color: _c.textPrimary),
                  decoration: InputDecoration(
                    labelText: 'Intervalo (km)',
                    labelStyle: TextStyle(color: _c.textSecondary),
                    suffixText: 'km',
                  ),
                ),
              ],
              if (usesDate) ...[
                const SizedBox(height: 12),
                OutlinedButton.icon(
                  onPressed: _pickDate,
                  icon: const Icon(Icons.calendar_today_rounded, size: 16),
                  label: Text(
                    'Fecha objetivo: ${_selectedDate.day.toString().padLeft(2, "0")}/${_selectedDate.month.toString().padLeft(2, "0")}/${_selectedDate.year}',
                  ),
                ),
              ],
              if (_error != null) ...[
                const SizedBox(height: 10),
                Text(
                  _error!,
                  style: TextStyle(
                    color: _c.danger,
                    fontSize: 12,
                  ),
                ),
              ],
              const SizedBox(height: 16),
              ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: _c.accent,
                  foregroundColor: _c.onAccent,
                  padding: const EdgeInsets.symmetric(vertical: 14),
                ),
                onPressed: _saving ? null : _submit,
                child: const Text(
                  'Guardar recordatorio',
                  style: TextStyle(fontWeight: FontWeight.w800),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
