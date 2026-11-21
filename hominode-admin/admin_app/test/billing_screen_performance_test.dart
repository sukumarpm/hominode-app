import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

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
}
