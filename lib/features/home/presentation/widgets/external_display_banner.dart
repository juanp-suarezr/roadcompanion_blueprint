import 'package:flutter/material.dart';

import '../../../../app/theme/app_colors.dart';

/// Banner informativo sobre el estado del pod o pantalla externa de navegación.
///
/// Informa el estado del enlace con el Tripper Pod sin iniciar búsquedas Bluetooth
/// ni solicitar permisos innecesarios desde la pantalla de inicio.
class ExternalDisplayBanner extends StatelessWidget {
  final VoidCallback? onTap;

  const ExternalDisplayBanner({super.key, this.onTap});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    return Container(
      decoration: BoxDecoration(
        color: isDark
            ? AppColors.darkSurfaceVariant.withValues(alpha: 0.5)
            : AppColors.lightSurfaceVariant,
        borderRadius: BorderRadius.circular(12.0),
        border: Border.all(
          color: isDark ? const Color(0xFF263A48) : const Color(0xFFD7DFE8),
          width: 1.0,
        ),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 14.0, vertical: 10.0),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(8.0),
            decoration: BoxDecoration(
              color: isDark ? AppColors.stormNavy : Colors.white,
              shape: BoxShape.circle,
            ),
            child: Icon(
              Icons.bluetooth_disabled,
              size: 18.0,
              color: isDark ? AppColors.silver : AppColors.secondaryTextLight,
            ),
          ),
          const SizedBox(width: 12.0),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Wrap(
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      'Pantalla externa: ',
                      style: TextStyle(
                        fontSize: 13.0,
                        fontWeight: FontWeight.w700,
                        color: theme.colorScheme.onSurface,
                      ),
                    ),
                    Text(
                      'No conectada',
                      style: TextStyle(
                        fontSize: 13.0,
                        fontWeight: FontWeight.w600,
                        color: isDark
                            ? AppColors.silver
                            : AppColors.secondaryTextLight,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 2.0),
                Text(
                  'Opcional: conecta tu Tripper Pod de Royal Enfield para navegación giro a giro.',
                  style: TextStyle(
                    fontSize: 12.0,
                    color: isDark
                        ? AppColors.secondaryTextDark
                        : AppColors.secondaryTextLight,
                  ),
                ),
              ],
            ),
          ),
          if (onTap != null)
            IconButton(
              icon: const Icon(Icons.chevron_right_rounded, size: 22.0),
              color: isDark ? AppColors.silver : AppColors.secondaryTextLight,
              tooltip: 'Conectar mi Tripper Pod',
              onPressed: onTap,
            ),
        ],
      ),
    );
  }
}
