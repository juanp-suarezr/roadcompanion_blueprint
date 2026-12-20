import 'package:flutter/material.dart';

import '../../../../app/theme/app_colors.dart';
import '../../../../app/theme/app_typography.dart';

/// Encabezado compacto de sección para agrupar categorías en `HomeScreen`.
class HomeSectionHeader extends StatelessWidget {
  final String title;
  final IconData icon;
  final Widget? badge;
  final String? trailingText;

  const HomeSectionHeader({
    super.key,
    required this.title,
    required this.icon,
    this.badge,
    this.trailingText,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final labelColor = isDark
        ? AppColors.silver
        : AppColors.secondaryTextLight;
    final accentColor = isDark
        ? AppColors.cyanLuminous
        : AppColors.electricBlue;

    return Row(
      children: [
        Icon(icon, size: 15.0, color: accentColor),
        const SizedBox(width: 6.0),
        Flexible(
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTypography.badgeLabel.copyWith(
                    color: labelColor,
                    fontSize: 11.5,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 1.15,
                  ),
                ),
              ),
              if (badge != null) ...[const SizedBox(width: 8.0), badge!],
            ],
          ),
        ),
        if (trailingText != null && trailingText!.trim().isNotEmpty) ...[
          const SizedBox(width: 8.0),
          Text(
            trailingText!.trim(),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 12.0,
              fontWeight: FontWeight.w700,
              color: accentColor,
            ),
          ),
        ],
      ],
    );
  }
}
