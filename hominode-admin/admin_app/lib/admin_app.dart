import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';

import 'admin_login_screen.dart';
import 'auth_wrapper.dart';
import 'navigation/admin_module_destinations.dart';
import 'navigation/admin_module_routes.dart';
import 'services/admin_notification_router.dart';
import 'super_admin_admins_screen.dart';
import 'super_admin_communities_screen.dart';
import 'super_admin_home_screen.dart';
import 'super_admin_pricing_screen.dart';
import 'theme/hominode_theme.dart';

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
