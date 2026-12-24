import 'dart:async';
import 'package:flutter/material.dart';

import '../../../../app/state/app_settings_state.dart';
import '../../../../app/theme/app_colors.dart';
import '../../../../app/theme/app_typography.dart';
import '../../../entitlements/domain/entities/feature_key.dart';
import '../../../entitlements/domain/services/billing_sync_controller.dart';
import '../../../entitlements/presentation/screens/estela_pro_paywall_screen.dart';
import '../../../maintenance/domain/entities/maintenance_reminder.dart';
import '../../../maintenance/domain/services/maintenance_service.dart';
import '../../../navigation/domain/entities/tripper_connection_state.dart';
import '../../../navigation/domain/services/tripper_ble_service.dart';
import '../../../navigation/infrastructure/services/flutter_blue_plus_tripper_service.dart';
import '../../domain/services/fuel_analytics_service.dart';
import '../../domain/services/trip_distance_tracker.dart';
import '../../../settings/presentation/motorcycle_screen.dart';

/// Tablero dark-tech en vivo **Cockpit / Solo Tripper** sin mapa.
///
/// Reutiliza en modo de solo lectura [TripDistanceTracker], [FuelAnalyticsService],
/// [MaintenanceService] y el estado BLE de [TripperBleService] sin abrir ningún
/// stream GPS adicional ni modificar el protocolo BLE.
class SoloCockpitScreen extends StatefulWidget {
  final TripDistanceTracker? tripDistanceTracker;
  final FuelAnalyticsService? analyticsService;
  final MaintenanceService? maintenanceService;
  final TripperBleService? bleService;
  final BillingSyncController? billingController;

  const SoloCockpitScreen({
    super.key,
    this.tripDistanceTracker,
    this.analyticsService,
    this.maintenanceService,
    this.bleService,
    this.billingController,
  });

  @override
  State<SoloCockpitScreen> createState() => _SoloCockpitScreenState();
}

class _SoloCockpitScreenState extends State<SoloCockpitScreen> {
  late final TripDistanceTracker _tripTracker;
  late final FuelAnalyticsService _analytics;
  late final MaintenanceService _maintenance;
  late final TripperBleService _bleService;

  StreamSubscription<TripperConnectionState>? _bleStateSub;
  TripperConnectionState _bleState = TripperConnectionState.disconnected;
  Timer? _durationTimer;
  int _lastRenderedDurationSec = 0;

  @override
  void initState() {
    super.initState();
    _tripTracker = widget.tripDistanceTracker ?? TripDistanceTracker.instance;
    _analytics = widget.analyticsService ?? FuelAnalyticsService.instance;
    _maintenance = widget.maintenanceService ?? MaintenanceService.instance;
    _bleService = widget.bleService ?? FlutterBluePlusTripperService();

    _bleState = _bleService.currentState;
    _bleStateSub = _bleService.stateStream.listen((state) {
      if (!mounted) return;
      if (_bleState != state) {
        setState(() => _bleState = state);
      }
    }, onError: (_) {});

    _tripTracker.addListener(_onStateChanged);
    _analytics.addListener(_onStateChanged);
    _maintenance.addListener(_onStateChanged);

    _syncDurationTicker();
    unawaited(_bootstrap());
  }

  Future<void> _bootstrap() async {
    try {
      if (!_tripTracker.entitlementService.isInitialized) {
        await _tripTracker.entitlementService.initialize();
      }
      if (!_tripTracker.isInitialized) {
        await _tripTracker.initialize();
      }
      if (!_analytics.isInitialized) {
        await _analytics.initialize();
      }
      if (!_maintenance.isInitialized) {
        await _maintenance.initialize();
      }
    } catch (_) {
      // Tolerar entornos de prueba sin almacenamiento o plataforma nativa
    }
  }

  void _onStateChanged() {
    _syncDurationTicker();
    if (mounted) {
      _lastRenderedDurationSec = _tripTracker.activeDurationSeconds;
      setState(() {});
    }
  }

  void _syncDurationTicker() {
    final shouldTick = _tripTracker.isRecording && !_tripTracker.isInGracePeriod;
    if (shouldTick && _durationTimer == null) {
      _durationTimer = Timer.periodic(const Duration(seconds: 1), (_) {
        if (!mounted) return;
        final currentSec = _tripTracker.activeDurationSeconds;
        if (currentSec != _lastRenderedDurationSec) {
          setState(() => _lastRenderedDurationSec = currentSec);
        }
      });
    } else if (!shouldTick && _durationTimer != null) {
      _durationTimer?.cancel();
      _durationTimer = null;
    }
  }

  @override
  void dispose() {
    _durationTimer?.cancel();
    _durationTimer = null;
    _bleStateSub?.cancel();
    _bleStateSub = null;
    _tripTracker.removeListener(_onStateChanged);
    _analytics.removeListener(_onStateChanged);
    _maintenance.removeListener(_onStateChanged);
    super.dispose();
  }

  void _openPaywall() {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => EstelaProPaywallScreen(
          entitlementService: _tripTracker.entitlementService,
          billingController: widget.billingController,
        ),
      ),
    );
  }

  void _openMotorcycleScreen() {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => MotorcycleScreen(
          analyticsService: _analytics,
          maintenanceService: _maintenance,
        ),
      ),
    );
  }

  Future<void> _onToggleTrip() async {
    if (!_tripTracker.hasTrackingAccess) {
      _openPaywall();
      return;
    }

    if (_tripTracker.isRecording) {
      final saved = await _tripTracker.stopManualTrip();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            saved != null
                ? 'Tramo finalizado (${saved.distanceKm.toStringAsFixed(2)} km).'
                : 'Tramo finalizado (menos de 50 m recorridos).',
          ),
          backgroundColor: AppColors.deepBlue,
        ),
      );
      return;
    }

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

  @override
  Widget build(BuildContext context) {
    final isBleConnected = _bleState.isReadyForNavigation;
    final hasTripAccess = _tripTracker.hasTrackingAccess;
    final hasAnalyticsAccess = _tripTracker.entitlementService.hasAccess(
      FeatureKey.fuelAnalytics,
    );
    final isRecording = _tripTracker.isRecording;
    final modeLabel = isRecording
        ? _tripTracker.activeMode.displayLabel
        : 'Sin tramo activo';

    final speedKmh = _tripTracker.currentSpeedKmh;
    final motionState = _tripTracker.motionState;
    final nextMaintenance = _resolveNextMaintenance();

    return Scaffold(
      backgroundColor: const Color(0xFF050B14),
      appBar: AppBar(
        backgroundColor: AppColors.nightBlue,
        foregroundColor: AppColors.whiteSurface,
        elevation: 0,
        title: const Text(
          'Cockpit',
          style: TextStyle(fontWeight: FontWeight.w800, fontSize: 17),
        ),
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(18, 12, 18, 28),
          children: [
            _buildTopStatusRow(
              isBleConnected: isBleConnected,
              modeLabel: modeLabel,
              isRecording: isRecording,
            ),
            const SizedBox(height: 12),
            _buildOdometerHeaderBar(),
            const SizedBox(height: 14),
            _buildSpeedAndMotionHero(
              speedKmh: speedKmh,
              motionState: motionState,
            ),
            const SizedBox(height: 16),
            _buildActiveTripCard(
              hasTripAccess: hasTripAccess,
              isRecording: isRecording,
              isBleConnected: isBleConnected,
            ),
            const SizedBox(height: 16),
            _buildBikeStatusCard(
              hasAnalyticsAccess: hasAnalyticsAccess,
              nextMaintenance: nextMaintenance,
            ),
          ],
        ),
      ),
    );
  }

  MaintenanceEvaluation? _resolveNextMaintenance() {
    final active = _maintenance.evaluations
        .where((e) => e.reminder.isActive)
        .toList();
    if (active.isEmpty) return null;
    return active.first;
  }

  Widget _buildTopStatusRow({
    required bool isBleConnected,
    required String modeLabel,
    required bool isRecording,
  }) {
    final bleColor = isBleConnected
        ? const Color(0xFF4CD97B)
        : AppColors.silver;
    final modeColor = isRecording
        ? AppColors.cyanLuminous
        : AppColors.secondaryTextDark;

    return Row(
      children: [
        Expanded(
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: BoxDecoration(
              color: AppColors.stormNavy,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: bleColor.withValues(alpha: 0.45)),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  isBleConnected
                      ? Icons.bluetooth_connected_rounded
                      : Icons.two_wheeler_rounded,
                  color: bleColor,
                  size: 16,
                ),
                const SizedBox(width: 6),
                Flexible(
                  child: Text(
                    isBleConnected ? 'Tripper conectado' : 'Modo universal',
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: bleColor,
                      fontSize: 11.5,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(width: 10),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          decoration: BoxDecoration(
            color: AppColors.stormNavy,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: modeColor.withValues(alpha: 0.45)),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                isRecording ? Icons.sensors_rounded : Icons.route_outlined,
                color: modeColor,
                size: 15,
              ),
              const SizedBox(width: 6),
              Text(
                modeLabel,
                style: TextStyle(
                  color: modeColor,
                  fontSize: 11.5,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildOdometerHeaderBar() {
    final odoKm = _analytics.estimatedOdometerKm;
    final activeMotoName =
        AppSettingsScope.maybeOf(context)?.activeMotorcycle.displayName;

    return InkWell(
      onTap: _openMotorcycleScreen,
      borderRadius: BorderRadius.circular(14),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color: AppColors.stormNavy,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: AppColors.cyanLuminous.withValues(alpha: 0.4),
          ),
        ),
        child: Row(
          children: [
            const Icon(
              Icons.speed_rounded,
              color: AppColors.cyanLuminous,
              size: 20,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Odómetro estimado',
                    style: TextStyle(
                      color: AppColors.secondaryTextDark,
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  Text(
                    '${odoKm.toStringAsFixed(1)} km',
                    style: const TextStyle(
                      color: AppColors.whiteSurface,
                      fontSize: 18,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ],
              ),
            ),
            Flexible(
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Flexible(
                    child: Text(
                      activeMotoName != null && activeMotoName.isNotEmpty
                          ? '$activeMotoName · Motocicleta'
                          : 'Motocicleta',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: AppColors.silver,
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  const SizedBox(width: 2),
                  const Icon(
                    Icons.chevron_right_rounded,
                    color: AppColors.silver,
                    size: 16,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSpeedAndMotionHero({
    required double speedKmh,
    required TripMotionState motionState,
  }) {
    final motionColor = _colorForMotion(motionState);
    final motionIcon = _iconForMotion(motionState);

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: [
            AppColors.stormNavy,
            AppColors.nightBlue.withValues(alpha: 0.96),
          ],
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
        ),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
          color: motionColor.withValues(alpha: 0.55),
          width: 1.4,
        ),
      ),
      child: Column(
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Text(
                speedKmh.round().toString(),
                style: const TextStyle(
                  color: AppColors.whiteSurface,
                  fontSize: 72,
                  fontWeight: FontWeight.w900,
                  height: 1.0,
                  letterSpacing: -2.0,
                  fontFeatures: [FontFeature.tabularFigures()],
                ),
              ),
              const SizedBox(width: 8),
              const Text(
                'km/h',
                style: TextStyle(
                  color: AppColors.cyanLuminous,
                  fontSize: 18,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          // Badge de estado discreto (no interactivo / sin apariencia de botón)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
            decoration: BoxDecoration(
              color: motionColor.withValues(alpha: 0.10),
              borderRadius: BorderRadius.circular(20),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(motionIcon, color: motionColor, size: 15),
                const SizedBox(width: 6),
                Text(
                  motionState.displayLabel,
                  style: TextStyle(
                    color: motionColor,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.2,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildActiveTripCard({
    required bool hasTripAccess,
    required bool isRecording,
    required bool isBleConnected,
  }) {
    final distanceKm = _tripTracker.activeDistanceKm;
    final durationStr = _formatDuration(_tripTracker.activeDurationSeconds);
    final diagnosticText = _buildGpsDiagnosticLine();
    final isAutoTripper =
        isRecording &&
        isBleConnected &&
        !_tripTracker.isInGracePeriod &&
        !_tripTracker.isManualTrip;

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppColors.stormNavy,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFF223C54)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'TRAMO ACTUAL',
            style: AppTypography.badgeLabel.copyWith(
              color: AppColors.silver,
              letterSpacing: 1.1,
            ),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: _buildCompactMetric(
                  label: 'Distancia',
                  value: '${distanceKm.toStringAsFixed(2)} km',
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _buildCompactMetric(
                  label: 'Duración',
                  value: durationStr,
                ),
              ),
            ],
          ),
          if (isAutoTripper) ...[
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: const Color(0xFF4CD97B).withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: const Color(0xFF4CD97B).withValues(alpha: 0.45),
                ),
              ),
              child: const Row(
                children: [
                  Icon(
                    Icons.bluetooth_connected_rounded,
                    color: Color(0xFF4CD97B),
                    size: 17,
                  ),
                  SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Auto-activo con tu Tripper · No necesitas iniciar el tramo',
                      style: TextStyle(
                        color: Color(0xFF4CD97B),
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
          if (diagnosticText != null) ...[
            const SizedBox(height: 10),
            Text(
              diagnosticText,
              style: const TextStyle(
                color: AppColors.secondaryTextDark,
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
          const SizedBox(height: 14),
          if (!hasTripAccess)
            OutlinedButton.icon(
              style: OutlinedButton.styleFrom(
                foregroundColor: AppColors.cyanLuminous,
                side: BorderSide(
                  color: AppColors.cyanLuminous.withValues(alpha: 0.55),
                ),
                padding: const EdgeInsets.symmetric(vertical: 14),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
              icon: const Icon(Icons.lock_outline_rounded, size: 18),
              label: const Text(
                'Desbloquear tramos · REstellar Pro',
                style: TextStyle(fontWeight: FontWeight.w800, fontSize: 14),
              ),
              onPressed: _openPaywall,
            )
          else if (isAutoTripper)
            OutlinedButton.icon(
              style: OutlinedButton.styleFrom(
                foregroundColor: const Color(0xFFFF6B6B),
                side: BorderSide(
                  color: const Color(0xFFFF6B6B).withValues(alpha: 0.55),
                ),
                padding: const EdgeInsets.symmetric(vertical: 13),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
              icon: const Icon(Icons.stop_circle_outlined, size: 19),
              label: const Text(
                'Finalizar tramo',
                style: TextStyle(fontWeight: FontWeight.w800, fontSize: 14),
              ),
              onPressed: _onToggleTrip,
            )
          else
            ElevatedButton.icon(
              style: ElevatedButton.styleFrom(
                backgroundColor: isRecording
                    ? const Color(0xFFFF5C5C)
                    : AppColors.cyanLuminous,
                foregroundColor: isRecording
                    ? AppColors.whiteSurface
                    : AppColors.nightBlue,
                padding: const EdgeInsets.symmetric(vertical: 15),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
              icon: Icon(
                isRecording
                    ? Icons.stop_circle_outlined
                    : Icons.play_arrow_rounded,
                size: 22,
              ),
              label: Text(
                isRecording ? 'Finalizar tramo' : 'Iniciar tramo',
                style: const TextStyle(
                  fontWeight: FontWeight.w900,
                  fontSize: 15,
                ),
              ),
              onPressed: _onToggleTrip,
            ),
        ],
      ),
    );
  }

  Widget _buildBikeStatusCard({
    required bool hasAnalyticsAccess,
    required MaintenanceEvaluation? nextMaintenance,
  }) {
    final rangeKm = _analytics.estimatedRangeKm;

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppColors.stormNavy,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFF223C54)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'ESTADO DE LA MOTO',
            style: AppTypography.badgeLabel.copyWith(
              color: AppColors.silver,
              letterSpacing: 1.1,
            ),
          ),
          const SizedBox(height: 12),
          hasAnalyticsAccess
              ? _buildCompactMetric(
                  label: 'Autonomía estimada',
                  value: rangeKm != null
                      ? '~${rangeKm.toStringAsFixed(0)} km'
                      : 'Sin cálculo',
                )
              : InkWell(
                  onTap: _openPaywall,
                  borderRadius: BorderRadius.circular(10),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 10,
                    ),
                    decoration: BoxDecoration(
                      color: AppColors.nightBlue.withValues(alpha: 0.7),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: AppColors.cyanLuminous.withValues(alpha: 0.35),
                      ),
                    ),
                    child: const Row(
                      children: [
                        Icon(
                          Icons.lock_outline_rounded,
                          color: AppColors.cyanLuminous,
                          size: 16,
                        ),
                        SizedBox(width: 8),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'Autonomía · Pro',
                                style: TextStyle(
                                  color: AppColors.cyanLuminous,
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              SizedBox(height: 2),
                              Text(
                                'Ver REstellar Pro',
                                style: TextStyle(
                                  color: AppColors.whiteSurface,
                                  fontSize: 13.5,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                            ],
                          ),
                        ),
                        Icon(
                          Icons.chevron_right_rounded,
                          color: AppColors.cyanLuminous,
                          size: 18,
                        ),
                      ],
                    ),
                  ),
                ),
          const SizedBox(height: 12),
          if (nextMaintenance != null)
            _buildNextMaintenanceBar(nextMaintenance)
          else
            const Text(
              'Sin recordatorios de mantenimiento activos.',
              style: TextStyle(
                color: AppColors.secondaryTextDark,
                fontSize: 12,
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildNextMaintenanceBar(MaintenanceEvaluation eval) {
    final color = _colorForMaintenanceStatus(eval.status);
    final detail = eval.remainingKm != null
        ? (eval.remainingKm! <= 0
              ? 'Pasado por ${eval.remainingKm!.abs().toStringAsFixed(0)} km'
              : 'Faltan ${eval.remainingKm!.toStringAsFixed(0)} km')
        : (eval.remainingDays != null
              ? (eval.remainingDays! <= 0
                    ? 'Vencido hace ${eval.remainingDays!.abs()} días'
                    : 'Faltan ${eval.remainingDays} días')
              : 'Activo');

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppColors.nightBlue.withValues(alpha: 0.7),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withValues(alpha: 0.45)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.build_circle_outlined, color: color, size: 17),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  eval.reminder.title,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: AppColors.whiteSurface,
                    fontSize: 13,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              Text(
                '${eval.status.displayLabel} · $detail',
                style: TextStyle(
                  color: color,
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: LinearProgressIndicator(
              value: eval.progress.clamp(0.0, 1.0),
              minHeight: 6,
              backgroundColor: AppColors.stormNavy,
              valueColor: AlwaysStoppedAnimation<Color>(color),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCompactMetric({required String label, required String value}) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: AppColors.nightBlue.withValues(alpha: 0.7),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: const Color(0xFF223C54)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: const TextStyle(
              color: AppColors.secondaryTextDark,
              fontSize: 11,
            ),
          ),
          const SizedBox(height: 3),
          Text(
            value,
            style: const TextStyle(
              color: AppColors.whiteSurface,
              fontSize: 16,
              fontWeight: FontWeight.w800,
            ),
          ),
        ],
      ),
    );
  }

  String? _buildGpsDiagnosticLine() {
    final received = _tripTracker.receivedPointCount;
    final accepted = _tripTracker.acceptedPointCount;
    final lastAcc = _tripTracker.lastAccuracyMeters;
    final status = _tripTracker.statusMessage;

    if (received > 0) {
      final accStr = lastAcc != null
          ? ' · ±${lastAcc.toStringAsFixed(0)} m'
          : '';
      return 'GPS: $received recibidos · $accepted válidos$accStr';
    }
    if (status != null && status.isNotEmpty) {
      return status;
    }
    return null;
  }

  String _formatDuration(int totalSeconds) {
    final safe = totalSeconds < 0 ? 0 : totalSeconds;
    final hours = safe ~/ 3600;
    final minutes = (safe % 3600) ~/ 60;
    final seconds = safe % 60;
    if (hours > 0) {
      return '${hours}h ${minutes.toString().padLeft(2, '0')}m';
    }
    return '${minutes.toString().padLeft(2, '0')}:${seconds.toString().padLeft(2, '0')}';
  }

  Color _colorForMotion(TripMotionState state) {
    switch (state) {
      case TripMotionState.straight:
        return AppColors.cyanLuminous;
      case TripMotionState.turningLeft:
      case TripMotionState.turningRight:
        return AppColors.electricBlue;
      case TripMotionState.paused:
        return AppColors.silver;
    }
  }

  IconData _iconForMotion(TripMotionState state) {
    switch (state) {
      case TripMotionState.straight:
        return Icons.arrow_upward_rounded;
      case TripMotionState.turningLeft:
        return Icons.turn_left_rounded;
      case TripMotionState.turningRight:
        return Icons.turn_right_rounded;
      case TripMotionState.paused:
        return Icons.pause_circle_outline_rounded;
    }
  }

  Color _colorForMaintenanceStatus(MaintenanceStatus status) {
    switch (status) {
      case MaintenanceStatus.ok:
        return const Color(0xFF4CD97B);
      case MaintenanceStatus.upcoming:
        return AppColors.primaryGold;
      case MaintenanceStatus.overdue:
        return const Color(0xFFFF6B6B);
    }
  }
}
