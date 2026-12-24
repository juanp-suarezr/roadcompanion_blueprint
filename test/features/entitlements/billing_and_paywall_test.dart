import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:road_companion/features/entitlements/domain/entities/entitlement_snapshot.dart';
import 'package:road_companion/features/entitlements/domain/entities/feature_key.dart';
import 'package:road_companion/features/entitlements/domain/entities/user_tier.dart';
import 'package:road_companion/features/entitlements/domain/repositories/billing_repository.dart';
import 'package:road_companion/features/entitlements/domain/repositories/entitlement_repository.dart';
import 'package:road_companion/features/entitlements/domain/services/billing_sync_controller.dart';
import 'package:road_companion/features/entitlements/domain/services/entitlement_service.dart';
import 'package:road_companion/features/entitlements/presentation/screens/estela_pro_paywall_screen.dart';

class _InMemoryEntitlementRepo implements EntitlementRepository {
  EntitlementSnapshot? _stored;

  @override
  Future<EntitlementSnapshot?> load() async => _stored;

  @override
  Future<void> save(EntitlementSnapshot snapshot) async {
    _stored = snapshot;
  }

  @override
  Future<void> clear() async => _stored = null;
}

class FakeBillingRepository implements BillingRepository {
  final _eventsCtrl = StreamController<BillingPurchaseEvent>.broadcast();

  bool storeAvailable = true;
  ProProductDetails? product = const ProProductDetails(
    id: kEstelaProProductId,
    title: 'Estela Pro',
    description: 'Desbloqueo vitalicio de Estela Pro',
    priceLabel: r'$19.900',
    rawPrice: 19900,
    currencyCode: 'COP',
  );
  int buyCalls = 0;
  int restoreCalls = 0;
  BillingPurchaseStatus? autoEmitOnBuy;
  BillingPurchaseStatus? autoEmitOnRestore;

  @override
  Stream<BillingPurchaseEvent> get purchaseEvents => _eventsCtrl.stream;

  @override
  Future<bool> initialize() async => storeAvailable;

  @override
  Future<ProProductDetails?> fetchProProduct() async =>
      storeAvailable ? product : null;

  @override
  Future<bool> buyPro() async {
    buyCalls++;
    if (!storeAvailable || product == null) return false;
    if (autoEmitOnBuy != null) {
      emit(
        BillingPurchaseEvent(
          status: autoEmitOnBuy!,
          productId: product!.id,
          purchaseId: 'fake_tx_$buyCalls',
        ),
      );
    }
    return true;
  }

  @override
  Future<void> restorePurchases() async {
    restoreCalls++;
    if (autoEmitOnRestore != null) {
      emit(
        BillingPurchaseEvent(
          status: autoEmitOnRestore!,
          productId: kEstelaProProductId,
          purchaseId: 'fake_restore_$restoreCalls',
        ),
      );
    }
  }

  void emit(BillingPurchaseEvent event) {
    if (!_eventsCtrl.isClosed) {
      _eventsCtrl.add(event);
    }
  }

  @override
  void dispose() {
    _eventsCtrl.close();
  }
}

void main() {
  group('BillingSyncController - Sincronización con EntitlementService', () {
    late _InMemoryEntitlementRepo entitlementRepo;
    late EntitlementService entitlementService;
    late FakeBillingRepository billingRepo;
    late BillingSyncController controller;
    late DateTime now;

    setUp(() async {
      now = DateTime(2026, 12, 17, 20, 0);
      entitlementRepo = _InMemoryEntitlementRepo();
      entitlementService = EntitlementService(
        repository: entitlementRepo,
        clock: () => now,
      );
      await entitlementService.initialize();

      billingRepo = FakeBillingRepository();
      controller = BillingSyncController(
        entitlementService: entitlementService,
        billingRepository: billingRepo,
      );
      await controller.initialize();
    });

    tearDown(() {
      controller.dispose();
      billingRepo.dispose();
      entitlementService.dispose();
    });

    test(
      'Compra exitosa (purchased) otorga UserTier.pro y habilita FeatureKey.autoReconnectBle',
      () async {
        expect(entitlementService.currentTier, equals(UserTier.free));
        expect(
          entitlementService.hasAccess(FeatureKey.autoReconnectBle),
          isFalse,
        );

        billingRepo.autoEmitOnBuy = BillingPurchaseStatus.purchased;
        final started = await controller.purchasePro();
        await Future<void>.delayed(const Duration(milliseconds: 20));

        expect(started, isTrue);
        expect(billingRepo.buyCalls, equals(1));
        expect(entitlementService.currentTier, equals(UserTier.pro));
        expect(entitlementService.snapshot.lastBillingSyncAt, isNotNull);
        expect(
          entitlementService.hasAccess(FeatureKey.autoReconnectBle),
          isTrue,
        );
        expect(controller.isPurchasePending, isFalse);
      },
    );

    test('Restauración (restored) otorga UserTier.pro', () async {
      expect(entitlementService.currentTier, equals(UserTier.free));

      billingRepo.autoEmitOnRestore = BillingPurchaseStatus.restored;
      await controller.restorePurchases();
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(billingRepo.restoreCalls, equals(1));
      expect(entitlementService.currentTier, equals(UserTier.pro));
      expect(entitlementService.hasAccess(FeatureKey.autoReconnectBle), isTrue);
    });

    test(
      'Compra pendiente (pending) mantiene el tier actual y expone estado de espera',
      () async {
        billingRepo.autoEmitOnBuy = BillingPurchaseStatus.pending;
        await controller.purchasePro();
        await Future<void>.delayed(const Duration(milliseconds: 20));

        expect(entitlementService.currentTier, equals(UserTier.free));
        expect(
          entitlementService.hasAccess(FeatureKey.autoReconnectBle),
          isFalse,
        );
        expect(controller.isPurchasePending, isTrue);
        expect(controller.statusMessage, contains('pendiente'));
      },
    );

    test(
      'Cancelación y error no bloquean ni degradan un UserTier.pro existente',
      () async {
        await entitlementService.grantPro();
        expect(entitlementService.currentTier, equals(UserTier.pro));

        billingRepo.emit(
          BillingPurchaseEvent(
            status: BillingPurchaseStatus.canceled,
            productId: kEstelaProProductId,
          ),
        );
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(entitlementService.currentTier, equals(UserTier.pro));
        expect(controller.isPurchasePending, isFalse);

        billingRepo.emit(
          BillingPurchaseEvent(
            status: BillingPurchaseStatus.error,
            productId: kEstelaProProductId,
            message: 'Error de red temporal',
          ),
        );
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(entitlementService.currentTier, equals(UserTier.pro));
        expect(
          entitlementService.hasAccess(FeatureKey.autoReconnectBle),
          isTrue,
        );
        expect(controller.statusMessage, equals('Error de red temporal'));
      },
    );
  });

  group('EstelaProPaywallScreen - Pruebas de Interfaz y Estados', () {
    late _InMemoryEntitlementRepo entitlementRepo;
    late EntitlementService entitlementService;
    late FakeBillingRepository billingRepo;
    late BillingSyncController controller;
    late DateTime now;

    setUp(() async {
      now = DateTime(2026, 12, 17, 20, 0);
      entitlementRepo = _InMemoryEntitlementRepo();
      entitlementService = EntitlementService(
        repository: entitlementRepo,
        clock: () => now,
      );
      await entitlementService.initialize();

      billingRepo = FakeBillingRepository();
      controller = BillingSyncController(
        entitlementService: entitlementService,
        billingRepository: billingRepo,
      );
    });

    tearDown(() {
      controller.dispose();
      billingRepo.dispose();
      entitlementService.dispose();
    });

    testWidgets(
      'Muestra comparación Gratis vs Pro, precio dinámico, estado pending y oculta botón de prueba cuando Trial ya fue consumido o el usuario es Pro',
      (tester) async {
        tester.view.physicalSize = const Size(1080, 2400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        await tester.pumpWidget(
          MaterialApp(
            home: EstelaProPaywallScreen(
              entitlementService: entitlementService,
              billingController: controller,
            ),
          ),
        );
        await tester.pumpAndSettle();

        // 1. Plan Gratis sin Trial usado -> muestra botón de prueba, compra con precio dinámico y restaurar
        expect(find.text('GRATIS VS. RESTELLAR PRO'), findsOneWidget);
        expect(
          find.text('Iniciar prueba gratis (7 días o 7 viajes)'),
          findsOneWidget,
        );
        expect(
          find.text(r'Desbloquear REstellar Pro · $19.900'),
          findsOneWidget,
        );
        expect(find.text('Restaurar compras'), findsOneWidget);

        // 2. Activar Trial -> oculta botón de prueba y muestra días/viajes restantes
        await tester.ensureVisible(
          find.text('Iniciar prueba gratis (7 días o 7 viajes)'),
        );
        await tester.tap(find.text('Iniciar prueba gratis (7 días o 7 viajes)'));
        await tester.pumpAndSettle();

        expect(
          find.text('Iniciar prueba gratis (7 días o 7 viajes)'),
          findsNothing,
        );
        expect(find.textContaining('7 días · 7 viajes restantes'), findsOneWidget);

        // 3. Expirar Trial (regresa a free, pero trialStartedAt != null) -> el botón de prueba sigue oculto
        now = now.add(const Duration(days: 8));
        await entitlementService.initialize();
        await tester.pumpAndSettle();

        expect(
          find.text('Iniciar prueba gratis (7 días o 7 viajes)'),
          findsNothing,
        );

        // 4. Compra pendiente -> muestra banner de espera sin otorgar Pro
        billingRepo.autoEmitOnBuy = BillingPurchaseStatus.pending;
        await tester.ensureVisible(
          find.text(r'Desbloquear REstellar Pro · $19.900'),
        );
        await tester.tap(find.text(r'Desbloquear REstellar Pro · $19.900'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        expect(find.text('Compra pendiente de confirmación'), findsOneWidget);
        expect(entitlementService.currentTier, equals(UserTier.free));

        // 5. Confirmación de compra -> pasa a Pro, oculta compra y prueba
        billingRepo.emit(
          BillingPurchaseEvent(
            status: BillingPurchaseStatus.purchased,
            productId: kEstelaProProductId,
          ),
        );
        await tester.pumpAndSettle();

        expect(entitlementService.currentTier, equals(UserTier.pro));
        expect(find.text('Ya disfrutas de REstellar Pro'), findsOneWidget);
        expect(
          find.text('Iniciar prueba gratis (7 días o 7 viajes)'),
          findsNothing,
        );
        expect(
          find.textContaining('Desbloquear REstellar Pro'),
          findsNothing,
        );
      },
    );

    testWidgets(
      'Maneja tienda sin conexión en versión beta ocultando errores técnicos y manteniendo la prueba gratis',
      (tester) async {
        tester.view.physicalSize = const Size(1080, 2400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        billingRepo.storeAvailable = false;

        await tester.pumpWidget(
          MaterialApp(
            home: EstelaProPaywallScreen(
              entitlementService: entitlementService,
              billingController: controller,
            ),
          ),
        );
        await tester.pumpAndSettle();

        // En APK beta sin tienda no muestra botón "(sin conexión)" ni errores técnicos
        expect(
          find.text('Iniciar prueba gratis (7 días o 7 viajes)'),
          findsOneWidget,
        );
        expect(find.textContaining('(sin conexión)'), findsNothing);
        expect(
          find.textContaining('Sin conexión con Google Play'),
          findsNothing,
        );
        expect(
          find.textContaining(
            'La compra única de REstellar Pro estará disponible muy pronto en Google Play',
          ),
          findsOneWidget,
        );
      },
    );
  });
}
