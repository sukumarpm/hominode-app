// Firebase SDK test doubles only.
// ignore_for_file: subtype_of_sealed_class
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/material.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:resident_app/src/modals/booking_modal.dart';
import 'package:resident_app/src/models/amenity.dart';
import 'package:resident_app/src/services/booking_firestore_service.dart';
import 'localization_test_app.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:resident_app/src/services/facility_booking_info.dart';
import 'package:resident_app/src/widgets/resident_facility_booking_actions.dart';
import 'package:resident_app/src/widgets/calendar_grid.dart';
import 'package:resident_app/src/widgets/facility_payment_card.dart';
import 'package:resident_app/src/widgets/direct_upi_payment_card.dart';

class _Db extends Fake implements FirebaseFirestore {
  _Db(this.booking);
  final Map<String, dynamic> booking;
  @override
  CollectionReference<Map<String, dynamic>> collection(String path) =>
      _Collection(this);
}

class _Collection extends Fake
    implements CollectionReference<Map<String, dynamic>> {
  _Collection(this.db);
  final _Db db;
  @override
  DocumentReference<Map<String, dynamic>> doc([String? id]) => _Doc(db);
}

class _Doc extends Fake implements DocumentReference<Map<String, dynamic>> {
  _Doc(this.db);
  final _Db db;
  @override
  Stream<DocumentSnapshot<Map<String, dynamic>>> snapshots({
    bool includeMetadataChanges = false,
    ListenSource source = ListenSource.defaultSource,
  }) => Stream.value(_Snapshot(db.booking));
  @override
  Future<DocumentSnapshot<Map<String, dynamic>>> get([
    GetOptions? options,
  ]) async => _Snapshot({
    'communityId': 'C',
    'timeSlots': ['10:00 AM - 11:00 AM'],
  });
}

class _Snapshot extends Fake implements DocumentSnapshot<Map<String, dynamic>> {
  _Snapshot(this.value);
  final Map<String, dynamic> value;
  @override
  Map<String, dynamic> data() => value;
}

Map<String, dynamic> booking() => {
  'userId': 'resident',
  'communityId': 'C',
  'amenityId': 'pool',
  'amountMinor': 25000,
  'status': 'pending',
  'paymentStatus': 'awaiting_payment',
  'bookingTimeZone': 'Asia/Manila',
  'bookingStartAt': Timestamp.fromDate(
    DateTime.now().add(const Duration(days: 1)),
  ),
  'reservationExpiresAt': Timestamp.fromDate(
    DateTime.now().add(const Duration(minutes: 30)),
  ),
};

class _BookingService extends Fake implements BookingFirestoreService {
  _BookingService(this.free);
  final bool free;
  int creates = 0;
  @override
  Stream<AmenityModel?> streamAmenityDetails(String id) => Stream.value(
    AmenityModel(
      id: id,
      communityId: 'C',
      name: 'Pool',
      type: 'pool',
      isFree: free,
      pricePerDay: free ? 0 : 250,
      timeSlots: ['Evening'],
      isAvailable: true,
    ),
  );
  @override
  Future<Set<DateTime>> getFullyBookedDates({
    required String amenityId,
    required DateTime startDate,
    required DateTime endDate,
    int numberOfPeople = 1,
  }) async => {};
  @override
  Future<Map<String, Map<String, dynamic>>> getSlotAvailabilityForDate({
    required String amenityId,
    required DateTime date,
    int numberOfPeople = 1,
  }) async => {
    'Evening': {
      'availabilityVerified': true,
      'available': true,
      'totalCapacity': 1,
      'remainingSpots': 1,
    },
  };
  @override
  Future<BookingResult> createBooking({
    required String amenityId,
    required String amenityName,
    required DateTime date,
    required String timeSlot,
    String bookingType = 'daily',
    int numberOfPeople = 1,
    List<String>? familyMembers,
  }) async {
    creates++;
    return BookingResult.success(bookingId: 'b');
  }
}

void main() {
  setUpAll(initializeTestLocalization);
  testWidgets(
    'facility UPI preparation and reporting use booking identity and trusted amount',
    (tester) async {
      final calls = <String>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: FacilityPaymentCard(
              bookingId: 'booking',
              canPay: true,
              invoke: (name, data) async {
                calls.add(name);
                expect(data['bookingId'], 'booking');
                expect(data.containsKey('billId'), false);
                if (name == 'prepareFacilityPayment')
                  return {
                    'communityId': 'C',
                    'amountMinor': 25000,
                    'vpa': 'community@upi',
                    'payeeName': 'Community',
                    'paymentUri':
                        'upi://pay?pa=community%40upi&am=250.00&tr=F-STABLE',
                  };
                expect(data['transactionReference'], 'UTR-123');
                return {'paymentStatus': 'payment_reported'};
              },
            ),
          ),
        ),
      );
      final card = tester.widget<DirectUpiPaymentCard>(
        find.byType(DirectUpiPaymentCard),
      );
      final prepared = await card.preparePayment!('booking', null, false);
      expect(prepared.amount, 250);
      expect(prepared.paymentUri.queryParameters['tr'], 'F-STABLE');
      await tester.tap(find.text('I Have Paid — Report payment'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'UTR-123');
      await tester.tap(find.widgetWithText(FilledButton, 'Report payment'));
      await tester.pumpAndSettle();
      expect(calls, ['prepareFacilityPayment', 'reportFacilityPayment']);
      expect(find.text('Report completed facility payment'), findsNothing);
      expect(
        find.textContaining('Community Admin verification is required'),
        findsOneWidget,
      );
    },
  );
  testWidgets(
    'paid creation requires policy review while free creation stays immediate',
    (tester) async {
      tester.view.physicalSize = const Size(390, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      for (final free in [false, true]) {
        final service = _BookingService(free);
        await tester.pumpWidget(
          withEnglishLocalization(
            (context) => ScreenUtilInit(
              designSize: const Size(500, 844),
              builder: (context, child) => localizedMaterialApp(
                context,
                home: Scaffold(
                  body: BookingModal(
                    key: UniqueKey(),
                    bookingService: service,
                    amenity: Amenity(
                      id: 'pool',
                      communityId: 'C',
                      name: 'Pool',
                      price: '250',
                      isAvailable: true,
                      iconName: 'pool',
                      backgroundColor: '#fff',
                      iconColor: '#000',
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.text('Evening').last);
        await tester.tap(find.text('Evening').last);
        await tester.pumpAndSettle();
        final confirm = find.byType(ElevatedButton).last;
        await tester.ensureVisible(confirm);
        await tester.tap(confirm);
        // The booking form intentionally animates its submitting indicator while
        // the paid-policy dialog waits for the resident's decision.
        await tester.pump(const Duration(milliseconds: 300));
        if (!free) {
          expect(service.creates, 0);
          expect(find.textContaining('non-refundable'), findsOneWidget);
          expect(
            find.textContaining('Community Admin must verify'),
            findsOneWidget,
          );
          await tester.tap(find.text('Reserve awaiting payment'));
          await tester.pumpAndSettle();
        }
        expect(service.creates, 1);
        await tester.pumpWidget(const SizedBox());
        await tester.pumpAndSettle();
      }
    },
  );

  test(
    'same-day slot starts use community timezone for free and legacy bookings',
    () {
      final b = {
        'status': 'confirmed',
        'paymentStatus': 'paid',
        'bookingDateKey': '2030-01-15',
        'timeSlot': '10:00 AM - 11:00 AM',
      };
      expect(
        residentBookingStart(b, 'Asia/Manila'),
        DateTime.utc(2030, 1, 15, 2),
      );
      expect(
        residentBookingStart({...b, 'timeSlot': 'Morning'}, 'Asia/Manila'),
        DateTime.utc(2030, 1, 14, 16),
      );
      expect(residentBookingStart(b, 'invalid'), isNull);
    },
  );
  test(
    'refund activity preserves gross, signed net and rejects inconsistent totals',
    () {
      final r = {
        'id': 'r',
        'billId': 'b',
        'amountMinor': 5000,
        'payoutMethod': 'cash',
        'payoutAtMs': 1,
      };
      final v = {
        'grossReceivedMinor': 0,
        'facilityRefundsMinor': 5000,
        'netCollectionsMinor': -5000,
        'refunds': [r],
      };
      expect(facilityRefundActivity(v)?['netCollectionsMinor'], -5000);
      expect(statementFacilityRefunds(v, [r]), hasLength(1));
      expect(facilityMoney(-5000), '-₹50.00');
      expect(
        () => facilityRefundActivity({...v, 'netCollectionsMinor': 0}),
        throwsFormatException,
      );
      expect(() => facilityRefundRows([r, r]), throwsFormatException);
    },
  );
  test('cancellation request display does not replace stored financial status', () {
    final b = {...booking(), 'status': 'confirmed', 'paymentStatus': 'paid',
      'cancellationStatus': 'requested'};
    expect(facilityStatus(facilityBookingStatus(b)), 'Cancellation requested');
    expect(b['status'], 'confirmed');
    expect(b['paymentStatus'], 'paid');
    expect(facilityBookingStatus({...b, 'status': 'cancelled'}), 'cancelled');
    expect(facilityBookingStatus({...b, 'cancellationStatus': null}), 'confirmed');
  });
  testWidgets('pending cancellation shows Admin review and disables modifications', (tester) async {
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: ResidentFacilityBookingActions(
      bookingId: 'b', uid: 'resident',
      firestore: _Db({...booking(), 'status': 'confirmed', 'paymentStatus': 'paid',
        'cancellationStatus': 'requested'}),
    ))));
    await tester.pumpAndSettle();
    expect(find.textContaining('Booking: Cancellation requested'), findsOneWidget);
    expect(find.textContaining('Payment: Payment verified'), findsOneWidget);
    expect(find.text('Awaiting Community Admin confirmation.'), findsOneWidget);
    expect(find.text('Cancel Booking'), findsNothing);
    expect(find.text('Reschedule'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('verified payment takes precedence over historical report status', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ResidentFacilityBookingActions(
            bookingId: 'b',
            uid: 'resident',
            firestore: _Db({
              ...booking(),
              'status': 'confirmed',
              'paymentStatus': 'paid',
              'paymentMethod': 'upi',
              'paymentReport': {
                'status': 'reported',
                'transactionReference': 'bank-reference',
              },
            }),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('Payment: Payment verified'), findsOneWidget);
    expect(find.textContaining('awaiting verification'), findsNothing);
    expect(find.text('Payment method: UPI'), findsOneWidget);
    expect(find.text('Reported transaction reference: bank-reference'), findsOneWidget);
    expect(find.byType(FacilityPaymentCard), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('shows payment statuses and trusted cancellation errors', (
    tester,
  ) async {
    final calls = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ResidentFacilityBookingActions(
            bookingId: 'b',
            uid: 'resident',
            firestore: _Db(booking()),
            invoke: (name, payload) async {
              calls.add(name);
              expect(payload, {'bookingId': 'b', 'reason': 'Unable to attend'});
              throw FirebaseFunctionsException(
                code: 'failed-precondition',
                message: 'Reservation expired.',
              );
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('Awaiting payment'), findsOneWidget);
    expect(find.textContaining('₹250.00'), findsOneWidget);
    await tester.tap(find.text('Cancel Booking'));
    await tester.pumpAndSettle();
    expect(find.textContaining('non-refundable'), findsNothing);
    await tester.tap(find.text('Confirm cancellation'));
    await tester.pumpAndSettle();
    expect(find.text('Please enter a cancellation reason.'), findsOneWidget);
    expect(find.textContaining('FormatException'), findsNothing);
    expect(calls, isEmpty);
    await tester.enterText(find.byType(TextField), '   ');
    await tester.tap(find.text('Confirm cancellation'));
    await tester.pumpAndSettle();
    expect(find.text('Please enter a cancellation reason.'), findsOneWidget);
    expect(calls, isEmpty);
    await tester.enterText(find.byType(TextField), 'Unable to attend');
    await tester.tap(find.text('Confirm cancellation'));
    await tester.pumpAndSettle();
    expect(calls, ['cancelAmenityBooking']);
    expect(find.text('Reservation expired.'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets(
    'rescheduling loads original group availability and requires explicit confirmation',
    (tester) async {
      Map<String, dynamic>? sent;
      final calls = <String>[];
      bool failAvailability = true;
      await tester.pumpWidget(
        ScreenUtilInit(
          designSize: const Size(800, 600),
          builder: (_, child) => MaterialApp(
            home: Scaffold(
              body: ResidentFacilityBookingActions(
                bookingId: 'b',
                uid: 'resident',
                firestore: _Db({
                  ...booking(),
                  'status': 'confirmed',
                  'paymentStatus': 'paid',
                  'bookingDateKey': '2030-01-15',
                  'timeSlot': '9:00 AM - 10:00 AM',
                  'numberOfPeople': 3,
                }),
                invoke: (name, payload) async {
                  calls.add(name);
                  if (name == 'getAmenityAvailability') {
                    expect(payload['numberOfPeople'], 3);
                    if (failAvailability) {
                      failAvailability = false;
                      throw FirebaseFunctionsException(
                        code: 'unavailable',
                        message: 'UNAVAILABLE',
                      );
                    }
                    final key = DateTime.fromMillisecondsSinceEpoch(
                      payload['startDateMs'] as int,
                      isUtc: true,
                    ).toIso8601String().substring(0, 10);
                    return {
                      'dates': {
                        key: {
                          'slots': {
                            '10:00 AM - 11:00 AM': {'available': true},
                          },
                        },
                      },
                    };
                  }
                  sent = payload;
                },
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Reschedule'));
      await tester.pumpAndSettle();
      expect(calls, ['getAmenityAvailability']);
      final confirm = find.widgetWithText(FilledButton, 'Confirm Rescheduling');
      expect(tester.widget<FilledButton>(confirm).onPressed, isNull);
      expect(find.textContaining('10:00 AM - 11:00 AM · Not verified'), findsOneWidget);
      expect(find.textContaining('Unable to check slot availability'), findsOneWidget);
      final refresh = find.text('Refresh availability');
      await tester.ensureVisible(refresh);
      await tester.tap(refresh);
      await tester.pumpAndSettle();
      expect(find.textContaining('10:00 AM - 11:00 AM · Available'), findsOneWidget);
      expect(find.textContaining('Unable to check slot availability'), findsNothing);
      tester
          .widget<CalendarGrid>(find.byType(CalendarGrid))
          .onDateSelected(DateTime(2030, 1, 16));
      await tester.pumpAndSettle();
      final slot = find.textContaining('10:00 AM - 11:00 AM · Available');
      await tester.ensureVisible(slot);
      await tester.tap(slot);
      await tester.pumpAndSettle();
      expect(sent, isNull);
      expect(find.textContaining('Proposed: 16/01/2030'), findsOneWidget);
      await tester.tap(confirm);
      await tester.pumpAndSettle();
      expect(sent?.keys.toSet(), {
        'bookingId',
        'dateMs',
        'timezoneOffsetMinutes',
        'timeSlot',
      });
      expect(sent?['bookingId'], 'b');
      expect(sent?['timezoneOffsetMinutes'], 0);
      expect(find.byType(CalendarGrid), findsNothing);
      expect(find.text('Booking rescheduled successfully.'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    },
  );
  testWidgets('expired reservation prohibits all payment reporting', (tester) async {
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: ResidentFacilityBookingActions(
      bookingId: 'b', uid: 'resident',
      firestore: _Db({...booking(), 'status': 'pending', 'paymentStatus': 'awaiting_payment',
        'reservationExpiresAt': Timestamp.fromDate(DateTime.now().subtract(const Duration(minutes: 1)))}),
    ))));
    await tester.pumpAndSettle();
    expect(find.textContaining('Booking: Expired'), findsOneWidget);
    expect(find.text('Report previous payment'), findsNothing);
    expect(find.byType(FacilityPaymentCard), findsNothing);
    expect(find.byType(DirectUpiPaymentCard), findsNothing);
    expect(find.text('Reschedule'), findsNothing);
    expect(find.text('Cancel Booking'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('expired booking with late report preserves independent payment status', (tester) async {
    final b = {...booking(), 'status': 'expired', 'paymentStatus': 'awaiting_payment',
      'paymentReport': {'status': 'reported', 'transactionReference': 'late-reference'}};
    expect(facilityPaymentStatus(b, expired: true), 'report_expired');
    expect(facilityPaymentStatus({...b, 'paymentStatus': 'paid'}, expired: true), 'paid');
    expect(facilityPaymentStatus({...b, 'paymentStatus': 'report_rejected'}, expired: true), 'report_rejected');
    expect(facilityPaymentStatus({...b, 'paymentReport': null}, expired: true), 'payment_not_reported');
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: ResidentFacilityBookingActions(
      bookingId: 'b', uid: 'resident', firestore: _Db(b),
    ))));
    await tester.pumpAndSettle();
    expect(find.textContaining('Booking: Expired'), findsOneWidget);
    expect(find.textContaining('Payment: Reported — not verified before expiry'), findsOneWidget);
    expect(find.textContaining('Payment: Expired'), findsNothing);
    expect(find.text('Reported transaction reference: late-reference'), findsOneWidget);
    expect(find.byType(FacilityPaymentCard), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('expired and foreign bookings have no modification controls', (
    tester,
  ) async {
    for (final b in [
      booking()
        ..['reservationExpiresAt'] = Timestamp.fromDate(
          DateTime.now().subtract(const Duration(minutes: 1)),
        ),
      booking()..['userId'] = 'other',
    ]) {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ResidentFacilityBookingActions(
              key: UniqueKey(),
              bookingId: 'b',
              uid: 'resident',
              firestore: _Db(b),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Reschedule'), findsNothing);
      expect(find.text('Cancel Booking'), findsNothing);
    }
    await tester.pumpWidget(const SizedBox());
  });
}
