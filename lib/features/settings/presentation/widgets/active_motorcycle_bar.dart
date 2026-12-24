import 'dart:async';
import 'package:flutter/material.dart';

import '../../../../app/state/app_settings_state.dart';
import '../../../../app/theme/app_adaptive_colors.dart';
import '../../../fuel_tracker/domain/services/fuel_tracker_service.dart';
import '../../../fuel_tracker/domain/services/trip_distance_tracker.dart';
import '../../../maintenance/domain/entities/moto_profile.dart';
import '../../../maintenance/domain/services/maintenance_service.dart';
import '../motorcycle_screen.dart';

/// Barra unificada de **MOTO ACTIVA** con selector rápido en hoja modal,
/// compartida entre *Mis viajes*, *Combustible* y *Mantenimiento*.
class ActiveMotorcycleBar extends StatelessWidget {
  final AppSettingsState settings;
  final TripDistanceTracker? tripTracker;
  final MaintenanceService? maintenanceService;
  final Key? barKey;
  final Key? switchButtonKey;

  const ActiveMotorcycleBar({
    super.key,
    required this.settings,
    this.tripTracker,
    this.maintenanceService,
    this.barKey,
    this.switchButtonKey,
  });

  Future<void> _showQuickSwitcher(BuildContext context) async {
    final selected = await showModalBottomSheet<MotoProfile>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (ctx) {
        final c = ctx.adaptiveColors;
        final garage = settings.garage;
        final activeId = settings.activeMotorcycleId;
        return Container(
          padding: const EdgeInsets.fromLTRB(20, 18, 20, 24),
          decoration: BoxDecoration(
            color: c.sheetBg,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(22)),
            border: Border(top: BorderSide(color: c.borderStrong)),
          ),
          child: SafeArea(
            top: false,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  '¿Con qué moto vas a rodar?',
                  style: TextStyle(
                    color: c.textPrimary,
                    fontSize: 16.5,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  'Selecciona tu motocicleta activa para viajes, combustible y mantenimiento.',
                  style: TextStyle(color: c.textSecondary, fontSize: 12),
                ),
                const SizedBox(height: 12),
                for (final moto in garage) ...[
                  Material(
                    color: moto.id == activeId
                        ? c.cardElevatedBg
                        : c.surfaceInset,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                      side: BorderSide(
                        color: moto.id == activeId ? c.accent : c.border,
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
                        color: moto.id == activeId ? c.accent : c.textSecondary,
                      ),
                      title: Text(
                        moto.shortLabel,
                        style: TextStyle(
                          color: c.textPrimary,
                          fontSize: 14,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      subtitle: Text(
                        moto.hasTripperMac
                            ? 'Tripper MAC: ${moto.tripperMacAddress}'
                            : moto.brand,
                        style: TextStyle(
                          color: c.textSecondary,
                          fontSize: 11.5,
                        ),
                      ),
                      trailing: moto.id == activeId
                          ? Icon(Icons.check_circle_rounded, color: c.accent)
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

    if (selected == null) return;
    await settings.setActiveMotorcycle(selected.id);
    final maint = maintenanceService ?? MaintenanceService.instance;
    if (maint.isInitialized) {
      await maint.updateMotoProfile(selected);
    }
    FuelTrackerService.instance.setActiveMotorcycleId(selected.id);
    final tracker = tripTracker;
    if (tracker != null && tracker.isRecording) {
      tracker.updateActiveTripMotorcycle(selected.id, selected.shortLabel);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.adaptiveColors;
    final active = settings.activeMotorcycle;
    final garageCount = settings.garage.length;

    return Container(
      key: barKey,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: c.cardBg,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: c.accent.withValues(alpha: c.isDark ? 0.35 : 0.45),
        ),
      ),
      child: Row(
        children: [
          Icon(
            Icons.two_wheeler_rounded,
            color: c.accent,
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
                  style: TextStyle(
                    color: c.textMuted,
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
                  style: TextStyle(
                    color: c.textPrimary,
                    fontSize: 13.5,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          OutlinedButton(
            key: switchButtonKey,
            style: OutlinedButton.styleFrom(
              foregroundColor: c.accent,
              side: BorderSide(color: c.accent.withValues(alpha: 0.55)),
              visualDensity: VisualDensity.compact,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10),
              ),
            ),
            onPressed: () => unawaited(_showQuickSwitcher(context)),
            child: Text(
              garageCount > 1 ? 'Cambiar' : 'Garaje',
              style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800),
            ),
          ),
        ],
      ),
    );
  }
}
