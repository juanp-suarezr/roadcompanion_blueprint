import 'dart:async';
import 'package:flutter/foundation.dart';

import '../../infrastructure/billing/play_billing_repository.dart';
import '../repositories/billing_repository.dart';
import 'entitlement_service.dart';

/// Controlador que sincroniza [BillingRepository] con [EntitlementService].
///
/// Traduce eventos de Google Play Billing (`purchased`, `restored`, `pending`,
/// `canceled`, `error`) en cambios de entitlements seguros sin degradar nunca
/// una licencia Pro existente ante cancelaciones o errores de red.
class BillingSyncController extends ChangeNotifier {
  static BillingSyncController? _instance;

  static BillingSyncController get instance => _instance ??=
      BillingSyncController(
        entitlementService: EntitlementService.instance,
        billingRepository: PlayBillingRepository(),
        ownsRepository: true,
      );

  @visibleForTesting
  static void setMockInstance(BillingSyncController? mock) {
    _instance = mock;
  }

  @visibleForTesting
  static void resetForTesting() {
    _instance?.dispose();
    _instance = null;
  }

  final EntitlementService _entitlementService;
  final BillingRepository _billingRepository;
  final bool _ownsRepository;

  StreamSubscription<BillingPurchaseEvent>? _eventsSub;
  ProProductDetails? _proProduct;
  bool _initialized = false;
  bool _isDisposed = false;
  bool _isStoreAvailable = false;
  bool _isLoadingProduct = false;
  bool _isPurchasePending = false;
  bool _isRestoring = false;
  BillingPurchaseStatus? _lastPurchaseStatus;
  String? _statusMessage;

  BillingSyncController({
    required EntitlementService entitlementService,
    required BillingRepository billingRepository,
    bool ownsRepository = false,
  }) : _entitlementService = entitlementService,
       _billingRepository = billingRepository,
       _ownsRepository = ownsRepository;

  EntitlementService get entitlementService => _entitlementService;
  BillingRepository get billingRepository => _billingRepository;
  ProProductDetails? get proProduct => _proProduct;
  bool get isInitialized => _initialized;
  bool get isStoreAvailable => _isStoreAvailable;
  bool get isLoadingProduct => _isLoadingProduct;
  bool get isPurchasePending => _isPurchasePending;
  bool get isRestoring => _isRestoring;
  BillingPurchaseStatus? get lastPurchaseStatus => _lastPurchaseStatus;
  String? get statusMessage => _statusMessage;

  /// Inicializa la escucha de eventos de compra y carga el catálogo del producto Pro.
  Future<void> initialize() async {
    if (_isDisposed) return;

    if (!_initialized) {
      _initialized = true;
      _eventsSub = _billingRepository.purchaseEvents.listen(
        (event) => unawaited(_onPurchaseEvent(event)),
        onError: (_) {},
      );
    }

    await refreshProduct();
  }

  /// Consulta la disponibilidad de la tienda y el precio dinámico de Estela Pro.
  Future<void> refreshProduct() async {
    if (_isDisposed) return;
    _isLoadingProduct = true;
    _safeNotifyListeners();

    try {
      _isStoreAvailable = await _billingRepository.initialize();
      if (_isStoreAvailable) {
        _proProduct = await _billingRepository.fetchProProduct();
      } else {
        _proProduct = null;
      }
    } catch (_) {
      _isStoreAvailable = false;
      _proProduct = null;
    } finally {
      _isLoadingProduct = false;
      _safeNotifyListeners();
    }
  }

  /// Lanza la compra única de Estela Pro.
  Future<bool> purchasePro() async {
    if (_isDisposed) return false;
    _statusMessage = null;
    _safeNotifyListeners();

    try {
      final started = await _billingRepository.buyPro();
      if (!started && !_isDisposed && _statusMessage == null) {
        _statusMessage =
            'No se pudo abrir la ventana de compra. Verifica tu conexión con Google Play.';
        _safeNotifyListeners();
      }
      return started;
    } catch (_) {
      if (!_isDisposed) {
        _statusMessage =
            'No se pudo iniciar la compra. Tu plan actual permanece sin cambios.';
        _safeNotifyListeners();
      }
      return false;
    }
  }

  /// Solicita a Google Play restaurar compras previas.
  Future<void> restorePurchases() async {
    if (_isDisposed) return;
    _isRestoring = true;
    _statusMessage = 'Buscando compras previas en Google Play...';
    _safeNotifyListeners();

    try {
      await _billingRepository.restorePurchases();
    } catch (_) {
      if (!_isDisposed) {
        _statusMessage =
            'No se pudieron restaurar las compras en este momento. Intenta más tarde.';
      }
    } finally {
      _isRestoring = false;
      _safeNotifyListeners();
    }
  }

  Future<void> _onPurchaseEvent(BillingPurchaseEvent event) async {
    if (_isDisposed) return;
    _lastPurchaseStatus = event.status;

    switch (event.status) {
      case BillingPurchaseStatus.pending:
        // No otorgar Pro mientras el pago siga pendiente
        _isPurchasePending = true;
        _statusMessage =
            event.message ??
            'Compra pendiente de confirmación en Google Play. Te avisaremos al acreditarse.';
        _safeNotifyListeners();
        break;

      case BillingPurchaseStatus.purchased:
      case BillingPurchaseStatus.restored:
        _isPurchasePending = false;
        _isRestoring = false;
        await _entitlementService.grantPro(syncedAt: event.timestamp);
        if (_isDisposed) return;
        _statusMessage =
            event.message ??
            (event.status == BillingPurchaseStatus.restored
                ? 'REstellar Pro restaurado correctamente.'
                : '¡REstellar Pro desbloqueado de por vida!');
        _safeNotifyListeners();
        break;

      case BillingPurchaseStatus.canceled:
        _isPurchasePending = false;
        _isRestoring = false;
        _statusMessage =
            event.message ??
            'Compra cancelada. Tu plan actual permanece sin cambios.';
        _safeNotifyListeners();
        break;

      case BillingPurchaseStatus.error:
        _isPurchasePending = false;
        _isRestoring = false;
        _statusMessage =
            event.message ??
            'No se pudo completar la operación en Google Play. Tu plan actual no cambió.';
        _safeNotifyListeners();
        break;
    }
  }

  void _safeNotifyListeners() {
    if (!_isDisposed) {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    if (_isDisposed) return;
    _isDisposed = true;
    _eventsSub?.cancel();
    _eventsSub = null;
    if (_ownsRepository) {
      _billingRepository.dispose();
    }
    super.dispose();
  }
}
