import 'dart:async';
import 'package:flutter/material.dart';

import '../../../../app/theme/app_colors.dart';
import '../../../../app/theme/app_typography.dart';
import '../../../entitlements/domain/services/billing_sync_controller.dart';
import '../../../entitlements/presentation/screens/estela_pro_paywall_screen.dart';
import '../../../fuel_tracker/domain/services/fuel_analytics_service.dart';
import '../../../fuel_tracker/presentation/widgets/adjust_odometer_sheet.dart';
import '../../domain/entities/maintenance_reminder.dart';
import '../../domain/entities/moto_profile.dart';
import '../../domain/services/maintenance_service.dart';

/// Pantalla de recordatorios de mantenimiento por kilometraje y fecha (`maintenance`).
class MaintenanceScreen extends StatefulWidget {
  final MaintenanceService? maintenanceService;
  final BillingSyncController? billingController;

  const MaintenanceScreen({
    super.key,
    this.maintenanceService,
    this.billingController,
  });

  @override
  State<MaintenanceScreen> createState() => _MaintenanceScreenState();
}

class _MaintenanceScreenState extends State<MaintenanceScreen> {
  late final MaintenanceService _service;
  bool _showFreeLimitBanner = false;

  @override
  void initState() {
    super.initState();
    _service = widget.maintenanceService ?? MaintenanceService.instance;
    _service.addListener(_onServiceChanged);
    unawaited(_bootstrap());
  }

  Future<void> _bootstrap() async {
    if (!_service.entitlementService.isInitialized) {
      await _service.entitlementService.initialize();
    }
    if (!_service.isInitialized) {
      await _service.initialize();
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

  Future<void> _onTemplateTap(MaintenanceTemplate template) async {
    try {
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

  Future<void> _openAdjustOdometerSheet() async {
    final analytics =
        _service.analyticsService ?? FuelAnalyticsService.instance;
    if (!analytics.isInitialized) {
      await analytics.initialize();
    }
    if (!mounted) return;
    final anchor = await showAdjustOdometerSheet(
      context,
      analyticsService: analytics,
    );
    if (anchor != null && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Odómetro actualizado a ${anchor.odometerKm.toStringAsFixed(1)} km.',
          ),
          backgroundColor: AppColors.deepBlue,
        ),
      );
    }
  }

  Future<void> _openMotoProfileSheet() async {
    final updated = await showModalBottomSheet<MotoProfile>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _MotoProfileSheet(initialProfile: _service.motoProfile),
    );
    if (updated != null) {
      await _service.updateMotoProfile(updated);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Perfil de moto actualizado (${updated.brandPreset.displayLabel} · ${updated.modelName}).',
            ),
            backgroundColor: AppColors.deepBlue,
          ),
        );
      }
    }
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
    final evaluations = _service.evaluations;
    final odoKm = _service.currentEstimatedOdometerKm;
    final activeCount = _service.activeRemindersCount;
    final hasUnlimited = _service.hasUnlimitedReminders;
    final atFreeLimit = !hasUnlimited && !_service.canAddActiveReminder;

    return Scaffold(
      backgroundColor: AppColors.nightBlue,
      appBar: AppBar(
        backgroundColor: AppColors.stormNavy,
        foregroundColor: AppColors.whiteSurface,
        elevation: 0,
        title: const Text(
          'Mantenimiento',
          style: TextStyle(fontWeight: FontWeight.w800),
        ),
      ),
      floatingActionButton: FloatingActionButton.extended(
        backgroundColor: AppColors.cyanLuminous,
        foregroundColor: AppColors.nightBlue,
        icon: const Icon(Icons.add_task_rounded),
        label: const Text(
          'Nuevo recordatorio',
          style: TextStyle(fontWeight: FontWeight.w800),
        ),
        onPressed: _openCreateReminderSheet,
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 96),
          children: [
            _buildOdometerHeaderCard(
              odometerKm: odoKm,
              activeCount: activeCount,
              hasUnlimited: hasUnlimited,
            ),
            const SizedBox(height: 12),
            _buildMotoProfileCard(_service.motoProfile),
            if (_showFreeLimitBanner || atFreeLimit) ...[
              const SizedBox(height: 14),
              _buildFreeLimitBanner(),
            ],
            const SizedBox(height: 18),
            Text(
              'ATAJOS RÁPIDOS (1 TOQUE)',
              style: AppTypography.badgeLabel.copyWith(
                color: AppColors.silver,
                letterSpacing: 1.1,
              ),
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: MaintenanceTemplate.values.map((template) {
                return ActionChip(
                  backgroundColor: AppColors.stormNavy,
                  side: BorderSide(
                    color: AppColors.cyanLuminous.withValues(alpha: 0.4),
                  ),
                  avatar: Icon(
                    _iconForTemplate(template),
                    size: 16,
                    color: AppColors.cyanLuminous,
                  ),
                  label: Text(
                    template.title,
                    style: const TextStyle(
                      color: AppColors.whiteSurface,
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  onPressed: () => _onTemplateTap(template),
                );
              }).toList(),
            ),
            const SizedBox(height: 20),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  'RECORDATORIOS ACTIVOS',
                  style: AppTypography.badgeLabel.copyWith(
                    color: AppColors.silver,
                    letterSpacing: 1.1,
                  ),
                ),
                Text(
                  hasUnlimited
                      ? 'Ilimitados (Pro)'
                      : 'Gratis: $activeCount / ${MaintenanceService.freeMaxActiveReminders}',
                  style: const TextStyle(
                    color: AppColors.cyanLuminous,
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
          colors: [
            AppColors.stormNavy,
            AppColors.cardNavy.withValues(alpha: 0.95),
          ],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: AppColors.cyanLuminous.withValues(alpha: 0.4),
          width: 1.2,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                'ODÓMETRO ESTIMADO ACTUAL',
                style: AppTypography.badgeLabel.copyWith(
                  color: AppColors.cyanLuminous,
                  letterSpacing: 1.1,
                ),
              ),
              TextButton.icon(
                style: TextButton.styleFrom(
                  foregroundColor: AppColors.cyanLuminous,
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 2,
                  ),
                ),
                icon: const Icon(Icons.edit_road_rounded, size: 15),
                label: const Text(
                  'Ajustar odómetro',
                  style: TextStyle(fontWeight: FontWeight.w700, fontSize: 11.5),
                ),
                onPressed: _openAdjustOdometerSheet,
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            '${odometerKm.toStringAsFixed(1)} km',
            style: const TextStyle(
              color: AppColors.whiteSurface,
              fontSize: 28,
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            hasUnlimited
                ? '$activeCount recordatorios monitoreados con tu último tanqueo + tramos registrados.'
                : 'Plan Gratis: hasta ${MaintenanceService.freeMaxActiveReminders} recordatorios activos ($activeCount en uso).',
            style: const TextStyle(
              color: AppColors.silver,
              fontSize: 12,
              height: 1.3,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildMotoProfileCard(MotoProfile profile) {
    final serviceSummary = profile.hasFirstService
        ? '1.ª rev. ${profile.firstServiceKm.toStringAsFixed(0)} km → cada ${profile.recurringServiceIntervalKm.toStringAsFixed(0)} km'
        : 'Revisiones cada ${profile.recurringServiceIntervalKm.toStringAsFixed(0)} km';

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppColors.stormNavy,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: const Color(0xFF223C54)),
      ),
      child: Row(
        children: [
          const Icon(
            Icons.two_wheeler_rounded,
            color: AppColors.cyanLuminous,
            size: 22,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Perfil de moto · ${profile.brandPreset.displayLabel} (${profile.modelName})',
                  style: const TextStyle(
                    color: AppColors.whiteSurface,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  '$serviceSummary · Cadena ${profile.chainIntervalKm.toStringAsFixed(0)} km',
                  style: const TextStyle(
                    color: AppColors.silver,
                    fontSize: 11.5,
                  ),
                ),
              ],
            ),
          ),
          TextButton(
            style: TextButton.styleFrom(
              foregroundColor: AppColors.cyanLuminous,
              visualDensity: VisualDensity.compact,
            ),
            onPressed: _openMotoProfileSheet,
            child: const Text(
              'Editar',
              style: TextStyle(fontWeight: FontWeight.w800, fontSize: 12),
            ),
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
          color: AppColors.cyanLuminous.withValues(alpha: 0.45),
        ),
      ),
      child: Row(
        children: [
          const Icon(
            Icons.workspace_premium_rounded,
            color: AppColors.cyanLuminous,
            size: 22,
          ),
          const SizedBox(width: 10),
          const Expanded(
            child: Text(
              'El plan Gratis incluye hasta 2 recordatorios activos. Activa Estela Pro para agregar mantenimientos ilimitados.',
              style: TextStyle(
                color: AppColors.whiteSurface,
                fontSize: 12,
                height: 1.35,
              ),
            ),
          ),
          const SizedBox(width: 8),
          TextButton(
            style: TextButton.styleFrom(
              foregroundColor: AppColors.cyanLuminous,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            ),
            onPressed: _openPaywall,
            child: const Text(
              'Estela Pro',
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
        color: AppColors.stormNavy,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: const Color(0xFF223C54)),
      ),
      child: const Column(
        children: [
          Icon(
            Icons.build_circle_outlined,
            color: AppColors.cyanLuminous,
            size: 36,
          ),
          SizedBox(height: 10),
          Text(
            'Sin recordatorios de mantenimiento',
            style: TextStyle(
              color: AppColors.whiteSurface,
              fontSize: 15,
              fontWeight: FontWeight.w700,
            ),
          ),
          SizedBox(height: 6),
          Text(
            'Usa un atajo rápido (Revisión 500 km, Aceite, Cadena o SOAT) o pulsa "Nuevo recordatorio".',
            textAlign: TextAlign.center,
            style: TextStyle(
              color: AppColors.silver,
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
      detailParts.add(
        remDays <= 0
            ? 'Vencido hace ${remDays.abs()} días'
            : 'Faltan $remDays días',
      );
    }

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppColors.stormNavy,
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
                      style: const TextStyle(
                        color: AppColors.whiteSurface,
                        fontSize: 14.5,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      reminder.categoryLabel,
                      style: const TextStyle(
                        color: AppColors.secondaryTextDark,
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
              backgroundColor: AppColors.nightBlue,
              valueColor: AlwaysStoppedAnimation<Color>(statusColor),
            ),
          ),
          const SizedBox(height: 8),
          Text(
            detailParts.isNotEmpty
                ? detailParts.join(' · ')
                : 'Seguimiento activo',
            style: const TextStyle(color: AppColors.silver, fontSize: 12),
          ),
          const SizedBox(height: 10),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              TextButton.icon(
                style: TextButton.styleFrom(
                  foregroundColor: AppColors.cyanLuminous,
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
                icon: const Icon(
                  Icons.delete_outline_rounded,
                  color: AppColors.secondaryTextDark,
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
        return const Color(0xFF4CD97B);
      case MaintenanceStatus.upcoming:
        return AppColors.primaryGold;
      case MaintenanceStatus.overdue:
        return const Color(0xFFFF6B6B);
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

class _CreateMaintenanceSheet extends StatefulWidget {
  final MaintenanceService service;

  const _CreateMaintenanceSheet({required this.service});

  @override
  State<_CreateMaintenanceSheet> createState() =>
      _CreateMaintenanceSheetState();
}

class _CreateMaintenanceSheetState extends State<_CreateMaintenanceSheet> {
  final _titleCtrl = TextEditingController();
  final _intervalKmCtrl = TextEditingController(text: '3000');
  String _category = MaintenanceReminder.categoryService;
  String _triggerType = MaintenanceReminder.triggerKm;
  DateTime _selectedDate = DateTime.now().add(const Duration(days: 180));
  String? _error;
  bool _saving = false;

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
      firstDate: DateTime.now().subtract(const Duration(days: 30)),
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
      nextDueKm = currentOdo + intervalKm;
    }

    setState(() {
      _saving = true;
      _error = null;
    });

    try {
      final reminder = MaintenanceReminder(
        id: 'maint_${DateTime.now().millisecondsSinceEpoch}',
        title: title,
        category: _category,
        triggerType: _triggerType,
        lastServiceKm: usesKm ? currentOdo : null,
        intervalKm: intervalKm,
        nextDueKm: nextDueKm,
        nextDueDate: usesDate ? _selectedDate : null,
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

    return Container(
      padding: EdgeInsets.fromLTRB(20, 18, 20, 20 + bottomInset),
      decoration: const BoxDecoration(
        color: AppColors.stormNavy,
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      child: Material(
        type: MaterialType.transparency,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text(
                'Nuevo recordatorio de mantenimiento',
                style: TextStyle(
                  color: AppColors.whiteSurface,
                  fontSize: 17,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 14),
              TextField(
                controller: _titleCtrl,
                style: const TextStyle(color: AppColors.whiteSurface),
                decoration: const InputDecoration(
                  labelText: 'Título (ej. Cambio de aceite, Pastillas)',
                  labelStyle: TextStyle(color: AppColors.silver),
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
                  style: const TextStyle(color: AppColors.whiteSurface),
                  decoration: const InputDecoration(
                    labelText: 'Intervalo (km)',
                    labelStyle: TextStyle(color: AppColors.silver),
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
                  style: const TextStyle(
                    color: Color(0xFFFF6B6B),
                    fontSize: 12,
                  ),
                ),
              ],
              const SizedBox(height: 16),
              ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.cyanLuminous,
                  foregroundColor: AppColors.nightBlue,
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

class _MotoProfileSheet extends StatefulWidget {
  final MotoProfile initialProfile;

  const _MotoProfileSheet({required this.initialProfile});

  @override
  State<_MotoProfileSheet> createState() => _MotoProfileSheetState();
}

class _MotoProfileSheetState extends State<_MotoProfileSheet> {
  late MotoBrandPreset _preset;
  late bool _hasFirstService;
  late final TextEditingController _modelCtrl;
  late final TextEditingController _firstKmCtrl;
  late final TextEditingController _recurringKmCtrl;
  late final TextEditingController _chainKmCtrl;
  String? _error;

  @override
  void initState() {
    super.initState();
    final p = widget.initialProfile;
    _preset = p.brandPreset;
    _hasFirstService = p.hasFirstService;
    _modelCtrl = TextEditingController(text: p.modelName);
    _firstKmCtrl = TextEditingController(
      text: p.firstServiceKm.toStringAsFixed(0),
    );
    _recurringKmCtrl = TextEditingController(
      text: p.recurringServiceIntervalKm.toStringAsFixed(0),
    );
    _chainKmCtrl = TextEditingController(
      text: p.chainIntervalKm.toStringAsFixed(0),
    );
  }

  @override
  void dispose() {
    _modelCtrl.dispose();
    _firstKmCtrl.dispose();
    _recurringKmCtrl.dispose();
    _chainKmCtrl.dispose();
    super.dispose();
  }

  void _applyPreset(MotoBrandPreset preset) {
    final defaults = preset == MotoBrandPreset.royalEnfield
        ? MotoProfile.royalEnfieldDefault()
        : MotoProfile.generalDefault();
    setState(() {
      _preset = preset;
      _hasFirstService = defaults.hasFirstService;
      _modelCtrl.text = defaults.modelName;
      _firstKmCtrl.text = defaults.firstServiceKm.toStringAsFixed(0);
      _recurringKmCtrl.text = defaults.recurringServiceIntervalKm
          .toStringAsFixed(0);
      _chainKmCtrl.text = defaults.chainIntervalKm.toStringAsFixed(0);
      _error = null;
    });
  }

  void _save() {
    final model = _modelCtrl.text.trim();
    final firstKm = double.tryParse(
      _firstKmCtrl.text.trim().replaceAll(',', '.'),
    );
    final recurringKm = double.tryParse(
      _recurringKmCtrl.text.trim().replaceAll(',', '.'),
    );
    final chainKm = double.tryParse(
      _chainKmCtrl.text.trim().replaceAll(',', '.'),
    );

    if (model.isEmpty) {
      setState(() => _error = 'Ingresa el nombre o modelo de la moto.');
      return;
    }
    if (_hasFirstService && (firstKm == null || firstKm <= 0)) {
      setState(() => _error = 'Ingresa un kilometraje válido para 1.ª revisión.');
      return;
    }
    if (recurringKm == null || recurringKm <= 0) {
      setState(() => _error = 'Ingresa un intervalo válido para revisiones.');
      return;
    }
    if (chainKm == null || chainKm <= 0) {
      setState(() => _error = 'Ingresa un intervalo válido para cadena.');
      return;
    }

    Navigator.of(context).pop(
      MotoProfile(
        brandPreset: _preset,
        modelName: model,
        hasFirstService: _hasFirstService,
        firstServiceKm: firstKm ?? 500.0,
        recurringServiceIntervalKm: recurringKm,
        chainIntervalKm: chainKm,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;

    return Container(
      padding: EdgeInsets.fromLTRB(20, 18, 20, 20 + bottomInset),
      decoration: const BoxDecoration(
        color: AppColors.stormNavy,
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      child: Material(
        type: MaterialType.transparency,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text(
                'Perfil de moto',
                style: TextStyle(
                  color: AppColors.whiteSurface,
                  fontSize: 17,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  ChoiceChip(
                    label: const Text('Royal Enfield'),
                    selected: _preset == MotoBrandPreset.royalEnfield,
                    onSelected: (_) =>
                        _applyPreset(MotoBrandPreset.royalEnfield),
                  ),
                  const SizedBox(width: 8),
                  ChoiceChip(
                    label: const Text('Otra moto'),
                    selected: _preset == MotoBrandPreset.other,
                    onSelected: (_) => _applyPreset(MotoBrandPreset.other),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _modelCtrl,
                style: const TextStyle(color: AppColors.whiteSurface),
                decoration: const InputDecoration(
                  labelText: 'Modelo (ej. Meteor 350, Himalayan)',
                  labelStyle: TextStyle(color: AppColors.silver),
                ),
              ),
              const SizedBox(height: 8),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                activeThumbColor: AppColors.cyanLuminous,
                title: const Text(
                  'Incluir 1.ª revisión inicial',
                  style: TextStyle(
                    color: AppColors.whiteSurface,
                    fontSize: 13.5,
                  ),
                ),
                value: _hasFirstService,
                onChanged: (v) => setState(() => _hasFirstService = v),
              ),
              if (_hasFirstService) ...[
                TextField(
                  controller: _firstKmCtrl,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  style: const TextStyle(color: AppColors.whiteSurface),
                  decoration: const InputDecoration(
                    labelText: 'Kilometraje 1.ª revisión',
                    labelStyle: TextStyle(color: AppColors.silver),
                    suffixText: 'km',
                  ),
                ),
                const SizedBox(height: 10),
              ],
              TextField(
                controller: _recurringKmCtrl,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                style: const TextStyle(color: AppColors.whiteSurface),
                decoration: const InputDecoration(
                  labelText: 'Intervalo revisiones periódicas',
                  labelStyle: TextStyle(color: AppColors.silver),
                  suffixText: 'km',
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _chainKmCtrl,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                style: const TextStyle(color: AppColors.whiteSurface),
                decoration: const InputDecoration(
                  labelText: 'Intervalo tensión/lubricación cadena',
                  labelStyle: TextStyle(color: AppColors.silver),
                  suffixText: 'km',
                ),
              ),
              if (_error != null) ...[
                const SizedBox(height: 10),
                Text(
                  _error!,
                  style: const TextStyle(
                    color: Color(0xFFFF6B6B),
                    fontSize: 12,
                  ),
                ),
              ],
              const SizedBox(height: 16),
              ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.cyanLuminous,
                  foregroundColor: AppColors.nightBlue,
                  padding: const EdgeInsets.symmetric(vertical: 14),
                ),
                onPressed: _save,
                child: const Text(
                  'Guardar perfil',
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
