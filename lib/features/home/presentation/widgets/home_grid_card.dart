import 'package:flutter/material.dart';

import '../../../../app/theme/app_colors.dart';

/// Tarjeta compacta diseñada para cuadrículas de 2 columnas en `HomeScreen`.
///
/// Coloca el ícono arriba a la izquierda, un badge opcional arriba a la derecha,
/// título claro en 1 línea y subtítulo legible de hasta 2 líneas sin truncar palabras clave.
class HomeGridCard extends StatelessWidget {
  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback onTap;
  final Widget? badge;
  final Color? accentColor;

  const HomeGridCard({
    super.key,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
    this.badge,
    this.accentColor,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final resolvedIconColor =
        accentColor ?? (isDark ? AppColors.cyanLuminous : AppColors.deepBlue);

    return Card(
      elevation: 0,
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14.0),
        side: BorderSide(
          color: isDark ? const Color(0xFF1E3448) : const Color(0xFFD7DFE8),
          width: 1.0,
        ),
      ),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(14.0),
        child: Padding(
          padding: const EdgeInsets.all(13.0),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Container(
                    width: 38.0,
                    height: 38.0,
                    decoration: BoxDecoration(
                      color: isDark
                          ? AppColors.darkSurfaceVariant
                          : AppColors.lightSurfaceVariant,
                      borderRadius: BorderRadius.circular(10.0),
                      border: Border.all(
                        color: resolvedIconColor.withValues(alpha: 0.3),
                        width: 1.0,
                      ),
                    ),
                    child: Icon(icon, size: 20.0, color: resolvedIconColor),
                  ),
                  ?badge,
                ],
              ),
              const SizedBox(height: 11.0),
              Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: theme.colorScheme.onSurface,
                  fontSize: 14.5,
                  fontWeight: FontWeight.w800,
                  height: 1.2,
                ),
              ),
              const SizedBox(height: 3.0),
              Text(
                subtitle,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: isDark
                      ? AppColors.secondaryTextDark
                      : AppColors.secondaryTextLight,
                  fontSize: 11.5,
                  height: 1.28,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Tarjeta compacta de ancho completo con soporte de badge opcional y borde destacado.
class HomeWideCard extends StatelessWidget {
  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback onTap;
  final Widget? badge;
  final Color? accentColor;
  final bool highlighted;

  const HomeWideCard({
    super.key,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
    this.badge,
    this.accentColor,
    this.highlighted = false,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final resolvedAccent =
        accentColor ?? (isDark ? AppColors.cyanLuminous : AppColors.deepBlue);

    final borderColor = highlighted
        ? resolvedAccent.withValues(alpha: isDark ? 0.55 : 0.45)
        : (isDark ? const Color(0xFF1E3448) : const Color(0xFFD7DFE8));

    return Card(
      elevation: 0,
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      color: highlighted && isDark
          ? AppColors.stormNavy
          : theme.cardTheme.color,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14.0),
        side: BorderSide(color: borderColor, width: highlighted ? 1.25 : 1.0),
      ),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(14.0),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14.0, vertical: 12.0),
          child: Row(
            children: [
              Container(
                width: 40.0,
                height: 40.0,
                decoration: BoxDecoration(
                  color: highlighted
                      ? resolvedAccent.withValues(alpha: isDark ? 0.16 : 0.12)
                      : (isDark
                            ? AppColors.darkSurfaceVariant
                            : AppColors.lightSurfaceVariant),
                  borderRadius: BorderRadius.circular(10.0),
                  border: Border.all(
                    color: resolvedAccent.withValues(alpha: 0.3),
                    width: 1.0,
                  ),
                ),
                child: Icon(icon, size: 21.0, color: resolvedAccent),
              ),
              const SizedBox(width: 12.0),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Wrap(
                      spacing: 8.0,
                      runSpacing: 4.0,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: theme.colorScheme.onSurface,
                            fontSize: 14.5,
                            fontWeight: FontWeight.w800,
                            height: 1.2,
                          ),
                        ),
                        ?badge,
                      ],
                    ),
                    const SizedBox(height: 2.5),
                    Text(
                      subtitle,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: isDark
                            ? AppColors.secondaryTextDark
                            : AppColors.secondaryTextLight,
                        fontSize: 12.0,
                        height: 1.25,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 6.0),
              Icon(
                Icons.chevron_right_rounded,
                size: 20.0,
                color: isDark
                    ? AppColors.secondaryTextDark.withValues(alpha: 0.7)
                    : AppColors.secondaryTextLight.withValues(alpha: 0.7),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
