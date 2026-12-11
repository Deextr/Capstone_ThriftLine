import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../core/services/supabase_service.dart';
import '../../../core/utils/supabase_errors.dart';
import '../../../core/utils/supabase_rpc.dart';
import '../../auth/domain/auth_error.dart';
import 'checkout_payment_errors.dart';

/// Result of verifying a PayMongo app return. The redirect itself is not proof.
enum PaymongoAppReturnResult { paid, pending, failed }

/// UI after hosted checkout closes and the backend has been asked for status.
enum PaymongoHostedCheckoutUi {
  paid,
  failed,
  confirming,

  /// Session is still pending or unknown. Stop blocking the buyer; do not void.
  unverified,
}

/// Maps a verified PayMongo reconcile result onto checkout-exit UI.
/// Closing the browser is not treated as payment failure.
PaymongoHostedCheckoutUi paymongoHostedCheckoutUi({
  required PaymongoReconcileResult reconciled,
  required bool stillConfirmingAttempt,
}) {
  if (reconciled.isPaid) return PaymongoHostedCheckoutUi.paid;
  if (reconciled.isUnsuccessful) return PaymongoHostedCheckoutUi.failed;
  if (stillConfirmingAttempt) return PaymongoHostedCheckoutUi.confirming;
  return PaymongoHostedCheckoutUi.unverified;
}

/// Back navigation is blocked only while a start/reconcile request is in flight.
bool paymentNavigationBlocked({
  required bool isStartingPayment,
  required bool isConfirmingPayment,
}) => isStartingPayment || isConfirmingPayment;

class PaymongoCheckoutResult {
  const PaymongoCheckoutResult({
    required this.success,
    this.alreadyPaid = false,
    this.checkoutUrl,
    this.sessionId,
    this.error,
    this.errorCode,
    this.errorKind,
  });

  final bool success;
  final bool alreadyPaid;
  final String? checkoutUrl;
  final String? sessionId;
  final String? error;
  final String? errorCode;
  final PaymongoCheckoutErrorKind? errorKind;

  bool get isRetryable => errorKind?.isRetryable ?? true;

  factory PaymongoCheckoutResult.fromMap(
    Map<String, dynamic>? map, {
    int? statusCode,
  }) {
    if (map == null) {
      final kind = classifyPaymentStartError(statusCode: statusCode);
      return PaymongoCheckoutResult(
        success: false,
        errorCode: 'payment_init_failed',
        errorKind: kind,
        error: buyerFacingPaymentStartError(null, statusCode: statusCode),
      );
    }
    final success = map['success'] == true;
    final rawError = map['error']?.toString().trim();
    final errorCode = map['error_code']?.toString().trim();
    final checkoutUrl = map['checkout_url']?.toString().trim();
    final kind = success
        ? null
        : classifyPaymentStartError(
            errorCode: errorCode,
            statusCode: statusCode,
            rawMessage: rawError,
          );
    final safeError = success
        ? null
        : buyerFacingPaymentStartError(
            rawError,
            errorCode: errorCode,
            statusCode: statusCode,
          );
    return PaymongoCheckoutResult(
      success: success,
      alreadyPaid: map['already_paid'] == true,
      checkoutUrl: checkoutUrl != null && checkoutUrl.isNotEmpty
          ? checkoutUrl
          : null,
      sessionId: map['session_id']?.toString(),
      error: safeError,
      errorCode: errorCode != null && errorCode.isNotEmpty ? errorCode : null,
      errorKind: kind,
    );
  }
}

bool isSafePaymongoCheckoutUrl(String url) {
  final uri = Uri.tryParse(url);
  if (uri == null || !uri.isScheme('https')) return false;
  return uri.host == 'checkout.paymongo.com' ||
      uri.host.endsWith('.paymongo.com');
}

/// Checkout accepts QR Ph only. Card and GCash remain readable for past payments.
const kPaymongoCheckoutChannel = 'qrph';

const kPaymongoChannels = <String>[kPaymongoCheckoutChannel];

String? parsePaymongoChannel(String? raw) {
  final value = raw?.trim().toLowerCase();
  if (value == kPaymongoCheckoutChannel) return value;
  return null;
}

String paymongoChannelLabel(String channel) => switch (channel) {
  'qrph' => 'QR Ph',
  'card' => 'Credit / Debit Card',
  'gcash' => 'GCash',
  _ => 'PayMongo',
};

String paymongoChannelCategory(String channel) => switch (channel) {
  'qrph' => 'Scan to pay',
  'card' => 'Cards',
  'gcash' => 'E-Wallets',
  _ => 'Payment',
};

class PaymongoReconcileResult {
  const PaymongoReconcileResult({required this.outcome, this.error});

  final String outcome;
  final String? error;

  bool get isPaid => outcome == 'paid';
  bool get isPending => outcome == 'pending';
  bool get isExpired => outcome == 'expired';
  bool get isFailed => outcome == 'failed' || outcome == 'cancelled';
  bool get isUnsuccessful => isExpired || isFailed;

  factory PaymongoReconcileResult.fromMap(Map<String, dynamic>? map) {
    if (map == null) {
      return const PaymongoReconcileResult(
        outcome: 'pending',
        error: 'Unable to confirm payment status right now.',
      );
    }
    final err = map['error']?.toString().trim();
    var outcome = (map['outcome'] ?? '').toString().trim().toLowerCase();
    final voidMap = supabaseRpcMap(map['void']);
    if (outcome == 'pending' && voidMap != null && voidMap['success'] == true) {
      outcome = 'failed';
    }
    final allowed = {'paid', 'pending', 'expired', 'failed', 'cancelled'};
    return PaymongoReconcileResult(
      outcome: allowed.contains(outcome) ? outcome : 'pending',
      error: err != null && err.isNotEmpty ? err : null,
    );
  }

  factory PaymongoReconcileResult.fromFinalizeRpc(Map<String, dynamic>? map) {
    if (map == null || map['success'] != true) {
      final err = supabaseRpcError(
        map,
        fallback: 'Unable to finalize checkout.',
      );
      return PaymongoReconcileResult(outcome: 'pending', error: err);
    }
    final outcome = (map['outcome'] ?? 'pending')
        .toString()
        .trim()
        .toLowerCase();
    return PaymongoReconcileResult(outcome: outcome);
  }
}

Future<PaymongoReconcileResult> reconcilePaymongoCheckout(
  SupabaseService supabase, {
  required String orderId,
}) async {
  try {
    final response = await supabase.client.functions
        .invoke('reconcile-paymongo-checkout', body: {'order_id': orderId})
        .timeout(const Duration(seconds: 12));
    return PaymongoReconcileResult.fromMap(supabaseRpcMap(response.data));
  } on FunctionException catch (e) {
    return PaymongoReconcileResult.fromMap(_functionExceptionMap(e));
  } on TimeoutException {
    return const PaymongoReconcileResult(
      outcome: 'pending',
      error: 'Payment confirmation timed out.',
    );
  } catch (_) {
    return const PaymongoReconcileResult(
      outcome: 'pending',
      error: 'Unable to confirm payment status right now.',
    );
  }
}

Future<PaymongoReconcileResult> finalizeMyPaymongoCheckout(
  SupabaseService supabase, {
  required String orderId,
  required String clientOutcome,
  bool restoreCart = true,
}) async {
  try {
    final response = await supabase.client.rpc(
      'finalize_my_paymongo_checkout',
      params: {
        'p_order_id': orderId,
        'p_client_outcome': clientOutcome,
        'p_restore_cart': restoreCart,
      },
    );
    return PaymongoReconcileResult.fromFinalizeRpc(supabaseRpcMap(response));
  } catch (e) {
    debugPrint('finalize_my_paymongo_checkout error: $e');
    return const PaymongoReconcileResult(
      outcome: 'pending',
      error: 'Unable to finalize checkout.',
    );
  }
}

Future<PaymongoCheckoutResult> createPaymongoCheckout(
  SupabaseService supabase, {
  required String orderId,
  String channel = kPaymongoCheckoutChannel,
}) async {
  final parsed = parsePaymongoChannel(channel);
  if (parsed == null) {
    return const PaymongoCheckoutResult(
      success: false,
      errorCode: 'invalid_checkout_info',
      errorKind: PaymongoCheckoutErrorKind.invalidCheckoutInfo,
      error: 'Pay with QR Ph.',
    );
  }
  try {
    // Edge function runs prepare_paymongo_checkout (service role when needed).
    // Avoid a duplicate client RPC that can hit a stale (uuid, text) overload.
    final response = await supabase.client.functions
        .invoke(
          'create-paymongo-checkout',
          body: {'order_id': orderId, 'payment_method': parsed},
        )
        .timeout(const Duration(seconds: 45));
    final map = supabaseRpcMap(response.data);
    if (map == null) {
      debugPrint(
        'create-paymongo-checkout empty body status=${response.status}',
      );
      return PaymongoCheckoutResult.fromMap(null, statusCode: response.status);
    }
    return PaymongoCheckoutResult.fromMap(map, statusCode: response.status);
  } on PostgrestException catch (e) {
    debugPrint(
      'prepare_paymongo_checkout PostgrestException '
      'code=${e.code} message=${e.message}',
    );
    return PaymongoCheckoutResult(
      success: false,
      errorCode: 'backend_error',
      errorKind: classifyPaymentStartError(rawMessage: e.message),
      error: buyerFacingPaymentStartError(e.message),
    );
  } on TimeoutException {
    return const PaymongoCheckoutResult(
      success: false,
      errorCode: 'payment_network_error',
      errorKind: PaymongoCheckoutErrorKind.temporaryNetwork,
      error: 'Payment is taking too long to start. Please try again.',
    );
  } on FunctionException catch (e) {
    debugPrint(
      'create-paymongo-checkout FunctionException '
      'status=${e.status} details=${e.details}',
    );
    final map = _functionExceptionMap(e);
    if (e.status == 409) {
      return PaymongoCheckoutResult.fromMap({
        'success': false,
        'error_code': map?['error_code'] ?? 'payment_already_starting',
        'error': map?['error']?.toString() ?? 'Payment is already starting.',
      }, statusCode: e.status);
    }
    return PaymongoCheckoutResult.fromMap(map, statusCode: e.status);
  } catch (e, st) {
    debugPrint('createPaymongoCheckout error: $e\n$st');
    if (isLikelyNetworkError(e)) {
      return const PaymongoCheckoutResult(
        success: false,
        errorCode: 'payment_network_error',
        errorKind: PaymongoCheckoutErrorKind.temporaryNetwork,
        error:
            'Could not connect to the payment service. Check your connection and try again.',
      );
    }
    return const PaymongoCheckoutResult(
      success: false,
      errorCode: 'payment_init_failed',
      errorKind: PaymongoCheckoutErrorKind.paymentInitFailed,
      error:
          'We could not start your payment right now. Your order has not been charged—please try again.',
    );
  }
}

Map<String, dynamic>? _functionExceptionMap(FunctionException error) {
  final details = error.details;
  Map<String, dynamic>? rawMap;
  if (details is Map) {
    rawMap = supabaseRpcMap(details);
  } else if (details is String && details.trim().isNotEmpty) {
    try {
      rawMap = supabaseRpcMap(jsonDecode(details));
    } catch (_) {}
  }
  final payload = parseEdgeFunctionError(error.details);
  final message =
      rawMap?['error']?.toString().trim() ?? payload.message?.trim();
  final errorCode = rawMap?['error_code']?.toString().trim();
  if ((message != null && message.isNotEmpty) ||
      (errorCode != null && errorCode.isNotEmpty)) {
    return {
      'success': false,
      if (errorCode != null && errorCode.isNotEmpty) 'error_code': errorCode,
      if (message != null && message.isNotEmpty) 'error': message,
    };
  }
  return rawMap;
}
