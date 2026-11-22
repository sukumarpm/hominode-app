import 'package:flutter_test/flutter_test.dart';
import 'package:admin_app/src/utils/bill_reference.dart';
import 'package:admin_app/services/billing_service.dart';
import 'package:admin_app/services/invoice_generator_service.dart';

void main() {
  test('matches Resident and React short references exactly', () {
    expect(billDisplayReference('monthly_v2_${'a' * 64}'), 'B-3S76BQD6Q1G8G');
    expect(billDisplayReference('additional_${'b' * 64}'), 'B-3VQ2DNBCV49FD');
  });

  test('preserves legacy and short IDs', () {
    expect(
      billDisplayReference('recurring_P015_202611'),
      'recurring_P015_202611',
    );
    expect(billDisplayReference('bill-123'), 'bill-123');
  });

  test('invoice preview uses short reference for a legacy bill', () {
    final bill = BillModel.fromMap('recurring_P015_202611_${'x' * 64}', {
      'invoiceNumber': null,
      'communityId': 'community-1',
      'flatId': 'flat-1',
      'flatLabel': 'A-101',
      'residentId': 'resident-1',
      'residentName': 'Test Resident',
      'amount': 2500,
      'month': 'November',
      'year': '2026',
      'type': 'maintenance',
      'status': 'paid',
    });
    final reference = billDisplayReference(bill.id);

    expect(invoicePreviewLabel(bill), 'Bill Reference');
    expect(invoicePreviewReference(bill), reference);
    expect(invoicePreviewReference(bill), startsWith('B-'));
  });
}
