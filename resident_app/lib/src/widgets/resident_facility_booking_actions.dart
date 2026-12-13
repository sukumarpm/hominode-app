import 'dart:async';
import 'facility_payment_card.dart';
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
    this.showAmount = true,
    this.detailsBuilder,
  });
  final void Function(String message)? onCompleted;
  final Widget Function(BuildContext, Map<String, dynamic>, Widget)? builder;
  final bool showAmount;
  final Widget Function(BuildContext, Map<String, dynamic>, Widget, Widget)? detailsBuilder;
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
    timer = Timer.periodic(const Duration(seconds: 1), (_) {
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
        final reason = TextEditingController();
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
                    TextField(
                      controller: reason,
                      decoration: const InputDecoration(
                        labelText: 'Cancellation reason',
                      ),
                    ),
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
                            if (reason.text.trim().isEmpty) {
                              update(() => failure = 'Please enter a cancellation reason.');
                              return;
                            }
                            update(() {
                              processing = true;
                              failure = '';
                            });
                            try {
                              await call('cancelAmenityBooking', {
                                'bookingId': widget.bookingId,
                                'reason': reason.text.trim(),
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
          : (b['paymentStatus'] == 'paid' || b['paymentReport'] != null
                ? 'Cancellation request sent to Community Admin.'
                : 'Booking cancelled successfully.');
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
      final expiry =
          ((b['paymentStatus'] == 'payment_reported'
                      ? b['bookingStartAt']
                      : b['reservationExpiresAt'])
                  as Timestamp?)
              ?.toDate();
      final expired = facilityReservationExpired(b);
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
          ['pending', 'approved', 'confirmed'].contains(b['status']) &&
          b['cancellationStatus'] != 'requested';
      Widget body(num? refunded) {
        final compact = widget.detailsBuilder != null;
        final amount = b['amountMinor'] as num? ?? (b['price'] as num? ?? 0) * 100;
        final payment = facilityPaymentStatus(b, expired: expired);
        final content = Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (!compact)
              Text(
              '${(b['amountMinor'] as num? ?? (b['price'] as num? ?? 0) * 100) == 0 ? 'Free booking' : 'Paid booking'} · Booking: ${facilityStatus(expired ? 'expired' : facilityBookingStatus(b))} · Payment: ${facilityStatus(facilityPaymentStatus(b, expired: expired))}',
            ),
            if (compact) ...[
              if (widget.showAmount && amount > 0)
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: const Color(0xFF0E4778),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text('Booking amount',
                        style: TextStyle(color: Colors.white)),
                      const SizedBox(height: 4),
                      Text(facilityMoney(amount).replaceFirst(RegExp(r'\.00$'), ''),
                        style: const TextStyle(color: Colors.white, fontSize: 24, fontWeight: FontWeight.bold)),
                    ],
                  ),
                ),
              const SizedBox(height: 12),
              Text('Payment status',
                style: Theme.of(context).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.bold)),
              const SizedBox(height: 4),
              Text(payment == 'payment_reported' && expired
                ? 'Payment reported — reconciliation required'
                : facilityStatus(payment),
                style: TextStyle(color: Theme.of(context).colorScheme.onSurface)),
              const SizedBox(height: 8),
            ],
            if (compact && expired) ...[
              const Divider(height: 24),
              Text('Reservation status', style: Theme.of(context).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.bold)),
              const SizedBox(height: 8),
            ],
            if (expiry != null && b['paymentStatus'] == 'awaiting_payment')
              if (!expired && b['status'] == 'pending' && b['cancellationStatus'] != 'requested')
                _PaymentCountdown(deadline: expiry)
              else
                Text('Reservation expiry: ${facilityDate(expiry)} (device local time)'),
            if ((b['amountMinor'] as num? ?? (b['price'] as num? ?? 0) * 100) >
                    0 &&
                ((!compact && widget.showAmount) || b['paymentStatus'] == 'paid'))
              Text(
                '${!compact && widget.showAmount ? 'Booking amount: ${facilityMoney(b['amountMinor'] as num? ?? (b['price'] as num? ?? 0) * 100)}' : ''}${!compact && widget.showAmount && b['paymentStatus'] == 'paid' ? ' · ' : ''}${b['paymentStatus'] == 'paid' ? 'Exceptional refunds: ${refunded == null ? 'Unavailable' : facilityMoney(refunded)}' : ''}',
              ),
            if (b['paymentStatus'] == 'paid' && b['paymentMethod'] != null)
              Text('Payment method: ${facilityStatus(b['paymentMethod'])}'),
            if (!compact && eligible)
              Row(
                children: [
                  Expanded(
                    child: FilledButton(
                      style: FilledButton.styleFrom(
                        minimumSize: const Size(0, 48),
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                      ),
                      onPressed: busy ? null : () => act(b, false),
                      child: const Text('Cancel Booking', textAlign: TextAlign.center),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: OutlinedButton(
                      style: OutlinedButton.styleFrom(
                        minimumSize: const Size(0, 48),
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                      ),
                      onPressed:
                          busy ||
                              ((b['amountMinor'] as num? ??
                                          (b['price'] as num? ?? 0) * 100) >
                                      0 &&
                                  b['paymentStatus'] != 'paid')
                          ? null
                          : () => act(b, true),
                      child: const Text('Reschedule', textAlign: TextAlign.center),
                    ),
                  ),
                ],
              ),
            if (facilityBookingStatus(b) == 'cancellation_requested')
              const Text('Awaiting Community Admin confirmation.')
            else if (b['cancellationStatus'] != null)
              Text('Cancellation: ${facilityStatus(b['cancellationStatus'])}'),
            if (expired) ...[
              if (compact) const SizedBox(height: 8),
              const Text('Reservation expired. The time slot has been released.'),
            ],
            if (expired && facilityPaymentStatus(b, expired: expired) == 'payment_reported') ...[
              if (compact) const SizedBox(height: 8),
              const Text('Payment report awaiting Admin reconciliation. Verification will not restore the reservation.'),
            ],
            if (!expired && b['paymentStatus'] == 'payment_reported')
              const Text(
                'Reservation retained pending verification until booking start.',
              ),
            if (compact && b['paymentReport'] is Map) ...[
              const SizedBox(height: 12),
              if (payment == 'report_rejected' && b['paymentReport']['rejectionReason'] != null) ...[
                const Text('Rejection reason', style: TextStyle(fontWeight: FontWeight.bold)),
                Text(b['paymentReport']['rejectionReason'].toString()),
              ],
              if (b['paymentReport']['transactionReference'] != null) ...[
                const SizedBox(height: 8),
                Text('Transaction reference', style: Theme.of(context).textTheme.bodySmall),
                SelectableText(b['paymentReport']['transactionReference'].toString()),
              ],
            ] else if (b['paymentReport'] is Map)
              if (b['paymentStatus'] == 'paid') ...[
                if (b['paymentReport']['transactionReference'] != null)
                  Text(
                    'Reported transaction reference: ${b['paymentReport']['transactionReference']}',
                  ),
              ] else if (expired && facilityPaymentStatus(b, expired: expired) == 'payment_reported')
                Text('Reported transaction reference: ${b['paymentReport']['transactionReference']}')
              else
                Text(
                  'Payment report: ${facilityStatus(b['paymentReport']['status'])} · ${b['paymentReport']['transactionReference']}',
                ),
            if ((widget.uid ?? FirebaseAuth.instance.currentUser?.uid) ==
                    b['userId'] &&
                (b['amountMinor'] as num? ?? 0) > 0 &&
                b['paymentStatus'] != 'paid' &&
                b['paymentReport'] == null)
              FacilityPaymentCard(
                bookingId: widget.bookingId,
                canPay:
                    !expired &&
                    b['status'] == 'pending' &&
                    b['paymentStatus'] == 'awaiting_payment' &&
                    b['cancellationStatus'] != 'requested',
                expired: expired,
                invoke: call,
              ),
            if (error.isNotEmpty)
              Text(error, style: const TextStyle(color: Colors.red)),
          ],
        );
        final footer = !eligible ? const SizedBox.shrink() : Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      style: OutlinedButton.styleFrom(
                        foregroundColor: Colors.red.shade700,
                        side: BorderSide(color: Colors.red.shade700),
                        minimumSize: const Size(0, 48),
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                      ),
                      onPressed: busy ? null : () => act(b, false),
                      child: const Text('Cancel Booking', textAlign: TextAlign.center),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: OutlinedButton(
                      style: OutlinedButton.styleFrom(
                        minimumSize: const Size(0, 48),
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                      ),
                      onPressed:
                          busy ||
                              ((b['amountMinor'] as num? ??
                                          (b['price'] as num? ?? 0) * 100) >
                                      0 &&
                                  b['paymentStatus'] != 'paid')
                          ? null
                          : () => act(b, true),
                      child: const Text('Reschedule', textAlign: TextAlign.center),
                    ),
                  ),
                ],
              );
        return widget.detailsBuilder?.call(context, b, content, footer) ??
            widget.builder?.call(context, b, content) ?? content;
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

class _PaymentCountdown extends StatelessWidget {
  const _PaymentCountdown({required this.deadline});
  final DateTime deadline;

  @override
  Widget build(BuildContext context) {
    final remaining = deadline.difference(DateTime.now());
    final seconds = remaining.isNegative ? 0 : (remaining.inMilliseconds / 1000).ceil();
    final time = [seconds ~/ 3600, (seconds ~/ 60) % 60, seconds % 60]
        .map((n) => n.toString().padLeft(2, '0')).join(':');
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.symmetric(vertical: 8),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: const Color(0xFFFFF8ED),
        border: Border.all(color: const Color(0xFFE2C9A5)),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('Time remaining to pay and report payment',
            style: TextStyle(fontWeight: FontWeight.bold, color: Color(0xFF713F12))),
          const SizedBox(height: 8),
          Center(child: Text(time, style: const TextStyle(fontSize: 28,
            fontWeight: FontWeight.bold, color: Color(0xFF713F12)))),
          const SizedBox(height: 8),
          Text('Payment deadline: ${facilityDate(deadline)} (device local time)',
            style: const TextStyle(color: Color(0xFF713F12))),
          const SizedBox(height: 4),
          const Text('Your reservation will expire and the slot will be released if payment is not completed and reported before the deadline.',
            style: TextStyle(color: Color(0xFF991B1B))),
        ],
      ),
    );
  }
}
