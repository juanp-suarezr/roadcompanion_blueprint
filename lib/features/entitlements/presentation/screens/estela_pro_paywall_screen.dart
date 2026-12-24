import 'dart:async';
import 'package:flutter/material.dart';

import '../../../../app/theme/app_colors.dart';
import '../../../../app/theme/app_typography.dart';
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
    if (!mounted) return;
    if (started) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            '¡Prueba gratis de REstellar Pro activada (7 días o 7 viajes)!',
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
    final tier = _entitlementService.currentTier;
    final bool isPro = tier == UserTier.pro || tier == UserTier.plus;
    final bool isTrial = tier == UserTier.trial && _entitlementService.isTrialActive;
    final bool canStartTrial =
        tier == UserTier.free && !_entitlementService.hasUsedTrial;
    final ProProductDetails? product = _billingController.proProduct;
    final bool isPending = _billingController.isPurchasePending;
    final bool isLoadingProduct = _billingController.isLoadingProduct;
    final bool isRestoring = _billingController.isRestoring;

    return Scaffold(
      backgroundColor: AppColors.nightBlue,
      appBar: AppBar(
        backgroundColor: AppColors.stormNavy,
        foregroundColor: AppColors.whiteSurface,
        elevation: 0,
        title: const Text(
          'REstellar Pro',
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
              isTrial: isTrial,
              daysRemaining: _entitlementService.trialDaysRemaining,
              tripsRemaining: _entitlementService.trialTripsRemaining,
            ),
            const SizedBox(height: 16),

            if (isPending) ...[
              _buildNoticeBanner(
                icon: Icons.hourglass_top_rounded,
                accentColor: AppColors.primaryGold,
                title: 'Compra pendiente de confirmación',
                message:
                    _billingController.statusMessage ??
                    'Esperando confirmación de Google Play. REstellar Pro se activará automáticamente al acreditarse.',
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
                    ? AppColors.cyanLuminous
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
                  foregroundColor: AppColors.cyanLuminous,
                  side: const BorderSide(
                    color: AppColors.cyanLuminous,
                    width: 1.4,
                  ),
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
                        ? AppColors.cyanLuminous
                        : AppColors.cardNavy,
                    foregroundColor: product != null
                        ? const Color(0xFF0B1220)
                        : AppColors.secondaryTextDark,
                    disabledBackgroundColor: AppColors.cardNavy,
                    disabledForegroundColor: AppColors.secondaryTextDark,
                    minimumSize: const Size.fromHeight(52),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                  icon: isLoadingProduct || isPending
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: AppColors.cyanLuminous,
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
                    color: AppColors.surfaceNavy,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: const Color(0xFF223C54)),
                  ),
                  child: const Text(
                    'La compra única de REstellar Pro estará disponible muy pronto en Google Play. Mientras tanto, disfruta la prueba gratis y todas las funciones base.',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: AppColors.silver,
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
                foregroundColor: AppColors.silver,
                minimumSize: const Size.fromHeight(44),
              ),
              icon: isRestoring
                  ? const SizedBox(
                      width: 15,
                      height: 15,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: AppColors.cyanLuminous,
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
      return 'Desbloquear REstellar Pro · ${product.priceLabel}';
    }
    return 'Desbloquear REstellar Pro';
  }

  Widget _buildHeroStatusCard({
    required UserTier tier,
    required bool isPro,
    required bool isTrial,
    required int daysRemaining,
    required int tripsRemaining,
  }) {
    final String badgeText;
    final String titleText;
    final String subtitleText;
    final Color accent;

    if (isPro) {
      badgeText = 'LICENCIA ACTIVA · ${tier.displayName.toUpperCase()}';
      titleText = 'Ya disfrutas de REstellar Pro';
      subtitleText =
          'Todas las funciones avanzadas de reconexión automática, analítica y exportación están desbloqueadas en este dispositivo.';
      accent = AppColors.cyanLuminous;
    } else if (isTrial) {
      badgeText = 'PRUEBA PRO ACTIVA';
      titleText =
          '$daysRemaining ${daysRemaining == 1 ? "día" : "días"} · $tripsRemaining ${tripsRemaining == 1 ? "viaje" : "viajes"} restantes';
      subtitleText =
          'Estás probando todas las ventajas de REstellar Pro. Desbloquéalo en un pago único para conservarlas sin límite.';
      accent = AppColors.cyanLuminous;
    } else {
      badgeText = 'PLAN ACTUAL · GRATIS';
      titleText = 'Lleva tu experiencia en ruta al siguiente nivel';
      subtitleText =
          'Pago único vitalicio sin suscripciones mensuales. Tu conexión BLE y reconexión en 1 toque siempre serán gratuitas.';
      accent = AppColors.electricBlue;
    }

    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: [
            AppColors.stormNavy,
            AppColors.cardNavy.withValues(alpha: 0.95),
          ],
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
              color: accent.withValues(alpha: 0.16),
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
            style: const TextStyle(
              color: AppColors.whiteSurface,
              fontSize: 20,
              fontWeight: FontWeight.w800,
              height: 1.2,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            subtitleText,
            style: const TextStyle(
              color: AppColors.silver,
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
                  style: const TextStyle(
                    color: AppColors.whiteSurface,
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
    const rows = <_ComparisonRowData>[
      _ComparisonRowData(
        feature: 'Conexión BLE Tripper + Google Maps / Waze',
        freeLabel: 'Incluido',
        proLabel: 'Incluido',
      ),
      _ComparisonRowData(
        feature: 'Reconexión al encender la moto',
        freeLabel: '1 toque',
        proLabel: 'Automática',
      ),
      _ComparisonRowData(
        feature: 'Filtros inteligentes de notificaciones',
        freeLabel: '—',
        proLabel: 'Incluido',
      ),
      _ComparisonRowData(
        feature: 'Perfiles visuales Día / Noche / Lluvia',
        freeLabel: 'Básico',
        proLabel: 'Alto contraste',
      ),
      _ComparisonRowData(
        feature: 'Historial ilimitado de tanqueadas',
        freeLabel: 'Básico',
        proLabel: 'Ilimitado',
      ),
      _ComparisonRowData(
        feature: 'Captura opcional de km y viajes GPS',
        freeLabel: '—',
        proLabel: 'Incluido',
      ),
      _ComparisonRowData(
        feature: 'Analítica y predicción de autonomía',
        freeLabel: '—',
        proLabel: 'Incluido',
      ),
      _ComparisonRowData(
        feature: 'Recordatorios múltiples de mantenimiento',
        freeLabel: '—',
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
        color: AppColors.stormNavy,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFF223C54)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Row(
            children: [
              Expanded(
                flex: 5,
                child: Text(
                  'GRATIS VS. RESTELLAR PRO',
                  style: TextStyle(
                    color: AppColors.silver,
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
                    color: AppColors.secondaryTextDark,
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
                    color: AppColors.cyanLuminous,
                    fontSize: 11,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
            ],
          ),
          const Divider(color: Color(0xFF223C54), height: 20),
          for (int i = 0; i < rows.length; i++) ...[
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Row(
                children: [
                  Expanded(
                    flex: 5,
                    child: Text(
                      rows[i].feature,
                      style: const TextStyle(
                        color: AppColors.whiteSurface,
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
                      style: const TextStyle(
                        color: AppColors.secondaryTextDark,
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
                      style: const TextStyle(
                        color: AppColors.cyanLuminous,
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            if (i < rows.length - 1)
              const Divider(color: Color(0xFF1A2F42), height: 1),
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
