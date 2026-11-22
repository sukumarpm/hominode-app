import 'package:flutter_test/flutter_test.dart';
import 'package:resident_app/src/utils/bill_reference.dart';

void main() {
  test('matches React Admin short references exactly', () {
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

  test('uses a deterministic presentation-only fallback', () {
    expect(billDisplayReference(''), 'Reference unavailable');
    expect(
      billDisplayReference('monthly_v2_aabb001122'),
      'monthly_v2_aabb001122',
    );
  });
}
