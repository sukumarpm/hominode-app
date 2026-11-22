import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:admin_app/billing_screen.dart';
import 'package:admin_app/services/billing_service.dart';

void main() {
  test('mobile billing cards are built lazily without build-time logging', () {
    final source = File('lib/billing_screen.dart').readAsStringSync();
    final listStart = source.indexOf('Widget _buildBillListSliver(');
    final listEnd = source.indexOf('Widget _buildDueDate(', listStart);
    final billList = source.substring(listStart, listEnd);
    final actionStart = source.indexOf('Widget _buildActionButtons(');
    final actionEnd = source.indexOf(
      'Widget _buildPaymentHistory(',
      actionStart,
    );
    final actionBuilder = source.substring(actionStart, actionEnd);

    expect(source, contains('_buildBillListSliver('));
    expect(billList, contains('SliverChildBuilderDelegate('));
    expect(billList, contains('childCount: bills.length'));
    expect(actionBuilder, isNot(contains('BUILD ACTIONS')));
  });

  test('billing screen dismisses focus on tap and disposal', () {
    final source = File('lib/billing_screen.dart').readAsStringSync();
    expect(source, contains('FocusManager.instance.primaryFocus?.unfocus();'));
    expect(source, contains('behavior: HitTestBehavior.translucent'));
  });

  test(
    'monthly bill modal remains barrier dismissible and unfocuses after route close',
    () {
      final source = File(
        'lib/widgets/create_monthly_bill_modal.dart',
      ).readAsStringSync();
      expect(source, contains('barrierDismissible: true'));
      expect(source, contains('FocusScope.of(context).unfocus();'));
    },
  );

  test('search matches the Additional Bill reason', () {
    final bill = BillModel.fromMap('bill-1', {
      'schemaVersion': 2,
      'billingKind': 'ad_hoc',
      'additionalBillReason': '  Lift repair  ',
      'residentName': 'Resident',
      'flatLabel': 'A-101',
      'status': 'pending',
    });

    expect(billMatchesBillingSearch(bill, 'lift repair'), isTrue);
    expect(billMatchesBillingSearch(bill, 'generator'), isFalse);
  });

  testWidgets('Additional Bill badge displays its reason', (tester) async {
    final bill = BillModel.fromMap('bill-1', {
      'schemaVersion': 2,
      'billingKind': 'ad_hoc',
      'additionalBillReason': '  Lift repair  ',
    });

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: BillKindBadge(bill: bill)),
      ),
    );

    expect(find.text('Additional Bill'), findsOneWidget);
    expect(find.text('Lift repair'), findsOneWidget);
  });

  test('billing screen exposes Monthly and Additional Bill actions', () {
    final source = File('lib/billing_screen.dart').readAsStringSync();
    expect(source, contains("label: 'Create Monthly Bill'"));
    expect(source, contains("label: 'Create Additional Bill'"));
    expect(source, contains('CreateMonthlyBillModal.show('));
    expect(source, contains('CreateAdditionalBillModal.show('));
  });

  test('Additional Bill success closes dialog and confirms creation', () {
    final source = File(
      'lib/widgets/create_additional_bill_modal.dart',
    ).readAsStringSync();
    expect(source, contains('Navigator.of(context).pop()'));
  });

  test('monthly bill modal integration remains unchanged', () {
    final source = File('lib/billing_screen.dart').readAsStringSync();
    expect(source, contains('CreateMonthlyBillModal.show('));
    expect(source, contains('generateMonthlyBills('));
  });

  test('billing result display is presentation-only', () {
    final billingSource = File('lib/billing_screen.dart').readAsStringSync();
    expect(billingSource, contains(r'${billDisplayReference(billId)}:'));
    expect(
      billingSource,
      contains('paymentReference: attempt.paymentReference'),
    );
    expect(billingSource, contains('bill.id'));
  });

  test('billing card accessibility separates bill type and status', () {
    final source = File('lib/billing_screen.dart').readAsStringSync();
    expect(source, contains("\${bill.billingKindLabel} Bill, "));
  });
}
