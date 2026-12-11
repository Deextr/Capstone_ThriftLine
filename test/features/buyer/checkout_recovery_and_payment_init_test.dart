import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:thriftline/core/routes/paymongo_return_coordinator.dart';
import 'package:thriftline/core/routes/route_names.dart';
import 'package:thriftline/core/services/shared_preferences_service.dart';
import 'package:thriftline/features/buyer/controllers/buyer_orders_controller.dart';
import 'package:thriftline/features/buyer/controllers/checkout_controller.dart';
import 'package:thriftline/features/buyer/data/cart_shop_group.dart';
import 'package:thriftline/features/buyer/data/checkout_payment_errors.dart';
import 'package:thriftline/features/buyer/data/order_query.dart';
import 'package:thriftline/features/buyer/data/paymongo_checkout.dart';
import 'package:thriftline/features/buyer/data/paymongo_pending_checkout_store.dart';
import 'package:thriftline/features/buyer/domain/checkout_origin.dart';
import 'package:thriftline/features/buyer/domain/payment_checkout_context.dart';
import 'package:thriftline/features/buyer/presentation/screens/checkout_screen.dart';
import 'package:thriftline/features/buyer/presentation/widgets/payment_checkout_body.dart';
import 'package:thriftline/models/enums.dart';
import 'package:thriftline/models/order_model.dart';
import 'package:thriftline/models/product_model.dart';
import 'package:thriftline/providers/cart_provider.dart';

OrderModel _fixedOrder({
  String id = 'order-fixed-1',
  String status = 'pending',
  String checkoutSource = 'buy_now',
  List<Map<String, dynamic>>? payments,
  DateTime? createdAt,
}) {
  return OrderModel.fromSupabase({
    'order_id': id,
    'order_number': 'TL-261210-FIXED',
    'buyer_id': 'buyer-1',
    'seller_id': 'seller-1',
    'order_status': status,
    'order_type': 'fixed_price',
    'checkout_source': checkoutSource,
    'subtotal': 100,
    'shipping_fee': 40,
    'platform_fee': 2,
    'total_amount': 142,
    'shipping_address': {
      'formatted': '123 Main St, Davao City',
      'phone_number': '09171234567',
      'recipient_name': 'Buyer Test',
    },
    'items': [
      {
        'order_item_id': 'item-1',
        'product_id': 'prod-1',
        'title': 'Vintage Denim Jacket',
        'unit_price': 100,
        'quantity': 1,
        'line_total': 100,
      },
    ],
    'payments': ?payments,
    'created_at': (createdAt ?? DateTime.now()).toUtc().toIso8601String(),
  });
}

OrderModel _auctionOrder({
  String id = 'order-auc-1',
  String status = 'pending',
  String auctionId = 'auc-1',
  DateTime? dueAt,
  List<Map<String, dynamic>>? payments,
}) {
  return OrderModel.fromSupabase({
    'order_id': id,
    'order_number': 'TL-261210-AUC',
    'buyer_id': 'buyer-1',
    'seller_id': 'seller-1',
    'order_status': status,
    'order_type': 'auction',
    'auction_id': auctionId,
    'payment_due_at': (dueAt ?? DateTime.now().add(const Duration(hours: 6)))
        .toUtc()
        .toIso8601String(),
    'subtotal': 500,
    'shipping_fee': 50,
    'platform_fee': 10,
    'total_amount': 560,
    'payments': ?payments,
    'created_at': DateTime.now().toUtc().toIso8601String(),
  });
}

class _FakeBuyerOrdersController extends ChangeNotifier
    implements BuyerOrdersController {
  _FakeBuyerOrdersController({this.paymentStartError});

  @override
  final String? paymentStartError;

  @override
  bool get isStartingPayment => false;

  @override
  bool get isConfirmingPayment => false;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeCartProvider extends ChangeNotifier implements CartProvider {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeCheckoutController extends ChangeNotifier
    implements CheckoutController {
  _FakeCheckoutController({
    required List<OrderModel> orders,
    required this.selectedItems,
  }) : _awaiting = buyerUnpaidAuctionObligations(orders),
       _pendingFixed = buyerPendingFixedPriceCheckouts(orders);

  final List<OrderModel> _awaiting;
  final List<OrderModel> _pendingFixed;

  @override
  final List<CartItem> selectedItems;

  @override
  bool get isLoading => false;

  @override
  bool get isSubmitting => false;

  @override
  bool get isContinuingToPayment => false;

  @override
  bool get isCancellingCheckout => false;

  @override
  String? get errorMessage => null;

  @override
  String? get scopedProductId => null;

  @override
  List<OrderModel> get awaitingPayment => _awaiting;

  @override
  List<OrderModel> get pendingFixedPriceCheckouts => _pendingFixed;

  @override
  bool get hasUnpaidAuctionObligation => _awaiting.isNotEmpty;

  @override
  bool get hasUnpaidCheckouts => hasUnpaidAuctionObligation;

  @override
  int get selectedCount => selectedItems.length;

  @override
  List<CartShopGroup> get checkoutShops => groupCartItemsByShop(selectedItems);

  @override
  double get total => 142.0;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

CartItem _sampleCartItem() {
  return CartItem(
    product: ProductModel(
      id: 'prod-2',
      title: 'Classic Cotton Tee',
      description: 'Clean vintage cotton t-shirt in great condition.',
      price: 100,
      category: ProductCategory.tops,
      condition: ProductCondition.good,
      size: 'M',
      sellerId: 'seller-2',
      sellerUsername: 'thriftshopb',
      sellerName: 'Thrift Shop B',
      sellerAvatar: '',
      sellerVerified: true,
      sellingType: SellingType.fixedPrice,
      quantityAvailable: 3,
      createdAt: DateTime(2026, 12, 1),
    ),
    quantity: 1,
  );
}

void main() {
  group('Payment initialization structured results', () {
    test('parses provider auth failure distinctly without marking paid', () {
      final result = PaymongoCheckoutResult.fromMap({
        'success': false,
        'error_code': 'payment_provider_auth_failed',
        'error':
            'Online payment is temporarily unavailable. Please try again later.',
      }, statusCode: 503);
      expect(result.success, isFalse);
      expect(result.alreadyPaid, isFalse);
      expect(result.checkoutUrl, isNull);
      expect(result.errorCode, 'payment_provider_auth_failed');
      expect(
        result.errorKind,
        PaymongoCheckoutErrorKind.providerConfigUnavailable,
      );
      expect(result.isRetryable, isTrue);
      expect(result.error, contains('temporarily unavailable'));
    });

    test('parses PayMongo rejection and network errors distinctly', () {
      final rejected = PaymongoCheckoutResult.fromMap({
        'success': false,
        'error_code': 'paymongo_rejected',
        'error':
            'This order total is below the minimum amount accepted for QR Ph payment.',
      }, statusCode: 422);
      expect(rejected.errorKind, PaymongoCheckoutErrorKind.paymongoRejected);
      expect(rejected.isRetryable, isFalse);
      expect(rejected.error, contains('minimum amount'));

      final network = PaymongoCheckoutResult.fromMap({
        'success': false,
        'error_code': 'payment_network_error',
        'error': 'Payment took too long to connect. Please try again.',
      }, statusCode: 504);
      expect(network.errorKind, PaymongoCheckoutErrorKind.temporaryNetwork);
      expect(network.isRetryable, isTrue);
    });

    test('parses expired session and auth errors distinctly', () {
      final expired = PaymongoCheckoutResult.fromMap({
        'success': false,
        'error_code': 'checkout_session_expired',
        'error':
            'This checkout was not completed. The listing is still available if stock remains.',
      }, statusCode: 400);
      expect(expired.errorKind, PaymongoCheckoutErrorKind.sessionExpired);
      expect(expired.isRetryable, isFalse);

      final unauth = PaymongoCheckoutResult.fromMap({
        'success': false,
        'error_code': 'unauthenticated',
        'error': 'Please sign in to pay.',
      }, statusCode: 401);
      expect(unauth.errorKind, PaymongoCheckoutErrorKind.authFailure);
      expect(unauth.error, contains('sign in'));
    });

    test('parses existing obligation / concurrency 409 cleanly', () {
      final busy = PaymongoCheckoutResult.fromMap({
        'success': false,
        'error_code': 'payment_already_starting',
        'error': 'Payment is already starting. Please wait a moment.',
      }, statusCode: 409);
      expect(busy.errorKind, PaymongoCheckoutErrorKind.existingObligation);
      expect(busy.alreadyPaid, isFalse);
    });
  });

  group('Abandoned regular checkout vs auction obligation classification', () {
    test('abandoned Buy Now order never creates an auction payment due', () {
      final abandonedBuyNow = _fixedOrder(
        id: 'bn-1',
        status: 'pending',
        checkoutSource: 'buy_now',
      );
      expect(abandonedBuyNow.isBuyNowCheckout, isTrue);
      expect(abandonedBuyNow.isAuctionObligation, isFalse);
      expect(abandonedBuyNow.isActiveAuctionPaymentObligation, isFalse);
      expect(buyerUnpaidAuctionObligations([abandonedBuyNow]), isEmpty);
      expect(buyerAwaitingPayment([abandonedBuyNow]), isEmpty);
      expect(
        buyerPendingFixedPriceCheckouts([abandonedBuyNow]).map((o) => o.id),
        ['bn-1'],
      );
    });

    test(
      'abandoned Cart order preserves cart origin while Buy Now does not restore cart',
      () {
        final cartOrder = _fixedOrder(id: 'cart-1', checkoutSource: 'cart');
        final buyNowOrder = _fixedOrder(id: 'bn-1', checkoutSource: 'buy_now');

        final cartOrigin = resolveCheckoutOrigin(
          uri: Uri.parse(RouteNames.paymentForOrder('cart-1')),
          order: cartOrder,
        );
        final buyNowOrigin = resolveCheckoutOrigin(
          uri: Uri.parse(RouteNames.paymentForOrder('bn-1')),
          order: buyNowOrder,
        );

        expect(cartOrigin, CheckoutOrigin.cart);
        expect(cartOrigin.restoreCartOnAbandon, isTrue);
        expect(buyNowOrigin, CheckoutOrigin.buyNow);
        expect(buyNowOrigin.restoreCartOnAbandon, isFalse);
        expect(
          RouteNames.checkoutFor(productId: 'prod-1', buyNow: true),
          contains('source=buy_now'),
        );
      },
    );

    test(
      'expired fixed-price reservation (>90m) is excluded from active pending lists',
      () {
        final expiredFixed = _fixedOrder(
          id: 'old-fixed',
          status: 'pending',
          createdAt: DateTime.now().subtract(const Duration(minutes: 95)),
        );
        expect(expiredFixed.isFixedPriceReservationOpen, isFalse);
        expect(buyerPendingFixedPriceCheckouts([expiredFixed]), isEmpty);
        expect(buyerPendingPayments([expiredFixed]), isEmpty);
        expect(buyerUnpaidAuctionObligations([expiredFixed]), isEmpty);
      },
    );

    test(
      'paid order is preserved and never classified as unpaid or abandoned',
      () {
        final paidFixed = _fixedOrder(
          id: 'paid-fixed',
          status: 'paid',
          payments: [
            {'payment_status': 'paid'},
          ],
        );
        expect(paidFixed.isPaidCheckout, isTrue);
        expect(paidFixed.needsBuyerPayment, isFalse);
        expect(paidFixed.isAbandonedCheckout, isFalse);
        expect(buyerPendingFixedPriceCheckouts([paidFixed]), isEmpty);
        expect(buyerUnpaidAuctionObligations([paidFixed]), isEmpty);
      },
    );

    test(
      'genuine unpaid auction blocks checkout; paid, cancelled, and expired do not',
      () {
        final genuine = _auctionOrder(id: 'auc-active', status: 'pending');
        final paid = _auctionOrder(
          id: 'auc-paid',
          status: 'paid',
          payments: [
            {'payment_status': 'paid'},
          ],
        );
        final cancelled = _auctionOrder(
          id: 'auc-cancelled',
          status: 'cancelled',
        );
        final expiredDeadline = _auctionOrder(
          id: 'auc-expired-due',
          status: 'pending',
          dueAt: DateTime.now().subtract(const Duration(minutes: 1)),
        );
        final expiredPayment = _auctionOrder(
          id: 'auc-expired-pay',
          status: 'pending',
          payments: [
            {'payment_status': 'expired'},
          ],
        );

        final result = buyerUnpaidAuctionObligations([
          genuine,
          paid,
          cancelled,
          expiredDeadline,
          expiredPayment,
        ]);
        expect(result.map((o) => o.id).toList(), ['auc-active']);
      },
    );

    test('copyWith preserves checkoutSource for Buy Now orders', () {
      final order = _fixedOrder(id: 'bn-copy', checkoutSource: 'buy_now');
      final copied = order.copyWith(shippingAddress: 'New Address');
      expect(copied.isBuyNowCheckout, isTrue);
      expect(copied.checkoutSource, 'buy_now');
    });
  });

  group('Process death recovery store', () {
    test(
      'restores active PayMongo checkout and clears cleanly after exit',
      () async {
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferencesService.init();
        final store = PaymongoPendingCheckoutStore(prefs);
        final coordinator = PaymongoReturnCoordinator(pendingStore: store);

        coordinator.markCheckoutOpened('order-123', checkoutGroupId: 'group-1');
        await Future<void>.delayed(Duration.zero);

        final restoredCoordinator = PaymongoReturnCoordinator(
          pendingStore: store,
        );
        await restoredCoordinator.restorePersistedCheckout();
        expect(restoredCoordinator.checkoutOrderId, 'order-123');
        expect(restoredCoordinator.checkoutGroupId, 'group-1');

        restoredCoordinator.clearCheckoutOpened();
        await Future<void>.delayed(Duration.zero);

        final afterClear = PaymongoReturnCoordinator(pendingStore: store);
        await afterClear.restorePersistedCheckout();
        expect(afterClear.checkoutOrderId, isNull);
      },
    );
  });

  group('PaymentCheckoutBody inline error and retry UX', () {
    testWidgets('shows inline error banner and retry CTA without marking paid', (
      tester,
    ) async {
      const errMsg =
          'Online payment is temporarily unavailable. Please try again later.';
      final order = _fixedOrder(id: 'order-ui-1', checkoutSource: 'buy_now');
      final controller = _FakeBuyerOrdersController(paymentStartError: errMsg);

      await tester.pumpWidget(
        MaterialApp(
          home: ChangeNotifierProvider<BuyerOrdersController>.value(
            value: controller,
            child: Scaffold(
              body: PaymentCheckoutBody(
                order: order,
                confirming: false,
                paymentStartError: errMsg,
                isAbandoning: false,
                isSavingAddress: false,
                windowOpen: true,
                onChangeAddress: () {},
              ),
            ),
          ),
        ),
      );

      expect(find.text(errMsg), findsOneWidget);
      expect(find.textContaining('Try paying'), findsOneWidget);
      expect(find.text('Payment Successful'), findsNothing);
    });
  });

  group('CheckoutScreen auction vs abandoned regular checkout UI', () {
    testWidgets(
      'pending regular Buy Now checkout does NOT show auction due banner or block new regular purchase',
      (tester) async {
        final pendingBuyNow = _fixedOrder(
          id: 'bn-old',
          status: 'pending',
          checkoutSource: 'buy_now',
        );
        final checkout = _FakeCheckoutController(
          orders: [pendingBuyNow],
          selectedItems: [_sampleCartItem()],
        );

        await tester.pumpWidget(
          MaterialApp(
            home: MultiProvider(
              providers: [
                ChangeNotifierProvider<CartProvider>.value(
                  value: _FakeCartProvider(),
                ),
                ChangeNotifierProvider<CheckoutController>.value(
                  value: checkout,
                ),
              ],
              child: const CheckoutScreen(),
            ),
          ),
        );

        expect(find.text('You have an auction payment due'), findsNothing);
        expect(find.text('Pay auction win'), findsNothing);
        expect(find.text('You have an unpaid checkout'), findsOneWidget);
        expect(find.text('Continue to payment'), findsOneWidget);
        final cta = tester.widget<ElevatedButton>(
          find.widgetWithText(ElevatedButton, 'Continue to payment'),
        );
        expect(cta.onPressed, isNotNull);
      },
    );

    testWidgets(
      'genuine unpaid winning auction DOES show auction due banner and blocks new checkout',
      (tester) async {
        final unpaidAuction = _auctionOrder(id: 'auc-due-1', status: 'pending');
        final checkout = _FakeCheckoutController(
          orders: [unpaidAuction],
          selectedItems: [_sampleCartItem()],
        );

        await tester.pumpWidget(
          MaterialApp(
            home: MultiProvider(
              providers: [
                ChangeNotifierProvider<CartProvider>.value(
                  value: _FakeCartProvider(),
                ),
                ChangeNotifierProvider<CheckoutController>.value(
                  value: checkout,
                ),
              ],
              child: const CheckoutScreen(),
            ),
          ),
        );

        expect(find.text('You have an auction payment due'), findsOneWidget);
        expect(find.text('Pay auction win'), findsOneWidget);
        final cta = tester.widget<ElevatedButton>(
          find.widgetWithText(ElevatedButton, 'Pay auction win'),
        );
        expect(cta.onPressed, isNull);
      },
    );
  });
}
