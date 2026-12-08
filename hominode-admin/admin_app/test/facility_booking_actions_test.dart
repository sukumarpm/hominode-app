import 'package:admin_app/widgets/facility_booking_actions.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
    'reported hold remains verifiable after payment deadline and Admin can reject',
    (tester) async {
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
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: FacilityBookingActions(
              bookingId: 'reported',
              firestore: db,
              invoke: (name, data) async {
                called = name;
                sent = data;
                await ref.update({
                  'status': 'cancelled',
                  'paymentStatus': 'report_rejected',
                });
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Verify payment'), findsOneWidget);
      await tester.tap(
        find.text('Reject payment report and release reservation'),
      );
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
  testWidgets('cancellation with external refund submits one atomic contract', (
    tester,
  ) async {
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
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: FacilityBookingActions(
            bookingId: 'paid',
            firestore: db,
            invoke: (name, data) async {
              called = name;
              sent = data;
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Confirm cancellation with exceptional refund'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).at(0), '50');
    await tester.enterText(find.byType(TextField).at(2), 'voucher');
    await tester.enterText(
      find.byType(TextField).at(3),
      'Exceptional decision',
    );
    await tester.ensureVisible(find.byType(CheckboxListTile));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(CheckboxListTile));
    await tester.tap(find.text('Confirm'));
    await tester.pumpAndSettle();
    expect(called, 'confirmFacilityCancellation');
    expect(sent?['bookingId'], 'paid');
    expect(sent?['refund']['amountMinor'], 5000);
    expect(sent?['refund']['communityFundsConfirmed'], true);
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets(
    'verifies managed payment and records only attested community-funded refund',
    (tester) async {
      tester.view.physicalSize = const Size(1200, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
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
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: FacilityBookingActions(
              bookingId: 'b',
              firestore: db,
              invoke: (name, data) async {
                calls.add(name);
                payload = data;
                if (name == 'verifyFacilityPayment')
                  await ref.update({
                    'status': 'confirmed',
                    'paymentStatus': 'paid',
                    'facilityTransactionId': 'tx',
                  });
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('Awaiting payment'), findsOneWidget);
      await tester.tap(find.text('Verify payment'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Confirm'));
      await tester.pumpAndSettle();
      expect(calls, isEmpty);
      await tester.ensureVisible(find.byType(CheckboxListTile));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(CheckboxListTile));
      await tester.tap(find.text('Confirm'));
      await tester.pumpAndSettle();
      expect(calls, ['verifyFacilityPayment']);
      expect(payload?['amountMinor'], 25000);
      expect(payload?['paymentReceived'], true);
      await tester.tap(find.text('Record exceptional refund'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).at(0), '50.00');
      await tester.enterText(find.byType(TextField).at(2), 'voucher-1');
      await tester.enterText(
        find.byType(TextField).at(3),
        'Exceptional decision',
      );
      await tester.ensureVisible(find.byType(CheckboxListTile));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(CheckboxListTile));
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
    },
  );
}
