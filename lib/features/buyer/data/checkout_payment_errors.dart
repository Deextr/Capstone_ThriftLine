import '../../seller/data/listing_limit.dart';

/// Structured error categories for payment initialization so buyers receive
/// clear, specific guidance without exposing internal API/provider details.
enum PaymongoCheckoutErrorKind {
  temporaryNetwork,
  paymentInitFailed,
  invalidCheckoutInfo,
  authFailure,
  paymongoRejected,
  providerConfigUnavailable,
  existingObligation,
  sessionExpired,
  backendError;

  bool get isRetryable => switch (this) {
    PaymongoCheckoutErrorKind.temporaryNetwork ||
    PaymongoCheckoutErrorKind.paymentInitFailed ||
    PaymongoCheckoutErrorKind.providerConfigUnavailable ||
    PaymongoCheckoutErrorKind.backendError => true,
    PaymongoCheckoutErrorKind.invalidCheckoutInfo ||
    PaymongoCheckoutErrorKind.authFailure ||
    PaymongoCheckoutErrorKind.paymongoRejected ||
    PaymongoCheckoutErrorKind.existingObligation ||
    PaymongoCheckoutErrorKind.sessionExpired => false,
  };
}

PaymongoCheckoutErrorKind classifyPaymentStartError({
  String? errorCode,
  int? statusCode,
  String? rawMessage,
}) {
  final code = errorCode?.trim().toLowerCase() ?? '';
  switch (code) {
    case 'payment_network_error':
    case 'payment_provider_unavailable':
      return PaymongoCheckoutErrorKind.temporaryNetwork;
    case 'payment_provider_auth_failed':
      return PaymongoCheckoutErrorKind.providerConfigUnavailable;
    case 'paymongo_rejected':
      return PaymongoCheckoutErrorKind.paymongoRejected;
    case 'unauthenticated':
      return PaymongoCheckoutErrorKind.authFailure;
    case 'invalid_checkout_info':
      return PaymongoCheckoutErrorKind.invalidCheckoutInfo;
    case 'checkout_session_expired':
      return PaymongoCheckoutErrorKind.sessionExpired;
    case 'existing_payment_obligation':
    case 'payment_already_starting':
    case 'auction_payment_due':
      return PaymongoCheckoutErrorKind.existingObligation;
    case 'payment_init_failed':
      return PaymongoCheckoutErrorKind.paymentInitFailed;
  }

  final lower = rawMessage?.trim().toLowerCase() ?? '';
  if (statusCode == 401 ||
      statusCode == 403 ||
      lower.contains('please sign in') ||
      lower.contains('jwt expired') ||
      lower.contains('invalid jwt')) {
    return PaymongoCheckoutErrorKind.authFailure;
  }
  if (statusCode == 409 ||
      lower.contains('already starting') ||
      lower.contains('auction payment due') ||
      lower.contains('auction win that still needs payment')) {
    return PaymongoCheckoutErrorKind.existingObligation;
  }
  if (statusCode == 422 ||
      lower.contains('minimum amount') ||
      lower.contains('below the php')) {
    return PaymongoCheckoutErrorKind.paymongoRejected;
  }
  if (statusCode == 503) {
    return PaymongoCheckoutErrorKind.providerConfigUnavailable;
  }
  if (statusCode == 504 ||
      lower.contains('timed out') ||
      lower.contains('too long') ||
      lower.contains('connection') ||
      lower.contains('offline') ||
      lower.contains('network')) {
    return PaymongoCheckoutErrorKind.temporaryNetwork;
  }
  if (lower.contains('payment window') ||
      lower.contains('checkout expired') ||
      lower.contains('checkout was not completed')) {
    return PaymongoCheckoutErrorKind.sessionExpired;
  }
  if (lower.contains('delivery address') ||
      lower.contains('order not found') ||
      lower.contains('no payable amount') ||
      lower.contains('pay with qr ph') ||
      lower.contains('insufficient_stock')) {
    return PaymongoCheckoutErrorKind.invalidCheckoutInfo;
  }
  if (statusCode != null && statusCode >= 500) {
    return PaymongoCheckoutErrorKind.backendError;
  }
  return PaymongoCheckoutErrorKind.paymentInitFailed;
}

/// Maps backend/PostgREST/Edge-Function payment-start failures to buyer-safe copy.
String buyerFacingPaymentStartError(
  String? raw, {
  String? errorCode,
  int? statusCode,
}) {
  final text = raw?.trim() ?? '';
  final kind = classifyPaymentStartError(
    errorCode: errorCode,
    statusCode: statusCode,
    rawMessage: text,
  );

  if (text.isEmpty) {
    return _defaultCopyForKind(kind);
  }
  if (listingLimitMessageFromError(Exception(text)) != null) {
    return 'We could not prepare your payment. Please try again in a moment.';
  }
  final lower = text.toLowerCase();
  if (lower.contains('is not unique') &&
      lower.contains('void_unpaid_checkout')) {
    return 'We could not prepare your payment. Please try again in a moment.';
  }
  if (lower.contains('listing_limit_reached')) {
    return 'We could not prepare your payment. Please try again in a moment.';
  }
  if (lower.contains('insufficient_stock')) {
    return 'Available stock has changed. Refresh your cart and try again.';
  }
  if (lower.contains('delivery address')) {
    return 'Add a delivery address before paying.';
  }
  if (lower.contains('pay with qr ph') ||
      lower.contains('choose card or gcash') ||
      (lower.contains('choose card') && lower.contains('gcash'))) {
    return 'Pay with QR Ph.';
  }
  if (lower.contains('please sign in') ||
      lower.contains('jwt expired') ||
      lower.contains('invalid jwt')) {
    return 'Your session expired. Please sign in again to pay.';
  }
  if (lower.contains('payment window') && lower.contains('auction')) {
    return 'Your payment window for this auction has ended.';
  }
  if (lower.contains('checkout was not completed') ||
      lower.contains('checkout expired')) {
    return text;
  }
  if (lower.contains('already starting')) {
    return text;
  }
  if (lower.contains('minimum amount') || lower.contains('below the php')) {
    return text;
  }
  if (lower.contains('temporarily unavailable') ||
      lower.contains('service is busy') ||
      lower.contains('could not reach the payment service') ||
      lower.contains('payment took too long') ||
      lower.contains('could not be accepted by the payment provider')) {
    return text;
  }
  // Never leak raw Postgres, PostgREST, HTTP, or upstream API details.
  if (lower.contains('postgrest') ||
      lower.contains('postgres') ||
      lower.contains('42725') ||
      lower.contains('check_violation') ||
      lower.contains('pgrst') ||
      lower.contains('network_error') ||
      lower.contains('non-200') ||
      lower.contains('checkout_session') ||
      lower.contains('socketexception') ||
      lower.contains('clientexception') ||
      lower.contains('paymongo')) {
    return _defaultCopyForKind(kind);
  }
  return text;
}

String _defaultCopyForKind(PaymongoCheckoutErrorKind kind) => switch (kind) {
  PaymongoCheckoutErrorKind.temporaryNetwork =>
    'Could not connect to the payment service. Check your connection and try again.',
  PaymongoCheckoutErrorKind.providerConfigUnavailable =>
    'Online payment is temporarily unavailable. Please try again later.',
  PaymongoCheckoutErrorKind.paymongoRejected =>
    'Your payment could not be accepted by the payment provider. Check your order details and try again.',
  PaymongoCheckoutErrorKind.authFailure =>
    'Your session expired. Please sign in again to pay.',
  PaymongoCheckoutErrorKind.invalidCheckoutInfo =>
    'Some checkout details are invalid. Review your order and delivery address, then try again.',
  PaymongoCheckoutErrorKind.existingObligation =>
    'You have an existing payment in progress or an auction payment due.',
  PaymongoCheckoutErrorKind.sessionExpired =>
    'This checkout session has expired. Start checkout again to continue.',
  PaymongoCheckoutErrorKind.backendError =>
    'We could not prepare your payment right now. Your order has not been charged—please try again.',
  PaymongoCheckoutErrorKind.paymentInitFailed =>
    'We could not start your payment right now. Your order has not been charged—please try again.',
};
