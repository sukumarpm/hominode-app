import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/widgets.dart' show Navigator, NavigatorState, Size;
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:resident_app/payment_history_screen.dart';
import 'package:resident_app/receipt_screen.dart';
import 'package:resident_app/src/utils/payment_method.dart';

import 'localization_test_app.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(initializeTestLocalization);
  testWidgets('shows real paid bill fields newest first', (tester) async {
    await tester.pumpWidget(
      withEnglishLocalization(
        (context) => localizedMaterialApp(
          context,
          home: PaymentHistoryScreen(
            paidBills: [
              {
                'id': 'bill-older',
                'month': 'June',
                'year': '2026',
                'amount': 1200,
                'status': 'paid',
                'paidAt': Timestamp.fromDate(DateTime(2026, 6, 2)),
                'paymentMethod': 'cash',
                'paymentReference': 'CASH-001',
              },
              {
                'id': 'bill-newer',
                'month': 'July',
                'year': '2026',
                'amount': 1500.5,
                'status': 'paid',
                'paidAt': Timestamp.fromDate(DateTime(2026, 7, 3)),
                'paymentReference': 'ADMIN-RECEIPT-123',
                'transactionId': 'PAY-123',
                'paymentMethod': 'upi',
              },
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('July 2026'), findsOneWidget);
    expect(find.text('₹1500.50'), findsOneWidget);
    expect(find.text('Jul 3, 2026'), findsOneWidget);
    expect(find.text('bill-newer'), findsOneWidget);
    expect(find.text('PAID'), findsNWidgets(2));
    expect(find.text('ADMIN-RECEIPT-123'), findsOneWidget);
    expect(find.text('PAY-123'), findsNothing);
    expect(find.text('Cash'), findsOneWidget);
    expect(find.text('UPI'), findsOneWidget);
    expect(find.text('CASH-001'), findsOneWidget);

    final newer = tester.getTopLeft(find.text('July 2026')).dy;
    final older = tester.getTopLeft(find.text('June 2026')).dy;
    expect(newer, lessThan(older));
  });

  testWidgets('shows short references for Monthly and Additional bills', (
    tester,
  ) async {
    await tester.pumpWidget(
      withEnglishLocalization(
        (context) => localizedMaterialApp(
          context,
          home: PaymentHistoryScreen(
            paidBills: [
              {
                'id': 'monthly_v2_${'a' * 64}',
                'month': 'August',
                'year': '2026',
                'amount': 1200,
                'status': 'paid',
              },
              {
                'id': 'additional_${'b' * 64}',
                'month': 'September',
                'year': '2026',
                'amount': 800,
                'status': 'paid',
              },
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('B-3S76BQD6Q1G8G'), findsOneWidget);
    expect(find.text('B-3VQ2DNBCV49FD'), findsOneWidget);
  });

  test('normalizes payment methods consistently for history and receipts', () {
    expect(normalizePaymentMethod('cash'), 'Cash');
    expect(normalizePaymentMethod('upi'), 'UPI');
    expect(normalizePaymentMethod('bank_transfer'), 'Bank Transfer');
    expect(normalizePaymentMethod('cheque'), 'Cheque');
    expect(normalizePaymentMethod('manual'), 'Manual');
    expect(normalizePaymentMethod('external'), 'External');
    expect(normalizePaymentProvider('direct_upi'), 'Direct UPI');

    expect(Receipt.fromBill({'paymentMethod': 'cash'}).paymentMethod, 'Cash');
    expect(Receipt.fromBill({'paymentMethod': 'upi'}).paymentMethod, 'UPI');
    expect(
      Receipt.fromBill({'paymentMethod': 'bank_transfer'}).paymentMethod,
      'Bank Transfer',
    );
  });

  testWidgets('does not invent a missing payment reference', (tester) async {
    await tester.pumpWidget(
      withEnglishLocalization(
        (context) => localizedMaterialApp(
          context,
          home: const PaymentHistoryScreen(
            paidBills: [
              {
                'id': 'bill-without-transaction',
                'amount': 900,
                'status': 'paid',
              },
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Payment reference'), findsNothing);
    expect(find.text('Not recorded'), findsNWidgets(2));
  });

  testWidgets('View Receipt opens the receipt and Back returns to history', (
    tester,
  ) async {
    await tester.pumpWidget(
      withEnglishLocalization(
        (context) => ScreenUtilInit(
          designSize: const Size(375, 812),
          builder: (_, _) => localizedMaterialApp(
            context,
            home: PaymentHistoryScreen(
              paidBills: [
                {
                  'id': 'recurring_P015_202611_${'x' * 64}',
                  'month': 'June',
                  'year': '2026',
                  'amount': 1200,
                  'status': 'paid',
                  'paymentReference': 'CASH-001',
                },
                {
                  'id': 'bill-pending',
                  'month': 'May',
                  'year': '2026',
                  'amount': 900,
                  'status': 'pending',
                },
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('View Receipt'), findsOneWidget);
    await tester.tap(find.text('View Receipt'));
    await tester.pumpAndSettle();
    expect(find.byType(ReceiptScreen), findsOneWidget);
    expect(find.text('CASH-001'), findsOneWidget);

    await tester.state<NavigatorState>(find.byType(Navigator)).maybePop();
    await tester.pumpAndSettle();
    expect(find.byType(PaymentHistoryScreen), findsOneWidget);
  });
}
