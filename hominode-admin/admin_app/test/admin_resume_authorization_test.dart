import 'dart:async';

import 'package:admin_app/auth_wrapper.dart';
import 'package:admin_app/models/admin_profile.dart';
import 'package:admin_app/models/tenant_config.dart';
import 'package:admin_app/services/admin_tenant_context.dart';
import 'package:admin_app/services/admin_tenant_session.dart';
import 'package:admin_app/services/auth_service.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:flutter_test/flutter_test.dart';

class _MemoryStore implements ActiveTenantStore {
  String? selected;
  @override
  Future<String?> read(String uid) async => selected;
  @override
  Future<void> write(String uid, String communityId) async {
    selected = communityId;
  }
  @override
  Future<void> remove(String uid) async {
    selected = null;
  }
}

const profile = AdminProfile(
  uid: 'admin-1',
  phoneNumber: '+15550000001',
  role: 'admin',
  isActive: true,
  authorizedCommunityIds: ['GREEN-WAVE'],
);

Widget _app(AdminTenantSession session) => ScreenUtilInit(
  designSize: const Size(390, 844),
  builder: (_, __) => MaterialApp(
    home: AuthWrapper(
      authenticatedOverride: true,
      resolvedAuthOverride: const AuthResult(
        success: true,
        message: 'ok',
        status: AdminAuthStatus.authorized,
        adminProfile: profile,
      ),
      tenantSessionFactory: () => session,
      legalGateBuilder: (child) => child,
      adminDestinationBuilder: (_, __) => const Scaffold(
        body: TextField(key: ValueKey('payment-form')),
      ),
    ),
  ),
);

void main() {
  final context = AdminTenantContext.instance;
  setUp(context.clear);
  tearDown(context.clear);

  for (final denied in [false, true]) {
    testWidgets(
      denied
          ? 'resume fails closed when installation is revoked'
          : 'resume reauthorizes without discarding payment form',
      (tester) async {
        final originalPlatform = debugDefaultTargetPlatformOverride;
        debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
        try {
          final revalidation = Completer<void>();
          var authorizations = 0;
          final session = AdminTenantSession(
            context: context,
            store: _MemoryStore(),
            tenantLoader: (id) async => TenantConfig.fromMap(id, {
              'name': 'Green Wave',
              'slug': 'green-wave',
              'isActive': true,
            }),
            authorizeInstallation: (id) async {
              expect(id, 'GREEN-WAVE');
              authorizations++;
              if (authorizations > 1) await revalidation.future;
            },
          );
          await tester.pumpWidget(_app(session));
          await tester.pumpAndSettle();
          await tester.pump(const Duration(seconds: 4));
          expect(authorizations, 1);
          final field = find.byKey(const ValueKey('payment-form'));
          await tester.enterText(field, 'QA-TEST-SUB-001');
          await tester.pump();

          // A native image picker or external UPI app causes these lifecycle events.
          tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
          tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
          await tester.pump();
          expect(authorizations, 2);
          expect(find.byKey(const ValueKey('admin-installation-revalidation')), findsOneWidget);
          expect(context.requireCommunityId(), 'GREEN-WAVE');
          expect(tester.takeException(), isNull);

          if (denied) {
            revalidation.completeError(FirebaseFunctionsException(
              code: 'permission-denied',
              message: 'Installation revoked.',
            ));
          } else {
            revalidation.complete();
          }
          await tester.pumpAndSettle();
          expect(find.byKey(const ValueKey('admin-installation-revalidation')), findsNothing);
          expect(tester.takeException(), isNull);
          if (denied) {
            expect(find.text('Installation revoked.'), findsOneWidget);
            expect(field, findsNothing);
            expect(context.hasSelectedCommunity, isFalse);
          } else {
            expect(field, findsOneWidget);
            expect(find.text('QA-TEST-SUB-001'), findsOneWidget);
            expect(context.requireCommunityId(), 'GREEN-WAVE');
          }
        } finally {
          // Flutter verifies its debug globals before package:test tearDown.
          debugDefaultTargetPlatformOverride = originalPlatform;
        }
      },
    );
  }
}
