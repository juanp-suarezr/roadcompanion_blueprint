import 'dart:async';
import 'package:flutter/material.dart';

import '../../../../app/state/app_settings_state.dart';
import '../../../../app/theme/app_colors.dart';
import '../../../../app/theme/app_adaptive_colors.dart';
import '../../../../app/theme/app_typography.dart';
import '../../../entitlements/domain/entities/feature_key.dart';
import '../../../entitlements/domain/services/billing_sync_controller.dart';
import '../../../entitlements/presentation/screens/estela_pro_paywall_screen.dart';
import '../../domain/entities/fuel_log.dart';
import '../../domain/entities/trip_session.dart';
import '../../domain/services/fuel_analytics_service.dart';
import '../../domain/services/fuel_tracker_service.dart';
import '../../domain/services/trip_distance_tracker.dart';
import '../../../settings/presentation/motorcycle_screen.dart';
import '../../../settings/presentation/widgets/active_motorcycle_bar.dart';

/// Pantalla de registro y consulta de tanqueadas de combustible (`fuel_tracker`)
/// y tramos automáticos registrados con el Tripper Pod (`trip_sessions`).
class FuelTrackerScreen extends StatefulWidget {
  final FuelTrackerService? fuelTrackerService;
  final TripDistanceTracker? tripDistanceTracker;
  final FuelAnalyticsService? analyticsService;
  final BillingSyncController? billingController;

  const FuelTrackerScreen({
    super.key,
    this.fuelTrackerService,
    this.tripDistanceTracker,
    this.analyticsService,
    this.billingController,
  });

  @override
  State<FuelTrackerScreen> createState() => _FuelTrackerScreenState();
}

class _FuelTrackerScreenState extends State<FuelTrackerScreen> {
  AppAdaptiveColors get _c => AppAdaptiveColors.of(context);
  late final FuelTrackerService _service;
  late final TripDistanceTracker _tripTracker;
  late final FuelAnalyticsService _analytics;
  bool _ownsAnalytics = false;

  @override
  void initState() {
    super.initState();
    _service = widget.fuelTrackerService ?? FuelTrackerService.instance;
    _tripTracker = widget.tripDistanceTracker ?? TripDistanceTracker.instance;
    if (widget.analyticsService != null) {
      _analytics = widget.analyticsService!;
    } else if (widget.fuelTrackerService != null ||
        widget.tripDistanceTracker != null) {
      _analytics = FuelAnalyticsService(
        fuelTrackerService: _service,
        tripDistanceTracker: _tripTracker,
      );
      _ownsAnalytics = true;
    } else {
      _analytics = FuelAnalyticsService.instance;
    }
    _service.addListener(_onServiceChanged);
    _tripTracker.addListener(_onServiceChanged);
    _analytics.addListener(_onServiceChanged);
    unawaited(_bootstrap());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final settings = AppSettingsScope.maybeOf(context);
    if (settings != null) {
      _service.setActiveMotorcycleId(settings.activeMotorcycleId);
    }
  }

  Future<void> _bootstrap() async {
    if (!_service.entitlementService.isInitialized) {
      await _service.entitlementService.initialize();
    }
    if (!_service.isInitialized) {
      await _service.initialize();
    }
    try {
      if (!_tripTracker.isInitialized) {
        await _tripTracker.initialize();
      }
    } catch (_) {
      // Tolerar entornos de prueba sin canal nativo de ubicación/BLE
    }
    if (!_analytics.isInitialized) {
      await _analytics.initialize();
    }
  }

  void _onServiceChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _service.removeListener(_onServiceChanged);
    _tripTracker.removeListener(_onServiceChanged);
    _analytics.removeListener(_onServiceChanged);
    if (_ownsAnalytics) {
      _analytics.dispose();
    }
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

  void _openMotorcycleScreen() {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => MotorcycleScreen(analyticsService: _analytics),
      ),
    );
  }

  Future<void> _openAddFuelSheet() async {
    final settings = AppSettingsScope.maybeRead(context);
    if (settings != null) {
      _service.setActiveMotorcycleId(settings.activeMotorcycleId);
    }
    final added = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => _AddFuelLogSheet(
        service: _service,
        motorcycleId: settings?.activeMotorcycleId ?? _service.activeMotorcycleId,
      ),
    );

    if (added == true && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Tanqueada registrada correctamente.'),
          backgroundColor: AppColors.deepBlue,
        ),
      );
    }
  }

  Future<void> _openEditFuelSheet(FuelLog existing) async {
    final settings = AppSettingsScope.maybeRead(context);
    if (settings != null) {
      _service.setActiveMotorcycleId(settings.activeMotorcycleId);
    }
    final updated = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => _AddFuelLogSheet(
        service: _service,
        motorcycleId:
            existing.motorcycleId ??
            settings?.activeMotorcycleId ??
            _service.activeMotorcycleId,
        initialLog: existing,
      ),
    );

    if (updated == true && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Tanqueada actualizada correctamente.'),
          backgroundColor: AppColors.deepBlue,
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final settings = AppSettingsScope.maybeOf(context);
    final consumption = _service.latestConsumption;
    final visibleLogs = _service.visibleLogs;

    return Scaffold(
      backgroundColor: _c.pageBg,
      appBar: AppBar(
        backgroundColor: _c.appBarBg,
        foregroundColor: _c.appBarFg,
        elevation: 0,
        title: const Text(
          'Combustible',
          style: TextStyle(fontWeight: FontWeight.w800),
        ),
      ),
      floatingActionButton: FloatingActionButton.extended(
        backgroundColor: _c.accent,
        foregroundColor: _c.onAccent,
        icon: const Icon(Icons.local_gas_station_rounded),
        label: const Text(
          'Registrar tanqueada',
          style: TextStyle(fontWeight: FontWeight.w800),
        ),
        onPressed: _openAddFuelSheet,
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 112),
          children: [
            if (settings != null) ...[
              ActiveMotorcycleBar(
                settings: settings,
                tripTracker: _tripTracker,
                barKey: const Key('fuel_active_moto_bar'),
              ),
              const SizedBox(height: 12),
            ],
            _buildOdometerCard(),
            const SizedBox(height: 14),
            _buildSummaryCard(
              consumption: consumption,
              totalCount: _service.totalLogsCount,
            ),
            const SizedBox(height: 14),
            _buildAnalyticsAndRangeCard(),
            const SizedBox(height: 20),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  'HISTORIAL DE TANQUEADAS',
                  style: AppTypography.badgeLabel.copyWith(
                    color: _c.textSecondary,
                    letterSpacing: 1.1,
                  ),
                ),
                Text(
                  'Tanqueos ilimitados',
                  style: TextStyle(
                    color: _c.accent,
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            if (visibleLogs.isEmpty)
              _buildEmptyState()
            else
              for (final log in visibleLogs) ...[
                _buildFuelLogTile(log),
                const SizedBox(height: 10),
              ],
            const SizedBox(height: 24),
            _buildRecordedTripsSection(),
          ],
        ),
      ),
    );
  }

  Widget _buildOdometerCard() {
    final estimatedOdo = _analytics.estimatedOdometerKm;
    final extraTripsKm = _analytics.tripsDistanceSinceLastFuelKm;

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: _c.headerGradient,
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: _c.accent.withValues(alpha: 0.45),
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
            '${estimatedOdo.toStringAsFixed(1)} km',
            style: TextStyle(
              color: _c.textPrimary,
              fontSize: 28,
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            extraTripsKm > 0
                ? 'Incluye +${extraTripsKm.toStringAsFixed(1)} km en tramos registrados. Ajusta tu odómetro desde Motocicleta.'
                : 'Solo lectura · Ajusta el kilometraje real desde Motocicleta.',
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

  Widget _buildSummaryCard({
    required FuelConsumptionSummary? consumption,
    required int totalCount,
  }) {
    final avg = _analytics.averageConsumption;
    final monthly = _analytics.monthlySpend;
    final currency = _analytics.preferredCurrency;

    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: _c.cardBg,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: _c.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                'ÚLTIMO CONSUMO REAL',
                style: AppTypography.badgeLabel.copyWith(
                  color: _c.accent,
                  letterSpacing: 1.1,
                ),
              ),
              Text(
                '$totalCount ${totalCount == 1 ? "tanqueada" : "tanqueadas"}',
                style: TextStyle(
                  color: _c.textSecondary,
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            consumption != null ? consumption.formatted : 'Sin cálculo aún',
            style: TextStyle(
              color: _c.textPrimary,
              fontSize: 26,
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            consumption != null
                ? 'Calculado sobre ${consumption.distanceKm.toStringAsFixed(0)} km (${consumption.volumeUsed.toStringAsFixed(2)} ${consumption.unitLabel == 'km/L' ? 'L' : 'gal'})'
                : 'Registra al menos 2 tanqueos con tanque lleno para ver tu rendimiento real.',
            style: TextStyle(
              color: _c.textSecondary,
              fontSize: 12,
              height: 1.3,
            ),
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              Expanded(
                child: _buildMetricBox(
                  label: 'Consumo promedio',
                  value: avg != null ? avg.formatted : '—',
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _buildMetricBox(
                  label: 'Gasto del mes',
                  value: '${monthly.toStringAsFixed(0)} $currency',
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildMetricBox({required String label, required String value}) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: _c.surfaceInset,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: _c.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: TextStyle(
              color: _c.textMuted,
              fontSize: 11,
            ),
          ),
          const SizedBox(height: 3),
          Text(
            value,
            style: TextStyle(
              color: _c.textPrimary,
              fontSize: 15,
              fontWeight: FontWeight.w800,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildAnalyticsAndRangeCard() {
    final hasAnalytics = _analytics.hasAnalyticsAccess;

    if (!hasAnalytics) {
      return Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: _c.cardBg,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: _c.accent.withValues(alpha: 0.35),
          ),
        ),
        child: Row(
          children: [
            Icon(
              Icons.lock_outline_rounded,
              color: _c.accent,
              size: 22,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Analítica y Autonomía · REstelar Pro',
                    style: TextStyle(
                      color: _c.textPrimary,
                      fontSize: 13,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  SizedBox(height: 2),
                  Text(
                    'Desbloquea autonomía estimada restante, alerta de caída de rendimiento (> 15 %) y costo/km.',
                    style: TextStyle(
                      color: _c.textSecondary,
                      fontSize: 11.5,
                      height: 1.3,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            TextButton(
              style: TextButton.styleFrom(
                foregroundColor: _c.accent,
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 6,
                ),
              ),
              onPressed: _openPaywall,
              child: const Text(
                'Ver Pro',
                style: TextStyle(fontWeight: FontWeight.w800, fontSize: 12),
              ),
            ),
          ],
        ),
      );
    }

    final rangeKm = _analytics.estimatedRangeKm;
    final costKm = _analytics.costPerKm;
    final currency = _analytics.preferredCurrency;
    final hasDrop = _analytics.hasEfficiencyDropAlert;

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: _c.cardBg,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: _c.accent.withValues(alpha: 0.4),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.analytics_outlined,
                color: _c.accent,
                size: 18,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  'ANALÍTICA Y AUTONOMÍA',
                  style: AppTypography.badgeLabel.copyWith(
                    color: _c.accent,
                    letterSpacing: 1.1,
                  ),
                ),
              ),
              InkWell(
                onTap: _showTankCapacityDialog,
                borderRadius: BorderRadius.circular(8),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 2,
                  ),
                  child: Text(
                    'Tanque ${_analytics.tankCapacityLiters.toStringAsFixed(1)} L',
                    style: TextStyle(
                      color: _c.textSecondary,
                      fontSize: 11.5,
                      fontWeight: FontWeight.w700,
                      decoration: TextDecoration.underline,
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: _buildMetricBox(
                  label: 'Autonomía restante',
                  value: rangeKm != null
                      ? '~${rangeKm.toStringAsFixed(0)} km'
                      : '—',
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _buildMetricBox(
                  label: 'Costo / km',
                  value: costKm != null
                      ? '${costKm.toStringAsFixed(0)} $currency'
                      : '—',
                ),
              ),
            ],
          ),
          if (hasDrop) ...[
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: _c.gold.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: _c.gold.withValues(alpha: 0.55),
                ),
              ),
              child: Row(
                children: [
                  Icon(
                    Icons.warning_amber_rounded,
                    color: _c.gold,
                    size: 18,
                  ),
                  SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Alerta de consumo: tu último rendimiento cayó más de 15 % frente al promedio reciente.',
                      style: TextStyle(
                        color: _c.textPrimary,
                        fontSize: 11.5,
                        height: 1.3,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Future<void> _showTankCapacityDialog() async {
    final ctrl = TextEditingController(
      text: _analytics.tankCapacityLiters.toStringAsFixed(1),
    );
    final updated = await showDialog<double>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: _c.cardBg,
        title: Text(
          'Capacidad del tanque (Litros)',
          style: TextStyle(
            color: _c.textPrimary,
            fontSize: 16,
            fontWeight: FontWeight.w800,
          ),
        ),
        content: TextField(
          controller: ctrl,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          style: TextStyle(color: _c.textPrimary),
          decoration: const InputDecoration(
            hintText: 'Ej. 15.0',
            suffixText: 'L',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('Cancelar'),
          ),
          ElevatedButton(
            onPressed: () {
              final val = double.tryParse(ctrl.text.trim().replaceAll(',', '.'));
              if (val != null && val >= 1.0 && val <= 100.0) {
                Navigator.of(ctx).pop(val);
              }
            },
            child: const Text('Guardar'),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (updated != null) {
      await _analytics.setTankCapacity(updated, unit: FuelLog.unitLiters);
    }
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
            Icons.local_gas_station_outlined,
            color: _c.accent,
            size: 36,
          ),
          SizedBox(height: 10),
          Text(
            'Aún no tienes tanqueadas registradas',
            style: TextStyle(
              color: _c.textPrimary,
              fontSize: 15,
              fontWeight: FontWeight.w700,
            ),
          ),
          SizedBox(height: 6),
          Text(
            'Pulsa "Registrar tanqueada" para llevar tu control de odómetro, volumen y rendimiento real.',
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

  Widget _buildFuelLogTile(FuelLog log) {
    final dateStr = _formatDate(log.timestamp);
    final isQuickEntry = log.odometerKm <= 0 && log.volumeAmount <= 0;
    final station = log.stationName?.isNotEmpty == true
        ? log.stationName!
        : (isQuickEntry ? 'Tanqueada rápida' : 'Estación sin nombre');
    final badgeLabel = isQuickEntry
        ? (log.isFullTank ? 'Rápida · Lleno' : 'Rápida · Parcial')
        : (log.isFullTank ? 'Lleno' : 'Parcial');
    final badgeColor = log.isFullTank ? _c.accent : _c.gold;

    return Container(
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
              Expanded(
                child: Text(
                  station,
                  style: TextStyle(
                    color: _c.textPrimary,
                    fontSize: 14.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: badgeColor.withValues(alpha: 0.16),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  badgeLabel,
                  style: TextStyle(
                    color: badgeColor,
                    fontSize: 10.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              IconButton(
                key: ValueKey('edit_fuel_log_${log.id}'),
                tooltip: 'Editar tanqueada',
                visualDensity: VisualDensity.compact,
                icon: Icon(
                  Icons.edit_outlined,
                  color: _c.accent,
                  size: 18,
                ),
                onPressed: () => unawaited(_openEditFuelSheet(log)),
              ),
              IconButton(
                key: ValueKey('delete_fuel_log_${log.id}'),
                tooltip: 'Eliminar tanqueada',
                visualDensity: VisualDensity.compact,
                icon: Icon(
                  Icons.delete_outline_rounded,
                  color: _c.textMuted,
                  size: 18,
                ),
                onPressed: () => _service.deleteLog(log.id),
              ),
            ],
          ),
          Text(
            dateStr,
            style: TextStyle(
              color: _c.textMuted,
              fontSize: 11.5,
            ),
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 14,
            runSpacing: 6,
            children: [
              if (log.odometerKm > 0)
                _buildInlineMetric(
                  Icons.speed_rounded,
                  '${log.odometerKm.toStringAsFixed(1)} km',
                ),
              if (log.volumeAmount > 0)
                _buildInlineMetric(
                  Icons.local_gas_station_rounded,
                  '${log.volumeAmount.toStringAsFixed(2)} ${log.volumeUnit}',
                ),
              _buildInlineMetric(
                Icons.payments_outlined,
                '${log.totalCost.toStringAsFixed(0)} ${log.currency}',
              ),
            ],
          ),
          if (log.notes != null && log.notes!.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(
              log.notes!,
              style: TextStyle(
                color: _c.textSecondary,
                fontSize: 12,
                fontStyle: FontStyle.italic,
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildInlineMetric(IconData icon, String text) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 14, color: _c.accent),
        const SizedBox(width: 4),
        Text(
          text,
          style: TextStyle(
            color: _c.textPrimary,
            fontSize: 12.5,
            fontWeight: FontWeight.w600,
          ),
        ),
      ],
    );
  }

  String _formatDate(DateTime dt) {
    final day = dt.day.toString().padLeft(2, '0');
    final month = dt.month.toString().padLeft(2, '0');
    final hour = dt.hour.toString().padLeft(2, '0');
    final minute = dt.minute.toString().padLeft(2, '0');
    return '$day/$month/${dt.year} · $hour:$minute';
  }

  String _formatDuration(int totalSeconds) {
    final safeSeconds = totalSeconds < 0 ? 0 : totalSeconds;
    final hours = safeSeconds ~/ 3600;
    final minutes = (safeSeconds % 3600) ~/ 60;
    final seconds = safeSeconds % 60;
    if (hours > 0) {
      return '${hours}h ${minutes.toString().padLeft(2, '0')}m';
    }
    if (minutes > 0) {
      return '${minutes}m ${seconds.toString().padLeft(2, '0')}s';
    }
    return '${seconds}s';
  }

  Widget _buildRecordedTripsSection() {
    final hasAccess = widget.tripDistanceTracker != null
        ? _tripTracker.hasTrackingAccess
        : _service.entitlementService.hasAccess(FeatureKey.gpsTripTracking);
    final sessions = _tripTracker.sessions;

    final activeId = _tripTracker.isRecording
        ? _tripTracker.activeTripId
        : null;
    final completedSessions = activeId == null
        ? sessions
        : sessions.where((s) => s.id != activeId).toList();
    final diagnosticSummary = _buildTripDiagnosticLine();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(
              'TRAMOS REGISTRADOS',
              style: AppTypography.badgeLabel.copyWith(
                color: _c.textSecondary,
                letterSpacing: 1.1,
              ),
            ),
            Text(
              hasAccess
                  ? (_tripTracker.isRecording
                        ? 'Grabando en vivo'
                        : '${completedSessions.length} ${completedSessions.length == 1 ? "tramo" : "tramos"}')
                  : 'REstelar Pro',
              style: TextStyle(
                color: _tripTracker.isRecording
                    ? _c.success
                    : _c.accent,
                fontSize: 11.5,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        if (!hasAccess) ...[
          _buildTripTrackingProBanner(),
          if (completedSessions.isNotEmpty) const SizedBox(height: 10),
        ],
        if (hasAccess && _tripTracker.isRecording) ...[
          _buildLiveTripCard(diagnosticSummary: diagnosticSummary),
          const SizedBox(height: 10),
        ] else ...[
          if (hasAccess) ...[
            _buildStartManualTripButton(),
            const SizedBox(height: 10),
          ],
          if (hasAccess && diagnosticSummary != null) ...[
            _buildTripDiagnosticBanner(diagnosticSummary),
            const SizedBox(height: 10),
          ],
        ],
        if (completedSessions.isEmpty) ...[
          if (hasAccess && !_tripTracker.isRecording) _buildEmptyTripsCard(),
        ] else
          for (final session in completedSessions) ...[
            _buildTripSessionTile(session),
            const SizedBox(height: 10),
          ],
      ],
    );
  }

  Future<void> _onStartManualTrip() async {
    final started = await _tripTracker.startManualTrip();
    if (!mounted) return;
    if (!started && _tripTracker.statusMessage != null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(_tripTracker.statusMessage!),
          backgroundColor: AppColors.deepBlue,
        ),
      );
    }
  }

  Future<void> _onStopManualTrip() async {
    final saved = await _tripTracker.stopManualTrip();
    if (!mounted) return;
    final discardDetail = _tripTracker.statusMessage;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          saved != null
              ? 'Tramo finalizado y guardado (${saved.distanceKm.toStringAsFixed(2)} km).'
              : (discardDetail != null && discardDetail.isNotEmpty
                    ? discardDetail
                    : 'Tramo finalizado (menos de 50 m recorridos, no guardado).'),
        ),
        backgroundColor: AppColors.deepBlue,
      ),
    );
  }

  Widget _buildStartManualTripButton() {
    return SizedBox(
      width: double.infinity,
      child: OutlinedButton.icon(
        style: OutlinedButton.styleFrom(
          foregroundColor: _c.accent,
          side: BorderSide(
            color: _c.accent.withValues(alpha: 0.55),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
        ),
        icon: const Icon(Icons.play_arrow_rounded, size: 19),
        label: const Text(
          'Iniciar tramo manual',
          style: TextStyle(fontWeight: FontWeight.w800, fontSize: 13),
        ),
        onPressed: _onStartManualTrip,
      ),
    );
  }

  String? _buildTripDiagnosticLine() {
    final received = _tripTracker.receivedPointCount;
    final accepted = _tripTracker.acceptedPointCount;
    final lastAcc = _tripTracker.lastAccuracyMeters;
    final status = _tripTracker.statusMessage;

    if (received > 0) {
      final accStr = lastAcc != null ? ' · ±${lastAcc.toStringAsFixed(0)} m' : '';
      final accDisc = _tripTracker.discardedByAccuracyCount;
      final spdDisc = _tripTracker.discardedBySpeedCount;
      final minDisc = _tripTracker.discardedByMinMoveCount;
      final totalDisc = accDisc + spdDisc + minDisc;
      final discStr = totalDisc > 0
          ? ' · desc: $totalDisc'
          : '';
      return 'GPS: $received recibidos · $accepted válidos$accStr$discStr';
    }

    if (status != null && status.isNotEmpty) {
      return status;
    }

    return null;
  }

  Widget _buildTripDiagnosticBanner(String message) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: _c.cardBg,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: _c.accent.withValues(alpha: 0.3),
        ),
      ),
      child: Row(
        children: [
          Icon(
            Icons.gps_fixed_rounded,
            color: _c.accent,
            size: 16,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              message,
              style: TextStyle(
                color: _c.textSecondary,
                fontSize: 11.5,
                height: 1.3,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTripTrackingProBanner() {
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
            Icons.route_rounded,
            color: _c.accent,
            size: 22,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              'El rastreo automático de tramos (GPS en segundo plano o con Tripper Pod) es una función de REstelar Pro.',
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
              'REstelar Pro',
              style: TextStyle(fontWeight: FontWeight.w800, fontSize: 12.5),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildLiveTripCard({String? diagnosticSummary}) {
    final modeLabel = _tripTracker.activeMode.displayLabel;
    final inGrace = _tripTracker.isInGracePeriod;
    final isAutoTripper = _tripTracker.isAutoRecordingWithTripper;
    final distanceStr = '${_tripTracker.activeDistanceKm.toStringAsFixed(2)} km';

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: _c.cardBg,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: (inGrace ? _c.gold : _c.success)
              .withValues(alpha: 0.65),
          width: 1.2,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                inGrace
                    ? Icons.pause_circle_outline_rounded
                    : (isAutoTripper
                          ? Icons.bluetooth_connected_rounded
                          : Icons.sensors_rounded),
                color: inGrace
                    ? _c.gold
                    : _c.success,
                size: 24,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      inGrace
                          ? 'Tramo en pausa (esperando reconexión Tripper)'
                          : 'Tramo en curso · $distanceStr',
                      style: TextStyle(
                        color: _c.textPrimary,
                        fontSize: 13.5,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      inGrace
                          ? '$distanceStr acumulados · $modeLabel'
                          : (isAutoTripper
                                ? 'Auto-activo con tu Tripper · No necesitas iniciar el tramo'
                                : 'Tramo manual en curso · $modeLabel'),
                      style: TextStyle(
                        color: isAutoTripper
                            ? _c.success
                            : _c.textSecondary,
                        fontSize: 11.5,
                        fontWeight: isAutoTripper
                            ? FontWeight.w700
                            : FontWeight.normal,
                      ),
                    ),
                  ],
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: _c.accent.withValues(alpha: 0.16),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  modeLabel,
                  style: TextStyle(
                    color: _c.accent,
                    fontSize: 10.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
          if (diagnosticSummary != null) ...[
            const SizedBox(height: 8),
            Text(
              diagnosticSummary,
              style: TextStyle(
                color: _c.textMuted,
                fontSize: 11,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
          const SizedBox(height: 10),
          SizedBox(
            width: double.infinity,
            child: OutlinedButton.icon(
              style: OutlinedButton.styleFrom(
                foregroundColor: _c.danger,
                side: BorderSide(
                  color: _c.danger.withValues(alpha: 0.6),
                ),
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 9,
                ),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10),
                ),
              ),
              icon: const Icon(Icons.stop_circle_outlined, size: 17),
              label: const Text(
                'Finalizar tramo',
                style: TextStyle(fontWeight: FontWeight.w800, fontSize: 12.5),
              ),
              onPressed: _onStopManualTrip,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildEmptyTripsCard() {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: _c.cardBg,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: _c.border),
      ),
      child: Row(
        children: [
          Icon(Icons.route_outlined, color: _c.accent, size: 22),
          SizedBox(width: 12),
          Expanded(
            child: Text(
              'Tus tramos se registrarán automáticamente al conectarte al Tripper Pod (con Maps/Waze o solo Tripper).',
              style: TextStyle(
                color: _c.textSecondary,
                fontSize: 12,
                height: 1.35,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTripSessionTile(TripSession session) {
    final isManualAdjustment =
        session.mode == TripRecordingMode.manualAdjustment;
    final modeColor = session.mode == TripRecordingMode.guidedBridge
        ? _c.accent
        : (session.mode == TripRecordingMode.internalNav
              ? _c.success
              : _c.gold);
    final modeLabel = isManualAdjustment
        ? 'Ajuste manual del odómetro'
        : session.mode.displayLabel;

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: _c.cardBg,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: isManualAdjustment
              ? _c.gold.withValues(alpha: 0.45)
              : _c.border,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  _formatDate(session.startedAt),
                  style: TextStyle(
                    color: _c.textPrimary,
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: modeColor.withValues(alpha: 0.16),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  modeLabel,
                  style: TextStyle(
                    color: modeColor,
                    fontSize: 10.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 14,
            runSpacing: 6,
            children: [
              _buildInlineMetric(
                isManualAdjustment ? Icons.tune_rounded : Icons.route_rounded,
                isManualAdjustment
                    ? '+${session.distanceKm.toStringAsFixed(2)} km'
                    : '${session.distanceKm.toStringAsFixed(2)} km',
              ),
              if (!isManualAdjustment) ...[
                _buildInlineMetric(
                  Icons.timer_outlined,
                  _formatDuration(session.durationSeconds),
                ),
                if (session.estimatedAvgSpeedKmh > 0)
                  _buildInlineMetric(
                    Icons.speed_rounded,
                    '${session.estimatedAvgSpeedKmh.toStringAsFixed(0)} km/h',
                  ),
              ],
            ],
          ),
        ],
      ),
    );
  }
}

class _AddFuelLogSheet extends StatefulWidget {
  final FuelTrackerService service;
  final String? motorcycleId;
  final FuelLog? initialLog;

  const _AddFuelLogSheet({
    required this.service,
    this.motorcycleId,
    this.initialLog,
  });

  @override
  State<_AddFuelLogSheet> createState() => _AddFuelLogSheetState();
}

class _AddFuelLogSheetState extends State<_AddFuelLogSheet> {
  AppAdaptiveColors get _c => AppAdaptiveColors.of(context);
  final _odometerCtrl = TextEditingController();
  final _volumeCtrl = TextEditingController();
  final _costCtrl = TextEditingController();
  final _stationCtrl = TextEditingController();
  final _notesCtrl = TextEditingController();

  DateTime _selectedDate = DateTime.now();
  String _volumeUnit = FuelLog.unitGallons;
  bool _isFullTank = true;
  bool _expandDetailsInitially = false;
  bool _isSaving = false;
  String? _validationError;
  OdometerRegressionException? _pendingRegression;

  bool get _isEditing => widget.initialLog != null;

  @override
  void initState() {
    super.initState();
    final existing = widget.initialLog;
    if (existing != null) {
      _costCtrl.text = existing.totalCost == existing.totalCost.roundToDouble()
          ? existing.totalCost.toStringAsFixed(0)
          : existing.totalCost.toStringAsFixed(2);
      _selectedDate = existing.timestamp;
      if (existing.odometerKm > 0) {
        _odometerCtrl.text =
            existing.odometerKm == existing.odometerKm.roundToDouble()
            ? existing.odometerKm.toStringAsFixed(0)
            : existing.odometerKm.toStringAsFixed(1);
      }
      if (existing.volumeAmount > 0) {
        _volumeCtrl.text = existing.volumeAmount.toStringAsFixed(2);
      }
      _volumeUnit = existing.volumeUnit;
      _isFullTank = existing.isFullTank;
      _stationCtrl.text = existing.stationName ?? '';
      _notesCtrl.text = existing.notes ?? '';
      _expandDetailsInitially =
          existing.odometerKm > 0 ||
          existing.volumeAmount > 0 ||
          !existing.isFullTank ||
          (existing.stationName?.isNotEmpty ?? false) ||
          (existing.notes?.isNotEmpty ?? false);
    }
  }

  @override
  void dispose() {
    _odometerCtrl.dispose();
    _volumeCtrl.dispose();
    _costCtrl.dispose();
    _stationCtrl.dispose();
    _notesCtrl.dispose();
    super.dispose();
  }

  double? _parseNumber(String raw) {
    final normalized = raw.trim().replaceAll(',', '.');
    if (normalized.isEmpty) return null;
    return double.tryParse(normalized);
  }

  Future<void> _pickDate() async {
    final now = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: _selectedDate,
      firstDate: DateTime(2015, 1, 1),
      lastDate: DateTime(now.year + 1, 12, 31),
    );
    if (picked != null && mounted) {
      setState(() => _selectedDate = picked);
    }
  }

  String _formatDateLabel(DateTime date) {
    final now = DateTime.now();
    final isToday =
        date.year == now.year &&
        date.month == now.month &&
        date.day == now.day;
    final formatted =
        '${date.day.toString().padLeft(2, "0")}/${date.month.toString().padLeft(2, "0")}/${date.year}';
    return isToday ? 'Hoy · $formatted' : formatted;
  }

  Future<void> _submit({bool allowOdometerReset = false}) async {
    final cost = _parseNumber(_costCtrl.text);
    final rawOdo = _odometerCtrl.text.trim();
    final rawVol = _volumeCtrl.text.trim();
    final parsedOdo = _parseNumber(rawOdo);
    final parsedVol = _parseNumber(rawVol);

    if (cost == null || cost <= 0) {
      setState(() {
        _validationError = 'Ingresa un costo total válido (COP).';
        _pendingRegression = null;
      });
      return;
    }
    if (rawOdo.isNotEmpty && (parsedOdo == null || parsedOdo < 0)) {
      setState(() {
        _validationError = 'Ingresa un odómetro válido en kilómetros.';
        _pendingRegression = null;
      });
      return;
    }
    if (rawVol.isNotEmpty && (parsedVol == null || parsedVol <= 0)) {
      setState(() {
        _validationError = 'Ingresa un volumen mayor a 0.';
        _pendingRegression = null;
      });
      return;
    }

    final odo = parsedOdo ?? 0.0;
    final vol = parsedVol ?? 0.0;
    final effectiveFullTank = _isFullTank;

    setState(() {
      _isSaving = true;
      _validationError = null;
    });

    final existing = widget.initialLog;
    final now = DateTime.now();
    final isSameDayAsOriginal =
        existing != null &&
        _selectedDate.year == existing.timestamp.year &&
        _selectedDate.month == existing.timestamp.month &&
        _selectedDate.day == existing.timestamp.day;
    final isToday =
        _selectedDate.year == now.year &&
        _selectedDate.month == now.month &&
        _selectedDate.day == now.day;
    final timestamp = isSameDayAsOriginal
        ? existing.timestamp
        : (isToday
              ? now
              : DateTime(
                  _selectedDate.year,
                  _selectedDate.month,
                  _selectedDate.day,
                  now.hour,
                  now.minute,
                  now.second,
                ));

    final log = FuelLog(
      id: existing?.id ?? 'fuel_${now.microsecondsSinceEpoch}',
      motorcycleId:
          existing?.motorcycleId ??
          widget.motorcycleId ??
          widget.service.activeMotorcycleId,
      timestamp: timestamp,
      odometerKm: odo,
      volumeAmount: vol,
      volumeUnit: _volumeUnit,
      totalCost: cost,
      currency: existing?.currency ?? FuelLog.defaultCurrency,
      isFullTank: effectiveFullTank,
      stationName: _stationCtrl.text.trim().isEmpty
          ? null
          : _stationCtrl.text.trim(),
      notes: _notesCtrl.text.trim().isEmpty ? null : _notesCtrl.text.trim(),
      updatedAt: now.toUtc(),
    );

    try {
      if (_isEditing) {
        await widget.service.updateLog(log);
      } else {
        await widget.service.addLog(
          log,
          allowOdometerReset: allowOdometerReset,
        );
      }
      if (mounted) {
        Navigator.of(context).pop(true);
      }
    } on OdometerRegressionException catch (e) {
      if (mounted) {
        setState(() {
          _isSaving = false;
          _pendingRegression = e;
          _validationError = e.message;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _isSaving = false;
          _pendingRegression = null;
          _validationError = 'No se pudo guardar el registro: $e';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: EdgeInsets.only(
        left: 20,
        right: 20,
        top: 16,
        bottom: MediaQuery.of(context).viewInsets.bottom + 20,
      ),
      decoration: BoxDecoration(
        color: _c.cardBg,
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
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
                _isEditing ? 'Editar tanqueada' : 'Nueva tanqueada',
                style: TextStyle(
                  color: _c.textPrimary,
                  fontSize: 18,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 14),
              TextField(
                key: const Key('fuel_cost_field'),
                controller: _costCtrl,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                style: TextStyle(color: _c.textPrimary),
                decoration: _inputDecoration(
                  'Costo total (COP)',
                  hint: 'Ej. 38000',
                ),
              ),
              const SizedBox(height: 10),
              InkWell(
                key: const Key('fuel_date_picker_button'),
                onTap: _pickDate,
                borderRadius: BorderRadius.circular(10),
                child: InputDecorator(
                  decoration: _inputDecoration('Fecha'),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        _formatDateLabel(_selectedDate),
                        style: TextStyle(
                          color: _c.textPrimary,
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      Icon(
                        Icons.calendar_today_rounded,
                        size: 18,
                        color: _c.accent,
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 10),
              Theme(
                data: Theme.of(context).copyWith(
                  dividerColor: Colors.transparent,
                ),
                child: Material(
                  color: _c.surfaceInset,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                    side: BorderSide(color: _c.border),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: ExpansionTile(
                    key: const Key('fuel_more_details_tile'),
                    initiallyExpanded: _expandDetailsInitially,
                    tilePadding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 2,
                    ),
                    childrenPadding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                    iconColor: _c.accent,
                    collapsedIconColor: _c.textSecondary,
                    title: Text(
                      'Más detalles (opcional)',
                      style: TextStyle(
                        color: _c.textPrimary,
                        fontSize: 13.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    subtitle: Text(
                      'Odómetro, volumen, estación y tanque lleno',
                      style: TextStyle(
                        color: _c.textMuted,
                        fontSize: 11.5,
                      ),
                    ),
                    children: [
                      const SizedBox(height: 6),
                      TextField(
                        key: const Key('fuel_odometer_field'),
                        controller: _odometerCtrl,
                        keyboardType: const TextInputType.numberWithOptions(
                          decimal: true,
                        ),
                        style: TextStyle(color: _c.textPrimary),
                        decoration: _inputDecoration(
                          'Odómetro (km)',
                          hint: 'Ej. 12450',
                        ),
                      ),
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          Expanded(
                            child: TextField(
                              key: const Key('fuel_volume_field'),
                              controller: _volumeCtrl,
                              keyboardType:
                                  const TextInputType.numberWithOptions(
                                    decimal: true,
                                  ),
                              style: TextStyle(color: _c.textPrimary),
                              decoration: _inputDecoration(
                                'Volumen ($_volumeUnit)',
                                hint: 'Ej. 2.5',
                              ),
                            ),
                          ),
                          const SizedBox(width: 10),
                          SegmentedButton<String>(
                            segments: const [
                              ButtonSegment(
                                value: FuelLog.unitGallons,
                                label: Text('gal'),
                              ),
                              ButtonSegment(
                                value: FuelLog.unitLiters,
                                label: Text('L'),
                              ),
                            ],
                            selected: {_volumeUnit},
                            onSelectionChanged: (selection) {
                              setState(() => _volumeUnit = selection.first);
                            },
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      TextField(
                        key: const Key('fuel_station_field'),
                        controller: _stationCtrl,
                        style: TextStyle(color: _c.textPrimary),
                        decoration: _inputDecoration(
                          'Estación (opcional)',
                          hint: 'Ej. Terpel El Cable',
                        ),
                      ),
                      const SizedBox(height: 10),
                      TextField(
                        key: const Key('fuel_notes_field'),
                        controller: _notesCtrl,
                        style: TextStyle(color: _c.textPrimary),
                        decoration: _inputDecoration(
                          'Notas (opcional)',
                          hint: 'Ej. Corriente / Extra',
                        ),
                      ),
                      const SizedBox(height: 6),
                      SwitchListTile(
                        key: const Key('fuel_full_tank_switch'),
                        contentPadding: EdgeInsets.zero,
                        activeThumbColor: _c.accent,
                        title: Text(
                          'Tanque lleno',
                          style: TextStyle(
                            color: _c.textPrimary,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        subtitle: Text(
                          'Necesario para calcular el rendimiento real tanque a tanque.',
                          style: TextStyle(
                            color: _c.textMuted,
                            fontSize: 11.5,
                          ),
                        ),
                        value: _isFullTank,
                        onChanged: (v) => setState(() => _isFullTank = v),
                      ),
                    ],
                  ),
                ),
              ),
              if (_validationError != null) ...[
                const SizedBox(height: 8),
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: _c.gold.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: _c.gold.withValues(alpha: 0.5),
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                        _validationError!,
                        style: TextStyle(
                          color: _c.gold,
                          fontSize: 12,
                          height: 1.35,
                        ),
                      ),
                      if (_pendingRegression != null) ...[
                        const SizedBox(height: 8),
                        OutlinedButton(
                          style: OutlinedButton.styleFrom(
                            foregroundColor: _c.gold,
                            side: BorderSide(color: _c.gold),
                          ),
                          onPressed: _isSaving
                              ? null
                              : () => _submit(allowOdometerReset: true),
                          child: const Text('Confirmar reinicio de odómetro'),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
              const SizedBox(height: 14),
              ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: _c.accent,
                  foregroundColor: _c.onAccent,
                  minimumSize: const Size.fromHeight(48),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
                onPressed: _isSaving ? null : () => _submit(),
                child: Text(
                  _isEditing ? 'Guardar cambios' : 'Guardar tanqueada',
                  style: const TextStyle(
                    fontWeight: FontWeight.w800,
                    fontSize: 14.5,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  InputDecoration _inputDecoration(String label, {String? hint}) {
    return InputDecoration(
      labelText: label,
      hintText: hint,
      labelStyle: TextStyle(color: _c.textSecondary),
      hintStyle: TextStyle(color: _c.textMuted),
      filled: true,
      fillColor: _c.fieldBg,
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: BorderSide(color: _c.borderStrong),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: BorderSide(color: _c.borderStrong),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: BorderSide(color: _c.accent),
      ),
    );
  }
}
