import 'package:flutter_test/flutter_test.dart';
import 'package:thriftline/features/buyer/data/order_query.dart';
import 'package:thriftline/models/order_model.dart';

OrderModel _order({
  required String id,
  required String status,
  List<Map<String, dynamic>>? payments,
  String? auctionId,
  String orderType = 'fixed_price',
  DateTime? createdAt,
}) {
  return OrderModel.fromSupabase({
    'order_id': id,
    'order_number': 'TL-$id',
    'buyer_id': 'buyer-1',
    'seller_id': 'seller-1',
    'order_status': status,
    'order_type': orderType,
    'auction_id': ?auctionId,
    'payments': ?payments,
    'subtotal': 1000,
    'shipping_fee': 80,
    'platform_fee': 20,
    'total_amount': 1100,
    'created_at':
        (createdAt ?? DateTime.now().subtract(const Duration(minutes: 10)))
            .toUtc()
            .toIso8601String(),
  });
}

void main() {
  group('buyer awaiting payment visibility', () {
    test('keeps unpaid checkouts out of history and tracking', () {
      final pending = _order(id: 'pending', status: 'pending');
      expect(pending.needsBuyerPayment, isTrue);
      expect(pending.showsInPurchaseHistory, isFalse);
      expect(pending.isTrackable, isFalse);
    });

    test(
      'lists fixed-price pending checkouts for recovery without treating them as auction obligations',
      () {
        final pendingFixed = _order(id: 'pending', status: 'pending');
        expect(pendingFixed.needsBuyerPayment, isTrue);
        expect(pendingFixed.showsAsAwaitingPayment, isTrue);
        expect(pendingFixed.isAuctionObligation, isFalse);
        expect(pendingFixed.isActiveAuctionPaymentObligation, isFalse);
        expect(buyerPendingPayments([pendingFixed]).map((o) => o.id), [
          'pending',
        ]);
        expect(
          buyerPendingFixedPriceCheckouts([pendingFixed]).map((o) => o.id),
          ['pending'],
        );
        expect(buyerUnpaidAuctionObligations([pendingFixed]), isEmpty);
        expect(buyerAwaitingPayment([pendingFixed]), isEmpty);
      },
    );

    test(
      'buyerUnpaidAuctionObligations matches only genuine active unpaid auctions',
      () {
        final activeAuction = OrderModel.fromSupabase({
          'order_id': 'active-auction',
          'order_number': 'TL-AUC-1',
          'buyer_id': 'buyer-1',
          'seller_id': 'seller-1',
          'order_status': 'pending',
          'order_type': 'auction',
          'auction_id': 'auction-1',
          'payment_due_at': DateTime.now()
              .add(const Duration(hours: 6))
              .toUtc()
              .toIso8601String(),
          'subtotal': 500,
          'shipping_fee': 50,
          'platform_fee': 10,
          'total_amount': 560,
          'created_at': DateTime.now().toUtc().toIso8601String(),
        });
        final expiredWindowAuction = OrderModel.fromSupabase({
          'order_id': 'expired-window-auction',
          'order_number': 'TL-AUC-2',
          'buyer_id': 'buyer-1',
          'seller_id': 'seller-1',
          'order_status': 'pending',
          'order_type': 'auction',
          'auction_id': 'auction-2',
          'payment_due_at': DateTime.now()
              .subtract(const Duration(minutes: 5))
              .toUtc()
              .toIso8601String(),
          'subtotal': 500,
          'shipping_fee': 50,
          'platform_fee': 10,
          'total_amount': 560,
          'created_at': DateTime.now()
              .subtract(const Duration(hours: 13))
              .toUtc()
              .toIso8601String(),
        });
        final paidAuction = _order(
          id: 'paid-auction',
          status: 'paid',
          auctionId: 'auction-3',
          orderType: 'auction',
          payments: [
            {'payment_status': 'paid'},
          ],
        );
        final cancelledAuction = _order(
          id: 'cancelled-auction',
          status: 'cancelled',
          auctionId: 'auction-4',
          orderType: 'auction',
        );
        final buyNowFixed = OrderModel.fromSupabase({
          'order_id': 'buy-now-fixed',
          'order_number': 'TL-BN-1',
          'buyer_id': 'buyer-1',
          'seller_id': 'seller-1',
          'order_status': 'pending',
          'order_type': 'fixed_price',
          'checkout_source': 'buy_now',
          'subtotal': 200,
          'shipping_fee': 40,
          'platform_fee': 4,
          'total_amount': 244,
          'created_at': DateTime.now().toUtc().toIso8601String(),
        });
        final cartFixed = OrderModel.fromSupabase({
          'order_id': 'cart-fixed',
          'order_number': 'TL-CART-1',
          'buyer_id': 'buyer-1',
          'seller_id': 'seller-1',
          'order_status': 'pending',
          'order_type': 'fixed_price',
          'checkout_source': 'cart',
          'subtotal': 300,
          'shipping_fee': 40,
          'platform_fee': 6,
          'total_amount': 346,
          'created_at': DateTime.now().toUtc().toIso8601String(),
        });

        final all = [
          activeAuction,
          expiredWindowAuction,
          paidAuction,
          cancelledAuction,
          buyNowFixed,
          cartFixed,
        ];

        expect(buyerUnpaidAuctionObligations(all).map((o) => o.id).toList(), [
          'active-auction',
        ]);
        expect(buyerAwaitingPayment(all).map((o) => o.id).toList(), [
          'active-auction',
        ]);
        expect(buyerPendingFixedPriceCheckouts(all).map((o) => o.id).toSet(), {
          'buy-now-fixed',
          'cart-fixed',
        });
      },
    );

    test('lists only live auction wins and fixed reservations for pending', () {
      final pendingAuction = _order(
        id: 'pending-auction',
        status: 'pending',
        auctionId: 'auction-1',
        orderType: 'auction',
      );
      final pendingFixed = _order(id: 'pending-fixed', status: 'pending');
      final paid = _order(id: 'paid', status: 'paid');
      final voided = _order(id: 'voided', status: 'cancelled');
      final expired = _order(
        id: 'expired',
        status: 'pending',
        auctionId: 'auction-2',
        orderType: 'auction',
        payments: [
          {'payment_status': 'expired'},
        ],
      );
      final staleFixed = _order(
        id: 'stale-fixed',
        status: 'pending',
        createdAt: DateTime.now().subtract(const Duration(hours: 2)),
      );

      expect(
        buyerPendingPayments([
          pendingAuction,
          pendingFixed,
          paid,
          voided,
          expired,
          staleFixed,
        ]).map((o) => o.id).toSet(),
        {'pending-auction', 'pending-fixed'},
      );
    });
  });
}
