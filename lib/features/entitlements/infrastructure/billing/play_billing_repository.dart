import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:in_app_purchase/in_app_purchase.dart';

import '../../domain/repositories/billing_repository.dart';

/// Implementación de [BillingRepository] sobre `in_app_purchase` (Google Play Billing).
///
/// Gestiona consultas de catálogo, compra única no consumible (`estela_pro_lifetime`),
/// restauración de compras y confirmación obligatoria (`completePurchase`), protegiendo
/// contra tienda no disponible, falta de conexión o producto aún no configurado.
class PlayBillingRepository implements BillingRepository {
  final String productId;
  final InAppPurchase? _injectedInAppPurchase;

  InAppPurchase? _inAppPurchase;
  ProductDetails? _cachedProductDetails;
  StreamSubscription<List<PurchaseDetails>>? _purchaseSub;
  final _eventsController = StreamController<BillingPurchaseEvent>.broadcast();

  bool _isAvailable = false;
  bool _isDisposed = false;

  PlayBillingRepository({
    this.productId = kEstelaProProductId,
    InAppPurchase? inAppPurchase,
  }) : _injectedInAppPurchase = inAppPurchase;

  InAppPurchase? _resolveClient() {
    if (_inAppPurchase != null) return _inAppPurchase;
    if (_injectedInAppPurchase != null) {
      _inAppPurchase = _injectedInAppPurchase;
      return _inAppPurchase;
    }
    if (kIsWeb) return null;
    try {
      _inAppPurchase = InAppPurchase.instance;
      return _inAppPurchase;
    } catch (_) {
      return null;
    }
  }

  @override
  Stream<BillingPurchaseEvent> get purchaseEvents => _eventsController.stream;

  @override
  Future<bool> initialize() async {
    if (_isDisposed) return false;
    final client = _resolveClient();
    if (client == null) {
      _isAvailable = false;
      return false;
    }

    try {
      _isAvailable = await client.isAvailable();
      if (_isAvailable && _purchaseSub == null) {
        _purchaseSub = client.purchaseStream.listen(
          (purchases) => unawaited(_handlePurchaseUpdates(purchases)),
          onError: (Object err) {
            _emitEvent(
              BillingPurchaseEvent(
                status: BillingPurchaseStatus.error,
                productId: productId,
                message: 'Error en el flujo de Google Play Billing: $err',
              ),
            );
          },
        );
      }
      return _isAvailable;
    } catch (_) {
      _isAvailable = false;
      return false;
    }
  }

  @override
  Future<ProProductDetails?> fetchProProduct() async {
    if (_isDisposed) return null;
    final client = _resolveClient();
    if (client == null) return null;

    try {
      if (!_isAvailable) {
        final ready = await initialize();
        if (!ready) return null;
      }

      final response = await client.queryProductDetails({productId});
      if (response.error != null || response.productDetails.isEmpty) {
        _cachedProductDetails = null;
        return null;
      }

      ProductDetails? match;
      for (final item in response.productDetails) {
        if (item.id == productId) {
          match = item;
          break;
        }
      }
      match ??= response.productDetails.first;
      _cachedProductDetails = match;

      return ProProductDetails(
        id: match.id,
        title: match.title,
        description: match.description,
        priceLabel: match.price,
        rawPrice: match.rawPrice,
        currencyCode: match.currencyCode,
      );
    } catch (_) {
      _cachedProductDetails = null;
      return null;
    }
  }

  @override
  Future<bool> buyPro() async {
    if (_isDisposed) return false;
    final client = _resolveClient();
    if (client == null) {
      _emitEvent(
        BillingPurchaseEvent(
          status: BillingPurchaseStatus.error,
          productId: productId,
          message: 'Tienda no disponible en este dispositivo.',
        ),
      );
      return false;
    }

    try {
      if (_cachedProductDetails == null) {
        await fetchProProduct();
      }
      final product = _cachedProductDetails;
      if (product == null) {
        _emitEvent(
          BillingPurchaseEvent(
            status: BillingPurchaseStatus.error,
            productId: productId,
            message:
                'Producto REstellar Pro no disponible por el momento. Verifica tu conexión o intenta más tarde.',
          ),
        );
        return false;
      }

      final purchaseParam = PurchaseParam(productDetails: product);
      return await client.buyNonConsumable(purchaseParam: purchaseParam);
    } catch (e) {
      _emitEvent(
        BillingPurchaseEvent(
          status: BillingPurchaseStatus.error,
          productId: productId,
          message: 'No se pudo iniciar la compra en Google Play: $e',
        ),
      );
      return false;
    }
  }

  @override
  Future<void> restorePurchases() async {
    if (_isDisposed) return;
    final client = _resolveClient();
    if (client == null) {
      _emitEvent(
        BillingPurchaseEvent(
          status: BillingPurchaseStatus.error,
          productId: productId,
          message: 'Tienda no disponible para restaurar compras.',
        ),
      );
      return;
    }

    try {
      if (!_isAvailable) {
        final ready = await initialize();
        if (!ready) {
          _emitEvent(
            BillingPurchaseEvent(
              status: BillingPurchaseStatus.error,
              productId: productId,
              message:
                  'No se pudo conectar con Google Play para restaurar compras.',
            ),
          );
          return;
        }
      }
      await client.restorePurchases();
    } catch (e) {
      _emitEvent(
        BillingPurchaseEvent(
          status: BillingPurchaseStatus.error,
          productId: productId,
          message: 'Error al restaurar compras: $e',
        ),
      );
    }
  }

  Future<void> _handlePurchaseUpdates(List<PurchaseDetails> purchases) async {
    final client = _resolveClient();
    for (final purchase in purchases) {
      if (purchase.productID != productId) continue;

      switch (purchase.status) {
        case PurchaseStatus.pending:
          _emitEvent(
            BillingPurchaseEvent(
              status: BillingPurchaseStatus.pending,
              productId: purchase.productID,
              purchaseId: purchase.purchaseID,
              message:
                  'Compra pendiente de confirmación en Google Play. Se activará automáticamente al acreditarse.',
            ),
          );
          break;
        case PurchaseStatus.purchased:
          _emitEvent(
            BillingPurchaseEvent(
              status: BillingPurchaseStatus.purchased,
              productId: purchase.productID,
              purchaseId: purchase.purchaseID,
              message: '¡REstellar Pro desbloqueado con éxito!',
            ),
          );
          break;
        case PurchaseStatus.restored:
          _emitEvent(
            BillingPurchaseEvent(
              status: BillingPurchaseStatus.restored,
              productId: purchase.productID,
              purchaseId: purchase.purchaseID,
              message: 'Compra de REstellar Pro restaurada correctamente.',
            ),
          );
          break;
        case PurchaseStatus.canceled:
          _emitEvent(
            BillingPurchaseEvent(
              status: BillingPurchaseStatus.canceled,
              productId: purchase.productID,
              purchaseId: purchase.purchaseID,
              message: 'Compra cancelada. Tu plan actual permanece sin cambios.',
            ),
          );
          break;
        case PurchaseStatus.error:
          _emitEvent(
            BillingPurchaseEvent(
              status: BillingPurchaseStatus.error,
              productId: purchase.productID,
              purchaseId: purchase.purchaseID,
              message:
                  purchase.error?.message ??
                  'Ocurrió un error al procesar la compra en Google Play.',
            ),
          );
          break;
      }

      if (purchase.pendingCompletePurchase && client != null) {
        try {
          await client.completePurchase(purchase);
        } catch (_) {
          // Proteger el stream ante fallos transitorios de confirmación
        }
      }
    }
  }

  void _emitEvent(BillingPurchaseEvent event) {
    if (!_isDisposed && !_eventsController.isClosed) {
      _eventsController.add(event);
    }
  }

  @override
  void dispose() {
    if (_isDisposed) return;
    _isDisposed = true;
    _purchaseSub?.cancel();
    _purchaseSub = null;
    _eventsController.close();
  }
}
