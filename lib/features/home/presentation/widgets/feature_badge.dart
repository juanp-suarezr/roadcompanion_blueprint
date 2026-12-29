import 'package:flutter/material.dart';

/// Variante visual para [FeatureBadge].
enum FeatureBadgeVariant { pro, royalEnfield, freeQuota }

/// Pill pequeño de alto contraste para distinguir funciones `PRO` y exclusivas
/// de hardware Royal Enfield (`RE · TRIPPER` / `RE`).
class FeatureBadge extends StatelessWidget {
  final String label;
  final FeatureBadgeVariant variant;

  const FeatureBadge({
    super.key,
    required this.label,
    required this.variant,
  });

  /// Badge dorado/ámbar para funciones de Estela Pro.
  const FeatureBadge.pro({super.key, this.label = 'PRO'})
    : variant = FeatureBadgeVariant.pro;

  /// Badge distintivo para integraciones exclusivas de Royal Enfield Tripper Pod.
  const FeatureBadge.royalEnfield({super.key, this.label = 'RE · TRIPPER'})
    : variant = FeatureBadgeVariant.royalEnfield;

  /// Badge informativo para funciones con cuota gratuita diaria/mensual (ej. `1/día`).
  const FeatureBadge.freeQuota({super.key, required this.label})
    : variant = FeatureBadgeVariant.freeQuota;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;

    final Color accent;
    switch (variant) {
      case FeatureBadgeVariant.pro:
        accent = isDark ? const Color(0xFFF59E0B) : const Color(0xFFB45309);
        break;
      case FeatureBadgeVariant.royalEnfield:
        accent = isDark ? const Color(0xFFE05A6D) : const Color(0xFFBE123C);
        break;
      case FeatureBadgeVariant.freeQuota:
        accent = isDark ? const Color(0xFF38BDF8) : const Color(0xFF0369A1);
        break;
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7.0, vertical: 2.5),
      decoration: BoxDecoration(
        color: accent.withValues(alpha: isDark ? 0.14 : 0.10),
        borderRadius: BorderRadius.circular(6.0),
        border: Border.all(
          color: accent.withValues(alpha: isDark ? 0.55 : 0.45),
          width: 0.9,
        ),
      ),
      child: Text(
        label,
        maxLines: 1,
        softWrap: false,
        style: TextStyle(
          color: accent,
          fontSize: 9.5,
          fontWeight: FontWeight.w800,
          letterSpacing: 0.6,
          height: 1.15,
        ),
      ),
    );
  }
}
