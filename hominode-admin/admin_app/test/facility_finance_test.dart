import 'package:flutter_test/flutter_test.dart';
import 'package:admin_app/services/facility_finance.dart';

void main() {
  test('INR parsing preserves paise and rejects invalid amounts', () {
    expect(facilityAmount('250.05'), 25005);
    for (final v in ['0', '-1', '1.001', 'abc']) {
      expect(() => facilityAmount(v), throwsFormatException);
    }
  });
  test(
    'refund reporting validates gross less refunds and supports negative net',
    () {
      final activity = {
        'grossReceivedMinor': 0,
        'facilityRefundsMinor': 5000,
        'netCollectionsMinor': -5000,
      };
      expect(parseFacilityRefundActivity(activity), activity);
      expect(facilityReportText(activity), contains('-₹50.00'));
      expect(
        () => parseFacilityRefundActivity({
          ...activity,
          'netCollectionsMinor': 5000,
        }),
        throwsFormatException,
      );
      expect(facilityReportText(null), contains('unavailable'));
    },
  );
}
