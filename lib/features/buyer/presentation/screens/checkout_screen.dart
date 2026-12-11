import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../../../../core/constants/app_colors.dart';
import '../../../../core/constants/app_typography.dart';
import '../../../../models/order_model.dart';
import '../../../../core/routes/paymongo_return_coordinator.dart';
import '../../../../core/routes/route_names.dart';
import '../../../../core/utils/formatters.dart';
import '../../../../providers/cart_provider.dart';
import '../../../../widgets/thrift_widgets.dart';
import '../../controllers/checkout_controller.dart';
import '../../domain/checkout_origin.dart';
import '../widgets/awaiting_payment_tile.dart';
import '../widgets/cart_checkout_shop_section.dart';

class CheckoutScreen extends StatelessWidget {
  const CheckoutScreen({super.key});

  void _handleBack(BuildContext context) {
    if (context.canPop()) {
      context.pop();
    } else {
      context.go(RouteNames.cart);
    }
  }

  @override
  Widget build(BuildContext context) {
    context.watch<CartProvider>();
    final checkout = context.watch<CheckoutController>();
    final reviewShops = checkout.checkoutShops;
    final reviewCount = checkout.selectedCount;
    final awaiting = checkout.awaitingPayment;
    final pendingFixed = checkout.pendingFixedPriceCheckouts;

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        _handleBack(context);
      },
      child: Scaffold(
        backgroundColor: AppColors.background,
        appBar: AppBar(
          backgroundColor: AppColors.surface,
          surfaceTintColor: Colors.transparent,
          elevation: 0,
          leading: IconButton(
            icon: Icon(Icons.arrow_back_rounded, color: AppColors.textPrimary),
            onPressed: () => _handleBack(context),
          ),
          title: Column(
            children: [
              Text(
                'Checkout',
                style: AppTypography.heading.copyWith(fontSize: 18),
              ),
              Text(
                reviewCount == 0
                    ? 'Review your order'
                    : reviewShops.length > 1
                    ? '${reviewShops.length} orders from ${reviewShops.length} shops · $reviewCount ${reviewCount == 1 ? 'item' : 'items'}'
                    : '$reviewCount ${reviewCount == 1 ? 'item' : 'items'} to pay',
                style: AppTypography.caption.copyWith(fontSize: 11),
              ),
            ],
          ),
          centerTitle: true,
        ),
        body: checkout.isLoading
            ? const Center(
                child: CircularProgressIndicator(color: AppColors.primary),
              )
            : reviewCount == 0
            ? _EmptyCheckoutState(
                awaiting: awaiting,
                pendingFixed: pendingFixed,
              )
            : Column(
                children: [
                  if (awaiting.isNotEmpty)
                    _AwaitingPaymentBanner(awaiting: awaiting),
                  if (pendingFixed.isNotEmpty)
                    _PendingFixedCheckoutBanner(orders: pendingFixed),
                  if (reviewShops.length > 1)
                    _MultiSellerNotice(sellerCount: reviewShops.length),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 10, 16, 4),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: Text(
                        checkout.scopedProductId != null
                            ? 'To change quantity, go back to the listing.'
                            : 'To change items or quantities, go back to your cart.',
                        style: AppTypography.caption.copyWith(fontSize: 11),
                      ),
                    ),
                  ),
                  Expanded(
                    child: ListView(
                      padding: const EdgeInsets.fromLTRB(16, 6, 16, 20),
                      children: [
                        for (var i = 0; i < reviewShops.length; i++)
                          CartCheckoutShopSection(
                            shop: reviewShops[i],
                            mode: CartLineInteractionMode.checkoutReview,
                            orderIndex: i,
                            totalOrders: reviewShops.length,
                          ),
                      ],
                    ),
                  ),
                ],
              ),
        bottomNavigationBar: reviewCount == 0
            ? null
            : const _CheckoutBottomBar(),
      ),
    );
  }
}

class _EmptyCheckoutState extends StatelessWidget {
  const _EmptyCheckoutState({
    required this.awaiting,
    this.pendingFixed = const [],
  });

  final List<OrderModel> awaiting;
  final List<OrderModel> pendingFixed;

  @override
  Widget build(BuildContext context) {
    if (awaiting.isNotEmpty) {
      return ListView(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
        children: [
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: AppColors.error.withValues(alpha: 0.06),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: AppColors.error.withValues(alpha: 0.25),
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(
                      Icons.warning_amber_rounded,
                      size: 18,
                      color: AppColors.error,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        awaiting.length == 1
                            ? 'You have an auction payment due'
                            : 'You have ${awaiting.length} auction payments due',
                        style: AppTypography.subheading.copyWith(
                          fontSize: 13,
                          color: AppColors.error,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  'Pay your auction win before starting a new checkout.',
                  style: AppTypography.caption.copyWith(fontSize: 12),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          for (final order in awaiting) AwaitingPaymentTile(order: order),
        ],
      );
    }
    if (pendingFixed.isNotEmpty) {
      return ListView(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
        children: [
          _PendingFixedCheckoutBanner(
            orders: pendingFixed,
            outerPadding: EdgeInsets.zero,
          ),
          const SizedBox(height: 20),
          Center(
            child: TextButton(
              onPressed: () => context.go(RouteNames.cart),
              child: const Text('Back to cart'),
            ),
          ),
        ],
      );
    }
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 80,
            height: 80,
            decoration: BoxDecoration(
              color: AppColors.primaryLight.withValues(alpha: 0.5),
              shape: BoxShape.circle,
            ),
            child: const Icon(
              Icons.shopping_bag_outlined,
              size: 36,
              color: AppColors.primary,
            ),
          ),
          const SizedBox(height: 16),
          Text(
            'Nothing to check out',
            style: AppTypography.subheading.copyWith(
              color: AppColors.textSecondary,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            'Select items in your cart,\nthen proceed to checkout',
            style: AppTypography.caption,
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 20),
          TextButton(
            onPressed: () => context.go(RouteNames.cart),
            child: const Text('Back to cart'),
          ),
        ],
      ),
    );
  }
}

class _AwaitingPaymentBanner extends StatelessWidget {
  const _AwaitingPaymentBanner({required this.awaiting});

  final List<OrderModel> awaiting;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: AppColors.error.withValues(alpha: 0.06),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: AppColors.error.withValues(alpha: 0.25),
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(
                      Icons.warning_amber_rounded,
                      size: 18,
                      color: AppColors.error,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        awaiting.length == 1
                            ? 'You have an auction payment due'
                            : 'You have ${awaiting.length} auction payments due',
                        style: AppTypography.subheading.copyWith(
                          fontSize: 13,
                          color: AppColors.error,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  'Pay your auction win before starting a new checkout.',
                  style: AppTypography.caption.copyWith(fontSize: 12),
                ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          for (final order in awaiting)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: ThriftCard(
                onTap: () => context.push(RouteNames.paymentForOrder(order.id)),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            order.productTitle,
                            style: AppTypography.body.copyWith(
                              fontWeight: FontWeight.w600,
                              fontSize: 13,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          const SizedBox(height: 2),
                          Text(
                            'Order #${order.orderNumber} · ${formatCurrency(order.total)}',
                            style: AppTypography.caption.copyWith(fontSize: 11),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 6,
                      ),
                      decoration: BoxDecoration(
                        color: AppColors.primary,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(
                        'Pay now',
                        style: AppTypography.caption.copyWith(
                          color: Colors.white,
                          fontWeight: FontWeight.w700,
                          fontSize: 11,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _PendingFixedCheckoutBanner extends StatelessWidget {
  const _PendingFixedCheckoutBanner({
    required this.orders,
    this.outerPadding = const EdgeInsets.fromLTRB(16, 12, 16, 0),
  });

  final List<OrderModel> orders;
  final EdgeInsetsGeometry outerPadding;

  @override
  Widget build(BuildContext context) {
    final checkout = context.watch<CheckoutController>();
    return Padding(
      padding: outerPadding,
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: AppColors.primary.withValues(alpha: 0.06),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: AppColors.primary.withValues(alpha: 0.2)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              orders.length == 1
                  ? 'You have an unpaid checkout'
                  : 'You have ${orders.length} unpaid checkouts',
              style: AppTypography.subheading.copyWith(fontSize: 13),
            ),
            const SizedBox(height: 4),
            Text(
              'You can still check out other items. Finish payment or cancel below to release reserved stock.',
              style: AppTypography.caption.copyWith(fontSize: 12),
            ),
            const SizedBox(height: 10),
            for (var i = 0; i < orders.take(3).length; i++) ...[
              if (i > 0)
                Divider(
                  height: 16,
                  color: AppColors.primary.withValues(alpha: 0.14),
                ),
              _PendingFixedCheckoutRow(
                order: orders[i],
                isCancelling: checkout.isCancellingCheckout,
                onOpen: () => context.push(
                  RouteNames.paymentForOrder(
                    orders[i].id,
                    checkoutSource: orders[i].isBuyNowCheckout
                        ? CheckoutOrigin.buyNow.routeValue
                        : CheckoutOrigin.cart.routeValue,
                    productId: orders[i].isBuyNowCheckout
                        ? orders[i].productId
                        : null,
                  ),
                ),
                onCancel: () async {
                  final err = await context
                      .read<CheckoutController>()
                      .cancelUnpaidCheckout(orders[i].id);
                  if (!context.mounted) return;
                  showThriftSnackBar(
                    context,
                    err ??
                        (orders[i].isBuyNowCheckout
                            ? 'Unpaid checkout cancelled. Stock has been released.'
                            : 'Unpaid checkout cancelled. Items returned to your cart.'),
                    isError: err != null,
                  );
                },
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _PendingFixedCheckoutRow extends StatelessWidget {
  const _PendingFixedCheckoutRow({
    required this.order,
    required this.isCancelling,
    required this.onOpen,
    required this.onCancel,
  });

  final OrderModel order;
  final bool isCancelling;
  final VoidCallback onOpen;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Expanded(
          child: InkWell(
            onTap: isCancelling ? null : onOpen,
            borderRadius: BorderRadius.circular(8),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    order.productTitle,
                    style: AppTypography.body.copyWith(
                      fontWeight: FontWeight.w600,
                      fontSize: 13,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: 2),
                  Text(
                    'Order #${order.orderNumber} · ${formatCurrency(order.total)}',
                    style: AppTypography.caption.copyWith(fontSize: 11),
                  ),
                ],
              ),
            ),
          ),
        ),
        const SizedBox(width: 8),
        TextButton(
          onPressed: isCancelling ? null : onCancel,
          style: TextButton.styleFrom(
            foregroundColor: AppColors.textSecondary,
            visualDensity: VisualDensity.compact,
            padding: const EdgeInsets.symmetric(horizontal: 8),
            minimumSize: const Size(44, 36),
          ),
          child: const Text('Cancel'),
        ),
        const SizedBox(width: 4),
        TextButton(
          onPressed: isCancelling ? null : onOpen,
          style: TextButton.styleFrom(
            foregroundColor: AppColors.primaryDark,
            visualDensity: VisualDensity.compact,
            padding: const EdgeInsets.symmetric(horizontal: 10),
            minimumSize: const Size(44, 36),
          ),
          child: const Text(
            'Pay',
            style: TextStyle(fontWeight: FontWeight.w700),
          ),
        ),
      ],
    );
  }
}

class _MultiSellerNotice extends StatelessWidget {
  const _MultiSellerNotice({required this.sellerCount});
  final int sellerCount;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color: AppColors.primary.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: AppColors.primary.withValues(alpha: 0.2)),
        ),
        child: Row(
          children: [
            const Icon(
              Icons.storefront_outlined,
              size: 18,
              color: AppColors.primary,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                'Items from $sellerCount shops become $sellerCount separate orders. Shipping and platform fees are calculated per shop, and you pay once.',
                style: AppTypography.caption.copyWith(
                  color: AppColors.textPrimary,
                  fontSize: 12,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _CheckoutBottomBar extends StatelessWidget {
  const _CheckoutBottomBar();

  @override
  Widget build(BuildContext context) {
    final checkout = context.watch<CheckoutController>();
    final total = checkout.total;
    final blocked = checkout.hasUnpaidAuctionObligation;

    return Container(
      padding: EdgeInsets.fromLTRB(
        20,
        14,
        20,
        MediaQuery.of(context).padding.bottom + 14,
      ),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.08),
            blurRadius: 18,
            offset: const Offset(0, -4),
          ),
        ],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (blocked) ...[
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: AppColors.error.withValues(alpha: 0.08),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: AppColors.error.withValues(alpha: 0.25),
                ),
              ),
              child: Row(
                children: [
                  const Icon(
                    Icons.warning_amber_rounded,
                    size: 16,
                    color: AppColors.error,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Pay your auction win before starting a new checkout.',
                      style: AppTypography.caption.copyWith(
                        color: AppColors.error,
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 10),
          ],
          if (checkout.errorMessage != null) ...[
            Text(
              checkout.errorMessage!,
              style: AppTypography.caption.copyWith(color: AppColors.error),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 10),
          ],
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      'Total payment',
                      style: AppTypography.caption.copyWith(
                        color: AppColors.textSecondary,
                        fontSize: 12,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      formatCurrency(total),
                      style: AppTypography.heading.copyWith(
                        fontSize: 20,
                        color: AppColors.primaryDark,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 16),
              ElevatedButton(
                onPressed:
                    blocked ||
                        checkout.isLoading ||
                        checkout.isSubmitting ||
                        checkout.isContinuingToPayment
                    ? null
                    : () async {
                        final leftoverCount = context
                            .read<CheckoutController>()
                            .remainingOtherSellerCount;
                        final result = await context
                            .read<CheckoutController>()
                            .continueToPayment();
                        if (!context.mounted) return;
                        if (result.error != null) {
                          showThriftSnackBar(
                            context,
                            result.error!,
                            isError: true,
                          );
                          return;
                        }
                        if (leftoverCount > 0) {
                          showThriftSnackBar(
                            context,
                            'Other cart items are still in your cart.',
                          );
                        }
                        final checkoutCtrl = context.read<CheckoutController>();
                        final buyNow = checkoutCtrl.isBuyNowCheckout;
                        final paymongoReturn = context
                            .read<PaymongoReturnCoordinator>();
                        paymongoReturn.clear();
                        paymongoReturn.clearCheckoutOpened();
                        context.go(
                          RouteNames.paymentForOrder(
                            result.orderId!,
                            checkoutSource: buyNow
                                ? CheckoutOrigin.buyNow.routeValue
                                : CheckoutOrigin.cart.routeValue,
                            productId: buyNow
                                ? checkoutCtrl.scopedProductId
                                : null,
                          ),
                        );
                      },
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.primary,
                  foregroundColor: Colors.white,
                  disabledBackgroundColor: AppColors.textHint,
                  elevation: 0,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 22,
                    vertical: 14,
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                ),
                child: checkout.isSubmitting || checkout.isContinuingToPayment
                    ? const SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white,
                        ),
                      )
                    : Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            blocked ? Icons.block_rounded : Icons.lock_rounded,
                            size: 17,
                          ),
                          const SizedBox(width: 8),
                          Text(
                            blocked ? 'Pay auction win' : 'Continue to payment',
                            style: AppTypography.subheading.copyWith(
                              color: Colors.white,
                              fontSize: 15,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ],
                      ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
