import 'dart:async';
import 'package:flutter/material.dart';

import '../../../../app/state/app_settings_state.dart';
import '../../../../app/theme/app_colors.dart';
import '../../../../app/theme/app_adaptive_colors.dart';
import '../../../../app/theme/app_typography.dart';
import '../../../entitlements/presentation/screens/estela_pro_paywall_screen.dart';
import '../../../fuel_tracker/domain/entities/trip_session.dart';
import '../../../fuel_tracker/domain/services/trip_distance_tracker.dart';
import '../../../settings/presentation/widgets/active_motorcycle_bar.dart';
import '../../domain/services/trip_route_estimator_service.dart';
import '../../domain/services/trip_stats_calculator.dart';

/// Pantalla **Mis viajes**: bitácora real de recorridos GPS registrados por
/// [TripDistanceTracker], con métricas acumuladas, nivel de piloto, insignias
/// locales y base estructurada para los rankings comunitarios v2 (por viaje y
/// por kilómetro).
class MyTripsScreen extends StatefulWidget {
  final TripDistanceTracker? tripTracker;
  final TripRouteEstimatorService? routeEstimator;
  final DateTime Function()? clock;

  const MyTripsScreen({
    super.key,
    this.tripTracker,
    this.routeEstimator,
    this.clock,
  });

  @override
  State<MyTripsScreen> createState() => _MyTripsScreenState();
}

class _MyTripsScreenState extends State<MyTripsScreen> {
  AppAdaptiveColors get _c => AppAdaptiveColors.of(context);
  late final TripDistanceTracker _tracker;
  TripHistoryPeriodFilter _periodFilter = TripHistoryPeriodFilter.all;
  TripHistorySortOrder _sortOrder = TripHistorySortOrder.recent;

  @override
  void initState() {
    super.initState();
    _tracker = widget.tripTracker ?? TripDistanceTracker.instance;
    _tracker.addListener(_onTrackerChanged);
    if (!_tracker.isInitialized) {
      unawaited(_tracker.initialize());
    }
  }

  void _onTrackerChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _tracker.removeListener(_onTrackerChanged);
    super.dispose();
  }

  DateTime get _now => (widget.clock ?? DateTime.now).call();

  Future<void> _startTrip() async {
    final started = await _tracker.startManualTrip();
    if (!mounted) return;
    if (!started && _tracker.statusMessage != null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(_tracker.statusMessage!),
          backgroundColor: AppColors.deepBlue,
        ),
      );
    }
  }

  Future<void> _stopTrip() async {
    final saved = await _tracker.stopManualTrip();
    if (!mounted) return;
    final String msg;
    if (saved == null) {
      msg =
          _tracker.statusMessage ??
          'Viaje finalizado (menor a 50 m o sin señal GPS, no guardado).';
    } else if (saved.incompleteGps) {
      msg =
          'Viaje guardado con GPS incompleto (${_formatDuration(saved.durationSeconds)} · 0.00 km). Puedes editar los km en el historial.';
    } else {
      msg = 'Viaje guardado: ${saved.distanceKm.toStringAsFixed(2)} km';
    }
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(msg),
        backgroundColor: AppColors.deepBlue,
      ),
    );
  }

  Future<void> _editTripDetails(TripSession trip) async {
    final estimator = widget.routeEstimator ?? TripRouteEstimatorService();
    final result = await showModalBottomSheet<
      ({
        String title,
        String notes,
        double? distanceKm,
        List<String> routeStops,
      })
    >(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _EditTripDetailsSheet(
        trip: trip,
        formattedDate: _formatDate(trip.startedAt),
        formattedDuration: _formatDuration(trip.durationSeconds),
        routeEstimator: estimator,
      ),
    );

    if (result != null) {
      await _tracker.updateSessionDetails(
        trip.id,
        title: result.title,
        notes: result.notes,
        distanceKm: result.distanceKm,
        routeStops: result.routeStops,
      );
    }
  }

  Future<void> _confirmDeleteTrip(TripSession trip) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: _c.cardBg,
        title: Text(
          'Eliminar viaje',
          style: TextStyle(
            color: _c.textPrimary,
            fontSize: 16,
            fontWeight: FontWeight.w800,
          ),
        ),
        content: Text(
          '¿Deseas eliminar "${trip.displayTitle}" (${trip.distanceKm.toStringAsFixed(2)} km) de tu historial?',
          style: TextStyle(color: _c.textSecondary, fontSize: 13),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancelar'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: _c.dangerMuted,
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Eliminar'),
          ),
        ],
      ),
    );

    if (confirmed == true) {
      await _tracker.deleteSession(trip.id);
    }
  }

  void _openPaywall() {
    Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => const EstelaProPaywallScreen()),
    );
  }

  @override
  Widget build(BuildContext context) {
    final settings = AppSettingsScope.maybeOf(context);
    final activeId = _tracker.isRecording ? _tracker.activeTripId : null;
    final now = _now;
    final historyItems = TripStatsCalculator.historyEntries(
      _tracker.sessions,
      excludeActiveTripId: activeId,
    );
    final stats = TripStatsCalculator.calculate(
      _tracker.sessions,
      excludeActiveTripId: activeId,
      now: now,
    );
    final visibleTrips = TripStatsCalculator.filterAndSort(
      historyItems,
      period: _periodFilter,
      sortOrder: _sortOrder,
      now: now,
    );
    final longestId = stats.longestTrip?.id;

    return Scaffold(
      backgroundColor: _c.pageBg,
      appBar: AppBar(
        backgroundColor: _c.appBarBg,
        foregroundColor: _c.appBarFg,
        elevation: 0,
        title: const Text(
          'Mis viajes',
          style: TextStyle(fontWeight: FontWeight.w800),
        ),
        actions: [
          IconButton(
            tooltip: 'Actualizar historial',
            icon: const Icon(Icons.refresh_rounded),
            onPressed: () => unawaited(_tracker.refresh()),
          ),
        ],
      ),
      body: SafeArea(
        child: RefreshIndicator(
          color: _c.accent,
          onRefresh: _tracker.refresh,
          child: ListView(
            key: const Key('my_trips_list'),
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 28),
            children: [
              if (settings != null) ...[
                ActiveMotorcycleBar(
                  settings: settings,
                  tripTracker: _tracker,
                  barKey: const Key('my_trips_active_moto_bar'),
                  switchButtonKey: const Key('my_trips_switch_moto_button'),
                ),
                const SizedBox(height: 12),
              ],
              // 1. Tarjeta de perfil de piloto + progreso de nivel + 4 métricas clave
              _buildRiderStatsCard(stats),
              const SizedBox(height: 12),

              // 2. Estado en vivo o botón de inicio rápido / upgrade Pro
              _buildTripActionBanner(),
              const SizedBox(height: 14),

              // 3. Insignias locales + preparación Ranking v2
              _buildAchievementsSection(stats),
              const SizedBox(height: 12),
              _buildRankingV2TeaserCard(stats),
              const SizedBox(height: 18),

              // 4. Encabezado + filtros de periodo y ordenamiento
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    'HISTORIAL DE VIAJES · ${visibleTrips.length}',
                    style: AppTypography.badgeLabel.copyWith(
                      color: _c.textSecondary,
                      letterSpacing: 1.0,
                    ),
                  ),
                  if (_periodFilter != TripHistoryPeriodFilter.all ||
                      _sortOrder != TripHistorySortOrder.recent)
                    InkWell(
                      onTap: () => setState(() {
                        _periodFilter = TripHistoryPeriodFilter.all;
                        _sortOrder = TripHistorySortOrder.recent;
                      }),
                      child: Text(
                        'Restablecer',
                        style: TextStyle(
                          color: _c.accent,
                          fontSize: 11.5,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 8),
              _buildFiltersBar(),
              const SizedBox(height: 12),

              // 5. Lista de viajes o estado vacío
              if (visibleTrips.isEmpty)
                _buildEmptyTripsState(
                  hasAnyTrips: historyItems.isNotEmpty,
                )
              else
                for (int i = 0; i < visibleTrips.length; i++) ...[
                  if (i > 0) const SizedBox(height: 10),
                  _buildTripCard(
                    visibleTrips[i],
                    isLongestRecord:
                        longestId != null &&
                        visibleTrips[i].mode !=
                            TripRecordingMode.manualAdjustment &&
                        visibleTrips[i].id == longestId &&
                        visibleTrips[i].distanceKm > 0,
                  ),
                ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildRiderStatsCard(TripHistoryStats stats) {
    final level = stats.currentLevel;
    final nextLevel = stats.nextLevel;

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: _c.cardBg,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: _c.accent.withValues(alpha: 0.38),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: _c.gold.withValues(alpha: 0.16),
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(
                    color: _c.gold.withValues(alpha: 0.45),
                  ),
                ),
                child: Text(
                  'NIVEL ${level.tierIndex}',
                  style: TextStyle(
                    color: _c.gold,
                    fontSize: 10.5,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 0.7,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  level.name,
                  style: TextStyle(
                    color: _c.textPrimary,
                    fontSize: 16,
                    fontWeight: FontWeight.w800,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              Text(
                '${stats.unlockedAchievementsCount}/${stats.achievements.length} logros',
                style: TextStyle(
                  color: _c.accent,
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          ClipRRect(
            borderRadius: BorderRadius.circular(6),
            child: LinearProgressIndicator(
              value: stats.progressToNextLevel,
              minHeight: 7,
              backgroundColor: _c.pageBg,
              valueColor: AlwaysStoppedAnimation<Color>(
                _c.accent,
              ),
            ),
          ),
          const SizedBox(height: 6),
          Text(
            nextLevel != null
                ? 'Te faltan ${stats.kmToNextLevel.toStringAsFixed(1)} km para alcanzar "${nextLevel.name}" (${nextLevel.minKm.toStringAsFixed(0)} km).'
                : 'Has alcanzado el rango máximo local de piloto REstelar.',
            style: TextStyle(
              color: _c.textSecondary,
              fontSize: 11.5,
            ),
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              Expanded(
                child: _buildSummaryTile(
                  label: 'Km totales',
                  value: '${stats.totalDistanceKm.toStringAsFixed(1)} km',
                  accent: _c.accent,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _buildSummaryTile(
                  label: 'Viajes',
                  value: '${stats.totalTrips}',
                  accent: _c.textPrimary,
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: _buildSummaryTile(
                  label: 'Viaje récord',
                  value: stats.longestTripKm > 0
                      ? '${stats.longestTripKm.toStringAsFixed(1)} km'
                      : '—',
                  accent: _c.gold,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _buildSummaryTile(
                  label: 'Este mes',
                  value:
                      '${stats.thisMonthDistanceKm.toStringAsFixed(1)} km (${stats.thisMonthTrips})',
                  accent: _c.success,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildSummaryTile({
    required String label,
    required String value,
    required Color accent,
  }) {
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
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 3),
          Text(
            value,
            style: TextStyle(
              color: accent,
              fontSize: 15,
              fontWeight: FontWeight.w800,
            ),
            overflow: TextOverflow.ellipsis,
          ),
        ],
      ),
    );
  }

  Widget _buildTripActionBanner() {
    final hasAccess = _tracker.hasTrackingAccess;

    if (!hasAccess) {
      return Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: _c.cardBg,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: _c.gold.withValues(alpha: 0.4),
          ),
        ),
        child: Row(
          children: [
            Icon(
              Icons.route_outlined,
              color: _c.gold,
              size: 22,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'GPS automático · REstelar Pro',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: _c.textPrimary,
                      fontSize: 13,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  SizedBox(height: 2),
                  Text(
                    'Graba tus recorridos en segundo plano (con Tripper o manual) para sumar kilómetros y logros.',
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
                foregroundColor: _c.gold,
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

    if (_tracker.isRecording) {
      final liveDiag = _formatDiagnosticLine(
        received: _tracker.receivedPointCount,
        accepted: _tracker.acceptedPointCount,
        discAcc: _tracker.discardedByAccuracyCount,
        discSpeed: _tracker.discardedBySpeedCount,
        discMove: _tracker.discardedByMinMoveCount,
        recoveries: _tracker.streamRecoveryCount,
      );
      return Container(
        key: const Key('my_trips_live_card'),
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: _c.liveBannerBg,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: _c.success.withValues(alpha: 0.65),
          ),
        ),
        child: Row(
          children: [
            Icon(
              Icons.fiber_manual_record_rounded,
              color: _c.success,
              size: 16,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Viaje en curso · ${_tracker.activeMode.displayLabel}',
                    style: TextStyle(
                      color: _c.success,
                      fontSize: 12.5,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    '${_tracker.activeDistanceKm.toStringAsFixed(2)} km · ${_formatDuration(_tracker.activeDurationSeconds)} · ${_tracker.activePointCount} pts',
                    style: TextStyle(
                      color: _c.textPrimary,
                      fontSize: 13.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    liveDiag,
                    style: TextStyle(
                      color: _c.textSecondary,
                      fontSize: 10.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            ElevatedButton(
              key: const Key('my_trips_stop_btn'),
              style: ElevatedButton.styleFrom(
                backgroundColor: _c.dangerMuted,
                foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 8,
                ),
                visualDensity: VisualDensity.compact,
              ),
              onPressed: () => unawaited(_stopTrip()),
              child: const Text(
                'Finalizar',
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800),
              ),
            ),
          ],
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: _c.cardBg,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: _c.border),
      ),
      child: Row(
        children: [
          Icon(
            Icons.play_circle_outline_rounded,
            color: _c.accent,
            size: 22,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              _tracker.isTripperConnected
                  ? 'Tripper Pod conectado: el viaje arrancará automáticamente.'
                  : '¿Sales sin Tripper? Inicia un viaje GPS manual.',
              style: TextStyle(
                color: _c.textSecondary,
                fontSize: 12,
                height: 1.25,
              ),
            ),
          ),
          if (!_tracker.isTripperConnected) ...[
            const SizedBox(width: 8),
            OutlinedButton(
              key: const Key('my_trips_start_btn'),
              style: OutlinedButton.styleFrom(
                foregroundColor: _c.accent,
                side: BorderSide(
                  color: _c.accent.withValues(alpha: 0.6),
                ),
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 6,
                ),
              ),
              onPressed: () => unawaited(_startTrip()),
              child: const Text(
                'Iniciar',
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildAchievementsSection(TripHistoryStats stats) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'LOGROS DE RUTA',
          style: AppTypography.badgeLabel.copyWith(
            color: _c.textSecondary,
            letterSpacing: 1.0,
          ),
        ),
        const SizedBox(height: 8),
        SizedBox(
          height: 88,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            itemCount: stats.achievements.length,
            separatorBuilder: (_, _) => const SizedBox(width: 8),
            itemBuilder: (_, idx) {
              final item = stats.achievements[idx];
              return Container(
                width: 158,
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: _c.cardBg,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: item.unlocked
                        ? _c.gold.withValues(alpha: 0.6)
                        : _c.border,
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Row(
                      children: [
                        Icon(
                          item.unlocked
                              ? Icons.emoji_events_rounded
                              : Icons.lock_outline_rounded,
                          size: 16,
                          color: item.unlocked
                              ? _c.gold
                              : _c.textMuted,
                        ),
                        const SizedBox(width: 5),
                        Expanded(
                          child: Text(
                            item.title,
                            style: TextStyle(
                              color: item.unlocked
                                  ? _c.textPrimary
                                  : _c.textSecondary,
                              fontSize: 12,
                              fontWeight: FontWeight.w800,
                            ),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                    ),
                    Text(
                      item.subtitle,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: _c.textMuted,
                        fontSize: 10.5,
                        height: 1.2,
                      ),
                    ),
                    Text(
                      item.progressLabel,
                      style: TextStyle(
                        color: item.unlocked
                            ? _c.success
                            : _c.accent,
                        fontSize: 10.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _buildRankingV2TeaserCard(TripHistoryStats stats) {
    return Container(
      padding: const EdgeInsets.all(13),
      decoration: BoxDecoration(
        color: _c.cardBg,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: _c.gold.withValues(alpha: 0.35),
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: _c.gold.withValues(alpha: 0.14),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(
              Icons.leaderboard_rounded,
              color: _c.gold,
              size: 20,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Ranking comunitario y beneficios',
                  style: TextStyle(
                    color: _c.textPrimary,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  'Tus ${stats.totalDistanceKm.toStringAsFixed(1)} km y ${stats.totalTrips} ${stats.totalTrips == 1 ? 'viaje' : 'viajes'} GPS quedan en tu bitácora base para futuros rankings por kilómetro, por viaje más largo y beneficios con Aliados REstelar.',
                  style: TextStyle(
                    color: _c.textSecondary,
                    fontSize: 11.5,
                    height: 1.3,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildFiltersBar() {
    final selectedChipTextColor = _c.chipSelectedFg;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: [
              for (final period in TripHistoryPeriodFilter.values) ...[
                ChoiceChip(
                  key: ValueKey('trips_period_${period.name}'),
                  label: Text(
                    period.label,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w800,
                      color: _periodFilter == period
                          ? selectedChipTextColor
                          : _c.textPrimary,
                    ),
                  ),
                  labelStyle: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w800,
                    color: _periodFilter == period
                        ? selectedChipTextColor
                        : _c.textPrimary,
                  ),
                  checkmarkColor: selectedChipTextColor,
                  surfaceTintColor: Colors.transparent,
                  selected: _periodFilter == period,
                  selectedColor: _c.accent,
                  backgroundColor: _c.surfaceInset,
                  side: BorderSide(
                    color: _periodFilter == period
                        ? _c.accent
                        : _c.borderStrong,
                  ),
                  visualDensity: VisualDensity.compact,
                  onSelected: (_) => setState(() => _periodFilter = period),
                ),
                const SizedBox(width: 8),
              ],
            ],
          ),
        ),
        const SizedBox(height: 6),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: [
              Text(
                'Ordenar: ',
                style: TextStyle(
                  color: _c.textMuted,
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
              for (final order in TripHistorySortOrder.values) ...[
                ChoiceChip(
                  key: ValueKey('trips_sort_${order.name}'),
                  label: Text(
                    order.label,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w800,
                      color: _sortOrder == order
                          ? selectedChipTextColor
                          : _c.textPrimary,
                    ),
                  ),
                  labelStyle: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w800,
                    color: _sortOrder == order
                        ? selectedChipTextColor
                        : _c.textPrimary,
                  ),
                  checkmarkColor: selectedChipTextColor,
                  surfaceTintColor: Colors.transparent,
                  selected: _sortOrder == order,
                  selectedColor: _c.gold,
                  backgroundColor: _c.surfaceInset,
                  side: BorderSide(
                    color: _sortOrder == order
                        ? _c.gold
                        : _c.border,
                  ),
                  visualDensity: VisualDensity.compact,
                  onSelected: (_) => setState(() => _sortOrder = order),
                ),
                const SizedBox(width: 6),
              ],
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildEmptyTripsState({required bool hasAnyTrips}) {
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
            Icons.map_outlined,
            color: _c.accent,
            size: 38,
          ),
          const SizedBox(height: 10),
          Text(
            hasAnyTrips
                ? 'Sin viajes en este periodo'
                : 'Aún no tienes viajes registrados',
            textAlign: TextAlign.center,
            style: TextStyle(
              color: _c.textPrimary,
              fontSize: 15,
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            hasAnyTrips
                ? 'Cambia el filtro de periodo a "Todos" para consultar tu bitácora completa.'
                : 'Cuando inicies un viaje manual o ruedes con tu Tripper Pod conectado, cada recorrido aparecerá aquí con sus kilómetros, duración y velocidad media.',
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

  Widget _buildTripCard(TripSession trip, {required bool isLongestRecord}) {
    final isManualAdjustment = trip.mode == TripRecordingMode.manualAdjustment;
    final badgeColor = isManualAdjustment ? _c.gold : _c.accent;
    final badgeLabel = isManualAdjustment
        ? 'Ajuste manual del odómetro'
        : trip.mode.displayLabel;
    final cardTitle =
        isManualAdjustment &&
            (trip.title == null || trip.title!.trim().isEmpty)
        ? 'Ajuste manual del odómetro'
        : trip.displayTitle;

    return InkWell(
      onTap: () => unawaited(_editTripDetails(trip)),
      borderRadius: BorderRadius.circular(14),
      child: Container(
        key: ValueKey('trip_card_${trip.id}'),
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: _c.cardBg,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: (isLongestRecord || isManualAdjustment)
                ? _c.gold.withValues(alpha: 0.5)
                : _c.border,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        cardTitle,
                        style: TextStyle(
                          color: _c.textPrimary,
                          fontSize: 14.5,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        _formatDate(trip.startedAt),
                        style: TextStyle(
                          color: _c.textMuted,
                          fontSize: 11.5,
                        ),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  key: ValueKey('edit_trip_${trip.id}'),
                  tooltip: 'Editar viaje',
                  visualDensity: VisualDensity.compact,
                  icon: Icon(
                    Icons.edit_outlined,
                    color: _c.accent,
                    size: 18,
                  ),
                  onPressed: () => unawaited(_editTripDetails(trip)),
                ),
                IconButton(
                  key: ValueKey('delete_trip_${trip.id}'),
                  tooltip: 'Eliminar viaje',
                  visualDensity: VisualDensity.compact,
                  icon: Icon(
                    Icons.delete_outline_rounded,
                    color: _c.textMuted,
                    size: 18,
                  ),
                  onPressed: () => unawaited(_confirmDeleteTrip(trip)),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                Container(
                  key: isManualAdjustment
                      ? ValueKey('trip_manual_adj_badge_${trip.id}')
                      : null,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: badgeColor.withValues(alpha: 0.16),
                    borderRadius: BorderRadius.circular(6),
                    border: isManualAdjustment
                        ? Border.all(color: badgeColor.withValues(alpha: 0.45))
                        : null,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (isManualAdjustment) ...[
                        Icon(
                          Icons.tune_rounded,
                          size: 12,
                          color: badgeColor,
                        ),
                        const SizedBox(width: 4),
                      ],
                      Text(
                        badgeLabel,
                        style: TextStyle(
                          color: badgeColor,
                          fontSize: 10.5,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ],
                  ),
                ),
                if (trip.navigationAppDisplayLabel != null)
                  Container(
                    key: ValueKey('trip_nav_app_badge_${trip.id}'),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 3,
                    ),
                    decoration: BoxDecoration(
                      color: _c.surfaceInset,
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(
                        color: _c.accent.withValues(alpha: 0.4),
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.navigation_outlined,
                          size: 11.5,
                          color: _c.accent,
                        ),
                        const SizedBox(width: 4),
                        Text(
                          trip.navigationAppDisplayLabel!,
                          style: TextStyle(
                            color: _c.textSecondary,
                            fontSize: 10.5,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ],
                    ),
                  ),
                if (trip.incompleteGps)
                  Container(
                    key: ValueKey('trip_incomplete_gps_badge_${trip.id}'),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 3,
                    ),
                    decoration: BoxDecoration(
                      color: _c.gold.withValues(alpha: 0.16),
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(
                        color: _c.gold.withValues(alpha: 0.55),
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.gps_off_rounded,
                          size: 11.5,
                          color: _c.gold,
                        ),
                        const SizedBox(width: 4),
                        Text(
                          'GPS incompleto',
                          style: TextStyle(
                            color: _c.gold,
                            fontSize: 10.5,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ],
                    ),
                  ),
                if (trip.motorcycleName != null &&
                    trip.motorcycleName!.isNotEmpty)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 3,
                    ),
                    decoration: BoxDecoration(
                      color: _c.cardBg,
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(color: _c.borderStrong),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.two_wheeler_rounded,
                          size: 12,
                          color: _c.textSecondary,
                        ),
                        const SizedBox(width: 4),
                        Text(
                          trip.motorcycleName!,
                          style: TextStyle(
                            color: _c.textSecondary,
                            fontSize: 10.5,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ],
                    ),
                  ),
                if (isLongestRecord)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 3,
                    ),
                    decoration: BoxDecoration(
                      color: _c.gold.withValues(alpha: 0.18),
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(
                        color: _c.gold.withValues(alpha: 0.5),
                      ),
                    ),
                    child: Text(
                      'Récord',
                      style: TextStyle(
                        color: _c.gold,
                        fontSize: 10.5,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 14,
              runSpacing: 6,
              children: [
                _buildInlineMetric(
                  isManualAdjustment
                      ? Icons.speed_rounded
                      : Icons.straighten_rounded,
                  isManualAdjustment
                      ? '+${trip.distanceKm.toStringAsFixed(2)} km'
                      : '${trip.distanceKm.toStringAsFixed(2)} km',
                ),
                if (!isManualAdjustment) ...[
                  _buildInlineMetric(
                    Icons.timer_outlined,
                    _formatDuration(trip.durationSeconds),
                  ),
                  _buildInlineMetric(
                    Icons.speed_rounded,
                    '${trip.estimatedAvgSpeedKmh.toStringAsFixed(1)} km/h',
                  ),
                  if (trip.pointCount > 0)
                    _buildInlineMetric(
                      Icons.gps_fixed_rounded,
                      '${trip.pointCount} pts',
                    ),
                ],
              ],
            ),
            if (trip.routeStopsSummary != null) ...[
              const SizedBox(height: 8),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(top: 1.5),
                    child: Icon(
                      Icons.route_rounded,
                      size: 14,
                      color: _c.accent,
                    ),
                  ),
                  const SizedBox(width: 5),
                  Expanded(
                    child: Text(
                      trip.routeStopsSummary!,
                      key: ValueKey('trip_route_stops_${trip.id}'),
                      style: TextStyle(
                        color: _c.textPrimary,
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        height: 1.3,
                      ),
                    ),
                  ),
                ],
              ),
            ],
            if (isManualAdjustment) ...[
              const SizedBox(height: 6),
              Text(
                'Diferencia de odómetro registrada manualmente (no corresponde a una rodada GPS con ruta).',
                style: TextStyle(
                  color: _c.textSecondary,
                  fontSize: 11.5,
                  height: 1.3,
                ),
              ),
            ],
            if (trip.notes != null && trip.notes!.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(
                trip.notes!,
                style: TextStyle(
                  color: _c.textSecondary,
                  fontSize: 12,
                  fontStyle: FontStyle.italic,
                  height: 1.3,
                ),
              ),
            ],
            if (trip.hasDiagnosticStats) ...[
              const SizedBox(height: 8),
              Text(
                _formatDiagnosticLine(
                  received: trip.receivedPointCount ?? trip.pointCount,
                  accepted: trip.pointCount,
                  discAcc: trip.discardedByAccuracyCount ?? 0,
                  discSpeed: trip.discardedBySpeedCount ?? 0,
                  discMove: trip.discardedByMinMoveCount ?? 0,
                  recoveries: trip.streamRecoveryCount ?? 0,
                ),
                key: ValueKey('trip_diag_${trip.id}'),
                style: TextStyle(
                  color: _c.textMuted,
                  fontSize: 10.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  String _formatDiagnosticLine({
    required int received,
    required int accepted,
    required int discAcc,
    required int discSpeed,
    required int discMove,
    required int recoveries,
  }) {
    final recupPart = recoveries > 0 ? ' · $recoveries recup.' : '';
    return 'GPS: $received rec · $accepted ok · desc $discAcc prec / $discSpeed vel / $discMove mov$recupPart';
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
            fontWeight: FontWeight.w700,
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
}

class _EditTripDetailsSheet extends StatefulWidget {
  final TripSession trip;
  final String formattedDate;
  final String formattedDuration;
  final TripRouteEstimatorService routeEstimator;

  const _EditTripDetailsSheet({
    required this.trip,
    required this.formattedDate,
    required this.formattedDuration,
    required this.routeEstimator,
  });

  @override
  State<_EditTripDetailsSheet> createState() => _EditTripDetailsSheetState();
}

class _EditTripDetailsSheetState extends State<_EditTripDetailsSheet> {
  AppAdaptiveColors get _c => AppAdaptiveColors.of(context);
  late final TextEditingController _titleCtrl;
  late final TextEditingController _distanceCtrl;
  late final TextEditingController _notesCtrl;
  late final List<TextEditingController> _stopCtrls;

  bool _isEstimating = false;
  String? _estimateMessage;
  bool _estimateIsError = false;
  String? _distanceError;

  /// Solo permite editar/calcular distancia con OSRM si el viaje tuvo fallo GPS
  /// (`incompleteGps == true`) o no registró kilómetros (`distanceKm <= 0`).
  bool get _canEditDistance =>
      widget.trip.incompleteGps || widget.trip.distanceKm <= 0;

  @override
  void initState() {
    super.initState();
    _titleCtrl = TextEditingController(text: widget.trip.title ?? '');
    _distanceCtrl = TextEditingController(
      text: widget.trip.distanceKm.toStringAsFixed(2),
    );
    _notesCtrl = TextEditingController(text: widget.trip.notes ?? '');
    if (widget.trip.routeStops.isNotEmpty) {
      _stopCtrls = widget.trip.routeStops
          .map((stop) => TextEditingController(text: stop))
          .toList();
    } else {
      _stopCtrls = [TextEditingController(), TextEditingController()];
    }
  }

  @override
  void dispose() {
    _titleCtrl.dispose();
    _distanceCtrl.dispose();
    _notesCtrl.dispose();
    for (final c in _stopCtrls) {
      c.dispose();
    }
    super.dispose();
  }

  String _stopLetter(int index) {
    if (index < 26) {
      return String.fromCharCode(65 + index);
    }
    return '${index + 1}';
  }

  void _addStop() {
    setState(() {
      _stopCtrls.add(TextEditingController());
    });
  }

  void _removeStop(int index) {
    if (index < 0 || index >= _stopCtrls.length) return;
    setState(() {
      final removed = _stopCtrls.removeAt(index);
      removed.dispose();
    });
  }

  Future<void> _estimateKmWithOsrm() async {
    if (_isEstimating) return;
    final stops = _stopCtrls
        .map((c) => c.text.trim())
        .where((s) => s.isNotEmpty)
        .toList();
    if (stops.length < 2) {
      setState(() {
        _estimateIsError = true;
        _estimateMessage =
            'Ingresa al menos 2 paradas (A y B) para calcular los km estimados.';
      });
      return;
    }

    setState(() {
      _isEstimating = true;
      _estimateMessage = null;
      _estimateIsError = false;
    });

    final result = await widget.routeEstimator.estimateDistanceKmForStops(
      stops,
    );
    if (!mounted) return;
    setState(() {
      _isEstimating = false;
      if (result.ok && result.distanceKm != null) {
        _distanceCtrl.text = result.distanceKm!.toStringAsFixed(2);
        _distanceError = null;
        _estimateIsError = false;
        _estimateMessage =
            'Ruta estimada por OSRM: ${result.distanceKm!.toStringAsFixed(2)} km (${stops.join(" → ")}). Puedes ajustarlo manualmente.';
      } else {
        _estimateIsError = true;
        _estimateMessage =
            result.errorMessage ?? 'No se pudo calcular la distancia estimada.';
      }
    });
  }

  void _submit() {
    double? parsedDist;
    if (_canEditDistance) {
      final rawDist = _distanceCtrl.text.trim().replaceAll(',', '.');
      if (rawDist.isNotEmpty) {
        parsedDist = double.tryParse(rawDist);
        if (parsedDist == null || !parsedDist.isFinite || parsedDist < 0) {
          setState(() {
            _distanceError =
                'Ingresa una distancia válida en kilómetros (≥ 0).';
          });
          return;
        }
      }
    }

    final stops = _stopCtrls
        .map((c) => c.text.trim())
        .where((s) => s.isNotEmpty)
        .toList(growable: false);

    Navigator.of(context).pop((
      title: _titleCtrl.text.trim(),
      notes: _notesCtrl.text.trim(),
      distanceKm: parsedDist,
      routeStops: stops,
    ));
  }

  InputDecoration _fieldDecoration({
    required String label,
    String? hint,
    String? errorText,
  }) {
    return InputDecoration(
      labelText: label,
      hintText: hint,
      errorText: errorText,
      labelStyle: TextStyle(color: _c.textSecondary),
      hintStyle: TextStyle(color: _c.textMuted),
      filled: true,
      fillColor: _c.fieldBg,
      isDense: true,
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: _c.borderStrong),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: _c.borderStrong),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;
    return Container(
      padding: EdgeInsets.fromLTRB(20, 18, 20, 20 + bottomInset),
      decoration: BoxDecoration(
        color: _c.cardBg,
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
        border: Border(top: BorderSide(color: _c.borderStrong)),
      ),
      child: SafeArea(
        top: false,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'Editar viaje',
                style: TextStyle(
                  color: _c.textPrimary,
                  fontSize: 16.5,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                _canEditDistance
                    ? '${widget.formattedDate} · Duración real: ${widget.formattedDuration}'
                    : '${widget.formattedDate} · ${widget.trip.distanceKm.toStringAsFixed(2)} km (GPS real) · Duración: ${widget.formattedDuration}',
                style: TextStyle(color: _c.textSecondary, fontSize: 12),
              ),
              const SizedBox(height: 14),
              TextField(
                key: const Key('edit_trip_title_field'),
                controller: _titleCtrl,
                textCapitalization: TextCapitalization.sentences,
                style: TextStyle(color: _c.textPrimary),
                decoration: _fieldDecoration(
                  label: 'Título del viaje (opcional)',
                  hint: 'Ej. Pereira → Santa Rosa',
                ),
              ),
              if (_canEditDistance) ...[
                const SizedBox(height: 12),
                TextField(
                  key: const Key('edit_trip_distance_field'),
                  controller: _distanceCtrl,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  style: TextStyle(color: _c.textPrimary),
                  onChanged: (_) {
                    if (_distanceError != null) {
                      setState(() => _distanceError = null);
                    }
                  },
                  decoration: _fieldDecoration(
                    label: 'Distancia (km)',
                    hint: 'Ej. 18.50',
                    errorText: _distanceError,
                  ),
                ),
              ],
              const SizedBox(height: 14),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    'PARADAS DE LA RUTA (A → B → C)',
                    style: AppTypography.badgeLabel.copyWith(
                      color: _c.textSecondary,
                      letterSpacing: 0.9,
                    ),
                  ),
                  TextButton.icon(
                    key: const Key('add_trip_stop_btn'),
                    style: TextButton.styleFrom(
                      foregroundColor: _c.accent,
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(horizontal: 6),
                    ),
                    onPressed: _addStop,
                    icon: const Icon(Icons.add_location_alt_outlined, size: 16),
                    label: const Text(
                      'Añadir parada',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              for (int i = 0; i < _stopCtrls.length; i++) ...[
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Row(
                    children: [
                      Container(
                        width: 24,
                        height: 24,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: _c.accent.withValues(alpha: 0.16),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          _stopLetter(i),
                          style: TextStyle(
                            color: _c.accent,
                            fontSize: 11,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextField(
                          key: ValueKey('edit_trip_stop_field_$i'),
                          controller: _stopCtrls[i],
                          textCapitalization: TextCapitalization.words,
                          style: TextStyle(
                            color: _c.textPrimary,
                            fontSize: 13.5,
                          ),
                          decoration: _fieldDecoration(
                            label: i == 0
                                ? 'Origen (A)'
                                : (i == _stopCtrls.length - 1
                                      ? 'Destino (${_stopLetter(i)})'
                                      : 'Parada ${_stopLetter(i)}'),
                            hint: i == 0
                                ? 'Ej. Pereira'
                                : 'Ej. Santa Rosa de Cabal',
                          ),
                        ),
                      ),
                      if (_stopCtrls.length > 1)
                        IconButton(
                          key: ValueKey('remove_trip_stop_$i'),
                          tooltip: 'Eliminar parada',
                          visualDensity: VisualDensity.compact,
                          icon: Icon(
                            Icons.close_rounded,
                            color: _c.textMuted,
                            size: 18,
                          ),
                          onPressed: () => _removeStop(i),
                        ),
                    ],
                  ),
                ),
              ],
              if (_canEditDistance) ...[
                OutlinedButton.icon(
                  key: const Key('estimate_trip_km_btn'),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: _c.accent,
                    side: BorderSide(color: _c.accent.withValues(alpha: 0.65)),
                    padding: const EdgeInsets.symmetric(vertical: 10),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                  ),
                  onPressed: _isEstimating ? null : _estimateKmWithOsrm,
                  icon: _isEstimating
                      ? SizedBox(
                          width: 15,
                          height: 15,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: _c.accent,
                          ),
                        )
                      : const Icon(Icons.alt_route_rounded, size: 17),
                  label: Text(
                    _isEstimating
                        ? 'Calculando km con OSRM...'
                        : 'Calcular km estimado',
                    style: const TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
                if (_estimateMessage != null) ...[
                  const SizedBox(height: 6),
                  Text(
                    _estimateMessage!,
                    key: const Key('estimate_trip_km_feedback'),
                    style: TextStyle(
                      color: _estimateIsError ? _c.gold : _c.success,
                      fontSize: 11.5,
                      height: 1.3,
                    ),
                  ),
                ],
              ],
              const SizedBox(height: 12),
              TextField(
                key: const Key('edit_trip_notes_field'),
                controller: _notesCtrl,
                maxLines: 3,
                textCapitalization: TextCapitalization.sentences,
                style: TextStyle(color: _c.textPrimary),
                decoration: _fieldDecoration(
                  label: 'Notas de la ruta (opcional)',
                  hint: 'Clima, paradas, estado de la vía...',
                ),
              ),
              const SizedBox(height: 16),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      style: OutlinedButton.styleFrom(
                        foregroundColor: _c.textSecondary,
                        side: BorderSide(color: _c.borderStrong),
                        padding: const EdgeInsets.symmetric(vertical: 12),
                      ),
                      onPressed: () => Navigator.of(context).pop(),
                      child: const Text('Cancelar'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: ElevatedButton(
                      key: const Key('save_trip_details_btn'),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: _c.accent,
                        foregroundColor: _c.onAccent,
                        padding: const EdgeInsets.symmetric(vertical: 12),
                      ),
                      onPressed: _submit,
                      child: const Text(
                        'Guardar',
                        style: TextStyle(fontWeight: FontWeight.w800),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
