import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../../features/auth/domain/legal_documents.dart';
import '../../features/auth/presentation/screens/legal_document_screen.dart';
import '../../features/auth/presentation/screens/admin_portal_required_screen.dart';
import '../../features/auth/presentation/screens/forgot_password_screen.dart';
import '../../features/auth/presentation/screens/login_screen.dart';
import '../../features/auth/presentation/screens/reset_password_screen.dart';
import '../../features/auth/presentation/screens/signup_screen.dart';
import '../../features/auth/presentation/screens/splash_screen.dart';
import '../../features/auth/presentation/screens/verify_email_otp_screen.dart';
import '../../features/auth/presentation/screens/verify_phone_screen.dart';
import '../../features/profile/presentation/screens/address_book_screen.dart';
import '../../features/profile/presentation/screens/payment_methods_screen.dart';
import '../../features/seller/controllers/seller_payout_method_controller.dart';
import '../../features/buyer/presentation/screens/become_seller_screen.dart';
import '../../features/buyer/presentation/screens/buyer_shell_screen.dart';
import '../../features/buyer/presentation/screens/buy_now_screen.dart';
import '../../features/buyer/presentation/screens/cart_screen.dart';
import '../../features/buyer/presentation/screens/checkout_screen.dart';
import '../../features/profile/controllers/following_shops_controller.dart';
import '../../features/profile/controllers/seller_public_profile_controller.dart';
import '../../features/profile/screens/edit_profile_screen.dart';
import '../../features/profile/screens/following_shops_screen.dart';
import '../../features/profile/screens/seller_public_profile_screen.dart';
import '../../providers/following_shops_provider.dart';
import '../../features/buyer/presentation/screens/order_confirmation_screen.dart';
import '../../features/buyer/presentation/screens/order_tracking_screen.dart';
import '../../features/buyer/presentation/screens/payment_proof_screen.dart';
import '../../features/buyer/controllers/buyer_orders_controller.dart';
import '../../features/buyer/controllers/checkout_controller.dart';
import '../../features/buyer/controllers/product_detail_controller.dart';
import '../../features/buyer/controllers/buyer_search_controller.dart';
import '../../features/seller/controllers/my_shop_controller.dart';
import '../../features/seller/controllers/seller_analytics_controller.dart';
import '../../features/seller/data/seller_analytics_service.dart';
import '../../features/seller/presentation/screens/seller_analytics_screen.dart';
import '../../features/seller/controllers/seller_shop_address_controller.dart';
import '../../features/seller/data/seller_shop_address_service.dart';
import '../../features/seller/presentation/screens/seller_shop_address_screen.dart';
import '../../features/seller/controllers/seller_saved_riders_controller.dart';
import '../../features/seller/data/seller_saved_riders_service.dart';
import '../../features/seller/presentation/screens/seller_saved_rider_editor_screen.dart';
import '../../features/seller/presentation/screens/seller_saved_riders_screen.dart';
import '../../features/seller/controllers/seller_earnings_controller.dart';
import '../../features/seller/controllers/seller_orders_controller.dart';
import '../../features/seller/controllers/seller_product_ratings_controller.dart';
import '../../features/seller/controllers/seller_shop_ratings_controller.dart';
import '../../features/seller/presentation/screens/seller_product_rating_detail_screen.dart';
import '../../features/seller/presentation/screens/seller_product_ratings_screen.dart';
import '../../features/seller/presentation/screens/seller_shop_ratings_screen.dart';
import '../../providers/cart_provider.dart';
import '../../features/buyer/presentation/screens/product_detail_screen.dart';
import '../../features/buyer/data/buyer_purchase_category.dart';
import '../../features/buyer/controllers/buyer_transaction_history_controller.dart';
import '../../features/buyer/presentation/screens/buyer_transaction_history_screen.dart';
import '../../features/seller/controllers/seller_transaction_history_controller.dart';
import '../../features/seller/presentation/screens/seller_transaction_history_screen.dart';
import '../../features/buyer/presentation/screens/my_purchases_screen.dart';
import '../../features/buyer/presentation/screens/saved_items_screen.dart';
import '../../features/buyer/presentation/screens/buyer_search_tab.dart';
import '../../features/chat/controllers/chat_detail_controller.dart';
import '../../features/chat/controllers/chat_list_controller.dart';
import '../../features/chat/presentation/screens/chat_detail_screen.dart';
import '../../features/chat/presentation/screens/chat_list_screen.dart';
import '../../features/buyer/controllers/home_collection_controller.dart';
import '../../features/buyer/controllers/home_controller.dart';
import '../../features/buyer/controllers/looking_for_controller.dart';
import '../../features/buyer/controllers/looking_for_detail_controller.dart';
import '../../features/buyer/presentation/screens/home_collection_screen.dart';
import '../../features/buyer/presentation/screens/looking_for_detail_screen.dart';
import '../../features/notifications/presentation/screens/notifications_screen.dart';
import '../../features/seller/controllers/add_listing_controller.dart';
import '../../features/seller/controllers/edit_listing_controller.dart';
import '../../features/seller/presentation/screens/add_listing_screen.dart';
import '../../features/seller/presentation/screens/edit_listing_screen.dart';
import '../services/shared_preferences_service.dart';
import '../services/supabase_service.dart';
import '../../features/seller/presentation/screens/arrange_delivery_screen.dart';
import '../../features/seller/presentation/screens/arrange_return_screen.dart';
import '../../features/seller/presentation/screens/seller_order_detail_screen.dart';
import '../../features/seller/presentation/screens/seller_shell_screen.dart';
import '../../features/settings/presentation/screens/settings_screen.dart';
import '../../features/seller/presentation/screens/my_shop_screen.dart';
import '../../features/trust_safety/controllers/buyer_to_rate_controller.dart';
import '../../features/trust_safety/controllers/leave_review_controller.dart';
import '../../features/trust_safety/controllers/my_looking_for_report_controller.dart';
import '../../features/trust_safety/controllers/my_confirmed_violations_controller.dart';
import '../../features/trust_safety/controllers/my_reports_controller.dart';
import '../../features/trust_safety/controllers/report_appeal_controller.dart';
import '../../features/trust_safety/data/confirmed_violations_service.dart';
import '../../features/trust_safety/controllers/report_user_controller.dart';
import '../../features/trust_safety/presentation/screens/buyer_to_rate_screen.dart';
import '../../features/trust_safety/presentation/screens/leave_review_screen.dart';
import '../../features/trust_safety/presentation/screens/my_looking_for_report_detail_screen.dart';
import '../../features/trust_safety/presentation/screens/confirmed_violation_detail_screen.dart';
import '../../features/trust_safety/presentation/screens/my_confirmed_violations_screen.dart';
import '../../features/trust_safety/presentation/screens/my_reports_screen.dart';
import '../../features/trust_safety/presentation/screens/report_appeal_screen.dart';
import '../../features/trust_safety/presentation/screens/report_detail_screen.dart';
import '../../features/trust_safety/controllers/order_delivery_report_controller.dart';
import '../../features/trust_safety/controllers/order_fulfillment_report_controller.dart';
import '../../features/trust_safety/presentation/screens/order_delivery_report_screen.dart';
import '../../features/trust_safety/presentation/screens/order_fulfillment_report_screen.dart';
import '../../features/trust_safety/presentation/screens/report_seller_screen.dart';
import '../../providers/app_provider.dart';
import '../../providers/auth_provider.dart';
import 'auth_redirect.dart';
import 'password_recovery_coordinator.dart';
import 'paymongo_return_coordinator.dart';
import 'route_names.dart';

GoRouter createMobileAppRouter({
  required AuthProvider authProvider,
  required AppProvider appProvider,
  PaymongoReturnCoordinator? paymongoReturn,
  PasswordRecoveryCoordinator? passwordRecovery,
}) {
  return GoRouter(
    initialLocation: RouteNames.splash,
    refreshListenable: Listenable.merge([
      authProvider,
      appProvider,
      ?paymongoReturn,
      ?passwordRecovery,
    ]),
    redirect: (context, state) {
      final location = state.matchedLocation;
      final isSplash = location == RouteNames.splash;
      final isOnboarding = location == RouteNames.onboarding;
      final isLogin = location == RouteNames.login;
      final isSignup = location == RouteNames.signup;
      final isForgotPassword = location == RouteNames.forgotPassword;
      final isResetPassword = location == RouteNames.resetPassword;
      final isLegal = location.startsWith('/legal/');
      final isVerifyEmailOtp = location == RouteNames.verifyEmailOtp;

      if (isSplash) return null;

      // The legal documents must stay reachable at every stage, including
      // while the user is deciding whether to consent.
      if (isLegal) return null;

      if (holdAuthScreenForTrustedDeviceCheck(
        resolvingTrustedDevice: authProvider.isResolvingTrustedDevice,
        location: location,
      )) {
        return null;
      }

      if (passwordRecovery?.linkError != null && !isResetPassword) {
        return RouteNames.resetPassword;
      }

      final recoveryRoute = passwordRecoveryWorkspaceRedirect(
        recoveryActive: authProvider.isPasswordRecoveryActive,
        location: location,
      );
      if (recoveryRoute != null) return recoveryRoute;

      if (authProvider.isEmailOtpPending) {
        if (!authProvider.isAuthenticated) {
          return unauthenticatedEmailOtpRedirect(
            location: location,
            isAuthenticated: false,
            emailOtpPending: true,
          );
        }
        if (!isVerifyEmailOtp) return RouteNames.verifyEmailOtp;
        return null;
      }

      if (!authProvider.isFullyAuthenticated &&
          !isLogin &&
          !isSignup &&
          !isOnboarding &&
          !isForgotPassword &&
          !isResetPassword) {
        return RouteNames.login;
      }

      if (authProvider.isFullyAuthenticated) {
        final paymongoLocation = paymongoReturn?.peekLocation();
        if (paymongoLocation != null) {
          final pendingUri = Uri.parse(paymongoLocation);
          final paymentPath = pendingUri.path;
          final pendingOrderId = pendingUri.pathSegments.length >= 2
              ? pendingUri.pathSegments.last
              : null;
          final activeOrderId = state.pathParameters['orderId'];
          if (activeOrderId != null &&
              pendingOrderId != null &&
              activeOrderId != pendingOrderId) {
            paymongoReturn?.clear();
          } else if (state.matchedLocation != paymentPath ||
              state.uri.queryParameters['returned'] != '1') {
            return paymongoLocation;
          } else {
            paymongoReturn?.clear();
          }
        }
        if (isLogin ||
            isSignup ||
            isOnboarding ||
            isVerifyEmailOtp ||
            isForgotPassword ||
            isResetPassword) {
          if (authProvider.isAdmin) return RouteNames.adminPortalRequired;
          final resumeOrderId = paymongoReturn?.checkoutOrderId?.trim();
          if (resumeOrderId != null &&
              resumeOrderId.isNotEmpty &&
              paymongoReturn?.peekLocation() == null) {
            return RouteNames.paymentForOrder(resumeOrderId);
          }
          return authProvider.homeRoute;
        }
        return authenticatedWorkspaceRedirect(
          isAdmin: authProvider.isAdmin,
          isSellerMode: authProvider.isSeller,
          isBuyerMode: authProvider.isBuyer,
          location: location,
          homeRoute: authProvider.homeRoute,
        );
      }
      return null;
    },
    routes: [
      GoRoute(path: RouteNames.splash, builder: (_, _) => const SplashScreen()),
      GoRoute(
        path: RouteNames.onboarding,
        redirect: (_, _) => RouteNames.login,
      ),
      GoRoute(path: RouteNames.login, builder: (_, _) => const LoginScreen()),
      GoRoute(
        path: RouteNames.emailLogin,
        redirect: (_, _) => '${RouteNames.login}?email=1',
      ),
      GoRoute(path: RouteNames.signup, builder: (_, _) => const SignupScreen()),
      GoRoute(
        path: RouteNames.forgotPassword,
        builder: (_, _) => const ForgotPasswordScreen(),
      ),
      GoRoute(
        path: RouteNames.resetPassword,
        builder: (_, _) => const ResetPasswordScreen(),
      ),
      GoRoute(
        path: RouteNames.verifyEmailOtp,
        builder: (_, _) => const VerifyEmailOtpScreen(),
      ),
      GoRoute(
        path: RouteNames.legal,
        builder: (_, state) => LegalDocumentScreen(
          type: switch (state.pathParameters['doc']) {
            'privacy' => LegalDocumentType.privacy,
            'about' => LegalDocumentType.about,
            'faq' => LegalDocumentType.faq,
            _ => LegalDocumentType.terms,
          },
        ),
      ),
      GoRoute(
        path: RouteNames.buyerHome,
        builder: (context, _) => MultiProvider(
          providers: [
            ChangeNotifierProvider(
              create: (context) => BuyerOrdersController(
                supabase: context.read<SupabaseService>(),
                auth: context.read<AuthProvider>(),
              ),
            ),
            ChangeNotifierProvider(
              create: (context) => LookingForController(
                supabase: context.read<SupabaseService>(),
                auth: context.read<AuthProvider>(),
              ),
            ),
          ],
          child: const BuyerShellScreen(),
        ),
      ),
      GoRoute(
        path: RouteNames.sellerHome,
        builder: (context, _) => MultiProvider(
          providers: [
            ChangeNotifierProvider(
              create: (context) => SellerOrdersController(
                supabase: context.read<SupabaseService>(),
                auth: context.read<AuthProvider>(),
              ),
            ),
            ChangeNotifierProvider(
              create: (context) => LookingForController(
                supabase: context.read<SupabaseService>(),
                auth: context.read<AuthProvider>(),
              ),
            ),
            ChangeNotifierProvider(
              create: (context) => SellerEarningsController(
                supabase: context.read<SupabaseService>(),
              ),
            ),
          ],
          child: const SellerShellScreen(),
        ),
      ),
      GoRoute(
        path: RouteNames.search,
        builder: (context, _) => ChangeNotifierProvider(
          create: (context) => BuyerSearchController(
            supabase: context.read<SupabaseService>(),
            prefs: context.read<SharedPreferencesService>(),
            userId: context.read<AuthProvider>().user?.id,
          ),
          child: const SearchScreen(),
        ),
      ),
      ..._homeCollectionRoutes(),
      GoRoute(
        path: RouteNames.product,
        builder: (context, state) {
          final ownerPreview = state.uri.queryParameters['ownerPreview'] == '1';
          final productId = state.pathParameters['id']!;
          return ChangeNotifierProvider(
            create: (context) => ProductDetailController(
              productId: productId,
              supabase: context.read<SupabaseService>(),
              auth: context.read<AuthProvider>(),
              ownerPreviewMode: ownerPreview,
            ),
            child: ProductDetailScreen(productId: productId),
          );
        },
      ),
      GoRoute(
        path: RouteNames.buyNow,
        builder: (_, state) =>
            BuyNowScreen(productId: state.pathParameters['id']!),
      ),
      GoRoute(
        path: RouteNames.payment,
        redirect: (_, state) {
          final id = state.pathParameters['id'];
          if (id == null || id.isEmpty) return RouteNames.checkout;
          return RouteNames.checkoutFor(productId: id, buyNow: true);
        },
      ),
      GoRoute(
        path: RouteNames.orderConfirm,
        builder: (context, state) => ChangeNotifierProvider(
          create: (context) => BuyerOrdersController(
            supabase: context.read<SupabaseService>(),
            auth: context.read<AuthProvider>(),
            orderId: state.pathParameters['orderId'],
          ),
          child: OrderConfirmationScreen(
            orderId: state.pathParameters['orderId']!,
          ),
        ),
      ),
      GoRoute(
        path: RouteNames.paymentProof,
        builder: (context, state) => ChangeNotifierProvider(
          create: (context) => BuyerOrdersController(
            supabase: context.read<SupabaseService>(),
            auth: context.read<AuthProvider>(),
            orderId: state.pathParameters['orderId'],
          ),
          child: PaymentProofScreen(orderId: state.pathParameters['orderId']!),
        ),
      ),
      GoRoute(
        path: RouteNames.trackOrder,
        builder: (context, state) => ChangeNotifierProvider(
          create: (context) => BuyerOrdersController(
            supabase: context.read<SupabaseService>(),
            auth: context.read<AuthProvider>(),
            orderId: state.pathParameters['orderId'],
          ),
          child: OrderTrackingScreen(orderId: state.pathParameters['orderId']!),
        ),
      ),
      GoRoute(
        path: RouteNames.orderDeliveryReport,
        builder: (context, state) => ChangeNotifierProvider(
          create: (context) => OrderDeliveryReportController(
            supabase: context.read<SupabaseService>(),
            auth: context.read<AuthProvider>(),
            orderId: state.pathParameters['orderId']!,
          ),
          child: const OrderDeliveryReportScreen(),
        ),
      ),
      GoRoute(
        path: RouteNames.orderFulfillmentReport,
        builder: (context, state) => ChangeNotifierProvider(
          create: (context) => OrderFulfillmentReportController(
            supabase: context.read<SupabaseService>(),
            auth: context.read<AuthProvider>(),
            orderId: state.pathParameters['orderId']!,
          ),
          child: const OrderFulfillmentReportScreen(),
        ),
      ),
      GoRoute(
        path: RouteNames.addListing,
        builder: (context, _) => ChangeNotifierProvider(
          create: (context) => AddListingController(
            supabase: context.read<SupabaseService>(),
            auth: context.read<AuthProvider>(),
          ),
          child: const AddListingScreen(),
        ),
      ),
      GoRoute(
        path: RouteNames.editListing,
        builder: (context, state) => ChangeNotifierProvider(
          create: (context) => EditListingController(
            productId: state.pathParameters['id']!,
            supabase: context.read<SupabaseService>(),
            auth: context.read<AuthProvider>(),
          ),
          child: const EditListingScreen(),
        ),
      ),
      GoRoute(
        path: RouteNames.arrangeReturn,
        builder: (context, state) => ChangeNotifierProvider(
          create: (context) => SellerOrdersController(
            supabase: context.read<SupabaseService>(),
            auth: context.read<AuthProvider>(),
            orderId: state.pathParameters['id'],
          ),
          child: ArrangeReturnScreen(orderId: state.pathParameters['id']!),
        ),
      ),
      GoRoute(
        path: RouteNames.arrangeDelivery,
        builder: (context, state) => ChangeNotifierProvider(
          create: (context) => SellerOrdersController(
            supabase: context.read<SupabaseService>(),
            auth: context.read<AuthProvider>(),
            orderId: state.pathParameters['id'],
          ),
          child: ArrangeDeliveryScreen(orderId: state.pathParameters['id']!),
        ),
      ),
      GoRoute(
        path: RouteNames.sellerOrder,
        builder: (context, state) => ChangeNotifierProvider(
          create: (context) => SellerOrdersController(
            supabase: context.read<SupabaseService>(),
            auth: context.read<AuthProvider>(),
            orderId: state.pathParameters['id'],
          ),
          child: SellerOrderDetailScreen(orderId: state.pathParameters['id']!),
        ),
      ),
      GoRoute(
        path: RouteNames.chat,
        builder: (context, _) => ChangeNotifierProvider(
          create: (context) => ChatListController(
            supabase: context.read<SupabaseService>(),
            auth: context.read<AuthProvider>(),
          ),
          child: const ChatListScreen(),
        ),
      ),
      GoRoute(
        path: RouteNames.chatDetail,
        builder: (context, state) => ChangeNotifierProvider(
          create: (context) => ChatDetailController(
            conversationId: state.pathParameters['id']!,
            supabase: context.read<SupabaseService>(),
            auth: context.read<AuthProvider>(),
          ),
          child: ChatDetailScreen(chatId: state.pathParameters['id']!),
        ),
      ),
      GoRoute(
        path: RouteNames.lookingFor,
        builder: (context, state) => ChangeNotifierProvider(
          create: (context) => LookingForDetailController(
            postId: state.pathParameters['id']!,
            supabase: context.read<SupabaseService>(),
            auth: context.read<AuthProvider>(),
          ),
          child: const LookingForDetailScreen(),
        ),
      ),
      GoRoute(
        path: RouteNames.notifications,
        builder: (_, _) => const NotificationsScreen(),
      ),
      GoRoute(
        path: RouteNames.editProfile,
        builder: (_, _) => const EditProfileScreen(),
      ),
      GoRoute(
        path: RouteNames.settings,
        builder: (_, _) => const SettingsScreen(),
      ),
      GoRoute(
        path: RouteNames.myPurchases,
        builder: (context, state) {
          final tab = BuyerPurchaseCategory.fromQuery(
            state.uri.queryParameters['tab'],
          );
          return ChangeNotifierProvider(
            create: (context) => BuyerOrdersController(
              supabase: context.read<SupabaseService>(),
              auth: context.read<AuthProvider>(),
            ),
            child: MyPurchasesScreen(initialCategory: tab),
          );
        },
      ),
      GoRoute(
        path: RouteNames.trackOrders,
        redirect: (_, _) => RouteNames.myPurchases,
      ),
      GoRoute(
        path: RouteNames.purchaseHistory,
        redirect: (_, _) => RouteNames.myPurchases,
      ),
      GoRoute(
        path: RouteNames.transactionHistory,
        builder: (context, _) => ChangeNotifierProvider(
          create: (context) => BuyerTransactionHistoryController(
            supabase: context.read<SupabaseService>(),
            auth: context.read<AuthProvider>(),
          ),
          child: const BuyerTransactionHistoryScreen(),
        ),
      ),
      GoRoute(
        path: RouteNames.sellerTransactionHistory,
        builder: (context, _) => ChangeNotifierProvider(
          create: (context) => SellerTransactionHistoryController(
            supabase: context.read<SupabaseService>(),
            auth: context.read<AuthProvider>(),
          ),
          child: const SellerTransactionHistoryScreen(),
        ),
      ),
      GoRoute(
        path: RouteNames.savedItems,
        builder: (_, _) => const SavedItemsScreen(),
      ),
      GoRoute(
        path: RouteNames.followingShops,
        builder: (context, _) => ChangeNotifierProvider(
          create: (context) => FollowingShopsController(
            supabase: context.read<SupabaseService>(),
            auth: context.read<AuthProvider>(),
            provider: context.read<FollowingShopsProvider>(),
          ),
          child: const FollowingShopsScreen(),
        ),
      ),
      GoRoute(
        path: RouteNames.becomeSeller,
        builder: (_, _) => const BecomeSellerScreen(),
      ),
      GoRoute(
        path: RouteNames.sellerProfile,
        builder: (context, state) => ChangeNotifierProvider(
          create: (context) => SellerPublicProfileController(
            username: state.pathParameters['username']!,
            supabase: context.read<SupabaseService>(),
            auth: context.read<AuthProvider>(),
            followingProvider: context.read<FollowingShopsProvider>(),
          ),
          child: SellerPublicProfileScreen(
            username: state.pathParameters['username']!,
          ),
        ),
      ),
      GoRoute(path: RouteNames.cart, builder: (_, _) => const CartScreen()),
      GoRoute(
        path: RouteNames.checkout,
        builder: (context, state) {
          final selected = (state.uri.queryParameters['products'] ?? '')
              .split(',')
              .map((id) => id.trim())
              .where((id) => id.isNotEmpty)
              .toList();
          final checkoutSource = state.uri.queryParameters['source']
              ?.trim()
              .toLowerCase();
          final isBuyNowCheckout = checkoutSource == 'buy_now';
          final scopedProduct = isBuyNowCheckout
              ? state.uri.queryParameters['product']
              : null;
          return ChangeNotifierProvider(
            create: (context) => CheckoutController(
              supabase: context.read<SupabaseService>(),
              auth: context.read<AuthProvider>(),
              cart: context.read<CartProvider>(),
              buyNowProductId: scopedProduct,
              isBuyNowCheckout: isBuyNowCheckout,
              selectedProductIds: selected,
            ),
            child: const CheckoutScreen(),
          );
        },
      ),
      GoRoute(
        path: RouteNames.reportSeller,
        builder: (context, state) => ChangeNotifierProvider(
          create: (context) => ReportUserController(
            supabase: context.read<SupabaseService>(),
            auth: context.read<AuthProvider>(),
            followingShops: context.read<FollowingShopsProvider>(),
            username: state.uri.queryParameters['seller'],
            userId: state.uri.queryParameters['user'],
          ),
          child: const ReportSellerScreen(),
        ),
      ),
      GoRoute(
        path: RouteNames.myReports,
        builder: (context, _) => ChangeNotifierProvider(
          create: (context) => MyReportsController(
            supabase: context.read<SupabaseService>(),
            auth: context.read<AuthProvider>(),
          ),
          child: const MyReportsScreen(),
        ),
      ),
      GoRoute(
        path: RouteNames.myLookingForReportDetail,
        builder: (context, state) => ChangeNotifierProvider(
          create: (context) => MyLookingForReportController(
            supabase: context.read<SupabaseService>(),
            auth: context.read<AuthProvider>(),
            reportId: state.pathParameters['id']!,
          ),
          child: const MyLookingForReportDetailScreen(),
        ),
      ),
      GoRoute(
        path: RouteNames.reportDetail,
        builder: (context, state) => ChangeNotifierProvider(
          create: (context) => MyReportsController(
            supabase: context.read<SupabaseService>(),
            auth: context.read<AuthProvider>(),
            reportId: state.pathParameters['id'],
          ),
          child: const ReportDetailScreen(),
        ),
      ),
      GoRoute(
        path: RouteNames.accountReview,
        builder: (context, state) => ChangeNotifierProvider(
          create: (context) => ReportAppealController(
            reportId: state.pathParameters['reportId']!,
            supabase: context.read<SupabaseService>(),
          ),
          child: const ReportAppealScreen(),
        ),
      ),
      GoRoute(
        path: RouteNames.confirmedViolations,
        builder: (context, _) => ChangeNotifierProvider(
          create: (context) => MyConfirmedViolationsController(
            service: ConfirmedViolationsService(
              context.read<SupabaseService>(),
            ),
          ),
          child: const MyConfirmedViolationsScreen(),
        ),
      ),
      GoRoute(
        path: RouteNames.confirmedViolationDetail,
        builder: (context, state) => ChangeNotifierProvider(
          create: (context) => ConfirmedViolationDetailController(
            service: ConfirmedViolationsService(
              context.read<SupabaseService>(),
            ),
            source: state.pathParameters['source']!,
            recordId: state.pathParameters['recordId']!,
          ),
          child: const ConfirmedViolationDetailScreen(),
        ),
      ),
      GoRoute(
        path: RouteNames.leaveReview,
        builder: (context, state) => ChangeNotifierProvider(
          create: (context) => LeaveReviewController(
            orderId: state.pathParameters['orderId']!,
            supabase: context.read<SupabaseService>(),
            auth: context.read<AuthProvider>(),
          ),
          child: const LeaveReviewScreen(),
        ),
      ),
      GoRoute(
        path: RouteNames.buyerToRate,
        builder: (context, state) {
          final tab = state.uri.queryParameters['tab'];
          final initialTab = tab == 'reviews' ? 1 : 0;
          return ChangeNotifierProvider(
            create: (context) => BuyerToRateController(
              supabase: context.read<SupabaseService>(),
              auth: context.read<AuthProvider>(),
            ),
            child: BuyerToRateScreen(initialTab: initialTab),
          );
        },
      ),
      GoRoute(
        path: RouteNames.myShop,
        builder: (context, _) => ChangeNotifierProvider(
          create: (context) => MyShopController(
            supabase: context.read<SupabaseService>(),
            auth: context.read<AuthProvider>(),
          ),
          child: const MyShopScreen(),
        ),
      ),
      GoRoute(
        path: RouteNames.sellerAnalytics,
        builder: (context, _) => ChangeNotifierProvider(
          create: (context) => SellerAnalyticsController(
            service: SellerAnalyticsService(context.read<SupabaseService>()),
          ),
          child: const SellerAnalyticsScreen(),
        ),
      ),
      GoRoute(
        path: RouteNames.sellerShopRatings,
        builder: (context, _) => ChangeNotifierProvider(
          create: (context) => SellerShopRatingsController(
            supabase: context.read<SupabaseService>(),
            auth: context.read<AuthProvider>(),
          ),
          child: const SellerShopRatingsScreen(),
        ),
      ),
      GoRoute(
        path: RouteNames.sellerProductRatings,
        builder: (context, _) => ChangeNotifierProvider(
          create: (context) => SellerProductRatingsController(
            supabase: context.read<SupabaseService>(),
            auth: context.read<AuthProvider>(),
          ),
          child: const SellerProductRatingsScreen(),
        ),
      ),
      GoRoute(
        path: RouteNames.sellerProductRatingDetail,
        builder: (context, state) => ChangeNotifierProvider(
          create: (context) => SellerProductRatingsController(
            supabase: context.read<SupabaseService>(),
            auth: context.read<AuthProvider>(),
          ),
          child: SellerProductRatingDetailScreen(
            productId: state.pathParameters['productId']!,
          ),
        ),
      ),
      GoRoute(
        path: RouteNames.adminPortalRequired,
        builder: (_, _) => const AdminPortalRequiredScreen(),
      ),
      GoRoute(
        path: RouteNames.verifyPhone,
        builder: (context, _) => const VerifyPhoneScreen(),
      ),
      GoRoute(
        path: RouteNames.addresses,
        builder: (_, state) =>
            AddressBookScreen(currentAddressId: state.extra as String?),
      ),
      GoRoute(
        path: RouteNames.sellerShopAddress,
        builder: (context, _) => ChangeNotifierProvider(
          create: (context) => SellerShopAddressController(
            service: SellerShopAddressService(context.read<SupabaseService>()),
          ),
          child: const SellerShopAddressScreen(),
        ),
      ),
      GoRoute(
        path: RouteNames.sellerMyRiders,
        builder: (context, _) => ChangeNotifierProvider(
          create: (context) => SellerSavedRidersController(
            service: SellerSavedRidersService(context.read<SupabaseService>()),
          ),
          child: const SellerSavedRidersScreen(),
        ),
      ),
      GoRoute(
        path: RouteNames.sellerSavedRiderEditor,
        builder: (context, state) {
          final id = state.uri.queryParameters['id'];
          return SellerSavedRiderEditorScreen(savedRiderId: id);
        },
      ),
      GoRoute(
        path: RouteNames.paymentMethods,
        builder: (context, _) => ChangeNotifierProvider(
          create: (context) => SellerPayoutMethodController(
            supabase: context.read<SupabaseService>(),
          ),
          child: const PaymentMethodsScreen(),
        ),
      ),
    ],
    errorBuilder: (_, state) =>
        Scaffold(body: Center(child: Text('Page not found: ${state.uri}'))),
  );
}

/// Mobile buyer/seller application router.
GoRouter createAppRouter({
  required AuthProvider authProvider,
  required AppProvider appProvider,
  PaymongoReturnCoordinator? paymongoReturn,
  PasswordRecoveryCoordinator? passwordRecovery,
}) => createMobileAppRouter(
  authProvider: authProvider,
  appProvider: appProvider,
  paymongoReturn: paymongoReturn,
  passwordRecovery: passwordRecovery,
);

List<GoRoute> _homeCollectionRoutes() {
  GoRoute collection(String path, HomeCollectionType type) {
    return GoRoute(
      path: path,
      builder: (context, _) => ChangeNotifierProvider(
        create: (context) => HomeCollectionController(
          supabase: context.read<SupabaseService>(),
          type: type,
        ),
        child: HomeCollectionScreen(type: type),
      ),
    );
  }

  return [
    collection(RouteNames.homeEndingSoon, HomeCollectionType.endingSoon),
    collection(RouteNames.homeSuggested, HomeCollectionType.suggested),
    collection(RouteNames.homeBidding, HomeCollectionType.bidding),
    collection(
      RouteNames.homeVerifiedSellers,
      HomeCollectionType.verifiedSellers,
    ),
  ];
}
