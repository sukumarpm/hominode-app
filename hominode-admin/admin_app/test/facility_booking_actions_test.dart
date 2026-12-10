import 'package:admin_app/services/facility_finance.dart';
import 'package:admin_app/widgets/facility_booking_actions.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void bigScreen(WidgetTester tester) {
  tester.view.physicalSize = const Size(1200, 2400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Future<void> pumpActions(
  WidgetTester tester,
  FakeFirebaseFirestore db,
  String id, {
  Future<dynamic> Function(String, Map<String, dynamic>)? invoke,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: FacilityBookingActions(
            bookingId: id,
            firestore: db,
            invoke: invoke,
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

/// Picks "today, current time" through the real pickers.
Future<void> pickReceiptTime(WidgetTester tester) async {
  await tester.tap(find.text('Select date & time'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('OK'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('OK'));
  await tester.pumpAndSettle();
}

Future<void> tickConfirmation(WidgetTester tester) async {
  await tester.ensureVisible(find.byType(CheckboxListTile));
  await tester.pumpAndSettle();
  await tester.tap(find.byType(CheckboxListTile));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
    'reported hold remains verifiable after payment deadline and Admin can reject',
    (tester) async {
      bigScreen(tester);
      final db = FakeFirebaseFirestore();
      final ref = db.collection('bookings').doc('reported');
      await ref.set({
        'facilityFinancialVersion': 1,
        'status': 'pending',
        'paymentStatus': 'payment_reported',
        'amountMinor': 25000,
        'communityId': 'C',
        'reservationExpiresAt': Timestamp.fromDate(
          DateTime.now().subtract(const Duration(minutes: 1)),
        ),
        'bookingStartAt': Timestamp.fromDate(
          DateTime.now().add(const Duration(hours: 1)),
        ),
        'paymentReport': {
          'status': 'reported',
          'transactionReference': 'UTR-123',
        },
      });
      String? called;
      Map<String, dynamic>? sent;
      await pumpActions(
        tester,
        db,
        'reported',
        invoke: (name, data) async {
          called = name;
          sent = data;
          await ref.update({
            'status': 'cancelled',
            'paymentStatus': 'report_rejected',
          });
        },
      );
      expect(find.text('Verify payment'), findsOneWidget);
      await tester.tap(find.text('Reject report'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'Not received');
      await tester.tap(find.text('Confirm'));
      await tester.pumpAndSettle();
      expect(called, 'rejectFacilityPaymentReport');
      expect(sent, {'bookingId': 'reported', 'reason': 'Not received'});
      expect(find.textContaining('Payment report rejected'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'verify, cancel and reject use a two-column grid with a full-width final action',
    (tester) async {
      bigScreen(tester);
      final db = FakeFirebaseFirestore();
      await db.collection('bookings').doc('grid').set({
        'facilityFinancialVersion': 1,
        'status': 'pending',
        'paymentStatus': 'payment_reported',
        'amountMinor': 25000,
        'communityId': 'C',
        'bookingStartAt': Timestamp.fromDate(
          DateTime.now().add(const Duration(hours: 2)),
        ),
        'paymentReport': {
          'status': 'reported',
          'paymentMethod': 'upi',
          'transactionReference': 'UTR-1',
        },
      });
      await pumpActions(tester, db, 'grid');
      final verify = tester.getRect(
        find.widgetWithText(ElevatedButton, 'Verify payment'),
      );
      final cancel = tester.getRect(
        find.widgetWithText(OutlinedButton, 'Cancel booking'),
      );
      final reject = tester.getRect(
        find.widgetWithText(OutlinedButton, 'Reject report'),
      );
      expect(verify.width, cancel.width);
      expect(verify.height, 44);
      expect(cancel.top, verify.top);
      expect(reject.top, greaterThan(verify.bottom));
      expect(reject.left, verify.left);
      expect(reject.right, cancel.right);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'reported payment verification is confirmation-only and keeps receipt time explicit',
    (tester) async {
      bigScreen(tester);
      final db = FakeFirebaseFirestore();
      final reportedAt = DateTime.now()
          .subtract(const Duration(hours: 1))
          .millisecondsSinceEpoch;
      await db.collection('bookings').doc('r').set({
        'facilityFinancialVersion': 1,
        'status': 'pending',
        'paymentStatus': 'payment_reported',
        'amountMinor': 25000,
        'communityId': 'C',
        'bookingStartAt': Timestamp.fromDate(
          DateTime.now().add(const Duration(hours: 2)),
        ),
        'paymentReport': {
          'status': 'reported',
          'paymentMethod': 'upi',
          'transactionReference': 'UTR-777',
          'reportedAtMs': reportedAt,
        },
      });
      final calls = <String>[];
      Map<String, dynamic>? payload;
      final before = DateTime.now().millisecondsSinceEpoch;
      await pumpActions(
        tester,
        db,
        'r',
        invoke: (name, data) async {
          calls.add(name);
          payload = data;
        },
      );
      await tester.tap(find.text('Verify payment'));
      await tester.pumpAndSettle();
      expect(find.byType(TextField), findsNothing);
      expect(find.byType(DropdownButtonFormField<String>), findsNothing);
      expect(find.text('UTR-777'), findsWidgets);
      expect(find.text('₹250.00'), findsWidgets);
      expect(find.textContaining('recorded automatically'), findsOneWidget);
      await tester.tap(find.text('Confirm'));
      await tester.pumpAndSettle();
      expect(calls, isEmpty, reason: 'attestation is required');
      await tickConfirmation(tester);
      await tester.tap(find.text('Confirm'));
      await tester.pumpAndSettle();
      expect(calls, isEmpty, reason: 'receipt time is never fabricated');
      expect(find.textContaining('Select when the payment'), findsOneWidget);
      await pickReceiptTime(tester);
      await tester.tap(find.text('Confirm'));
      await tester.pumpAndSettle();
      expect(calls, ['verifyFacilityPayment']);
      expect(payload?['amountMinor'], 25000);
      expect(payload?['paymentMethod'], 'upi');
      expect(payload?['paymentReference'], 'UTR-777');
      expect(payload?['paymentReceived'], true);
      final received = payload?['receivedAtMs'] as int;
      expect(received, greaterThanOrEqualTo(before - 60000));
      expect(received, lessThanOrEqualTo(DateTime.now().millisecondsSinceEpoch));
      expect(received, isNot(reportedAt));
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('cancellation with external refund submits one atomic contract', (
    tester,
  ) async {
    bigScreen(tester);
    final db = FakeFirebaseFirestore();
    await db.collection('bookings').doc('paid').set({
      'facilityFinancialVersion': 1,
      'status': 'confirmed',
      'paymentStatus': 'paid',
      'amountMinor': 25000,
      'communityId': 'C',
      'facilityTransactionId': 'tx',
    });
    String? called;
    Map<String, dynamic>? sent;
    await pumpActions(
      tester,
      db,
      'paid',
      invoke: (name, data) async {
        called = name;
        sent = data;
      },
    );
    await tester.tap(find.text('Cancel + refund'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).at(0), '50');
    await tester.enterText(find.byType(TextField).at(1), 'voucher');
    await tester.enterText(find.byType(TextField).at(2), 'Exceptional decision');
    await pickReceiptTime(tester);
    await tickConfirmation(tester);
    await tester.tap(find.text('Confirm'));
    await tester.pumpAndSettle();
    expect(called, 'confirmFacilityCancellation');
    expect(sent?['bookingId'], 'paid');
    expect(sent?['refund']['amountMinor'], 5000);
    expect(sent?['refund']['communityFundsConfirmed'], true);
    expect(sent?['refund']['payoutAtMs'], isA<int>());
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'verifies managed payment and records only attested community-funded refund',
    (tester) async {
      bigScreen(tester);
      final db = FakeFirebaseFirestore();
      final ref = db.collection('bookings').doc('b');
      await ref.set({
        'facilityFinancialVersion': 1,
        'status': 'pending',
        'paymentStatus': 'awaiting_payment',
        'amountMinor': 25000,
        'communityId': 'C',
        'reservationExpiresAt': Timestamp.fromDate(
          DateTime.now().add(const Duration(minutes: 30)),
        ),
      });
      final calls = <String>[];
      Map<String, dynamic>? payload;
      await pumpActions(
        tester,
        db,
        'b',
        invoke: (name, data) async {
          calls.add(name);
          payload = data;
          if (name == 'verifyFacilityPayment') {
            await ref.update({
              'status': 'confirmed',
              'paymentStatus': 'paid',
              'facilityTransactionId': 'tx',
            });
          }
        },
      );
      expect(find.textContaining('Awaiting payment'), findsOneWidget);
      await tester.tap(find.text('Verify payment'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Confirm'));
      await tester.pumpAndSettle();
      expect(calls, isEmpty);
      await pickReceiptTime(tester);
      await tickConfirmation(tester);
      await tester.tap(find.text('Confirm'));
      await tester.pumpAndSettle();
      expect(calls, ['verifyFacilityPayment']);
      expect(payload?['amountMinor'], 25000);
      expect(payload?['paymentReceived'], true);
      await tester.tap(find.text('Record refund'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).at(0), '50.00');
      await tester.enterText(find.byType(TextField).at(1), 'voucher-1');
      await tester.enterText(find.byType(TextField).at(2), 'Exceptional decision');
      await pickReceiptTime(tester);
      await tickConfirmation(tester);
      await tester.tap(find.text('Confirm'));
      await tester.pumpAndSettle();
      expect(calls.last, 'recordFacilityRefund');
      expect(payload?['fundingSource'], 'community');
      expect(payload?['communityFundsConfirmed'], true);
      expect(payload?['payoutCompleted'], true);
      expect(payload?['amountMinor'], 5000);
      await tester.tap(find.text('Cancel booking'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Confirm'));
      await tester.pumpAndSettle();
      expect(calls.last, 'confirmFacilityCancellation');
      await tester.pumpWidget(const SizedBox());
    },
  );

  test('expired reservation keeps payment evidence status independent', () {
    final b = <String, dynamic>{'status': 'expired', 'paymentStatus': 'awaiting_payment',
      'paymentReport': {'status': 'reported'}};
    expect(facilityPaymentStatus(b, expired: true), 'payment_reported');
    expect(facilityPaymentStatus({...b, 'paymentStatus': 'paid'}, expired: true), 'paid');
    expect(facilityPaymentStatus({...b, 'paymentStatus': 'report_rejected'}, expired: true), 'report_rejected');
    expect(facilityPaymentStatus({...b, 'paymentReport': null}, expired: true), 'payment_not_reported');
  });
  test('effective expiration respects terminal status and reported payment hold', () {
    final now = DateTime.utc(2030, 1, 1);
    final b = <String, dynamic>{'status': 'pending', 'paymentStatus': 'awaiting_payment',
      'reservationExpiresAt': Timestamp.fromDate(now)};
    expect(facilityReservationExpired(b, now), isTrue);
    expect(facilityReservationExpired({...b, 'status': 'cancelled'}, now), isFalse);
    expect(facilityReservationExpired({...b, 'status': 'expired', 'paymentStatus': 'paid'}, now), isTrue);
    expect(facilityReservationExpired({...b, 'paymentStatus': 'payment_reported',
      'bookingStartAt': Timestamp.fromDate(now.add(const Duration(hours: 1)))}, now), isFalse);
  });
  test('booking date, time slot and plural helpers use fixed formats', () {
    expect(facilityBookingDate('2026-12-09'), '09/12/2026');
    expect(facilityBookingDate('bad'), '');
    expect(facilityTimeSlot('6:00 AM - 7:00 AM'), '6:00 AM – 7:00 AM');
    expect(facilityTimeSlot('06:00 - 18:30'), '6:00 AM – 6:30 PM');
    expect(facilityTimeSlot('Morning batch'), 'Morning batch');
    expect(facilityPeople(1), '1 person');
    expect(facilityPeople(3), '3 people');
    expect(facilityPaymentMethod('bank_transfer'), 'Bank transfer');
  });
}
