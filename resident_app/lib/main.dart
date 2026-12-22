import 'src/widgets/resident_legal_session_gate.dart';
import 'src/services/notification_preferences_service.dart';
// import 'package:flutter/material.dart';
// import 'package:flutter/services.dart';
// import 'package:flutter_localizations/flutter_localizations.dart';
// import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_storage/firebase_storage.dart';
// import 'package:provider/provider.dart';
// import 'package:easy_localization/easy_localization.dart';
// import 'main_navigation.dart';
// import 'src/providers/theme_provider.dart';
// import 'src/providers/language_provider.dart';
// import 'src/providers/localization_provider.dart';
// import 'src/screens/splash_screen_clean.dart';
// import 'src/screens/simple_login_screen.dart';
// import 'src/services/firebase_auth_service.dart';
// import 'src/services/tenant_resolution_service.dart';

// void main() async {
//   WidgetsFlutterBinding.ensureInitialized();

//   // Initialize Firebase
//   await Firebase.initializeApp();

//   // Initialize EasyLocalization
//   await EasyLocalization.ensureInitialized();

//   // Set system UI to light mode
//   SystemChrome.setSystemUIOverlayStyle(
//     const SystemUiOverlayStyle(
//       statusBarColor: Colors.transparent,
//       statusBarIconBrightness: Brightness.dark,
//       statusBarBrightness: Brightness.light,
//     ),
//   );

//   runApp(
//     EasyLocalization(
//       supportedLocales: const [
//         Locale('en'),
//         Locale('ta'),
//         Locale('hi'),
//         Locale('es'),
//         Locale('ar'),
//       ],
//       path: 'assets/translations',
//       fallbackLocale: const Locale('en'),
//       startLocale: const Locale('en'),
//       child: MultiProvider(
//         providers: [
//           ChangeNotifierProvider(create: (_) => LanguageProvider()),
//           ChangeNotifierProvider(create: (_) => LocalizationProvider()),
//           ChangeNotifierProvider(create: (_) => TenantResolutionService()),
//         ],
//         child: const MyApp(),
//       ),
//     ),
//   );
// }

// class MyApp extends StatelessWidget {
//   const MyApp({super.key});

//   @override
//   Widget build(BuildContext context) {
//     return MaterialApp(
//       title: 'app_title'.tr(),
//       debugShowCheckedModeBanner: false,

//       // Localization configuration
//       localizationsDelegates: [
//         GlobalMaterialLocalizations.delegate,
//         GlobalWidgetsLocalizations.delegate,
//         GlobalCupertinoLocalizations.delegate,
//         EasyLocalization.of(context)!.delegate,
//       ],
//       supportedLocales: EasyLocalization.of(context)!.supportedLocales,
//       locale: context.locale,

//       // Apply light theme only
//       theme: AppTheme.lightTheme,
//       themeMode: ThemeMode.light,

//       home: const AuthCheckScreen(),
//       onGenerateRoute: (settings) {
//         switch (settings.name) {
//           case '/splash':
//             return MaterialPageRoute(
//               builder: (context) => CleanSplashScreen(
//                 logoAssetPath: 'lib/assets/Resident_New.png',
//                 appName: 'Lyvo',
//                 tagline: 'Your Community, Connected',
//                 duration: const Duration(milliseconds: 3000),
//                 onFinish: () async {
//                   final result = await FirebaseAuthService()
//                       .restoreResidentSession(
//                         context.read<TenantResolutionService>(),
//                       );
//                   if (context.mounted) {
//                     if (result.success) {
//                       Navigator.of(context).pushReplacementNamed('/home');
//                     } else {
//                       Navigator.of(context).pushReplacementNamed('/login');
//                     }
//                   }
//                 },
//               ),
//             );
//           case '/login':
//             return MaterialPageRoute(
//               builder: (context) => const SimpleLoginScreen(),
//             );
//           case '/home':
//             return MaterialPageRoute(
//               builder: (context) => const MainNavigation(),
//             );
//           default:
//             return MaterialPageRoute(
//               builder: (context) => const MainNavigation(),
//             );
//         }
//       },
//     );
//   }
// }

// // Auth Check Screen - Determines initial route based on login state
// class AuthCheckScreen extends StatefulWidget {
//   const AuthCheckScreen({super.key});

//   @override
//   State<AuthCheckScreen> createState() => _AuthCheckScreenState();
// }

// class _AuthCheckScreenState extends State<AuthCheckScreen> {
//   @override
//   void initState() {
//     super.initState();
//     _checkAuthStatus();
//   }

//   Future<void> _checkAuthStatus() async {
//     await Future.delayed(const Duration(milliseconds: 500));

//     if (mounted) {
//       final result = await FirebaseAuthService().restoreResidentSession(
//         context.read<TenantResolutionService>(),
//       );

//       if (mounted) {
//         if (result.success) {
//           Navigator.of(context).pushReplacementNamed('/home');
//         } else {
//           Navigator.of(context).pushReplacementNamed('/login');
//         }
//       }
//     }
//   }

//   @override
//   Widget build(BuildContext context) {
//     return Scaffold(
//       body: Center(
//         child: Column(
//           mainAxisAlignment: MainAxisAlignment.center,
//           children: [
//             Image.asset('assets/logo1.png', width: 100, height: 100),
//             const SizedBox(height: 24),
//             const CircularProgressIndicator(
//               valueColor: AlwaysStoppedAnimation<Color>(Color(0xFF2563EB)),
//             ),
//           ],
//         ),
//       ),
//     );
//   }
// }
import 'dart:async';
import 'dart:typed_data';

import 'package:admin_app/admin_app.dart' as admin_app;
import 'package:admin_app/services/auth_service.dart' as admin_auth;
import 'package:admin_app/services/admin_notification_router.dart';
import 'package:security_app/main.dart' as security_app;
import 'package:security_app/services/auth_service.dart' as security_auth;
import 'package:security_app/services/security_notification_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'src/services/single_app_role.dart';
import 'src/widgets/resident_ipad_shell.dart';

import 'package:easy_localization/easy_localization.dart';
import 'package:firebase_app_check/firebase_app_check.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:hominode_legal/hominode_legal.dart';
import 'package:hominode_notifications/hominode_notifications.dart';
import 'package:provider/provider.dart';

import 'main_navigation.dart';
import 'src/providers/language_provider.dart';
import 'src/providers/localization_provider.dart';
import 'src/providers/theme_provider.dart';
import 'src/screens/access_blocked_screen.dart';
import 'src/screens/account_deletion_request_screen.dart';
import 'src/screens/awaiting_approval_screen.dart';
import 'src/screens/resident_identity_verification_screen.dart';
import 'src/screens/resident_registration_screen.dart';
import 'src/screens/simple_login_screen.dart';
import 'src/screens/splash_screen_clean.dart';
import 'src/services/firebase_auth_service.dart';
import 'src/services/resident_auth_routing.dart';
import 'src/services/resident_notification_router.dart';
import 'src/services/tenant_resolution_service.dart';
import 'src/widgets/resident_startup_gate.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // ------------------------------------------------------------
  // Localization
  // ------------------------------------------------------------
  await EasyLocalization.ensureInitialized();

  // ------------------------------------------------------------
  // System UI
  // ------------------------------------------------------------
  SystemChrome.setSystemUIOverlayStyle(
    const SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: Brightness.dark,
      statusBarBrightness: Brightness.light,
    ),
  );

  // ------------------------------------------------------------
  // App
  // ------------------------------------------------------------
  runApp(
    ResidentStartupGate(
      initialize: _initializeResidentServices,
      onReady: _initializeResidentNotificationsSafely,
      child: EasyLocalization(
        supportedLocales: const [
          Locale('en'),
          Locale('ta'),
          Locale('hi'),
          Locale('es'),
          Locale('ar'),
          Locale('ml'),
          Locale('te'),
          Locale('kn'),
        ],
        path: 'assets/translations',
        fallbackLocale: const Locale('en'),
        startLocale: const Locale('en'),
        child: MultiProvider(
          providers: [
            ChangeNotifierProvider(create: (_) => LanguageProvider()),
            ChangeNotifierProvider(create: (_) => LocalizationProvider()),
            ChangeNotifierProvider(create: (_) => TenantResolutionService()),
          ],
          child: const SingleAppRoleHost(),
        ),
      ),
    ),
  );
}

const bool _localPaymentEmulatorMode =
    bool.fromEnvironment('HOMINODE_LOCAL_EMULATOR', defaultValue: false);
const String _localPaymentEmulatorHost = '10.0.2.2';
const String _localPaymentEmulatorProjectId = 'demo-hominode-upi';

Future<void> _initializeLocalPaymentEmulators() async {
  // Fail closed: this mode is for the Android emulator only and must never
  // execute against the native production Firebase configuration.
  if (!kDebugMode || defaultTargetPlatform != TargetPlatform.android) {
    throw StateError('Local payment emulator requires Android debug mode.');
  }
  const options = FirebaseOptions(
    apiKey: 'demo-emulator-only-not-a-real-api-key',
    appId: '1:123456789012:android:0000000000000000000000',
    messagingSenderId: '123456789012',
    projectId: _localPaymentEmulatorProjectId,
    storageBucket: 'demo-hominode-upi.appspot.com',
  );
  if (Firebase.apps.isEmpty) {
    await Firebase.initializeApp(options: options);
  }
  if (Firebase.app().options.projectId != _localPaymentEmulatorProjectId) {
    throw StateError('Refusing payment test outside demo Firebase project.');
  }
  await FirebaseAuth.instance.useAuthEmulator(_localPaymentEmulatorHost, 9099);
  FirebaseFirestore.instance.useFirestoreEmulator(_localPaymentEmulatorHost, 8080);
  FirebaseFunctions.instanceFor(region: 'asia-southeast1')
      .useFunctionsEmulator(_localPaymentEmulatorHost, 5001);
  await FirebaseStorage.instance.useStorageEmulator(_localPaymentEmulatorHost, 9199);
  debugPrint('LOCAL PAYMENT EMULATOR: Auth/Firestore/Functions/Storage only.');
}

bool _residentAppCheckActivated = false;
Future<void>? _residentInitializationInFlight;

Future<void> _initializeResidentServices() {
  final pending = _residentInitializationInFlight;
  if (pending != null) return pending;
  late final Future<void> attempt;
  attempt = _performResidentInitialization().whenComplete(() {
    if (identical(_residentInitializationInFlight, attempt)) {
      _residentInitializationInFlight = null;
    }
  });
  _residentInitializationInFlight = attempt;
  return attempt;
}

Future<void> _performResidentInitialization() async {
  if (_localPaymentEmulatorMode) {
    await _initializeLocalPaymentEmulators();
    return;
  }
  if (Firebase.apps.isEmpty) {
    await Firebase.initializeApp().timeout(const Duration(seconds: 20));
  }
  if (!_residentAppCheckActivated) {
    await FirebaseAppCheck.instance
        .activate(
          androidProvider: kDebugMode
              ? AndroidProvider.debug
              : AndroidProvider.playIntegrity,
          appleProvider: kDebugMode
              ? AppleProvider.debug
              : AppleProvider.appAttest,
        )
        .timeout(const Duration(seconds: 20));
    _residentAppCheckActivated = true;
  }
  // Let the SDK reuse a valid cached token. A new one is fetched if expired.
  final token = await FirebaseAppCheck.instance.getToken().timeout(
    const Duration(seconds: 20),
  );
  if (token == null || token.isEmpty) {
    throw StateError('App Check did not provide an attestation token.');
  }
}

Future<void> _initializeResidentNotificationsSafely() async {
  if (_localPaymentEmulatorMode) return; // No production FCM registration.
  try {
    await HominodePushNotifications.instance
        .initialize(
          onAuthorizedTap: ResidentNotificationRouter.handle,
          registrationPreferences:
              NotificationPreferencesService().registrationPreferences,
        )
        .timeout(const Duration(seconds: 8));
  } catch (error) {
    debugPrint('Notification initialization failed (${error.runtimeType}).');
  }
}

/// A saved role is only a UI destination. Each existing app still checks
/// verified phone identity, canonical profile, legal state and tenant access.
class SingleAppRoleHost extends StatefulWidget {
  const SingleAppRoleHost({super.key});

  @override
  State<SingleAppRoleHost> createState() => _SingleAppRoleHostState();
}

class _SingleAppRoleHostState extends State<SingleAppRoleHost> {
  static const _roleKey = 'hominode_single_app_role';
  static const _uidKey = 'hominode_single_app_role_uid';
  SingleAppRole _role = SingleAppRole.resident;
  String? _roleUid;
  bool _ready = false;
  StreamSubscription<User?>? _authSubscription;

  @override
  void initState() {
    super.initState();
    unawaited(_restore());
  }

  Future<void> _restore() async {
    try {
      final user = await FirebaseAuth.instance.authStateChanges().first;
      final prefs = await SharedPreferences.getInstance();
      if (user != null && prefs.getString(_uidKey) == user.uid) {
        final saved = prefs.getString(_roleKey);
        for (final role in SingleAppRole.values) {
          if (role.name == saved) {
            _role = role;
            _roleUid = user.uid;
          }
        }
      }
      await _setNotificationRouter(_role);
    } catch (_) {
      _role = SingleAppRole.resident;
      _roleUid = null;
    }
    if (!mounted) return;
    _authSubscription = FirebaseAuth.instance.authStateChanges().listen((user) {
      if (_role != SingleAppRole.resident && user?.uid != _roleUid) {
        unawaited(_returnToLogin());
      }
    });
    setState(() => _ready = true);
  }

  Future<void> _setNotificationRouter(SingleAppRole role) async {
    if (_localPaymentEmulatorMode) return;
    try {
      switch (role) {
        case SingleAppRole.resident:
          await _initializeResidentNotificationsSafely();
          break;
        case SingleAppRole.admin:
          await HominodePushNotifications.instance.initialize(
            onAuthorizedTap: AdminNotificationRouter.handle,
            workspaceRole: 'admin',
          ).timeout(const Duration(seconds: 5));
          break;
        case SingleAppRole.security:
          await HominodePushNotifications.instance.initialize(
            onAuthorizedTap: SecurityNotificationRouter.handle,
            workspaceRole: 'security',
          ).timeout(const Duration(seconds: 5));
          break;
      }
    } catch (_) {
      // Existing workspace authorization remains independent of push setup.
    }
  }

  Future<void> _returnToLogin() async {
    if (_role == SingleAppRole.resident) return;
    _role = SingleAppRole.resident;
    _roleUid = null;
    if (mounted) setState(() {});
    await _setNotificationRouter(SingleAppRole.resident);
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_roleKey);
    await prefs.remove(_uidKey);
  }

  Future<String?> _verifyStaff(
    SingleAppRole role, String code, String? verificationId,
  ) async {
    if (verificationId == null || verificationId.isEmpty ||
        role == SingleAppRole.resident) {
      return 'Request a new OTP to continue.';
    }
    String? verifiedUid;
    try {
      if (role == SingleAppRole.admin) {
        final result = await admin_auth.AuthService().verifyOtp(
          verificationId: verificationId, smsCode: code,
        );
        if (!result.success) {
          if (FirebaseAuth.instance.currentUser != null) {
            await admin_auth.AuthService().signOut();
          }
          return result.message;
        }
        verifiedUid = result.user?.uid;
      } else {
        await security_auth.AuthService().verifyOtp(
          verificationId: verificationId, smsCode: code,
        );
        verifiedUid = FirebaseAuth.instance.currentUser?.uid;
      }
      if (!mounted || verifiedUid == null ||
          FirebaseAuth.instance.currentUser?.uid != verifiedUid) {
        return 'Your session changed. Please sign in again.';
      }
      final prefs = await SharedPreferences.getInstance();
      if (!await prefs.setString(_roleKey, role.name) ||
          !await prefs.setString(_uidKey, verifiedUid)) {
        throw StateError('Unable to save role.');
      }
      await _setNotificationRouter(role);
      if (!mounted || FirebaseAuth.instance.currentUser?.uid != verifiedUid) {
        return 'Your session changed. Please sign in again.';
      }
      setState(() {
        _role = role;
        _roleUid = verifiedUid;
      });
      return null;
    } on security_auth.SecurityAuthException catch (error) {
      if (FirebaseAuth.instance.currentUser != null) {
        await security_auth.AuthService().logout();
      }
      return error.message;
    } catch (_) {
      if (FirebaseAuth.instance.currentUser != null) {
        if (role == SingleAppRole.admin) {
          await admin_auth.AuthService().signOut();
        } else {
          await security_auth.AuthService().logout();
        }
      }
      return 'Unable to verify this account. Please try again.';
    }
  }

  @override
  void dispose() {
    unawaited(_authSubscription?.cancel());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_ready) return const MaterialApp(home: _ResidentLegalLoadingScreen());
    switch (_role) {
      case SingleAppRole.resident:
        return MyApp(staffOtpVerifier: _verifyStaff);
      case SingleAppRole.admin:
        return EasyLocalization(
          key: const ValueKey('admin-workspace'),
          supportedLocales: const [
            Locale('en'), Locale('ta'), Locale('hi'), Locale('es'), Locale('ar'),
          ],
          path: 'packages/admin_app/assets/translations',
          fallbackLocale: const Locale('en'),
          child: DefaultAssetBundle(
            bundle: _RoleAssetBundle('admin_app'),
            child: const admin_app.MyApp(),
          ),
        );
      case SingleAppRole.security:
        return DefaultAssetBundle(
          bundle: _RoleAssetBundle('security_app'),
          child: const security_app.SecurityApp(hostInitialized: true),
        );
    }
  }
}

/// Package assets retain their original paths in the existing role modules.
class _RoleAssetBundle extends CachingAssetBundle {
  _RoleAssetBundle(this.package);
  final String package;

  @override
  Future<ByteData> load(String key) async {
    if (key.startsWith('assets/') || key.startsWith('lib/assets/')) {
      try {
        return await rootBundle.load('packages/$package/$key');
      } on FlutterError {
        // A shared host asset may intentionally be used by a role module.
      }
    }
    return rootBundle.load(key);
  }
}

class MyApp extends StatelessWidget {
  const MyApp({super.key, this.staffOtpVerifier});
  final StaffOtpVerifier? staffOtpVerifier;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        return ScreenUtilInit(
          // Base design size used by .w, .h, .r and .sp.
          //
          // ScreenUtil will automatically adapt this to different
          // Android/iPhone screen sizes.
          designSize: residentDesignSizeFor(constraints.biggest),

          minTextAdapt: true,
          splitScreenMode: true,

          builder: (context, child) {
            return MaterialApp(
              navigatorKey: residentNotificationNavigatorKey,
              title: 'app_title'.tr(),
              debugShowCheckedModeBanner: false,

              // ------------------------------------------------------
              // Localization
              // ------------------------------------------------------
              localizationsDelegates: [
                GlobalMaterialLocalizations.delegate,
                GlobalWidgetsLocalizations.delegate,
                GlobalCupertinoLocalizations.delegate,
                EasyLocalization.of(context)!.delegate,
              ],
              supportedLocales: EasyLocalization.of(context)!.supportedLocales,
              locale: context.locale,

              // ------------------------------------------------------
              // Theme
              // ------------------------------------------------------
              theme: AppTheme.lightTheme,
              themeMode: ThemeMode.light,

              // ------------------------------------------------------
              // Initial screen
              // ------------------------------------------------------
              home: child,

              // ------------------------------------------------------
              // Routes
              // ------------------------------------------------------
              onGenerateRoute: (settings) {
                switch (settings.name) {
                  case '/splash':
                    return MaterialPageRoute(
                      builder: (context) => CleanSplashScreen(
                        logoAssetPath:
                            'lib/assets/branding/resident_transparent.png',
                        appName: 'Hominode',
                        tagline: 'Your Community, Connected',
                        duration: const Duration(milliseconds: 3000),
                        onFinish: () async {
                          final result = await FirebaseAuthService()
                              .restoreResidentSession(
                                context.read<TenantResolutionService>(),
                              );

                          if (!context.mounted) {
                            return;
                          }

                          Navigator.of(context).pushReplacementNamed(
                            ResidentAuthRouting.routeFor(result),
                            arguments: result.message,
                          );
                        },
                      ),
                    );

                  case '/login':
                    return MaterialPageRoute(
                      builder: (context) => SimpleLoginScreen(staffOtpVerifier: staffOtpVerifier),
                    );

                  case '/account-deletion-request':
                    return MaterialPageRoute(
                      builder: (context) => const AccountDeletionRequestScreen(),
                    );

                  case '/home':
                    return PageRouteBuilder(
                      transitionDuration: Duration.zero,
                      reverseTransitionDuration: Duration.zero,
                      pageBuilder: (context, animation, secondaryAnimation) =>
                          const ResidentLegalSessionGate(
                            child: HominodeLegalAcceptanceGate(
                              profileCollection: 'users',
                              loadingWidget: _ResidentLegalLoadingScreen(),
                              child: MainNavigation(),
                            ),
                          ),
                    );

                  case '/resident-registration':
                    return MaterialPageRoute(
                      builder: (context) => const ResidentRegistrationScreen(),
                    );

                  case '/awaiting-approval':
                    return MaterialPageRoute(
                      builder: (context) => const AwaitingApprovalScreen(),
                    );

                  case '/resident-access-blocked':
                    return MaterialPageRoute(
                      builder: (context) => AccessBlockedScreen(
                        message:
                            settings.arguments as String? ??
                            'Resident access is unavailable. Contact your community administrator.',
                      ),
                    );

                  case '/resident-identity-verification':
                    return MaterialPageRoute(
                      builder: (context) =>
                          const ResidentIdentityVerificationScreen(),
                    );

                  default:
                    return MaterialPageRoute(
                      builder: (context) => SimpleLoginScreen(staffOtpVerifier: staffOtpVerifier),
                    );
                }
              },
            );
          },

          child: const AuthCheckScreen(),
        );
      },
    );
  }
}

// ============================================================================
// AUTH CHECK SCREEN
// Determines whether an existing resident session can be restored.
// ============================================================================

class AuthCheckScreen extends StatefulWidget {
  const AuthCheckScreen({super.key});

  @override
  State<AuthCheckScreen> createState() => _AuthCheckScreenState();
}

class _AuthCheckScreenState extends State<AuthCheckScreen> {
  @override
  void initState() {
    super.initState();
    _checkAuthStatus();
  }

  Future<void> _checkAuthStatus() async {
    await Future.delayed(const Duration(milliseconds: 500));

    if (!mounted) return;

    final result = await FirebaseAuthService().restoreResidentSession(
      context.read<TenantResolutionService>(),
    );

    if (!mounted) return;

    final route = ResidentAuthRouting.routeFor(result);

    Navigator.of(
      context,
    ).pushReplacementNamed(route, arguments: result.message);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF06182B),
      body: Stack(
        fit: StackFit.expand,
        children: [
          Image.asset(
            'lib/assets/images/resident_login_background.png',
            fit: BoxFit.cover,
          ),

          Container(color: const Color(0xFF06182B).withValues(alpha: 0.18)),

          Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Image.asset(
                  'lib/assets/branding/resident_transparent.png',
                  width: 130,
                  height: 130,
                  fit: BoxFit.contain,
                ),
                const SizedBox(height: 24),
                const SizedBox(
                  width: 32,
                  height: 32,
                  child: CircularProgressIndicator(
                    strokeWidth: 3,
                    color: Color(0xFF31D6E5),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _ResidentLegalLoadingScreen extends StatelessWidget {
  const _ResidentLegalLoadingScreen();

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF06182B),
      body: Stack(
        fit: StackFit.expand,
        children: [
          Image.asset(
            'lib/assets/images/resident_login_background.png',
            fit: BoxFit.cover,
          ),

          Container(color: const Color(0xFF06182B).withValues(alpha: 0.18)),

          Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Image.asset(
                  'lib/assets/branding/resident_transparent.png',
                  width: 130,
                  height: 130,
                  fit: BoxFit.contain,
                ),
                const SizedBox(height: 24),
                const SizedBox(
                  width: 32,
                  height: 32,
                  child: CircularProgressIndicator(
                    strokeWidth: 3,
                    color: Color(0xFF31D6E5),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
