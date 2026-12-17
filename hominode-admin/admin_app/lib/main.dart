import 'package:firebase_app_check/firebase_app_check.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_web_plugins/url_strategy.dart';
import 'package:hominode_notifications/hominode_notifications.dart';

import 'admin_app.dart';
import 'widgets/admin_startup_gate.dart';
import 'firebase_options.dart';
import 'services/admin_notification_router.dart';

export 'admin_app.dart' show MyApp;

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
