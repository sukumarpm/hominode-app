import 'package:admin_app/widgets/facility_booking_actions.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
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
      expect(find.textContaining('awaiting_payment'), findsOneWidget);
      await tester.tap(find.text('Verify payment'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Confirm'));
      await tester.pumpAndSettle();
      expect(calls, isEmpty);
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
      await tester.tap(find.byType(CheckboxListTile));
      await tester.tap(find.text('Confirm'));
      await tester.pumpAndSettle();
      expect(calls.last, 'recordFacilityRefund');
      expect(payload?['fundingSource'], 'community');
      expect(payload?['communityFundsConfirmed'], true);
      expect(payload?['payoutCompleted'], true);
      expect(payload?['amountMinor'], 5000);
      await tester.tap(find.text('Cancel booking'));await tester.pumpAndSettle();await tester.tap(find.text('Confirm'));await tester.pumpAndSettle();expect(calls.last,'cancelAdminAmenityBooking');
    },
  );
}
