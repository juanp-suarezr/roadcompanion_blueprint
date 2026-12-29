import 'dart:async';
import 'package:flutter/material.dart';

import '../../../../app/theme/app_adaptive_colors.dart';
import '../../../../app/theme/app_colors.dart';
import '../../../../app/theme/app_typography.dart';
import '../../../../core/network/auth_service.dart';
import '../../../../core/network/sync_service.dart';
import '../../domain/entities/user_tier.dart';
import '../../domain/repositories/billing_repository.dart';
import '../../domain/services/billing_sync_controller.dart';
import '../../domain/services/entitlement_service.dart';

/// Pantalla de comparación Gratis vs. Estela Pro, activación de prueba offline,
/// compra única vitalicia en Google Play y restauración de compras.
class EstelaProPaywallScreen extends StatefulWidget {
  final EntitlementService? entitlementService;
  final BillingSyncController? billingController;

  const EstelaProPaywallScreen({
    super.key,
    this.entitlementService,
    this.billingController,
  });

  @override
  State<EstelaProPaywallScreen> createState() => _EstelaProPaywallScreenState();
}

class _EstelaProPaywallScreenState extends State<EstelaProPaywallScreen> {
  late final EntitlementService _entitlementService;
  late final BillingSyncController _billingController;

  @override
  void initState() {
    super.initState();
    _entitlementService =
        widget.entitlementService ?? EntitlementService.instance;
    _billingController =
        widget.billingController ?? BillingSyncController.instance;

    _entitlementService.addListener(_onStateChanged);
    _billingController.addListener(_onStateChanged);

    unawaited(_bootstrap());
  }

  Future<void> _bootstrap() async {
    if (!_entitlementService.isInitialized) {
      await _entitlementService.initialize();
    }
    if (!_billingController.isInitialized ||
        _billingController.proProduct == null) {
      await _billingController.initialize();
    }
  }

  void _onStateChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _entitlementService.removeListener(_onStateChanged);
    _billingController.removeListener(_onStateChanged);
    super.dispose();
  }

  Future<void> _handleStartTrial() async {
    final started = await _entitlementService.startTrial();
    if (started) {
      try {
        final auth = AuthService.instance;
        final token = auth.isInitialized ? auth.bearerToken : null;
        if (token != null && token.isNotEmpty) {
          unawaited(
            SyncService.instance.pushSubscriptionSnapshot(
              bearerToken: token,
              entitlementService: _entitlementService,
            ),
          );
        }
      } catch (_) {}
    }
    if (!mounted) return;
    if (started) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            '¡Prueba gratis de REstelar Pro activada (7 días o 7 viajes)!',
          ),
          backgroundColor: AppColors.deepBlue,
        ),
      );
    }
  }

  Future<void> _handlePurchasePro() async {
    await _billingController.purchasePro();
  }

  Future<void> _handleRestorePurchases() async {
    await _billingController.restorePurchases();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.adaptiveColors;
    final tier = _entitlementService.currentTier;
    final bool isFocusGroupPro = _entitlementService.isFocusGroupProActive;
    final bool isPro = tier == UserTier.pro || tier == UserTier.plus;
    final bool isTrial =
        !isFocusGroupPro &&
        tier == UserTier.trial &&
        _entitlementService.isTrialActive;
    final bool canStartTrial =
        !isFocusGroupPro &&
        tier == UserTier.free &&
        !_entitlementService.hasUsedTrial;
    final ProProductDetails? product = _billingController.proProduct;
    final bool isPending = _billingController.isPurchasePending;
    final bool isLoadingProduct = _billingController.isLoadingProduct;
    final bool isRestoring = _billingController.isRestoring;

    return Scaffold(
      backgroundColor: c.pageBg,
      appBar: AppBar(
        backgroundColor: c.appBarBg,
        foregroundColor: c.appBarFg,
        elevation: 0,
        title: const Text(
          'REstelar Pro',
          style: TextStyle(fontWeight: FontWeight.w800),
        ),
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 28),
          children: [
            _buildHeroStatusCard(
              tier: tier,
              isPro: isPro,
              isFocusGroupPro: isFocusGroupPro,
              isTrial: isTrial,
              daysRemaining: _entitlementService.trialDaysRemaining,
              tripsRemaining: _entitlementService.trialTripsRemaining,
            ),
            const SizedBox(height: 16),

            if (isPending) ...[
              _buildNoticeBanner(
                icon: Icons.hourglass_top_rounded,
                accentColor: c.gold,
                title: 'Compra pendiente de confirmación',
                message:
                    _billingController.statusMessage ??
                    'Esperando confirmación de Google Play. REstelar Pro se activará automáticamente al acreditarse.',
              ),
              const SizedBox(height: 14),
            ] else if (_billingController.statusMessage != null &&
                _billingController.statusMessage!.trim().isNotEmpty &&
                (_billingController.lastPurchaseStatus ==
                        BillingPurchaseStatus.purchased ||
                    _billingController.lastPurchaseStatus ==
                        BillingPurchaseStatus.restored ||
                    product != null)) ...[
              _buildNoticeBanner(
                icon:
                    _billingController.lastPurchaseStatus ==
                            BillingPurchaseStatus.purchased ||
                        _billingController.lastPurchaseStatus ==
                            BillingPurchaseStatus.restored
                    ? Icons.verified_rounded
                    : Icons.info_outline_rounded,
                accentColor:
                    _billingController.lastPurchaseStatus ==
                            BillingPurchaseStatus.purchased ||
                        _billingController.lastPurchaseStatus ==
                            BillingPurchaseStatus.restored
                    ? c.accent
                    : AppColors.electricBlue,
                title: 'Estado de tienda',
                message: _billingController.statusMessage!,
              ),
              const SizedBox(height: 14),
            ],

            _buildComparisonCard(),
            const SizedBox(height: 20),

            if (canStartTrial) ...[
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  foregroundColor: c.accent,
                  side: BorderSide(color: c.accent, width: 1.4),
                  minimumSize: const Size.fromHeight(48),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
                icon: const Icon(Icons.bolt_rounded, size: 20),
                label: const Text(
                  'Iniciar prueba gratis (7 días o 7 viajes)',
                  style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700),
                ),
                onPressed: isPending ? null : _handleStartTrial,
              ),
              const SizedBox(height: 12),
            ],

            if (!isPro) ...[
              if (product != null || isLoadingProduct || isPending) ...[
                ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: product != null
                        ? c.accent
                        : c.surfaceInset,
                    foregroundColor: product != null
                        ? c.onAccent
                        : c.textMuted,
                    disabledBackgroundColor: c.surfaceInset,
                    disabledForegroundColor: c.textMuted,
                    minimumSize: const Size.fromHeight(52),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                  icon: isLoadingProduct || isPending
                      ? SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: c.accent,
                          ),
                        )
                      : const Icon(Icons.workspace_premium_rounded, size: 20),
                  label: Text(
                    _buildBuyButtonLabel(
                      product: product,
                      isLoading: isLoadingProduct,
                      isPending: isPending,
                    ),
                    style: const TextStyle(
                      fontSize: 14.5,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  onPressed:
                      (product != null && !isPending && !isLoadingProduct)
                      ? _handlePurchasePro
                      : null,
                ),
              ] else ...[
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 12,
                  ),
                  decoration: BoxDecoration(
                    color: c.cardBg,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: c.border),
                  ),
                  child: Text(
                    'La compra única de REstelar Pro estará disponible muy pronto en Google Play. Mientras tanto, disfruta la prueba gratis y todas las funciones base.',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: c.textSecondary,
                      fontSize: 12.5,
                      height: 1.35,
                    ),
                  ),
                ),
              ],
              const SizedBox(height: 10),
            ],

            TextButton.icon(
              style: TextButton.styleFrom(
                foregroundColor: c.textSecondary,
                minimumSize: const Size.fromHeight(44),
              ),
              icon: isRestoring
                  ? SizedBox(
                      width: 15,
                      height: 15,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: c.accent,
                      ),
                    )
                  : const Icon(Icons.restore_rounded, size: 18),
              label: Text(
                isRestoring ? 'Restaurando compras...' : 'Restaurar compras',
                style: const TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
              onPressed: (isRestoring || isPending)
                  ? null
                  : _handleRestorePurchases,
            ),
          ],
        ),
      ),
    );
  }

  String _buildBuyButtonLabel({
    required ProProductDetails? product,
    required bool isLoading,
    required bool isPending,
  }) {
    if (isPending) return 'Compra pendiente en Google Play...';
    if (isLoading) return 'Consultando precio en Google Play...';
    if (product != null) {
      return 'Desbloquear REstelar Pro · ${product.priceLabel}';
    }
    return 'Desbloquear REstelar Pro';
  }

  Widget _buildHeroStatusCard({
    required UserTier tier,
    required bool isPro,
    required bool isFocusGroupPro,
    required bool isTrial,
    required int daysRemaining,
    required int tripsRemaining,
  }) {
    final c = context.adaptiveColors;
    final String badgeText;
    final String titleText;
    final String subtitleText;
    final Color accent;

    if (isFocusGroupPro) {
      badgeText = 'ACCESO PRO ACTIVO · BETA FOCUS GROUP';
      titleText = 'Acceso Pro completo desbloqueado';
      subtitleText =
          'Gracias por probar la beta de REstelar. Todas las funciones Pro (Cockpit ilimitado, tramos GPS, analítica y autonomía) están activas para este Focus Group.';
      accent = c.accent;
    } else if (isPro) {
      badgeText = 'LICENCIA ACTIVA · ${tier.displayName.toUpperCase()}';
      titleText = 'Ya disfrutas de REstelar Pro';
      subtitleText =
          'Todas las funciones avanzadas de reconexión automática, analítica y exportación están desbloqueadas en este dispositivo.';
      accent = c.accent;
    } else if (isTrial) {
      badgeText = 'PRUEBA PRO ACTIVA';
      titleText =
          '$daysRemaining ${daysRemaining == 1 ? "día" : "días"} · $tripsRemaining ${tripsRemaining == 1 ? "viaje" : "viajes"} restantes';
      subtitleText =
          'Estás probando todas las ventajas de REstelar Pro. Desbloquéalo en un pago único para conservarlas sin límite.';
      accent = c.accent;
    } else {
      badgeText = 'PLAN ACTUAL · GRATIS';
      titleText = 'Lleva tu experiencia en ruta al siguiente nivel';
      subtitleText =
          'Pago único vitalicio sin suscripciones mensuales. Tu conexión BLE y reconexión en 1 toque siempre serán gratuitas.';
      accent = c.isDark ? AppColors.electricBlue : c.accent;
    }

    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: c.headerGradient,
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: accent.withValues(alpha: 0.55), width: 1.2),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            decoration: BoxDecoration(
              color: accent.withValues(alpha: 0.14),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: accent.withValues(alpha: 0.45)),
            ),
            child: Text(
              badgeText,
              style: AppTypography.badgeLabel.copyWith(
                color: accent,
                letterSpacing: 1.0,
              ),
            ),
          ),
          const SizedBox(height: 12),
          Text(
            titleText,
            style: TextStyle(
              color: c.textPrimary,
              fontSize: 20,
              fontWeight: FontWeight.w800,
              height: 1.2,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            subtitleText,
            style: TextStyle(
              color: c.textSecondary,
              fontSize: 13,
              height: 1.4,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildNoticeBanner({
    required IconData icon,
    required Color accentColor,
    required String title,
    required String message,
  }) {
    final c = context.adaptiveColors;
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: accentColor.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: accentColor.withValues(alpha: 0.45)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, color: accentColor, size: 20),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    color: accentColor,
                    fontSize: 12.5,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  message,
                  style: TextStyle(
                    color: c.textPrimary,
                    fontSize: 12,
                    height: 1.35,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildComparisonCard() {
    final c = context.adaptiveColors;
    const rows = <_ComparisonRowData>[
      _ComparisonRowData(
        feature: 'Conexión BLE Tripper + Google Maps / Waze',
        freeLabel: 'Incluido',
        proLabel: 'Incluido',
      ),
      _ComparisonRowData(
        feature: 'Tanqueadas e historial básico',
        freeLabel: 'Ilimitado',
        proLabel: 'Ilimitado',
      ),
      _ComparisonRowData(
        feature: 'Cockpit en vivo (velocímetro / GPS)',
        freeLabel: '1/día · 15/mes',
        proLabel: 'Ilimitado',
      ),
      _ComparisonRowData(
        feature: 'Tramos GPS y rutas',
        freeLabel: '—',
        proLabel: 'Ilimitados',
      ),
      _ComparisonRowData(
        feature: 'Autonomía estimada y analítica',
        freeLabel: '—',
        proLabel: 'Exclusivo Pro',
      ),
      _ComparisonRowData(
        feature: 'Reconexión al encender la moto',
        freeLabel: '1 toque',
        proLabel: 'Automática',
      ),
      _ComparisonRowData(
        feature: 'Alertas en Tripper (llamadas, clima y vía)',
        freeLabel: 'Incluido',
        proLabel: 'Incluido',
      ),
      _ComparisonRowData(
        feature: 'Recordatorios de mantenimiento y SOAT',
        freeLabel: 'Básico',
        proLabel: 'Ilimitados',
      ),
      _ComparisonRowData(
        feature: 'Exportación de rutas .gpx',
        freeLabel: '—',
        proLabel: 'Incluido',
      ),
    ];

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: c.cardBg,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: c.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                flex: 5,
                child: Text(
                  'GRATIS VS. RESTELAR PRO',
                  style: TextStyle(
                    color: c.textSecondary,
                    fontSize: 11.5,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 1.0,
                  ),
                ),
              ),
              Expanded(
                flex: 2,
                child: Text(
                  'GRATIS',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: c.textMuted,
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              Expanded(
                flex: 2,
                child: Text(
                  'PRO',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: c.accent,
                    fontSize: 11,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
            ],
          ),
          Divider(color: c.border, height: 20),
          for (int i = 0; i < rows.length; i++) ...[
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Row(
                children: [
                  Expanded(
                    flex: 5,
                    child: Text(
                      rows[i].feature,
                      style: TextStyle(
                        color: c.textPrimary,
                        fontSize: 12.5,
                        height: 1.25,
                      ),
                    ),
                  ),
                  Expanded(
                    flex: 2,
                    child: Text(
                      rows[i].freeLabel,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: c.textMuted,
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  Expanded(
                    flex: 2,
                    child: Text(
                      rows[i].proLabel,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: c.accent,
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            if (i < rows.length - 1)
              Divider(
                color: c.border.withValues(alpha: 0.6),
                height: 1,
              ),
          ],
        ],
      ),
    );
  }
}

class _ComparisonRowData {
  final String feature;
  final String freeLabel;
  final String proLabel;

  const _ComparisonRowData({
    required this.feature,
    required this.freeLabel,
    required this.proLabel,
  });
}
