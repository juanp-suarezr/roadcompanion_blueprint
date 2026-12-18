/// ID de producto de compra única (no consumible) para Estela Pro en Google Play Console.
const String kEstelaProProductId = 'estela_pro_lifetime';

/// Metadatos inmutables del producto Estela Pro consultados desde la tienda.
class ProProductDetails {
  final String id;
  final String title;
  final String description;
  final String priceLabel;
  final double? rawPrice;
  final String? currencyCode;

  const ProProductDetails({
    required this.id,
    required this.title,
    required this.description,
    required this.priceLabel,
    this.rawPrice,
    this.currencyCode,
  });

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is ProProductDetails &&
        other.id == id &&
        other.title == title &&
        other.description == description &&
        other.priceLabel == priceLabel &&
        other.rawPrice == rawPrice &&
        other.currencyCode == currencyCode;
  }

  @override
  int get hashCode =>
      Object.hash(id, title, description, priceLabel, rawPrice, currencyCode);
}

/// Estado normalizado de un evento de compra o restauración de la tienda.
enum BillingPurchaseStatus { pending, purchased, restored, canceled, error }

/// Evento emitido por [BillingRepository] ante actualizaciones de compra.
class BillingPurchaseEvent {
  final BillingPurchaseStatus status;
  final String productId;
  final String? purchaseId;
  final String? message;
  final DateTime timestamp;

  BillingPurchaseEvent({
    required this.status,
    required this.productId,
    this.purchaseId,
    this.message,
    DateTime? timestamp,
  }) : timestamp = timestamp ?? DateTime.now();
}

/// Contrato desacoplado de facturación para la compra única de Estela Pro.
abstract class BillingRepository {
  /// Inicializa la conexión con la tienda y comienza a escuchar eventos de compra.
  Future<bool> initialize();

  /// Consulta los detalles del producto Estela Pro (o `null` si no está disponible).
  Future<ProProductDetails?> fetchProProduct();

  /// Lanza el flujo de compra única no consumible de Estela Pro.
  Future<bool> buyPro();

  /// Solicita a la tienda restaurar compras previas asociadas a la cuenta del usuario.
  Future<void> restorePurchases();

  /// Flujo continuo de eventos de compra, restauración, cancelación o error.
  Stream<BillingPurchaseEvent> get purchaseEvents;

  /// Libera suscripciones y controladores internos.
  void dispose();
}
