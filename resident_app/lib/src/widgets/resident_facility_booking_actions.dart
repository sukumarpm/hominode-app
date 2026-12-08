import 'dart:async';
import 'package:flutter/material.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';
import '../services/facility_booking_info.dart';

class ResidentFacilityBookingActions extends StatefulWidget {
  const ResidentFacilityBookingActions({
    super.key,
    required this.bookingId,
    this.firestore,
    this.invoke,
    this.uid,
  });
  final String bookingId;
  final FirebaseFirestore? firestore;
  final String? uid;
  final Future<dynamic> Function(String, Map<String, dynamic>)? invoke;
  @override
  State<ResidentFacilityBookingActions> createState() =>
      _ResidentFacilityBookingActionsState();
}

class _ResidentFacilityBookingActionsState
    extends State<ResidentFacilityBookingActions> {
  FirebaseFirestore get db => widget.firestore ?? FirebaseFirestore.instance;
  late final stream = db
      .collection('bookings')
      .doc(widget.bookingId)
      .snapshots();
  Timer? timer;
  bool busy = false;
  String error = '';
  String? communityZone;
  String? zoneKey;
  String? refundKey;
  Stream<QuerySnapshot<Map<String, dynamic>>>? refunds;
  @override
  void initState() {
    super.initState();
    timer = Timer.periodic(const Duration(seconds: 15), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    timer?.cancel();
    super.dispose();
  }

  Future<dynamic> call(String name, Map<String, dynamic> data) =>
      widget.invoke?.call(name, data) ??
      FirebaseFunctions.instanceFor(
        region: 'asia-southeast1',
      ).httpsCallable(name).call(data);
  Future<void> act(Map<String, dynamic> b, bool move) async {
    if (busy) return;
    setState(() => busy = true);
    DateTime? date;
    String? slot;
    List<String> slots = [];
    try {
      if (move) {
        final amenity = await db
            .collection('amenities')
            .doc(b['amenityId'] as String)
            .get();
        if (amenity.data()?['communityId'] != b['communityId']) {
          throw StateError('Facility unavailable.');
        }
        slots = (amenity.data()?['timeSlots'] as List? ?? [])
            .whereType<String>()
            .toList();
      }
      if (!mounted) return;
      final approved = await showDialog<bool>(
        context: context,
        builder: (context) => StatefulBuilder(
          builder: (context, update) => AlertDialog(
            title: Text(move ? 'Reschedule booking' : 'Cancel booking'),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    move
                        ? 'Same facility and total price only. The original payment deadline and package validity cannot be extended.'
                        : 'Payments are non-refundable by default. Cancellation does not automatically refund money or issue credit.',
                  ),
                  if (move) ...[
                    TextButton(
                      onPressed: () async {
                        final d = await showDatePicker(
                          context: context,
                          initialDate: DateTime.now(),
                          firstDate: DateTime.now().subtract(
                            const Duration(days: 1),
                          ),
                          lastDate: DateTime.now().add(
                            const Duration(days: 366),
                          ),
                        );
                        if (d != null) update(() => date = d);
                      },
                      child: Text(
                        date == null
                            ? 'Choose date (community calendar)'
                            : '${date!.year}-${date!.month}-${date!.day}',
                      ),
                    ),
                    DropdownButtonFormField<String>(
                      items: slots
                          .map(
                            (s) => DropdownMenuItem(value: s, child: Text(s)),
                          )
                          .toList(),
                      onChanged: (v) => update(() => slot = v),
                      decoration: const InputDecoration(labelText: 'Time slot'),
                    ),
                  ],
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('Back'),
              ),
              TextButton(
                onPressed: move && (date == null || slot == null)
                    ? null
                    : () => Navigator.pop(context, true),
                child: const Text('Confirm'),
              ),
            ],
          ),
        ),
      );
      if (approved != true) return;
      await call(move ? 'rescheduleAmenityBooking' : 'cancelAmenityBooking', {
        'bookingId': widget.bookingId,
        if (move) ...{
          'dateMs': DateTime.utc(
            date!.year,
            date!.month,
            date!.day,
          ).millisecondsSinceEpoch,
          'timezoneOffsetMinutes': 0,
          'timeSlot': slot,
        },
      });
      if (mounted) setState(() => error = '');
    } catch (e) {
      if (mounted) {
        setState(
          () => error = e is FirebaseFunctionsException
              ? e.message ?? e.code
              : e.toString(),
        );
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(
    BuildContext context,
  ) => StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
    stream: stream,
    builder: (context, snapshot) {
      if (snapshot.hasError) {
        return const Text('Unable to load booking details.');
      }
      final b = snapshot.data?.data();
      if (b == null) return const Text('Loading booking…');
      final expiry = (b['reservationExpiresAt'] as Timestamp?)?.toDate();
      final expired =
          b['paymentStatus'] == 'awaiting_payment' &&
          expiry != null &&
          !expiry.isAfter(DateTime.now());
      if (b['bookingTimeZone'] == null && zoneKey != b['communityId']) {
        zoneKey = b['communityId'] as String?;
        unawaited(
          db
              .collection('communities')
              .doc(zoneKey)
              .get()
              .then((doc) {
                if (mounted) {
                  setState(
                    () => communityZone = doc.data()?['timeZone'] as String?,
                  );
                }
              })
              .catchError((_) {}),
        );
      }
      final start = residentBookingStart(
        b,
        b['bookingTimeZone'] as String? ?? communityZone,
      );
      final eligible =
          (widget.uid ?? FirebaseAuth.instance.currentUser?.uid) ==
              b['userId'] &&
          !expired &&
          start != null &&
          start.isAfter(DateTime.now()) &&
          ['pending', 'approved', 'confirmed'].contains(b['status']);
      Widget body(num? refunded) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '${(b['amountMinor'] as num? ?? (b['price'] as num? ?? 0) * 100) == 0 ? 'Free booking' : 'Paid booking'} · Booking: ${expired ? 'expired' : b['status']} · Payment: ${expired ? 'expired' : b['paymentStatus'] ?? 'Legacy / not recorded'}',
          ),
          if (expiry != null)
            Text('Reservation expiry: ${expiry.toLocal()} (device local time)'),
          Text(
            'Booking amount: ${facilityMoney(b['amountMinor'] as num? ?? (b['price'] as num? ?? 0) * 100)} · Exceptional refunds: ${refunded == null ? 'Unavailable' : facilityMoney(refunded)}',
          ),
          if (b['facilityTransactionId'] != null)
            Text(
              'Verified receipt: ${b['facilityTransactionId']} · Method: ${b['paymentMethod'] ?? 'Not recorded'}',
            ),
          if (eligible)
            Wrap(
              children: [
                TextButton(
                  onPressed: busy ? null : () => act(b, false),
                  child: const Text('Cancel booking'),
                ),
                TextButton(
                  onPressed: busy ? null : () => act(b, true),
                  child: const Text('Reschedule'),
                ),
              ],
            ),
          if (error.isNotEmpty)
            Text(error, style: const TextStyle(color: Colors.red)),
        ],
      );
      if (b['facilityTransactionId'] == null) return body(0);
      final key = '${b['communityId']}/${b['facilityTransactionId']}';
      if (refundKey != key) {
        refundKey = key;
        refunds = db
            .collection('facilityRefundTransactions')
            .where('communityId', isEqualTo: b['communityId'])
            .where('residentId', isEqualTo: b['userId'])
            .snapshots();
      }
      return StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
        stream: refunds,
        builder: (context, s) {
          if (!s.hasData || s.hasError) return body(null);
          int total = 0;
          for (final doc in s.data!.docs) {
            final d = doc.data();
            if (d['transactionId'] == b['facilityTransactionId']) {
              final amount = d['amountMinor'];
              if (amount is! int || amount < 0) return body(null);
              total += amount;
            }
          }
          return body(total);
        },
      );
    },
  );
}
