import 'dart:async';
import 'package:flutter/material.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';
import '../services/facility_booking_info.dart';
import 'resident_booking_reschedule_sheet.dart';

class ResidentFacilityBookingActions extends StatefulWidget {
  const ResidentFacilityBookingActions({
    super.key,
    required this.bookingId,
    this.firestore,
    this.invoke,
    this.uid,
    this.onCompleted,
    this.builder,
  });
  final void Function(String message)? onCompleted;
  final Widget Function(BuildContext, Map<String, dynamic>, Widget)? builder;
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
    try {
      if (move) {
        final amenity = await db
            .collection('amenities')
            .doc(b['amenityId'] as String)
            .get();
        if (amenity.data()?['communityId'] != b['communityId']) {
          throw StateError('Facility unavailable.');
        }
        if (!mounted) return;
        final saved = await showModalBottomSheet<bool>(
          context: context,
          isScrollControlled: true,
          useSafeArea: true,
          builder: (context) => ResidentBookingRescheduleSheet(
            bookingId: widget.bookingId,
            booking: {
              ...b,
              'bookingTimeZone': b['bookingTimeZone'] ?? communityZone,
            },
            amenity: amenity.data()!,
            invoke: call,
          ),
        );
        if (saved != true) return;
      } else {
        final paid =
            b['paymentStatus'] == 'paid' ||
            b['facilityTransactionId'] != null ||
            (b['paymentStatus'] == null && (b['price'] as num? ?? 0) > 0);
        bool processing = false;
        String failure = '';
        final approved = await showDialog<bool>(
          barrierDismissible: false,
          context: context,
          builder: (context) => StatefulBuilder(
            builder: (context, update) => PopScope(
              canPop: !processing,
              child: AlertDialog(
                title: const Text('Cancel booking'),
                content: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (processing) const LinearProgressIndicator(),
                    if (processing) const Text('Cancelling booking…'),
                    if (failure.isNotEmpty)
                      Text(failure, style: const TextStyle(color: Colors.red)),
                    Text(
                      paid
                          ? 'Cancel this booking? Payments are non-refundable by default. No automatic refund or credit is issued.'
                          : 'Cancel this booking and release the reservation?',
                    ),
                  ],
                ),
                actions: [
                  TextButton(
                    onPressed: processing
                        ? null
                        : () => Navigator.pop(context, false),
                    child: const Text('Back'),
                  ),
                  FilledButton(
                    onPressed: processing
                        ? null
                        : () async {
                            update(() => processing = true);
                            try {
                              await call('cancelAmenityBooking', {
                                'bookingId': widget.bookingId,
                              });
                              if (context.mounted) Navigator.pop(context, true);
                            } catch (e) {
                              if (context.mounted)
                                update(() {
                                  processing = false;
                                  failure = e is FirebaseFunctionsException
                                      ? e.message ?? e.code
                                      : e.toString();
                                });
                            }
                          },
                    child: Text(
                      processing ? 'Cancelling…' : 'Confirm cancellation',
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
        if (approved != true) return;
      }
      if (!mounted) return;
      final message = move
          ? 'Booking rescheduled successfully.'
          : 'Booking cancelled successfully.';
      setState(() => error = '');
      if (widget.onCompleted != null) {
        widget.onCompleted!(message);
      } else {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(message)));
      }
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
      Widget body(num? refunded) {
        final content = Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '${(b['amountMinor'] as num? ?? (b['price'] as num? ?? 0) * 100) == 0 ? 'Free booking' : 'Paid booking'} · Booking: ${expired ? 'expired' : b['status']} · Payment: ${expired ? 'expired' : b['paymentStatus'] ?? 'Legacy / not recorded'}',
            ),
            if (expiry != null)
              Text(
                'Reservation expiry: ${expiry.toLocal()} (device local time)',
              ),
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
        return widget.builder?.call(context, b, content) ?? content;
      }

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
