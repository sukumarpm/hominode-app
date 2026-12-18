import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('reconciliation is an Amenities action independent of booking access', () {
    final billing = File('lib/billing_screen.dart').readAsStringSync();
    final amenities = File('lib/amenities_management_screen.dart').readAsStringSync();
    final quickAccess = File('lib/quick_access_page.dart').readAsStringSync();
    expect(billing, isNot(contains('FacilityReconciliationScreen')));
    expect(billing, contains('Amenity Reconciliation'));
    expect(billing, contains('listUnreportedFacilityReceipts'));
    expect(amenities, contains('FacilityReconciliationScreen(communityId: communityId)'));
    expect(amenities, contains('onPressed: _openFacilityReconciliation'));
    final openStart = amenities.indexOf('void _openFacilityReconciliation()');
    final openEnd = amenities.indexOf('@override', openStart);
    expect(amenities.substring(openStart, openEnd), isNot(contains('_facilityBookingAllowed')));
    expect(quickAccess, contains("label: 'Amenities'"));
    expect(quickAccess, contains('const AmenitiesManagementScreen()'));
  });
}
