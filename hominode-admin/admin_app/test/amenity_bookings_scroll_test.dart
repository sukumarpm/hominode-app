import 'package:admin_app/amenities_management_screen.dart';
import 'package:admin_app/services/admin_service.dart';
import 'package:admin_app/services/amenity_service.dart';
import 'package:admin_app/services/subscription_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hominode_entitlements/hominode_entitlements.dart';
import 'package:table_calendar/table_calendar.dart';

class _Admin implements AdminService {
  @override
  String requireCurrentCommunityId() => 'test-community';

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      super.noSuchMethod(invocation);
}

class _Subscription implements SubscriptionService {
  @override
  Future<HominodeEntitlement?> getEntitlement(String communityId) async =>
      HominodeEntitlement(
        communityId: communityId,
        planId: 'premium',
        status: HominodeSubscriptionStatus.active,
        features: const {'facilityBooking': true},
        limits: const {},
      );

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      super.noSuchMethod(invocation);
}

class _Amenities implements AmenityService {
  @override
  Stream<List<AmenityModel>> getAmenities() => Stream.value(<AmenityModel>[]);

  @override
  Future<Map<DateTime, List<AmenityBookingModel>>> getBookingsGroupedByDate({
    required DateTime startDate,
    required DateTime endDate,
  }) async {
    final now = DateTime.now();
    final day = DateTime(now.year, now.month, now.day);
    return {
      day: List.generate(
        12,
        (i) => AmenityBookingModel(
          id: 'booking-$i',
          amenityId: 'court',
          amenityName: 'Badminton Court',
          buildingId: 'building',
          buildingName: 'Tower',
          userId: 'user-$i',
          residentId: 'resident-$i',
          residentName: 'Resident $i',
          flatId: 'flat-$i',
          flatLabel: 'A$i',
          phone: '',
          bookingDate: '${day.year}-${day.month.toString().padLeft(2, '0')}-${day.day.toString().padLeft(2, '0')}',
          bookingDateTimestamp: day,
          timeSlot: '6:00 AM - 7:00 AM',
          startTime: '06:00',
          endTime: '07:00',
          status: 'confirmed',
          amount: 0,
          adminId: 'admin',
        ),
      ),
    };
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      super.noSuchMethod(invocation);
}

void main() {
  testWidgets('mobile booking calendar and final resident share one scroll',
      (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      ScreenUtilInit(
        designSize: const Size(390, 844),
        builder: (_, _) => MaterialApp(
          home: AmenitiesManagementScreen(
            amenityService: _Amenities(),
            adminService: _Admin(),
            subscriptionService: _Subscription(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('Bookings'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    final scroll = find.byKey(const ValueKey('amenity-bookings-page-scroll'));
    final calendar = find.byType(TableCalendar<AmenityBookingModel>);
    expect(scroll, findsOneWidget);
    expect(calendar, findsOneWidget);
    final before = tester.getTopLeft(calendar).dy;

    // A vertical drag starting on the calendar moves the entire page.
    await tester.drag(calendar, const Offset(0, -300));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(calendar).dy, lessThan(before));
    expect(find.text('Amenities Management'), findsOneWidget);
    expect(tester.takeException(), isNull);

    // The last resident can use the full viewport, not a tiny list below it.
    final last = find.text('Resident 11');
    await tester.ensureVisible(last);
    await tester.pumpAndSettle();
    expect(last.hitTestable(), findsOneWidget);
    expect(tester.getBottomLeft(calendar).dy,
        lessThan(tester.getTopLeft(last).dy));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
}
