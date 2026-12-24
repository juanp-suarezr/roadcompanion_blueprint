import 'dart:async';
import 'package:flutter/material.dart';

import '../../../../app/state/app_settings_state.dart';
import '../../../../app/theme/app_colors.dart';
import '../../../../app/theme/app_typography.dart';
import '../../../entitlements/presentation/screens/estela_pro_paywall_screen.dart';
import '../../../fuel_tracker/domain/entities/trip_session.dart';
import '../../../fuel_tracker/domain/services/trip_distance_tracker.dart';
import '../../../maintenance/domain/entities/moto_profile.dart';
import '../../../maintenance/domain/services/maintenance_service.dart';
import '../../../settings/presentation/motorcycle_screen.dart';
import '../../domain/services/trip_stats_calculator.dart';

/// Pantalla **Mis viajes**: bitácora real de recorridos GPS registrados por
/// [TripDistanceTracker], con métricas acumuladas, nivel de piloto, insignias
/// locales y base estructurada para los rankings comunitarios v2 (por viaje y
/// por kilómetro).
class MyTripsScreen extends StatefulWidget {
  final TripDistanceTracker? tripTracker;
  final DateTime Function()? clock;

  const MyTripsScreen({
    super.key,
    this.tripTracker,
    this.clock,
  });

  @override
  State<MyTripsScreen> createState() => _MyTripsScreenState();
}

class _MyTripsScreenState extends State<MyTripsScreen> {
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
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          saved != null
              ? 'Viaje guardado: ${saved.distanceKm.toStringAsFixed(2)} km'
              : 'Viaje finalizado (menor a 50 m, no guardado).',
        ),
        backgroundColor: AppColors.deepBlue,
      ),
    );
  }

  Future<void> _editTripDetails(TripSession trip) async {
    final result = await showModalBottomSheet<({String title, String notes})>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _EditTripDetailsSheet(
        trip: trip,
        formattedDate: _formatDate(trip.startedAt),
      ),
    );

    if (result != null) {
      await _tracker.updateSessionDetails(
        trip.id,
        title: result.title,
        notes: result.notes,
      );
    }
  }

  Future<void> _confirmDeleteTrip(TripSession trip) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppColors.stormNavy,
        title: const Text(
          'Eliminar viaje',
          style: TextStyle(
            color: AppColors.whiteSurface,
            fontSize: 16,
            fontWeight: FontWeight.w800,
          ),
        ),
        content: Text(
          '¿Deseas eliminar "${trip.displayTitle}" (${trip.distanceKm.toStringAsFixed(2)} km) de tu historial?',
          style: const TextStyle(color: AppColors.silver, fontSize: 13),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancelar'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFFE05A6D),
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

  Future<void> _showQuickMotoSwitcher(AppSettingsState settings) async {
    final selected = await showModalBottomSheet<MotoProfile>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (ctx) {
        final garage = settings.garage;
        final activeId = settings.activeMotorcycleId;
        return Container(
          padding: const EdgeInsets.fromLTRB(20, 18, 20, 24),
          decoration: const BoxDecoration(
            color: AppColors.stormNavy,
            borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
            border: Border(top: BorderSide(color: Color(0xFF2B4B68))),
          ),
          child: SafeArea(
            top: false,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text(
                  '¿Con qué moto vas a rodar?',
                  style: TextStyle(
                    color: AppColors.whiteSurface,
                    fontSize: 16.5,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 4),
                const Text(
                  'El próximo viaje GPS quedará asociado a la motocicleta seleccionada.',
                  style: TextStyle(color: AppColors.silver, fontSize: 12),
                ),
                const SizedBox(height: 12),
                for (final moto in garage) ...[
                  Material(
                    color: moto.id == activeId
                        ? AppColors.cardNavy
                        : AppColors.surfaceNavy,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                      side: BorderSide(
                        color: moto.id == activeId
                            ? AppColors.cyanLuminous
                            : const Color(0xFF223C54),
                      ),
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: ListTile(
                      key: ValueKey('quick_switch_moto_${moto.id}'),
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 2,
                      ),
                      leading: Icon(
                        Icons.two_wheeler_rounded,
                        color: moto.id == activeId
                            ? AppColors.cyanLuminous
                            : AppColors.silver,
                      ),
                      title: Text(
                        moto.shortLabel,
                        style: const TextStyle(
                          color: AppColors.whiteSurface,
                          fontSize: 14,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      subtitle: Text(
                        moto.hasTripperMac
                            ? 'Tripper MAC: ${moto.tripperMacAddress}'
                            : moto.brand,
                        style: const TextStyle(
                          color: AppColors.silver,
                          fontSize: 11.5,
                        ),
                      ),
                      trailing: moto.id == activeId
                          ? const Icon(
                              Icons.check_circle_rounded,
                              color: AppColors.cyanLuminous,
                            )
                          : null,
                      onTap: () => Navigator.of(ctx).pop(moto),
                    ),
                  ),
                  const SizedBox(height: 8),
                ],
                TextButton.icon(
                  onPressed: () {
                    Navigator.of(ctx).pop();
                    Navigator.of(context).push(
                      MaterialPageRoute(
                        builder: (_) => const MotorcycleScreen(),
                      ),
                    );
                  },
                  icon: const Icon(Icons.garage_outlined, size: 18),
                  label: const Text('Gestionar garaje'),
                ),
              ],
            ),
          ),
        );
      },
    );

    if (selected == null || !mounted) return;
    await settings.setActiveMotorcycle(selected.id);
    if (MaintenanceService.instance.isInitialized) {
      await MaintenanceService.instance.updateMotoProfile(selected);
    }
    if (_tracker.isRecording) {
      _tracker.updateActiveTripMotorcycle(selected.id, selected.shortLabel);
    }
  }

  @override
  Widget build(BuildContext context) {
    final settings = AppSettingsScope.maybeOf(context);
    final activeId = _tracker.isRecording ? _tracker.activeTripId : null;
    final now = _now;
    final realTrips = TripStatsCalculator.completedRealTrips(
      _tracker.sessions,
      excludeActiveTripId: activeId,
    );
    final stats = TripStatsCalculator.calculate(
      _tracker.sessions,
      excludeActiveTripId: activeId,
      now: now,
    );
    final visibleTrips = TripStatsCalculator.filterAndSort(
      realTrips,
      period: _periodFilter,
      sortOrder: _sortOrder,
      now: now,
    );
    final longestId = stats.longestTrip?.id;

    return Scaffold(
      backgroundColor: AppColors.nightBlue,
      appBar: AppBar(
        backgroundColor: AppColors.stormNavy,
        foregroundColor: AppColors.whiteSurface,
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
          color: AppColors.cyanLuminous,
          onRefresh: _tracker.refresh,
          child: ListView(
            key: const Key('my_trips_list'),
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 28),
            children: [
              if (settings != null) ...[
                _buildActiveMotorcycleBar(settings),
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
                      color: AppColors.silver,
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
                      child: const Text(
                        'Restablecer',
                        style: TextStyle(
                          color: AppColors.cyanLuminous,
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
                  hasAnyTrips: realTrips.isNotEmpty,
                )
              else
                for (int i = 0; i < visibleTrips.length; i++) ...[
                  if (i > 0) const SizedBox(height: 10),
                  _buildTripCard(
                    visibleTrips[i],
                    isLongestRecord:
                        longestId != null &&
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

  Widget _buildActiveMotorcycleBar(AppSettingsState settings) {
    final active = settings.activeMotorcycle;
    final garageCount = settings.garage.length;

    return Container(
      key: const Key('my_trips_active_moto_bar'),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: AppColors.surfaceNavy,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: AppColors.cyanLuminous.withValues(alpha: 0.35),
        ),
      ),
      child: Row(
        children: [
          const Icon(
            Icons.two_wheeler_rounded,
            color: AppColors.cyanLuminous,
            size: 20,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  garageCount > 1
                      ? 'MOTO ACTIVA ($garageCount en garaje)'
                      : 'MOTO ACTIVA',
                  style: const TextStyle(
                    color: AppColors.secondaryTextDark,
                    fontSize: 10,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 0.8,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  active.shortLabel,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: AppColors.whiteSurface,
                    fontSize: 13.5,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          OutlinedButton(
            key: const Key('my_trips_switch_moto_button'),
            style: OutlinedButton.styleFrom(
              foregroundColor: AppColors.cyanLuminous,
              side: BorderSide(
                color: AppColors.cyanLuminous.withValues(alpha: 0.55),
              ),
              visualDensity: VisualDensity.compact,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10),
              ),
            ),
            onPressed: () => unawaited(_showQuickMotoSwitcher(settings)),
            child: Text(
              garageCount > 1 ? 'Cambiar' : 'Garaje',
              style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildRiderStatsCard(TripHistoryStats stats) {
    final level = stats.currentLevel;
    final nextLevel = stats.nextLevel;

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppColors.stormNavy,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: AppColors.cyanLuminous.withValues(alpha: 0.38),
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
                  color: AppColors.primaryGold.withValues(alpha: 0.16),
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(
                    color: AppColors.primaryGold.withValues(alpha: 0.45),
                  ),
                ),
                child: Text(
                  'NIVEL ${level.tierIndex}',
                  style: const TextStyle(
                    color: AppColors.primaryGold,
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
                  style: const TextStyle(
                    color: AppColors.whiteSurface,
                    fontSize: 16,
                    fontWeight: FontWeight.w800,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              Text(
                '${stats.unlockedAchievementsCount}/${stats.achievements.length} logros',
                style: const TextStyle(
                  color: AppColors.cyanLuminous,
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
              backgroundColor: AppColors.nightBlue,
              valueColor: const AlwaysStoppedAnimation<Color>(
                AppColors.cyanLuminous,
              ),
            ),
          ),
          const SizedBox(height: 6),
          Text(
            nextLevel != null
                ? 'Te faltan ${stats.kmToNextLevel.toStringAsFixed(1)} km para alcanzar "${nextLevel.name}" (${nextLevel.minKm.toStringAsFixed(0)} km).'
                : 'Has alcanzado el rango máximo local de piloto Estela.',
            style: const TextStyle(
              color: AppColors.silver,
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
                  accent: AppColors.cyanLuminous,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _buildSummaryTile(
                  label: 'Viajes',
                  value: '${stats.totalTrips}',
                  accent: AppColors.whiteSurface,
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
                  accent: AppColors.primaryGold,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _buildSummaryTile(
                  label: 'Este mes',
                  value:
                      '${stats.thisMonthDistanceKm.toStringAsFixed(1)} km (${stats.thisMonthTrips})',
                  accent: const Color(0xFF4CD97B),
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
        color: AppColors.nightBlue.withValues(alpha: 0.65),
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
          color: AppColors.stormNavy,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: AppColors.primaryGold.withValues(alpha: 0.4),
          ),
        ),
        child: Row(
          children: [
            const Icon(
              Icons.route_outlined,
              color: AppColors.primaryGold,
              size: 22,
            ),
            const SizedBox(width: 10),
            const Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Registro automático GPS · Estela Pro',
                    style: TextStyle(
                      color: AppColors.whiteSurface,
                      fontSize: 13,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  SizedBox(height: 2),
                  Text(
                    'Graba tus recorridos en segundo plano (con Tripper o manual) para sumar kilómetros y logros.',
                    style: TextStyle(
                      color: AppColors.silver,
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
                foregroundColor: AppColors.primaryGold,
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
          color: const Color(0xFF0E2A22),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: const Color(0xFF4CD97B).withValues(alpha: 0.65),
          ),
        ),
        child: Row(
          children: [
            const Icon(
              Icons.fiber_manual_record_rounded,
              color: Color(0xFF4CD97B),
              size: 16,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Viaje en curso · ${_tracker.activeMode.displayLabel}',
                    style: const TextStyle(
                      color: Color(0xFF4CD97B),
                      fontSize: 12.5,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    '${_tracker.activeDistanceKm.toStringAsFixed(2)} km · ${_formatDuration(_tracker.activeDurationSeconds)} · ${_tracker.activePointCount} pts',
                    style: const TextStyle(
                      color: AppColors.whiteSurface,
                      fontSize: 13.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    liveDiag,
                    style: const TextStyle(
                      color: AppColors.silver,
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
                backgroundColor: const Color(0xFFE05A6D),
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
        color: AppColors.stormNavy,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: const Color(0xFF223C54)),
      ),
      child: Row(
        children: [
          const Icon(
            Icons.play_circle_outline_rounded,
            color: AppColors.cyanLuminous,
            size: 22,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              _tracker.isTripperConnected
                  ? 'Tripper Pod conectado: el viaje arrancará automáticamente.'
                  : '¿Sales sin Tripper? Inicia un viaje GPS manual.',
              style: const TextStyle(
                color: AppColors.silver,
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
                foregroundColor: AppColors.cyanLuminous,
                side: BorderSide(
                  color: AppColors.cyanLuminous.withValues(alpha: 0.6),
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
            color: AppColors.silver,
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
                  color: AppColors.stormNavy,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: item.unlocked
                        ? AppColors.primaryGold.withValues(alpha: 0.6)
                        : const Color(0xFF223C54),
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
                              ? AppColors.primaryGold
                              : AppColors.secondaryTextDark,
                        ),
                        const SizedBox(width: 5),
                        Expanded(
                          child: Text(
                            item.title,
                            style: TextStyle(
                              color: item.unlocked
                                  ? AppColors.whiteSurface
                                  : AppColors.silver,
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
                      style: const TextStyle(
                        color: AppColors.secondaryTextDark,
                        fontSize: 10.5,
                        height: 1.2,
                      ),
                    ),
                    Text(
                      item.progressLabel,
                      style: TextStyle(
                        color: item.unlocked
                            ? const Color(0xFF4CD97B)
                            : AppColors.cyanLuminous,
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
        color: AppColors.stormNavy.withValues(alpha: 0.85),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: AppColors.primaryGold.withValues(alpha: 0.35),
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: AppColors.primaryGold.withValues(alpha: 0.14),
              borderRadius: BorderRadius.circular(10),
            ),
            child: const Icon(
              Icons.leaderboard_rounded,
              color: AppColors.primaryGold,
              size: 20,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Ranking comunitario y beneficios · v2',
                  style: TextStyle(
                    color: AppColors.whiteSurface,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  'Tus ${stats.totalDistanceKm.toStringAsFixed(1)} km y ${stats.totalTrips} ${stats.totalTrips == 1 ? 'viaje' : 'viajes'} GPS quedan en tu bitácora base para futuros rankings por kilómetro, por viaje más largo y beneficios con Aliados Estela.',
                  style: const TextStyle(
                    color: AppColors.silver,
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
    const selectedChipTextColor = Color(0xFF0B1220);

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
                          : AppColors.whiteSurface,
                    ),
                  ),
                  labelStyle: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w800,
                    color: _periodFilter == period
                        ? selectedChipTextColor
                        : AppColors.whiteSurface,
                  ),
                  checkmarkColor: selectedChipTextColor,
                  surfaceTintColor: Colors.transparent,
                  selected: _periodFilter == period,
                  selectedColor: AppColors.cyanLuminous,
                  backgroundColor: AppColors.surfaceNavy,
                  side: BorderSide(
                    color: _periodFilter == period
                        ? AppColors.cyanLuminous
                        : const Color(0xFF2B4B68),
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
              const Text(
                'Ordenar: ',
                style: TextStyle(
                  color: AppColors.secondaryTextDark,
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
                          : AppColors.whiteSurface,
                    ),
                  ),
                  labelStyle: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w800,
                    color: _sortOrder == order
                        ? selectedChipTextColor
                        : AppColors.whiteSurface,
                  ),
                  checkmarkColor: selectedChipTextColor,
                  surfaceTintColor: Colors.transparent,
                  selected: _sortOrder == order,
                  selectedColor: AppColors.primaryGold,
                  backgroundColor: AppColors.surfaceNavy,
                  side: BorderSide(
                    color: _sortOrder == order
                        ? AppColors.primaryGold
                        : const Color(0xFF223C54),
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
        color: AppColors.stormNavy,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: const Color(0xFF223C54)),
      ),
      child: Column(
        children: [
          const Icon(
            Icons.map_outlined,
            color: AppColors.cyanLuminous,
            size: 38,
          ),
          const SizedBox(height: 10),
          Text(
            hasAnyTrips
                ? 'Sin viajes en este periodo'
                : 'Aún no tienes viajes registrados',
            textAlign: TextAlign.center,
            style: const TextStyle(
              color: AppColors.whiteSurface,
              fontSize: 15,
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            hasAnyTrips
                ? 'Cambia el filtro de periodo a "Todos" para consultar tu bitácora completa.'
                : 'Cuando ruedes con tu Tripper Pod conectado o inicies un viaje manual, cada recorrido aparecerá aquí con sus kilómetros, duración y velocidad media.',
            textAlign: TextAlign.center,
            style: const TextStyle(
              color: AppColors.silver,
              fontSize: 12.5,
              height: 1.35,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTripCard(TripSession trip, {required bool isLongestRecord}) {
    return InkWell(
      onTap: () => unawaited(_editTripDetails(trip)),
      borderRadius: BorderRadius.circular(14),
      child: Container(
        key: ValueKey('trip_card_${trip.id}'),
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: AppColors.stormNavy,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: isLongestRecord
                ? AppColors.primaryGold.withValues(alpha: 0.55)
                : const Color(0xFF223C54),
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
                        trip.displayTitle,
                        style: const TextStyle(
                          color: AppColors.whiteSurface,
                          fontSize: 14.5,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        _formatDate(trip.startedAt),
                        style: const TextStyle(
                          color: AppColors.secondaryTextDark,
                          fontSize: 11.5,
                        ),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  key: ValueKey('edit_trip_${trip.id}'),
                  tooltip: 'Editar nombre y notas',
                  visualDensity: VisualDensity.compact,
                  icon: const Icon(
                    Icons.edit_outlined,
                    color: AppColors.cyanLuminous,
                    size: 18,
                  ),
                  onPressed: () => unawaited(_editTripDetails(trip)),
                ),
                IconButton(
                  key: ValueKey('delete_trip_${trip.id}'),
                  tooltip: 'Eliminar viaje',
                  visualDensity: VisualDensity.compact,
                  icon: const Icon(
                    Icons.delete_outline_rounded,
                    color: AppColors.secondaryTextDark,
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
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: AppColors.cyanLuminous.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    trip.mode.displayLabel,
                    style: const TextStyle(
                      color: AppColors.cyanLuminous,
                      fontSize: 10.5,
                      fontWeight: FontWeight.w800,
                    ),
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
                      color: AppColors.surfaceNavy,
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(color: const Color(0xFF2B4B68)),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(
                          Icons.two_wheeler_rounded,
                          size: 12,
                          color: AppColors.silver,
                        ),
                        const SizedBox(width: 4),
                        Text(
                          trip.motorcycleName!,
                          style: const TextStyle(
                            color: AppColors.silver,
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
                      color: AppColors.primaryGold.withValues(alpha: 0.18),
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(
                        color: AppColors.primaryGold.withValues(alpha: 0.5),
                      ),
                    ),
                    child: const Text(
                      'Récord',
                      style: TextStyle(
                        color: AppColors.primaryGold,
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
                  Icons.straighten_rounded,
                  '${trip.distanceKm.toStringAsFixed(2)} km',
                ),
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
            ),
            if (trip.notes != null && trip.notes!.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(
                trip.notes!,
                style: const TextStyle(
                  color: AppColors.silver,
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
                style: const TextStyle(
                  color: AppColors.secondaryTextDark,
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
        Icon(icon, size: 14, color: AppColors.cyanLuminous),
        const SizedBox(width: 4),
        Text(
          text,
          style: const TextStyle(
            color: AppColors.whiteSurface,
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

  const _EditTripDetailsSheet({
    required this.trip,
    required this.formattedDate,
  });

  @override
  State<_EditTripDetailsSheet> createState() => _EditTripDetailsSheetState();
}

class _EditTripDetailsSheetState extends State<_EditTripDetailsSheet> {
  late final TextEditingController _titleCtrl;
  late final TextEditingController _notesCtrl;

  @override
  void initState() {
    super.initState();
    _titleCtrl = TextEditingController(text: widget.trip.title ?? '');
    _notesCtrl = TextEditingController(text: widget.trip.notes ?? '');
  }

  @override
  void dispose() {
    _titleCtrl.dispose();
    _notesCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;
    return Container(
      padding: EdgeInsets.fromLTRB(20, 18, 20, 20 + bottomInset),
      decoration: const BoxDecoration(
        color: AppColors.stormNavy,
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
        border: Border(top: BorderSide(color: Color(0xFF2B4B68))),
      ),
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text(
              'Editar detalles del viaje',
              style: TextStyle(
                color: AppColors.whiteSurface,
                fontSize: 16.5,
                fontWeight: FontWeight.w800,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              '${widget.formattedDate} · ${widget.trip.distanceKm.toStringAsFixed(2)} km',
              style: const TextStyle(color: AppColors.silver, fontSize: 12),
            ),
            const SizedBox(height: 14),
            TextField(
              key: const Key('edit_trip_title_field'),
              controller: _titleCtrl,
              textCapitalization: TextCapitalization.sentences,
              style: const TextStyle(color: AppColors.whiteSurface),
              decoration: InputDecoration(
                labelText: 'Nombre del viaje (opcional)',
                hintText: 'Ej. Medellín → Santa Elena',
                labelStyle: const TextStyle(color: AppColors.silver),
                hintStyle: const TextStyle(color: AppColors.secondaryTextDark),
                filled: true,
                fillColor: AppColors.nightBlue,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: const BorderSide(color: Color(0xFF2B4B68)),
                ),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              key: const Key('edit_trip_notes_field'),
              controller: _notesCtrl,
              maxLines: 3,
              textCapitalization: TextCapitalization.sentences,
              style: const TextStyle(color: AppColors.whiteSurface),
              decoration: InputDecoration(
                labelText: 'Notas de la ruta (opcional)',
                hintText: 'Clima, paradas, estado de la vía...',
                labelStyle: const TextStyle(color: AppColors.silver),
                hintStyle: const TextStyle(color: AppColors.secondaryTextDark),
                filled: true,
                fillColor: AppColors.nightBlue,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: const BorderSide(color: Color(0xFF2B4B68)),
                ),
              ),
            ),
            const SizedBox(height: 16),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    style: OutlinedButton.styleFrom(
                      foregroundColor: AppColors.silver,
                      side: const BorderSide(color: Color(0xFF2B4B68)),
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
                      backgroundColor: AppColors.cyanLuminous,
                      foregroundColor: AppColors.nightBlue,
                      padding: const EdgeInsets.symmetric(vertical: 12),
                    ),
                    onPressed: () => Navigator.of(context).pop((
                      title: _titleCtrl.text.trim(),
                      notes: _notesCtrl.text.trim(),
                    )),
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
    );
  }
}
