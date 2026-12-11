import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../../core/routes/paymongo_return_coordinator.dart';
import '../../../../widgets/thrift_widgets.dart';
import '../../controllers/buyer_orders_controller.dart';
import '../../data/checkout_payment_errors.dart';
import '../../data/paymongo_checkout.dart';

class PayNowButton extends StatelessWidget {
  const PayNowButton({
    super.key,
    required this.orderId,
    required this.amountLabel,
    this.expand = true,
  });

  final String orderId;
  final String amountLabel;
  final bool expand;

  @override
  Widget build(BuildContext context) {
    final controller = context.watch<BuyerOrdersController>();
    final busy = controller.isStartingPayment || controller.isConfirmingPayment;
    final hasStartError =
        controller.paymentStartError != null &&
        controller.paymentStartError!.trim().isNotEmpty;
    return ThriftButton(
      label: controller.isStartingPayment
          ? 'Opening PayMongo…'
          : controller.isConfirmingPayment
          ? 'Checking payment status...'
          : hasStartError
          ? 'Try paying $amountLabel again'
          : 'Pay $amountLabel with QR Ph',
      isLoading: busy,
      expand: expand,
      onPressed: busy
          ? null
          : () => startPaymongoPayment(
              context: context,
              controller: controller,
              orderId: orderId,
            ),
    );
  }
}

Future<void> startPaymongoPayment({
  required BuildContext context,
  required BuyerOrdersController controller,
  required String orderId,
}) async {
  final result = await controller.startPaymongoCheckout(orderId);
  if (!context.mounted) return;

  if (result.alreadyPaid) {
    showThriftSnackBar(context, 'This order is already paid.');
    await controller.load(showSpinner: false);
    return;
  }

  final checkoutUrl = result.checkoutUrl;
  if (result.success &&
      checkoutUrl != null &&
      isSafePaymongoCheckoutUrl(checkoutUrl)) {
    final launched = await launchUrl(
      Uri.parse(checkoutUrl),
      mode: LaunchMode.externalApplication,
    );
    if (!context.mounted) return;
    if (launched) {
      context.read<PaymongoReturnCoordinator>().markCheckoutOpened(
        orderId,
        checkoutGroupId: controller.order?.checkoutGroupId,
      );
      controller.markPaymongoBrowserOpened();
    } else {
      context.read<PaymongoReturnCoordinator>().clearCheckoutOpened();
      controller.clearPaymongoAwaiting();
      showThriftSnackBar(
        context,
        'Unable to open PayMongo. Please try again.',
        isError: true,
      );
    }
    return;
  }

  showThriftSnackBar(
    context,
    result.error ??
        buyerFacingPaymentStartError(null, errorCode: result.errorCode),
    isError: true,
  );
}
