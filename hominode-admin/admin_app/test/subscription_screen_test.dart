import 'dart:io';

import 'package:admin_app/quick_access_page.dart';
import 'package:admin_app/subscription_screen.dart';
import 'package:admin_app/widgets/subscription_payment_card.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/material.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, dynamic> subscriptionContext() => {
  'communityId': 'GREEN-WAVE',
  'communityName': 'Green Wave Residences',
  'planId': 'premium',
  'status': 'active',
  'contractStartsAtMs': 1797148800000,
  'contractEndsAtMs': 1828684800000,
  'paymentSchedule': 'yearly',
  'totalAmountMinor': 1078800,
  'price': {'annualPriceMinor': 1078800},
  'obligations': [
    {
      'installment': 1,
      'amountMinor': 1078800,
      'verifiedPaidMinor': 1078800,
      'outstandingMinor': 0,
      'paymentStatus': 'paid',
      'dueAtMs': 1797148800000,
    },
  ],
  'upi': {'enabled': false},
  'bank': {'enabled': false},
  'submissions': <Map<String, dynamic>>[],
};

Widget app(Widget home) => ScreenUtilInit(
  designSize: const Size(390, 844),
  builder: (_, _) => MaterialApp(home: home),
);

void main() {
  test('community Billing does not import or render subscription payments', () {
    final source = File('lib/billing_screen.dart').readAsStringSync();
    expect(source, isNot(contains('SubscriptionPaymentCard')));
    expect(source, isNot(contains('subscription_payment_card.dart')));
    expect(source, contains('Billing & Payments'));
    expect(source, contains('_buildBillListSliver('));
  });

  testWidgets('Quick Access opens subscriptions separately and refreshes them',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    var loads = 0;
    await tester.pumpWidget(app(QuickAccessPage(
      subscriptionBuilder: (_) => SubscriptionScreen(loadContext: () async {
        loads++;
        return subscriptionContext();
      }),
    )));
    expect(find.text('Billing'), findsOneWidget);
    expect(find.text('Subscriptions'), findsOneWidget);
    expect(loads, 0);

    await tester.ensureVisible(find.text('Subscriptions'));
    await tester.tap(find.text('Subscriptions'));
    await tester.pumpAndSettle();
    expect(find.byType(SubscriptionScreen), findsOneWidget);
    expect(find.byType(SubscriptionPaymentCard), findsOneWidget);
    expect(find.text('Green Wave Residences'), findsOneWidget);
    expect(find.text('Hominode Premium'), findsOneWidget);
    expect(find.text('Maintenance & Billing'), findsNothing);
    expect(loads, 1);

    await tester.tap(find.byTooltip('Refresh subscription'));
    await tester.pumpAndSettle();
    expect(loads, 2);

    await tester.tap(find.byIcon(Icons.arrow_back_ios_new));
    await tester.pumpAndSettle();
    expect(find.byType(QuickAccessPage), findsOneWidget);
  });

  testWidgets('no paid subscription has an explicit state and retry',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    var loads = 0;
    await tester.pumpWidget(app(SubscriptionScreen(loadContext: () async {
      loads++;
      if (loads == 1) {
        throw FirebaseFunctionsException(
          code: 'failed-precondition',
          message: 'A paid commercial subscription is required.',
        );
      }
      return subscriptionContext();
    })));
    await tester.pumpAndSettle();
    expect(find.text('No paid commercial subscription is available for this community.'), findsOneWidget);
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(find.text('Hominode Premium'), findsOneWidget);
    expect(loads, 2);
  });
}
