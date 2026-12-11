import 'package:flutter_test/flutter_test.dart';
import 'package:thriftline/features/buyer/data/checkout_payment_errors.dart';

void main() {
  group('buyerFacingPaymentStartError', () {
    test('never exposes seller listing limit text', () {
      const raw =
          'listing_limit_reached: You can have up to 10 active listings at a time.';
      final message = buyerFacingPaymentStartError(raw);
      expect(message.contains('10 active listings'), isFalse);
      expect(message.contains('listing_limit'), isFalse);
    });

    test('maps void_unpaid_checkout ambiguity to retry copy', () {
      final message = buyerFacingPaymentStartError(
        'function public.void_unpaid_checkout(uuid) is not unique',
      );
      expect(
        message,
        'We could not prepare your payment. Please try again in a moment.',
      );
    });

    test(
      'distinguishes error categories without leaking raw provider payloads',
      () {
        expect(
          classifyPaymentStartError(
            errorCode: 'payment_provider_auth_failed',
            statusCode: 503,
          ),
          PaymongoCheckoutErrorKind.providerConfigUnavailable,
        );
        final raw401Leak = buyerFacingPaymentStartError(
          'paymongo create session failed 401 {"errors":[{"code":"network_error","detail":"Received non-200 response: 404"}]}',
          errorCode: 'payment_provider_auth_failed',
          statusCode: 503,
        );
        expect(raw401Leak, contains('temporarily unavailable'));
        expect(raw401Leak.contains('401'), isFalse);
        expect(raw401Leak.contains('404'), isFalse);
        expect(raw401Leak.toLowerCase().contains('paymongo'), isFalse);

        expect(
          classifyPaymentStartError(
            errorCode: 'payment_network_error',
            statusCode: 504,
          ),
          PaymongoCheckoutErrorKind.temporaryNetwork,
        );
        expect(
          classifyPaymentStartError(
            errorCode: 'paymongo_rejected',
            statusCode: 422,
          ),
          PaymongoCheckoutErrorKind.paymongoRejected,
        );
        expect(
          classifyPaymentStartError(
            errorCode: 'unauthenticated',
            statusCode: 401,
          ),
          PaymongoCheckoutErrorKind.authFailure,
        );
        expect(
          classifyPaymentStartError(
            errorCode: 'checkout_session_expired',
            statusCode: 400,
          ),
          PaymongoCheckoutErrorKind.sessionExpired,
        );
        expect(
          classifyPaymentStartError(
            errorCode: 'existing_payment_obligation',
            statusCode: 409,
          ),
          PaymongoCheckoutErrorKind.existingObligation,
        );
        expect(
          classifyPaymentStartError(
            errorCode: 'invalid_checkout_info',
            statusCode: 400,
          ),
          PaymongoCheckoutErrorKind.invalidCheckoutInfo,
        );
        expect(
          classifyPaymentStartError(statusCode: 500),
          PaymongoCheckoutErrorKind.backendError,
        );
      },
    );
  });
}
