import 'package:firebase_app_check/firebase_app_check.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:flutter_web_plugins/url_strategy.dart';
import 'package:hominode_notifications/hominode_notifications.dart';

import 'admin_login_screen.dart';
import 'widgets/admin_startup_gate.dart';
import 'auth_wrapper.dart';
import 'firebase_options.dart';
import 'navigation/admin_module_destinations.dart';
import 'navigation/admin_module_routes.dart';
import 'services/admin_notification_router.dart';
import 'super_admin_admins_screen.dart';
import 'super_admin_communities_screen.dart';
import 'super_admin_home_screen.dart';
import 'super_admin_pricing_screen.dart';
import 'theme/hominode_theme.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // Clean web URLs such as:
  // https://admin.hominode.com/dashboard
  // instead of hash-based URLs.
  usePathUrlStrategy();

  await EasyLocalization.ensureInitialized();
  runApp(
    EasyLocalization(
      supportedLocales: const [
        Locale('en'),
        Locale('ta'),
        Locale('hi'),
        Locale('es'),
        Locale('ar'),
      ],
      path: 'assets/translations',
      fallbackLocale: const Locale('en'),
      child: AdminStartupGate(
        initialize: _initializeServices,
        child: const MyApp(),
      ),
    ),
  );
}

bool _appCheckActivated = false;
Future<void> _initializeServices() async {
  try {
    if (Firebase.apps.isEmpty) {
      await Firebase.initializeApp(
        options: DefaultFirebaseOptions.currentPlatform,
      ).timeout(const Duration(seconds: 20));
    }

    if (!_appCheckActivated) {
      await FirebaseAppCheck.instance
          .activate(
            // Keep the existing Android / Apple providers for now.
            // They are deprecated parameter names, but they remain functional.
            // ignore: deprecated_member_use
            androidProvider: kDebugMode
                ? AndroidProvider.debug
                : AndroidProvider.playIntegrity,
            // ignore: deprecated_member_use
            appleProvider: kDebugMode
                ? AppleProvider.debug
                : AppleProvider.appAttest,

            // Required for admin.hominode.com.
            providerWeb: ReCaptchaEnterpriseProvider(
              '6LfLtJstAAAAAFM2jk9KvFB-2f7zUr9DCNIl7HqN',
            ),
          )
          .timeout(const Duration(seconds: 20));
      _appCheckActivated = true;
    }

    try {
      // SDK caching handles refresh of expired tokens. Do not force refresh
      // merely because a previous acquisition failed.
      final appCheckToken = await FirebaseAppCheck.instance.getToken().timeout(
        const Duration(seconds: 20),
      );
      if (appCheckToken == null || appCheckToken.isEmpty) {
        throw StateError('App Check did not provide an attestation token.');
      }
    } catch (error, stackTrace) {
      debugPrint('App Check token acquisition failed (${error.runtimeType}).');

      if (kDebugMode) {
        debugPrintStack(stackTrace: stackTrace);
      }
      rethrow;
    }

    try {
      await HominodePushNotifications.instance
          .initialize(onAuthorizedTap: AdminNotificationRouter.handle)
          .timeout(const Duration(seconds: 5));
    } catch (error, stackTrace) {
      debugPrint('Notification initialization failed (${error.runtimeType}).');

      if (kDebugMode) {
        debugPrintStack(stackTrace: stackTrace);
      }
    }

    debugPrint(
      'Firebase initialized: project=${Firebase.app().options.projectId}',
    );
  } catch (error, stackTrace) {
    debugPrint(
      'Firebase/App Check initialization failed: '
      '${error.runtimeType}',
    );

    if (kDebugMode) {
      debugPrintStack(stackTrace: stackTrace);
    }

    // Firebase/App Check is required for this application.
    // Do not launch the UI with an incomplete Firebase startup.
    rethrow;
  }
}

class MyApp extends StatelessWidget {
  const MyApp({super.key});

  @override
  Widget build(BuildContext context) {
    return ScreenUtilInit(
      designSize: const Size(390, 844),
      minTextAdapt: true,
      splitScreenMode: true,
      builder: (context, child) {
        return MaterialApp(
          navigatorKey: adminNotificationNavigatorKey,
          title: 'hominode_admin'.tr(),
          debugShowCheckedModeBanner: false,
          localizationsDelegates: context.localizationDelegates,
          supportedLocales: context.supportedLocales,
          locale: context.locale,
          theme: HominodeTheme.light,
          home: const AuthWrapper(),
          routes: {
            '/login': (context) => const AdminLoginScreen(),

            adminDashboardRoute: (context) =>
                const AuthWrapper(requestedModule: AdminModuleId.dashboard),
            adminBuildingsRoute: (context) =>
                const AuthWrapper(requestedModule: AdminModuleId.buildings),
            adminResidentsRoute: (context) =>
                const AuthWrapper(requestedModule: AdminModuleId.residents),
            adminBillingRoute: (context) =>
                const AuthWrapper(requestedModule: AdminModuleId.billing),
            adminVisitorsRoute: (context) =>
                const AuthWrapper(requestedModule: AdminModuleId.visitors),
            adminComplaintsRoute: (context) =>
                const AuthWrapper(requestedModule: AdminModuleId.complaints),
            adminEventsRoute: (context) =>
                const AuthWrapper(requestedModule: AdminModuleId.events),
            adminAnnouncementsRoute: (context) =>
                const AuthWrapper(requestedModule: AdminModuleId.announcements),
            adminParkingRoute: (context) =>
                const AuthWrapper(requestedModule: AdminModuleId.parking),
            adminResidentVehiclesRoute: (context) => const AuthWrapper(
              requestedModule: AdminModuleId.residentVehicles,
            ),
            adminAmenitiesRoute: (context) =>
                const AuthWrapper(requestedModule: AdminModuleId.amenities),
            adminProfileRoute: (context) =>
                const AuthWrapper(requestedModule: AdminModuleId.profile),
            adminSettingsRoute: (context) =>
                const AuthWrapper(requestedModule: AdminModuleId.settings),

            // Legacy named routes continue to resolve through the same guard.
            adminVisitorsLegacyRoute: (context) =>
                const AuthWrapper(requestedModule: AdminModuleId.visitors),
            adminParkingLegacyRoute: (context) =>
                const AuthWrapper(requestedModule: AdminModuleId.parking),
            adminResidentVehiclesLegacyRoute: (context) => const AuthWrapper(
              requestedModule: AdminModuleId.residentVehicles,
            ),

            // Existing Super Admin routes remain protected
            // through AuthWrapper.
            SuperAdminHomeScreen.routeName: (context) => const AuthWrapper(),

            SuperAdminHomeScreen.communitiesRouteName: (context) =>
                const AuthWrapper(
                  superAdminDestination: SuperAdminCommunitiesScreen(),
                ),

            SuperAdminHomeScreen.adminsRouteName: (context) =>
                const AuthWrapper(
                  superAdminDestination: SuperAdminAdminsScreen(),
                ),

            SuperAdminHomeScreen.pricingRouteName: (context) =>
                const AuthWrapper(superAdminDestination: SuperAdminPricingScreen()),

            SuperAdminHomeScreen.overviewRouteName: (context) =>
                const AuthWrapper(
                  superAdminDestination: SuperAdminPlaceholderScreen(
                    title: 'Platform Overview',
                  ),
                ),
          },
        );
      },
    );
  }
}
