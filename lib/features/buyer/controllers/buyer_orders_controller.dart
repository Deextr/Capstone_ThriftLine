import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/services/supabase_service.dart';
import '../../../core/utils/supabase_errors.dart';
import '../../../core/utils/ph_phone.dart';
import '../../../core/utils/supabase_rpc.dart';
import '../../../models/address_model.dart';
import '../../../models/community_report_model.dart';
import '../../../models/order_model.dart';
import '../../../models/review_model.dart';
import '../../../providers/auth_provider.dart';
import '../../profile/data/address_service.dart';
import '../../trust_safety/data/report_query.dart';
import '../../trust_safety/data/review_query.dart';
import '../data/auction_checkout_order.dart';
import '../data/checkout_payment_errors.dart';
import '../data/checkout_payment_group.dart';
import '../data/buyer_order_refund.dart';
import '../data/buyer_transaction.dart';
import '../data/order_query.dart';
import '../data/paymongo_checkout.dart';

class BuyerOrdersController extends ChangeNotifier {
  BuyerOrdersController({
    required SupabaseService supabase,
    required AuthProvider auth,
    this.orderId,
  }) : _supabase = supabase,
       _auth = auth {
    _subscribe();
    _lifecycle = AppLifecycleListener(
      onResume: () {
        unawaited(_refreshAfterResume());
      },
    );
    load();
  }

  final SupabaseService _supabase;
  final AuthProvider _auth;
  final String? orderId;

  List<OrderModel> _orders = [];
  OrderModel? _order;
  List<OrderModel> _paymentGroup = [];
  Map<String, ReviewModel> _myReviews = {};
  Map<String, CommunityReportModel> _myReportsByOrderId = {};
  bool _isLoading = true;
  bool _isSavingAddress = false;
  bool _isStartingPayment = false;
  bool _isConfirmingPayment = false;
  bool _isAbandoning = false;
  bool _isUpdatingDelivery = false;
  String? _errorMessage;
  String? _paymentStartError;
  PaymongoCheckoutErrorKind? _paymentStartErrorKind;
  String? _unsuccessfulOutcome;
  String? _deliveryPin;
  BuyerOrderRefundInfo? _orderRefund;
  bool _isSubmittingRefundGcash = false;
  String? _refundGcashError;
  RealtimeChannel? _channel;
  AppLifecycleListener? _lifecycle;
  int _returnGeneration = 0;
  int _loadGeneration = 0;
  int _inFlightLoads = 0;
  bool _disposed = false;
  bool _skipPaymentReconcileOnce = false;
  bool _checkoutClosed = false;
  bool _awaitingPaymongoReturn = false;
  bool _checkoutReturnSettled = false;
  bool _paymentStatusUnverified = false;
  int _returnReconcileDepth = 0;
  Timer? _returnReconcileTimer;

  List<OrderModel> get orders => _orders;
  List<OrderModel> get awaitingPayment => buyerAwaitingPayment(_orders);
  OrderModel? get order => _order;
  List<OrderModel> get paymentGroup {
    if (_paymentGroup.isNotEmpty) return List.unmodifiable(_paymentGroup);
    final current = _order;
    return current == null ? const [] : [current];
  }

  double get paymentGroupTotal =>
      paymentGroup.fold<double>(0, (sum, order) => sum + order.total);
  ReviewModel? reviewFor(String orderId) => _myReviews[orderId];
  CommunityReportModel? reportForOrder(String orderId) =>
      _myReportsByOrderId[orderId];
  bool get isLoading => _isLoading;
  bool get isSavingAddress => _isSavingAddress;
  bool get isStartingPayment => _isStartingPayment;
  bool get isConfirmingPayment => _isConfirmingPayment;
  bool get awaitingPaymongoReturn => _awaitingPaymongoReturn;
  bool get isPaymentStatusUnverified =>
      _paymentStatusUnverified && !showsPaymentFailureUi && !isPaymentGroupPaid;
  bool get isAbandoning => _isAbandoning;
  bool get checkoutClosed => _checkoutClosed;
  bool get isUpdatingDelivery => _isUpdatingDelivery;
  String? get errorMessage => _errorMessage;
  String? get paymentStartError => _paymentStartError;
  PaymongoCheckoutErrorKind? get paymentStartErrorKind =>
      _paymentStartErrorKind;
  String? get deliveryPin => _deliveryPin;

  void clearPaymentStartError() {
    if (_paymentStartError == null && _paymentStartErrorKind == null) return;
    _paymentStartError = null;
    _paymentStartErrorKind = null;
    _notify();
  }

  BuyerOrderRefundInfo? get orderRefund => _orderRefund;
  BuyerTransaction? get orderRefundTransaction => _orderRefund?.transaction;
  bool get isSubmittingRefundGcash => _isSubmittingRefundGcash;
  String? get refundGcashError => _refundGcashError;

  RefundGcashFormBindings get refundGcashBindings => RefundGcashFormBindings(
    isSubmitting: _isSubmittingRefundGcash,
    error: _refundGcashError,
    clearError: clearRefundGcashError,
    submit: _submitOrderRefundGcash,
  );

  void clearRefundGcashError() {
    if (_refundGcashError == null) return;
    _refundGcashError = null;
    _notify();
  }

  Future<bool> _submitOrderRefundGcash({
    required String accountName,
    required String mobileNumber,
  }) async {
    final txn = _orderRefund?.transaction;
    final escrowId = txn?.escrowId;
    if (escrowId == null || txn == null || !txn.needsGcashDetails) {
      _refundGcashError = 'GCash details are not needed for this refund.';
      _notify();
      return false;
    }
    if (_isSubmittingRefundGcash) return false;
    _isSubmittingRefundGcash = true;
    _refundGcashError = null;
    _notify();
    try {
      _refundGcashError = await submitMyRefundGcash(
        supabase: _supabase,
        escrowId: escrowId,
        accountName: accountName,
        mobileNumber: mobileNumber,
      );
      if (_refundGcashError != null) return false;
      await _loadOrderRefund();
      return true;
    } finally {
      _isSubmittingRefundGcash = false;
      _notify();
    }
  }

  bool get isExpiredPayment =>
      _unsuccessfulOutcome == 'expired' || (_order?.isExpiredCheckout ?? false);

  bool get showsPaymentFailureUi =>
      !_checkoutClosed &&
      (isExpiredPayment ||
          _unsuccessfulOutcome == 'failed' ||
          checkoutPaymentGroupHasFailure(paymentGroup) ||
          (_order?.isPaymongoPaymentFailure ?? false));

  /// Combined checkout is paid only when every seller order in the group is paid.
  bool get isPaymentGroupPaid => isCheckoutPaymentGroupPaid(
    paymentGroup.isNotEmpty
        ? paymentGroup
        : (_order == null ? const <OrderModel>[] : [_order!]),
  );

  bool get paymentGroupNeedsPayment => checkoutPaymentGroupNeedsPayment(
    paymentGroup.isNotEmpty
        ? paymentGroup
        : (_order == null ? const <OrderModel>[] : [_order!]),
  );

  Future<void> _healAuctionCheckoutOrderIfNeeded() async {
    final current = _order;
    final auctionId = current?.auctionId?.trim();
    if (current == null ||
        auctionId == null ||
        auctionId.isEmpty ||
        !current.isAuctionObligation ||
        !current.needsBuyerPayment) {
      return;
    }
    final missingLineItems = current.items.isEmpty;
    final missingTotals = current.amount <= 0 || current.total <= 0;
    if (!missingLineItems && !missingTotals) return;

    final healed = await ensureMyAuctionOrder(_supabase, auctionId);
    if (!healed.success || healed.orderId == null) return;

    final myId = _auth.user?.id;
    if (myId == null) return;
    final refetched = await fetchOrderById(
      _supabase,
      healed.orderId!,
      buyerId: myId,
    );
    if (refetched != null) {
      _order = refetched;
    }
  }

  Future<void> load({bool showSpinner = true}) async {
    final myId = _auth.user?.id;
    final generation = ++_loadGeneration;
    if (myId == null) {
      _orders = [];
      _order = null;
      _paymentGroup = [];
      _myReviews = {};
      _myReportsByOrderId = {};
      _isLoading = false;
      _notify();
      return;
    }
    if (showSpinner) {
      _isLoading = true;
      _errorMessage = null;
      _notify();
    }
    _inFlightLoads++;
    try {
      unawaited(_completeExpiredInspections());
      if (orderId == null) {
        // Release abandoned session-less fixed-price checkouts (e.g. after app
        // termination before PayMongo started). Live PayMongo sessions, paid
        // orders, and auctions are protected server-side.
        await restoreAbandonedFixedPriceCheckouts(_supabase);
        await syncMyUnpaidCheckouts(_supabase);
      }
      if (generation != _loadGeneration) return;
      if (orderId != null) {
        final fetched = await fetchOrderById(
          _supabase,
          orderId!,
          buyerId: myId,
        );
        if (generation != _loadGeneration) return;
        _order = fetched;
        if (_order != null) {
          if (_order!.needsBuyerPayment && !_order!.isAuctionObligation) {
            await healMyPendingFixedCheckoutTotals(_supabase, _order!.id);
            if (generation != _loadGeneration) return;
            final refreshed = await fetchOrderById(
              _supabase,
              orderId!,
              buyerId: myId,
            );
            if (generation != _loadGeneration) return;
            if (refreshed != null) {
              _order = refreshed;
            }
          }
          await _healAuctionCheckoutOrderIfNeeded();
          if (generation != _loadGeneration) return;
        }
        if (_order != null && _order!.needsBuyerPayment) {
          if (_skipPaymentReconcileOnce) {
            _skipPaymentReconcileOnce = false;
          } else if (_returnReconcileDepth == 0 && _awaitingPaymongoReturn) {
            // Only reconcile after PayMongo hosted checkout — not on every
            // order reload (realtime would loop reconcile → UPDATE → reload).
            await _reconcileOpenCheckout(orderId!);
            if (generation != _loadGeneration) return;
          }
        }
        if (_order == null) {
          _errorMessage = 'Order not found.';
          _paymentGroup = [];
        } else {
          await _loadPaymentGroup(myId);
        }
        if (generation != _loadGeneration) return;
        if (_order != null && !_order!.needsBuyerPayment) {
          _isConfirmingPayment = false;
          _paymentStatusUnverified = false;
          if (!_checkoutClosed && _order!.isPaymongoPaymentFailure) {
            _unsuccessfulOutcome = _order!.isExpiredCheckout
                ? 'expired'
                : 'failed';
          }
        }
        await _maybeLoadDeliveryPin();
        await _loadOrderRefund();
      } else {
        _orders = await fetchOrdersForBuyer(_supabase, myId);
        if (generation != _loadGeneration) return;
        if (_orders.every((o) => !o.needsBuyerPayment)) {
          _isConfirmingPayment = false;
        }
      }
      await _loadMyReviews(myId);
      await _loadMyReportsForOrders(myId);
    } catch (e) {
      debugPrint('BuyerOrdersController.load error: $e');
      if (generation == _loadGeneration) {
        _errorMessage = userFacingOrderLoadError(
          e,
          fallback: 'Unable to load orders. Please try again.',
        );
      }
    } finally {
      _inFlightLoads--;
      if (_inFlightLoads <= 0) {
        _inFlightLoads = 0;
        _isLoading = false;
        _notify();
      }
    }
  }

  Future<String?> setAddress(String addressId) async {
    final id = orderId ?? _order?.id;
    if (id == null) return 'Order not found.';
    _isSavingAddress = true;
    _notify();
    try {
      final book = await AddressService(_supabase).listMine();
      AddressModel? saved;
      for (final row in book) {
        if (row.id == addressId) {
          saved = row;
          break;
        }
      }
      if (saved == null) return 'Address not found.';
      if (!saved.hasValidPhoneContact) {
        return 'Enter a valid 11-digit mobile number starting with 09. '
            'Edit this delivery address and try again.';
      }
      final rpcRes = await _supabase.client.rpc(
        'set_order_address',
        params: {'p_order_id': id, 'p_address_id': addressId},
      );
      if (!supabaseRpcSuccess(rpcRes)) {
        return supabaseRpcError(
          rpcRes,
          fallback: 'Could not save that address.',
        );
      }
      await load(showSpinner: false);
      return null;
    } catch (e) {
      debugPrint('BuyerOrdersController.setAddress error: $e');
      return 'Could not save that address.';
    } finally {
      _isSavingAddress = false;
      _notify();
    }
  }

  Future<PaymongoCheckoutResult> startPaymongoCheckout(
    String payOrderId,
  ) async {
    if (_isStartingPayment) {
      return const PaymongoCheckoutResult(
        success: false,
        errorCode: 'payment_already_starting',
        errorKind: PaymongoCheckoutErrorKind.existingObligation,
        error: 'Payment is already starting. Please wait a moment.',
      );
    }
    final current = _order;
    if (current != null && !current.hasValidDeliveryAddress) {
      const error = 'Add a delivery address before paying.';
      _paymentStartError = error;
      _paymentStartErrorKind = PaymongoCheckoutErrorKind.invalidCheckoutInfo;
      _notify();
      return const PaymongoCheckoutResult(
        success: false,
        errorCode: 'invalid_checkout_info',
        errorKind: PaymongoCheckoutErrorKind.invalidCheckoutInfo,
        error: error,
      );
    }
    _isStartingPayment = true;
    _paymentStartError = null;
    _paymentStartErrorKind = null;
    _invalidateReturnReconcile();
    _paymentStatusUnverified = false;
    _notify();
    try {
      final result = await createPaymongoCheckout(
        _supabase,
        orderId: payOrderId,
      );
      if (result.alreadyPaid) {
        _awaitingPaymongoReturn = false;
        _isConfirmingPayment = false;
        _paymentStatusUnverified = false;
        _paymentStartError = null;
        _paymentStartErrorKind = null;
        await load(showSpinner: false);
        return result;
      }
      if (!result.success) {
        _paymentStartError =
            result.error ??
            buyerFacingPaymentStartError(null, errorCode: result.errorCode);
        _paymentStartErrorKind = result.errorKind;
        if (result.errorKind == PaymongoCheckoutErrorKind.sessionExpired) {
          unawaited(load(showSpinner: false));
        }
      }
      return result;
    } finally {
      _isStartingPayment = false;
      _notify();
    }
  }

  /// Call after PayMongo hosted checkout opens in the external browser.
  void markPaymongoBrowserOpened() {
    _awaitingPaymongoReturn = true;
    _checkoutReturnSettled = false;
    _paymentStatusUnverified = false;
    _unsuccessfulOutcome = null;
    _notify();
  }

  void clearPaymongoAwaiting() {
    _awaitingPaymongoReturn = false;
    _isConfirmingPayment = false;
    _paymentStatusUnverified = false;
    _notify();
  }

  /// Buyer-initiated status check after checkout is closed. Does not start PayMongo.
  Future<PaymongoAppReturnResult> checkPaymongoPaymentStatus() {
    return handlePaymongoAppReturn(
      hostedCheckoutOpened: true,
      forceConfirmingUi: true,
    );
  }

  Future<PaymongoAppReturnResult> handlePaymongoAppReturn({
    String? returnStatus,
    bool fromReturnRedirect = false,
    bool hostedCheckoutOpened = false,
    bool forceConfirmingUi = false,
  }) async {
    final id = orderId ?? _order?.id;
    if (id == null || id.isEmpty) return PaymongoAppReturnResult.pending;

    final fromHostedCheckout =
        _awaitingPaymongoReturn || hostedCheckoutOpened || fromReturnRedirect;

    if (!fromHostedCheckout) {
      return PaymongoAppReturnResult.pending;
    }

    if (_returnReconcileDepth > 0 && !forceConfirmingUi) {
      return PaymongoAppReturnResult.pending;
    }

    final generation = ++_returnGeneration;
    _returnReconcileTimer?.cancel();
    _returnReconcileTimer = null;

    final showConfirmingUi = !_checkoutReturnSettled || forceConfirmingUi;
    if (showConfirmingUi) {
      _isConfirmingPayment = true;
      _unsuccessfulOutcome = null;
      _notify();
    }

    _returnReconcileDepth++;
    try {
      const retryDelaysMs = <int>[0, 800];
      for (var attempt = 0; attempt < retryDelaysMs.length; attempt++) {
        if (retryDelaysMs[attempt] > 0) {
          await Future<void>.delayed(
            Duration(milliseconds: retryDelaysMs[attempt]),
          );
        }
        if (_disposed || generation != _returnGeneration) {
          return PaymongoAppReturnResult.pending;
        }

        final started = DateTime.now();
        if (kDebugMode) {
          debugPrint(
            '[Payment] reconcile attempt ${attempt + 1} order=$id '
            'returnStatus=$returnStatus',
          );
        }

        final reconciled = await reconcilePaymongoCheckout(
          _supabase,
          orderId: id,
        );
        await _refreshOrderAfterReconcile(id);
        if (_disposed || generation != _returnGeneration) {
          return PaymongoAppReturnResult.pending;
        }

        if (kDebugMode) {
          debugPrint(
            '[Payment] reconcile outcome=${reconciled.outcome} '
            'elapsed=${DateTime.now().difference(started).inMilliseconds}ms',
          );
        }

        if (_isReconcilePaid(reconciled)) {
          _markCheckoutPaid();
          return PaymongoAppReturnResult.paid;
        }

        if (reconciled.isUnsuccessful ||
            checkoutPaymentGroupHasFailure(paymentGroup) ||
            (_order?.isPaymongoPaymentFailure ?? false)) {
          _awaitingPaymongoReturn = false;
          return _completePaymongoFailure(
            orderId: id,
            generation: generation,
            clientOutcome: reconciled.isExpired ? 'expired' : 'failed',
            showFailureUiFirst: true,
          );
        }
      }
    } finally {
      _returnReconcileDepth--;
    }

    if (_disposed || generation != _returnGeneration) {
      return PaymongoAppReturnResult.pending;
    }

    // Closing hosted checkout is not proof of failure. Stop blocking the UI.
    _checkoutReturnSettled = true;
    _isConfirmingPayment = false;
    _awaitingPaymongoReturn = false;
    _paymentStatusUnverified = paymentGroupNeedsPayment;
    _notify();
    _scheduleReturnReconcileFollowUp(orderId: id, generation: generation);
    return PaymongoAppReturnResult.pending;
  }

  void _markCheckoutPaid() {
    _awaitingPaymongoReturn = false;
    _checkoutReturnSettled = true;
    _isConfirmingPayment = false;
    _paymentStatusUnverified = false;
    _unsuccessfulOutcome = null;
    _errorMessage = null;
    _notify();
  }

  void _invalidateReturnReconcile() {
    _returnGeneration++;
    _returnReconcileTimer?.cancel();
    _returnReconcileTimer = null;
  }

  bool _isReconcilePaid(PaymongoReconcileResult reconciled) {
    return reconciled.isPaid ||
        isPaymentGroupPaid ||
        (_order?.isPaidCheckout ?? false);
  }

  void _scheduleReturnReconcileFollowUp({
    required String orderId,
    required int generation,
  }) {
    _returnReconcileTimer?.cancel();
    var followUp = 0;
    _returnReconcileTimer = Timer.periodic(const Duration(seconds: 3), (
      timer,
    ) async {
      followUp++;
      if (_disposed || generation != _returnGeneration || followUp > 20) {
        timer.cancel();
        _returnReconcileTimer = null;
        if (followUp > 20 && !_disposed && generation == _returnGeneration) {
          _isConfirmingPayment = false;
          _checkoutReturnSettled = true;
          _paymentStatusUnverified = paymentGroupNeedsPayment;
          _notify();
        }
        return;
      }

      final reconciled = await reconcilePaymongoCheckout(
        _supabase,
        orderId: orderId,
      );
      await _refreshOrderAfterReconcile(orderId);
      if (_disposed || generation != _returnGeneration) {
        timer.cancel();
        _returnReconcileTimer = null;
        return;
      }

      if (_isReconcilePaid(reconciled)) {
        timer.cancel();
        _returnReconcileTimer = null;
        _markCheckoutPaid();
        return;
      }

      if (reconciled.isUnsuccessful ||
          checkoutPaymentGroupHasFailure(paymentGroup) ||
          (_order?.isPaymongoPaymentFailure ?? false)) {
        timer.cancel();
        _returnReconcileTimer = null;
        unawaited(
          _completePaymongoFailure(
            orderId: orderId,
            generation: generation,
            clientOutcome: reconciled.isExpired ? 'expired' : 'failed',
            showFailureUiFirst: true,
          ),
        );
      }
    });
  }

  Future<void> _refreshOrderAfterReconcile(String id) async {
    final myId = _auth.user?.id;
    if (myId == null) return;
    try {
      _order = await fetchOrderById(_supabase, id, buyerId: myId);
      await _loadPaymentGroup(myId);
      _notify();
    } catch (e) {
      debugPrint('BuyerOrdersController._refreshOrderAfterReconcile error: $e');
    }
  }

  Future<PaymongoAppReturnResult> _completePaymongoFailure({
    required String orderId,
    required int generation,
    required String clientOutcome,
    bool showFailureUiFirst = false,
  }) async {
    if (_disposed || generation != _returnGeneration) {
      return PaymongoAppReturnResult.pending;
    }

    if (showFailureUiFirst) {
      _isConfirmingPayment = false;
      _paymentStatusUnverified = false;
      _unsuccessfulOutcome = clientOutcome == 'expired' ? 'expired' : 'failed';
      _notify();
    }

    if (_order == null || !_order!.isAuctionObligation) {
      final restoreCart = !(_order?.isBuyNowCheckout ?? false);
      await finalizeMyPaymongoCheckout(
        _supabase,
        orderId: orderId,
        clientOutcome: clientOutcome,
        restoreCart: restoreCart,
      );
      _skipPaymentReconcileOnce = true;
      await _refreshOrderAfterReconcile(orderId);
      if (_disposed || generation != _returnGeneration) {
        return PaymongoAppReturnResult.pending;
      }
      if (restoreCart) {
        unawaited(restoreAbandonedFixedPriceCheckouts(_supabase));
      }
    }

    _awaitingPaymongoReturn = false;
    _checkoutReturnSettled = true;
    _isConfirmingPayment = false;
    _paymentStatusUnverified = false;
    _unsuccessfulOutcome = clientOutcome == 'expired' ? 'expired' : 'failed';
    _notify();
    return PaymongoAppReturnResult.failed;
  }

  Future<void> _refreshAfterResume() async {
    if (_disposed || orderId == null) return;
    if (_awaitingPaymongoReturn) {
      if (kDebugMode) {
        debugPrint('[Payment] App resumed (controller) order=$orderId');
      }
      await handlePaymongoAppReturn(hostedCheckoutOpened: true);
      return;
    }
    await load(showSpinner: false);
  }

  Future<void> _loadPaymentGroup(String buyerId) async {
    final current = _order;
    final groupId = current?.checkoutGroupId;
    if (current == null) {
      _paymentGroup = [];
      return;
    }
    if (groupId == null || groupId.isEmpty) {
      _paymentGroup = [current];
      return;
    }
    try {
      final group = await fetchOrdersForCheckoutGroup(
        _supabase,
        groupId,
        buyerId: buyerId,
      );
      _paymentGroup = group.isEmpty ? [current] : group;
    } catch (e) {
      debugPrint('BuyerOrdersController._loadPaymentGroup error: $e');
      _paymentGroup = [current];
    }
  }

  Future<void> _reconcileOpenCheckout(String id) async {
    final reconciled = await reconcilePaymongoCheckout(_supabase, orderId: id);
    if (_disposed) return;
    await _refreshOrderAfterReconcile(id);
    if (_disposed) return;
    if (_isReconcilePaid(reconciled)) {
      _markCheckoutPaid();
      return;
    }
    if (reconciled.isPending && paymentGroupNeedsPayment) {
      if (_awaitingPaymongoReturn && !_checkoutReturnSettled) {
        return;
      }
      _isConfirmingPayment = false;
      if (_checkoutReturnSettled) {
        _paymentStatusUnverified = true;
      }
      _notify();
    }
  }

  /// Buyer intentionally leaves payment (not PayMongo failure).
  Future<String?> abandonUnpaidCheckout(
    String payOrderId, {
    bool restoreCart = true,
  }) async {
    if (_isAbandoning) return null;
    _isAbandoning = true;
    _invalidateReturnReconcile();
    _notify();
    final isAuction = (_order?.auctionId ?? '').isNotEmpty;
    final restore = restoreCart && !isAuction;
    final targetOrderId = _order?.id ?? payOrderId;
    try {
      final rpcMap = await _rpcAbandonUnpaidCheckout(
        targetOrderId,
        restoreCart: restore,
      );
      final rpcOk = supabaseRpcSuccess(rpcMap);
      if (!rpcOk) {
        debugPrint('abandonUnpaidCheckout RPC failed: $rpcMap');
        _checkoutClosed = false;
        await load(showSpinner: false);
        if (_order?.isAbandonedCheckout == true ||
            _order?.isFailedCheckout == true ||
            !(_order?.needsBuyerPayment ?? true)) {
          _isConfirmingPayment = false;
          _unsuccessfulOutcome = null;
          return null;
        }
        return supabaseRpcError(
          rpcMap,
          fallback: 'We could not close this checkout yet. Please try again.',
        );
      }
      if (rpcMap?['already_paid'] == true) {
        _checkoutClosed = false;
        await load(showSpinner: false);
        return 'This order is already paid.';
      }
      _skipPaymentReconcileOnce = true;
      _awaitingPaymongoReturn = false;
      _checkoutReturnSettled = true;
      _isConfirmingPayment = false;
      _paymentStatusUnverified = false;
      _errorMessage = null;
      _unsuccessfulOutcome = null;
      _checkoutClosed = true;
      _notify();
      await load(showSpinner: false);
      return null;
    } catch (e) {
      _checkoutClosed = false;
      if (e is PostgrestException) {
        debugPrint(
          'BuyerOrdersController.abandonUnpaidCheckout PostgrestException '
          'code=${e.code} message=${e.message} details=${e.details}',
        );
      } else {
        debugPrint('BuyerOrdersController.abandonUnpaidCheckout error: $e');
      }
      await load(showSpinner: false);
      if (_order?.isAbandonedCheckout == true ||
          _order?.isFailedCheckout == true ||
          !(_order?.needsBuyerPayment ?? true)) {
        return null;
      }
      if (e is PostgrestException) {
        final msg = e.message.trim();
        if (msg.isNotEmpty &&
            (msg.contains('Could not find the function') ||
                msg.contains('does not exist'))) {
          return 'We could not close this checkout yet. The server checkout '
              'update may be missing — apply the latest database migrations.';
        }
      }
      return 'We could not close this checkout yet. Please try again.';
    } finally {
      _isAbandoning = false;
      _notify();
    }
  }

  void clearCheckoutLeaveState() {
    _checkoutClosed = false;
  }

  Future<Map<String, dynamic>?> _rpcAbandonUnpaidCheckout(
    String payOrderId, {
    required bool restoreCart,
  }) async {
    Object? lastError;
    for (final params in [
      {'p_order_id': payOrderId, 'p_restore_cart': restoreCart},
      {'p_order_id': payOrderId},
    ]) {
      try {
        final rpcRes = await _supabase.client.rpc(
          'abandon_unpaid_checkout',
          params: params,
        );
        final map = supabaseRpcMap(rpcRes);
        if (map != null) return map;
      } catch (e) {
        lastError = e;
        debugPrint(
          'BuyerOrdersController._rpcAbandonUnpaidCheckout params=$params error: $e',
        );
      }
    }
    if (lastError != null) throw lastError;
    return null;
  }

  Future<void> _completeExpiredInspections() async {
    try {
      await _supabase.client.rpc('complete_expired_inspections');
    } catch (e) {
      debugPrint('complete_expired_inspections error: $e');
    }
    try {
      await _supabase.client.rpc('process_fulfillment_sla');
    } catch (e) {
      debugPrint('process_fulfillment_sla error: $e');
    }
  }

  Future<void> _loadOrderRefund() async {
    final current = _order;
    if (current == null || !current.isRefundedSale) {
      _orderRefund = null;
      return;
    }
    _orderRefund = await fetchMyOrderRefundStatus(_supabase, current.id);
  }

  Future<void> _maybeLoadDeliveryPin() async {
    final order = _order;
    if (order == null || order.shipment?.pinAvailable != true) {
      _deliveryPin = null;
      return;
    }
    try {
      final rpcRes = await _supabase.client.rpc(
        'get_my_delivery_pin',
        params: {'p_order_id': order.id},
      );
      if (supabaseRpcSuccess(rpcRes)) {
        _deliveryPin = supabaseRpcMap(rpcRes)?['pin']?.toString();
      } else {
        _deliveryPin = null;
      }
    } catch (e) {
      debugPrint('get_my_delivery_pin error: $e');
      _deliveryPin = null;
    }
  }

  Future<String?> confirmDelivery() async {
    final id = orderId ?? _order?.id;
    if (id == null) return 'Order not found.';
    if (_isUpdatingDelivery) return null;
    _isUpdatingDelivery = true;
    _notify();
    try {
      final rpcRes = await _supabase.client.rpc(
        'confirm_delivery',
        params: {'p_order_id': id},
      );
      if (!supabaseRpcSuccess(rpcRes)) {
        return supabaseRpcError(
          rpcRes,
          fallback: 'Could not confirm this delivery.',
        );
      }
      await load(showSpinner: false);
      return null;
    } catch (e) {
      debugPrint('confirm_delivery error: $e');
      return 'Could not confirm this delivery.';
    } finally {
      _isUpdatingDelivery = false;
      _notify();
    }
  }

  Future<String?> verifyReturnPickupPin(String pin) async {
    final id = orderId ?? _order?.id;
    if (id == null) return 'Order not found.';
    if (_isUpdatingDelivery) return null;
    _isUpdatingDelivery = true;
    _notify();
    try {
      final rpcRes = await _supabase.client.rpc(
        'verify_return_pickup_pin',
        params: {'p_order_id': id, 'p_pickup_pin': pin.trim()},
      );
      if (!supabaseRpcSuccess(rpcRes)) {
        return supabaseRpcError(
          rpcRes,
          fallback: 'Could not verify the pickup PIN.',
        );
      }
      await load(showSpinner: false);
      return null;
    } catch (e) {
      debugPrint('verify_return_pickup_pin error: $e');
      return 'Could not verify the pickup PIN.';
    } finally {
      _isUpdatingDelivery = false;
      _notify();
    }
  }

  Future<String?> reportDeliveryProblem({
    required String reason,
    String? details,
  }) async {
    final id = orderId ?? _order?.id;
    if (id == null) return 'Order not found.';
    if (_isUpdatingDelivery) return null;
    _isUpdatingDelivery = true;
    _notify();
    try {
      final rpcRes = await _supabase.client.rpc(
        'report_delivery_problem',
        params: {'p_order_id': id, 'p_reason': reason, 'p_details': details},
      );
      if (!supabaseRpcSuccess(rpcRes)) {
        return supabaseRpcError(
          rpcRes,
          fallback: 'Could not report this problem.',
        );
      }
      await load(showSpinner: false);
      return null;
    } catch (e) {
      debugPrint('report_delivery_problem error: $e');
      return 'Could not report this problem.';
    } finally {
      _isUpdatingDelivery = false;
      _notify();
    }
  }

  /// Opens the device dialer for the local rider assigned to this buyer's
  /// active delivery. RLS protects the order/shipment retrieval; this extra
  /// state check prevents stale screens from exposing an inactive contact.
  Future<String?> callRider() => _openRiderContact(scheme: 'tel');

  /// Opens the device SMS composer without sending a message automatically.
  Future<String?> messageRider() => _openRiderContact(scheme: 'sms');

  /// Opens a courier's official tracking page when the backend identifies a
  /// supported courier. Unknown couriers are left without a fabricated URL.
  Future<String?> trackCourier() async {
    final order = _order;
    final tracking = order?.trackingNumber?.trim();
    if (tracking == null || tracking.isEmpty) {
      return 'Tracking number unavailable.';
    }
    final courier = order?.courier?.trim().toLowerCase() ?? '';
    final encoded = Uri.encodeComponent(tracking);
    final url = courier.contains('j&t') || courier.contains('jnt')
        ? Uri.parse(
            'https://www.jtexpress.ph/index.php/track/track.html?waybillNo=$encoded',
          )
        : courier.contains('ninja')
        ? Uri.parse('https://www.ninjavan.co/en-ph/tracking?id=$encoded')
        : courier.contains('lbc')
        ? Uri.parse('https://www.lbcexpress.com/track?tracking_no=$encoded')
        : null;
    if (url == null) return 'Tracking link unavailable for this courier.';
    try {
      final opened = await launchUrl(url, mode: LaunchMode.externalApplication);
      return opened ? null : 'Unable to open the courier tracking page.';
    } catch (e) {
      debugPrint('BuyerOrdersController.trackCourier error: $e');
      return 'Unable to open the courier tracking page.';
    }
  }

  Future<String?> _openRiderContact({required String scheme}) async {
    final shipment = _order?.shipment;
    if (shipment?.isRiderContactVisibleToBuyer != true) {
      return 'Rider contact is not available for this delivery.';
    }
    final phone = normalizePhMobile(shipment?.riderPhone);
    if (phone == null) return 'Contact number unavailable.';

    try {
      final opened = await launchUrl(
        Uri.parse('$scheme:$phone'),
        mode: LaunchMode.externalApplication,
      );
      return opened
          ? null
          : 'Unable to open your ${scheme == 'tel' ? 'phone app' : 'messaging app'}.';
    } catch (e) {
      debugPrint('BuyerOrdersController._openRiderContact error: $e');
      return 'Unable to open your ${scheme == 'tel' ? 'phone app' : 'messaging app'}.';
    }
  }

  Future<void> _loadMyReviews(String myId) async {
    final ids = <String>{
      if (_order != null && _order!.isCompleted) _order!.id,
      for (final order in _orders)
        if (order.isCompleted) order.id,
    };
    _myReviews = await fetchMyReviewsForOrders(_supabase, myId, ids);
  }

  Future<void> _loadMyReportsForOrders(String myId) async {
    final ids = <String>{
      if (_order != null) _order!.id,
      for (final order in _orders) order.id,
    };
    _myReportsByOrderId = await fetchMyReportsForOrders(_supabase, myId, ids);
  }

  void _subscribe() {
    final myId = _auth.user?.id;
    if (myId == null) return;
    try {
      final channelName = orderId != null
          ? 'buyer-order-$orderId'
          : 'buyer-orders-$myId';
      _channel = _supabase.client
          .channel(channelName)
          .onPostgresChanges(
            event: PostgresChangeEvent.update,
            schema: 'public',
            table: 'orders',
            filter: PostgresChangeFilter(
              type: PostgresChangeFilterType.eq,
              column: orderId != null ? 'order_id' : 'buyer_id',
              value: orderId ?? myId,
            ),
            callback: (_) => unawaited(load(showSpinner: false)),
          )
          .onPostgresChanges(
            event: PostgresChangeEvent.all,
            schema: 'public',
            table: 'reports',
            filter: PostgresChangeFilter(
              type: PostgresChangeFilterType.eq,
              column: 'reporter_id',
              value: myId,
            ),
            callback: (_) => unawaited(load(showSpinner: false)),
          )
          .subscribe();
    } catch (e) {
      debugPrint('BuyerOrdersController realtime error: $e');
    }
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _returnGeneration++;
    _returnReconcileTimer?.cancel();
    _returnReconcileTimer = null;
    _lifecycle?.dispose();
    final channel = _channel;
    _channel = null;
    if (channel != null) {
      unawaited(_supabase.client.removeChannel(channel));
    }
    super.dispose();
  }
}
