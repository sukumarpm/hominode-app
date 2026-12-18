import 'package:admin_app/widgets/subscription_payment_card.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qr_flutter/qr_flutter.dart';

const start = 1799856000000;

Map<String, dynamic> _context({bool upi = true, bool pending = false, List<Map<String, dynamic>> history = const []}) => {
  'communityId': 'GREEN-WAVE',
  'communityName': 'Green Wave Residences',
  'planId': 'premium',
  'status': 'active',
  'contractStartsAtMs': start,
  'contractEndsAtMs': start + 365 * 86400000,
  'paymentSchedule': 'yearly',
  'totalAmountMinor': 1078800,
  'price': {
    'annualPriceMinor': 1078800,
    'discountBps': 0,
    'discountMinor': 0,
    'surchargeBps': 0,
    'surchargeMinor': 0,
  },
  'obligations': [
    {
      'installment': 1,
      'amountMinor': 1078800,
      'verifiedPaidMinor': 100000,
      'outstandingMinor': 978800,
      'paymentStatus': 'pending',
      'dueAtMs': start,
    },
  ],
  'upi': {'enabled': upi, 'vpa': 'hominode@bank', 'payeeName': 'Hominode'},
  'bank': {
    'enabled': true,
    'accountHolderName': 'Hominode',
    'bankName': 'Test bank',
    'accountNumber': '123456789',
    'ifsc': 'TEST0123456',
  },
  'submissions': [
    ...history,
    if (pending)
      {
        'contractStartsAtMs': start,
        'installment': 1,
        'amountMinor': 978800,
        'method': 'upi',
        'status': 'pending',
      },
  ],
};

Future<void> _pump(WidgetTester tester, {
  bool upi = true,
  bool pending = false,
  bool ios = true,
  List<Map<String, dynamic>> history = const [],
  Future<bool> Function(Uri)? launch,
}) async {
  await tester.binding.setSurfaceSize(const Size(500, 1600));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await tester.pumpWidget(MaterialApp(
    home: Scaffold(
      body: SingleChildScrollView(
        child: SubscriptionPaymentCard(
          loadContext: () async => _context(upi: upi, pending: pending, history: history),
          isIosOverride: ios,
          canLaunchPaymentApp: (uri) async => uri.scheme == 'phonepe',
          launchPayment: launch ?? (_) async => true,
        ),
      ),
    ),
  ));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('amount is locked and contract details show frozen pricing', (tester) async {
    await _pump(tester);
    final amount = tester.widget<Text>(find.byKey(const ValueKey('subscription-amount-due')));
    expect(amount.data, '₹9,788.00');
    // The only editable field is the payment reference.
    expect(find.byType(TextField), findsOneWidget);
    expect(find.text('Hominode Premium'), findsOneWidget);
    expect(find.text('₹10,788.00'), findsOneWidget);
    expect(find.text('₹1,000.00'), findsOneWidget);
    await tester.tap(find.text('Subscription details'));
    await tester.pumpAndSettle();
    expect(find.text('Annual plan price'), findsOneWidget);
    expect(find.text('Contract start'), findsOneWidget);
    expect(find.text('Contract end'), findsOneWidget);
    expect(find.text('Due date'), findsOneWidget);
  });

  testWidgets('Pay now selects installed iOS app and preserves exact payment values', (tester) async {
    final launched = <Uri>[];
    await _pump(tester, launch: (uri) async {
      launched.add(uri);
      return true;
    });
    // QrImageView in qr_flutter 4.1.0 does not expose the encoded data.
    // Verify the QR fallback is rendered and the launched URI against the
    // independently expected, authoritative payment values.
    expect(find.byType(QrImageView), findsOneWidget);
    const expectedPaymentParameters = {
      'pa': 'hominode@bank',
      'pn': 'Hominode',
      'am': '9788.00',
      'cu': 'INR',
    };
    await tester.tap(find.text('Pay now'));
    await tester.pumpAndSettle();
    expect(find.text('Choose UPI app'), findsOneWidget);
    expect(find.text('PhonePe'), findsOneWidget);
    expect(find.text('Google Pay'), findsNothing);
    expect(launched, isEmpty);
    await tester.tap(find.text('PhonePe'));
    await tester.pumpAndSettle();
    expect(launched.single.scheme, 'phonepe');
    expect(launched.single.host, 'pay');
    final note = launched.single.queryParameters['tn'];
    expect(note, matches(RegExp(r'^HN-SUB-GREEN-WAVE-I1-[0-9A-F]{20}$')));
    expect(launched.single.queryParameters, {
      ...expectedPaymentParameters,
      'tn': note,
    });
    final submitButton = tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, 'I have paid'),
    );
    expect(submitButton.onPressed, isNull);
    await tester.enterText(find.byType(TextField), 'QA-REF');
    await tester.pump();
    expect(tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, 'I have paid'),
    ).onPressed, isNotNull);
  });

  testWidgets('Android uses the generic UPI link and a new note on confirmed retry', (tester) async {
    final launched = <Uri>[];
    await _pump(tester, ios: false, launch: (uri) async {
      launched.add(uri);
      return true;
    });
    await tester.tap(find.text('Pay now'));
    await tester.pumpAndSettle();
    expect(launched.single.scheme, 'upi');
    expect(launched.single.queryParameters['am'], '9788.00');
    final first = launched.single;
    expect(first.queryParameters['tn'],
      matches(RegExp(r'^HN-SUB-GREEN-WAVE-I1-[0-9A-F]{20}$')));

    await tester.tap(find.text('Pay now'));
    await tester.pumpAndSettle();
    expect(find.text('Check previous payment'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(launched, hasLength(1));

    await tester.tap(find.text('Pay now'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Pay again'));
    await tester.pumpAndSettle();
    expect(launched, hasLength(2));
    final second = launched.last;
    final newNote = second.queryParameters['tn'];
    expect(newNote, matches(RegExp(r'^HN-SUB-GREEN-WAVE-I1-[0-9A-F]{20}$')));
    expect(newNote, isNot(first.queryParameters['tn']));
    expect(second.scheme, first.scheme);
    expect(second.host, first.host);
    expect(second.queryParameters, {...first.queryParameters, 'tn': newNote});
  });

  testWidgets('Bank-only configuration keeps manual payment and hides UPI', (tester) async {
    await _pump(tester, upi: false);
    expect(find.text('Bank transfer'), findsOneWidget);
    expect(find.text('Pay now'), findsNothing);
    expect(find.byType(QrImageView), findsNothing);
    expect(find.text('I have paid'), findsOneWidget);
  });

  testWidgets('Pending current installment cannot start another payment', (tester) async {
    await _pump(tester, pending: true);
    expect(find.textContaining('Awaiting Super Admin verification'), findsOneWidget);
    expect(find.text('Pay now'), findsNothing);
    expect(find.text('I have paid'), findsNothing);
  });
  testWidgets('shows rejected submissions and filters by status and India contract year without blocking payment', (tester) async {
    final olderStart = DateTime.parse('2026-01-01T00:00:00+05:30').millisecondsSinceEpoch;
    await _pump(tester, history: [
      {
        'submissionId': 'old-payment',
        'contractStartsAtMs': olderStart,
        'paidAtMs': start, // paid in 2027, but contract year is 2026
        'installment': 1,
        'amountMinor': 100000,
        'method': 'bank_transfer',
        'reference': 'OLD-APPROVED',
        'status': 'approved',
      },
      {
        'submissionId': 'qa-rejected',
        'contractStartsAtMs': start,
        'paidAtMs': start + 86400000,
        'installment': 1,
        'amountMinor': 978800,
        'method': 'upi',
        'reference': 'QA-TEST-SUB-001',
        'status': 'rejected',
        'reviewReason': 'QA test — no actual payment made',
      },
      {
        'submissionId': 'old-rejected',
        'contractStartsAtMs': olderStart,
        'paidAtMs': start,
        'installment': 1,
        'amountMinor': 100000,
        'method': 'upi',
        'reference': 'OLD-REJECTED',
        'status': 'rejected',
        'reviewReason': 'No matching transaction',
      },
    ]);

    expect(find.text('Rejection reason: QA test — no actual payment made'), findsOneWidget);
    expect(find.text('Reference: OLD-APPROVED'), findsOneWidget);
    expect(find.text('Reference: OLD-REJECTED'), findsOneWidget);
    expect(find.text('Receipt'), findsOneWidget);
    expect(tester.widget<Text>(find.byKey(const ValueKey('subscription-amount-due'))).data, '₹9,788.00');
    expect(find.text('Pay now'), findsOneWidget);
    expect(find.text('I have paid'), findsOneWidget);

    final statusFilter = find.byKey(const ValueKey('subscription-history-status'));
    await tester.ensureVisible(statusFilter);
    await tester.tap(statusFilter);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Rejected').last);
    await tester.pumpAndSettle();
    expect(find.text('Reference: OLD-APPROVED'), findsNothing);
    expect(find.text('Reference: QA-TEST-SUB-001'), findsOneWidget);
    expect(find.text('Reference: OLD-REJECTED'), findsOneWidget);
    expect(find.text('Receipt'), findsNothing);

    final yearFilter = find.byKey(const ValueKey('subscription-history-year-all'));
    await tester.ensureVisible(yearFilter);
    await tester.tap(yearFilter);
    await tester.pumpAndSettle();
    await tester.tap(find.text('2026').last);
    await tester.pumpAndSettle();
    expect(find.text('Reference: QA-TEST-SUB-001'), findsNothing);
    expect(find.text('Reference: OLD-REJECTED'), findsOneWidget);
    expect(find.text('Contract year: 2026'), findsOneWidget);
    expect(find.text('Pay now'), findsOneWidget);
  });

  testWidgets('history filtering cannot bypass a pending current installment', (tester) async {
    await _pump(tester, pending: true);
    final statusFilter = find.byKey(const ValueKey('subscription-history-status'));
    await tester.ensureVisible(statusFilter);
    await tester.tap(statusFilter);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Rejected').last);
    await tester.pumpAndSettle();
    expect(find.text('No payment submissions match the filters.'), findsOneWidget);
    expect(find.textContaining('Awaiting Super Admin verification'), findsOneWidget);
    expect(find.text('Pay now'), findsNothing);
    expect(find.text('I have paid'), findsNothing);
  });

}
