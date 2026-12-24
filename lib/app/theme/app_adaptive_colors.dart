import 'package:flutter/material.dart';

import 'app_colors.dart';

/// Tokens cromáticos adaptativos Claro/Oscuro para mantener coherencia visual
/// y alto contraste en todas las subpantallas de REstellar.
class AppAdaptiveColors {
  final bool isDark;

  const AppAdaptiveColors._(this.isDark);

  factory AppAdaptiveColors.of(BuildContext context) {
    return AppAdaptiveColors._(Theme.of(context).brightness == Brightness.dark);
  }

  // Fondos y superficies
  Color get pageBg => isDark ? AppColors.nightBlue : AppColors.lightBackground;
  Color get appBarBg => isDark ? AppColors.stormNavy : AppColors.whiteSurface;
  Color get appBarFg =>
      isDark ? AppColors.whiteSurface : AppColors.primaryTextLight;
  Color get cardBg => isDark ? AppColors.stormNavy : AppColors.whiteSurface;
  Color get cardElevatedBg =>
      isDark ? AppColors.cardNavy : AppColors.whiteSurface;
  Color get surfaceInset =>
      isDark ? AppColors.surfaceNavy : AppColors.lightSurfaceVariant;
  Color get fieldBg =>
      isDark ? AppColors.nightBlue : const Color(0xFFF8FAFC);
  Color get sheetBg => isDark ? AppColors.stormNavy : AppColors.whiteSurface;
  Color get liveBannerBg =>
      isDark ? const Color(0xFF0E2A22) : const Color(0xFFECFDF5);

  List<Color> get headerGradient => isDark
      ? [AppColors.stormNavy, AppColors.cardNavy.withValues(alpha: 0.95)]
      : [AppColors.whiteSurface, const Color(0xFFEFF6FF)];

  // Bordes y divisores
  Color get border =>
      isDark ? const Color(0xFF223C54) : const Color(0xFFD5DFE9);
  Color get borderStrong =>
      isDark ? const Color(0xFF2B4B68) : const Color(0xFFBCCAD8);

  // Tipografía
  Color get textPrimary =>
      isDark ? AppColors.whiteSurface : AppColors.primaryTextLight;
  Color get textSecondary =>
      isDark ? AppColors.silver : AppColors.secondaryTextLight;
  Color get textMuted =>
      isDark ? AppColors.secondaryTextDark : const Color(0xFF64748B);

  // Acentos y semántica
  Color get accent =>
      isDark ? AppColors.cyanLuminous : const Color(0xFF0284C7);
  Color get onAccent => isDark ? const Color(0xFF0B1220) : Colors.white;
  Color get gold => isDark ? AppColors.primaryGold : const Color(0xFFB45309);
  Color get success =>
      isDark ? const Color(0xFF4CD97B) : const Color(0xFF15803D);
  Color get danger =>
      isDark ? const Color(0xFFFF6B6B) : const Color(0xFFDC2626);
  Color get dangerMuted =>
      isDark ? const Color(0xFFE05A6D) : const Color(0xFFDC2626);

  // Chips
  Color get chipSelectedBg => accent;
  Color get chipSelectedFg => onAccent;
  Color get chipGoldSelectedBg => gold;
  Color get chipGoldSelectedFg =>
      isDark ? const Color(0xFF0B1220) : Colors.white;
  Color get chipUnselectedBg =>
      isDark ? AppColors.surfaceNavy : AppColors.lightSurfaceVariant;
  Color get chipUnselectedFg => textPrimary;
}

extension AppAdaptiveColorsContext on BuildContext {
  AppAdaptiveColors get adaptiveColors => AppAdaptiveColors.of(this);
}
