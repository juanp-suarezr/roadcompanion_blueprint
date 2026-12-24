import 'package:flutter/material.dart';

import '../../../../app/theme/app_colors.dart';
import '../../../../app/theme/app_typography.dart';
import '../../../../core/widgets/custom_road_art.dart';
import '../../../../core/widgets/storm_badge.dart';

/// Tarjeta principal compacta de la pantalla de inicio «Listo para rodar».
class ReadyToRideCard extends StatelessWidget {
  final VoidCallback onExploreNavigation;
  final String primaryButtonLabel;
  final IconData primaryButtonIcon;
  final String? activeMotoName;

  const ReadyToRideCard({
    super.key,
    required this.onExploreNavigation,
    this.primaryButtonLabel = 'Abrir Cockpit',
    this.primaryButtonIcon = Icons.speed_rounded,
    this.activeMotoName,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    return Card(
      elevation: 0,
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      child: Stack(
        children: [
          // Fondo artístico compacto con carretera vectorial
          Positioned(
            right: 0,
            left: 0,
            bottom: 42,
            child: Opacity(
              opacity: isDark ? 0.30 : 0.18,
              child: const CustomRoadArt(height: 104.0),
            ),
          ),

          Padding(
            padding: const EdgeInsets.fromLTRB(16.0, 14.0, 16.0, 16.0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                // Fila de estado y moto activa (sin etiqueta suelta "ESTADO")
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    const StormBadge(
                      label: 'Listo para rodar',
                      icon: Icons.check_circle_outline,
                      variant: StormBadgeVariant.success,
                    ),
                    if (activeMotoName != null &&
                        activeMotoName!.trim().isNotEmpty)
                      Flexible(
                        child: Padding(
                          padding: const EdgeInsets.only(left: 8.0),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(
                                Icons.two_wheeler_rounded,
                                size: 13.0,
                                color: AppColors.cyanLuminous,
                              ),
                              const SizedBox(width: 4.0),
                              Flexible(
                                child: Text(
                                  activeMotoName!.trim(),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w700,
                                    color: isDark
                                        ? AppColors.silver
                                        : AppColors.secondaryTextLight,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 11.0),

                // Título compacto de bienvenida
                Text(
                  'Tu próxima aventura comienza aquí.',
                  style: AppTypography.sectionTitle.copyWith(
                    fontSize: 19.5,
                    fontWeight: FontWeight.w800,
                    color: theme.colorScheme.onSurface,
                    height: 1.2,
                  ),
                ),
                const SizedBox(height: 4.0),

                Text(
                  'TU RUMBO. TU HISTORIA. Diseñada para cada kilómetro.',
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    letterSpacing: 0.15,
                    color: isDark
                        ? AppColors.secondaryTextDark
                        : AppColors.secondaryTextLight,
                    height: 1.3,
                  ),
                ),
                const SizedBox(height: 14.0),

                // Acción principal destacada
                ElevatedButton.icon(
                  onPressed: onExploreNavigation,
                  icon: Icon(primaryButtonIcon, size: 19.0),
                  label: Text(primaryButtonLabel),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
