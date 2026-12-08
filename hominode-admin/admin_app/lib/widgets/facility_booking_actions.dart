import 'dart:async';
import 'dart:math';
import 'package:flutter/material.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';

import '../services/facility_finance.dart';

class FacilityBookingActions extends StatefulWidget {
  const FacilityBookingActions({
    super.key,
    required this.bookingId,
    this.firestore,
    this.invoke,
  });
  final String bookingId;
  final FirebaseFirestore? firestore;
  final Future<dynamic> Function(String, Map<String, dynamic>)? invoke;
  @override
  State<FacilityBookingActions> createState() => _FacilityBookingActionsState();
}

class _FacilityBookingActionsState extends State<FacilityBookingActions> {
  late final Stream<DocumentSnapshot<Map<String, dynamic>>> stream =
      (widget.firestore ?? FirebaseFirestore.instance)
          .collection('bookings')
          .doc(widget.bookingId)
          .snapshots();
  String? refundKey;
  Stream<QuerySnapshot<Map<String, dynamic>>>? refundStream;
  Timer? timer;
  bool busy = false;
  String error = '';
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

  Future<void> run(String mode, Map<String, dynamic> b, int? remaining) async {
    if (busy) return;
    final amount = TextEditingController(
      text: mode == 'verify'
          ? ((b['amountMinor'] as num) / 100).toStringAsFixed(2)
          : '',
    );
    final reference = TextEditingController(),
        reason = TextEditingController(),
        when = TextEditingController(
          text: DateTime.now().toUtc().toIso8601String(),
        );
    final key = List.generate(
      24,
      (_) => Random.secure().nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
    String method = 'cash', message = '';
    bool confirmed = false, saving = false;
    final route = DialogRoute<void>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, update) => PopScope(
          canPop: !saving,
          child: AlertDialog(
            title: Text(
              mode == 'refund'
                  ? 'Record exceptional refund'
                  : mode == 'verify'
                  ? 'Verify payment'
                  : 'Cancel booking',
            ),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (mode == 'cancel')
                    const Text(
                      'Cancel booking? Original payments remain recorded. No refund is made.',
                    )
                  else ...[
                    Text(
                      mode == 'refund'
                          ? 'Payments are non-refundable by default. Record only a completed external payout from community funds.'
                          : 'Confirm the exact payment actually received.',
                    ),
                    TextField(
                      controller: amount,
                      enabled: !saving,
                      decoration: const InputDecoration(
                        labelText: 'Amount (INR)',
                      ),
                    ),
                    DropdownButtonFormField<String>(
                      initialValue: method,
                      items: ['cash', 'bank_transfer', 'upi']
                          .map(
                            (v) => DropdownMenuItem(value: v, child: Text(v)),
                          )
                          .toList(),
                      onChanged: saving
                          ? null
                          : (v) => update(() => method = v!),
                    ),
                    TextField(
                      controller: when,
                      enabled: !saving,
                      decoration: const InputDecoration(
                        labelText: 'Actual timestamp (ISO with timezone)',
                      ),
                    ),
                    TextField(
                      controller: reference,
                      enabled: !saving,
                      decoration: const InputDecoration(
                        labelText: 'Transaction reference / cash voucher',
                      ),
                    ),
                    if (mode == 'refund')
                      TextField(
                        controller: reason,
                        enabled: !saving,
                        decoration: const InputDecoration(labelText: 'Reason'),
                      ),
                    CheckboxListTile(
                      value: confirmed,
                      onChanged: saving
                          ? null
                          : (v) => update(() => confirmed = v!),
                      title: Text(
                        mode == 'refund'
                            ? 'Payout is complete using community funds, not personal funds.'
                            : 'Exact payment received and verified.',
                      ),
                    ),
                  ],
                  if (message.isNotEmpty)
                    Text(message, style: const TextStyle(color: Colors.red)),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: saving ? null : () => Navigator.pop(context),
                child: const Text('Back'),
              ),
              TextButton(
                onPressed: saving
                    ? null
                    : () async {
                        update(() => saving = true);
                        setState(() => busy = true);
                        try {
                          final payload = <String, dynamic>{
                            'bookingId': widget.bookingId,
                          };
                          String callable = 'cancelAdminAmenityBooking';
                          if (mode != 'cancel') {
                            final n = facilityAmount(amount.text);
                            if (!confirmed) {
                              throw const FormatException(
                                'Confirm the completed payment.',
                              );
                            }
                            if (!RegExp(
                              r'(Z|[+-]\d\d:\d\d)$',
                            ).hasMatch(when.text)) {
                              throw const FormatException(
                                'Timestamp must include a timezone.',
                              );
                            }
                            final at = DateTime.parse(
                              when.text,
                            ).millisecondsSinceEpoch;
                            if (at > DateTime.now().millisecondsSinceEpoch) {
                              throw const FormatException(
                                'Actual date cannot be in the future.',
                              );
                            }
                            payload.addAll({
                              'amountMinor': n,
                              'idempotencyKey': key,
                            });
                            if (mode == 'verify') {
                              if (n != b['amountMinor']) {
                                throw const FormatException(
                                  'Exact booking amount required.',
                                );
                              }
                              if (method != 'cash' &&
                                  reference.text.trim().isEmpty) {
                                throw const FormatException(
                                  'Transaction reference required.',
                                );
                              }
                              callable = 'verifyFacilityPayment';
                              payload.addAll({
                                'paymentMethod': method,
                                'paymentReference':
                                    reference.text.trim().isEmpty
                                    ? null
                                    : reference.text.trim(),
                                'receivedAtMs': at,
                                'paymentReceived': true,
                              });
                            } else {
                              if (remaining == null ||
                                  n > remaining ||
                                  reason.text.trim().isEmpty ||
                                  reference.text.trim().isEmpty) {
                                throw const FormatException(
                                  'Check remaining amount, reason and payout reference.',
                                );
                              }
                              callable = 'recordFacilityRefund';
                              payload.addAll({
                                'transactionId': b['facilityTransactionId'],
                                'reason': reason.text.trim(),
                                'payoutMethod': method,
                                'payoutAtMs': at,
                                'payoutReference': reference.text.trim(),
                                'fundingSource': 'community',
                                'communityFundsConfirmed': true,
                                'payoutCompleted': true,
                              });
                            }
                          }
                          if (widget.invoke != null) {
                            await widget.invoke!(callable, payload);
                          } else {
                            await FirebaseFunctions.instanceFor(
                              region: 'asia-southeast1',
                            ).httpsCallable(callable).call(payload);
                          }
                          if (context.mounted) Navigator.pop(context);
                        } catch (e) {
                          if (context.mounted) {
                            update(
                              () => message = e is FirebaseFunctionsException
                                  ? e.message ?? e.code
                                  : e.toString(),
                            );
                          }
                        } finally {
                          if (context.mounted) update(() => saving = false);
                          if (mounted) setState(() => busy = false);
                        }
                      },
                child: Text(saving ? 'Saving…' : 'Confirm'),
              ),
            ],
          ),
        ),
      ),
    );
    await Navigator.of(context).push(route);
    await route.completed;
    amount.dispose();
    reference.dispose();
    reason.dispose();
    when.dispose();
  }

  @override
  Widget build(
    BuildContext context,
  ) => StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
    stream: stream,
    builder: (context, snapshot) {
      if (snapshot.hasError) {
        return const Text('Unable to verify booking access.');
      }
      final b = snapshot.data?.data();
      if (b == null) return const Text('Loading payment…');
      if (b['facilityFinancialVersion'] != 1) return const SizedBox.shrink();
      final expiry = (b['reservationExpiresAt'] as Timestamp?)?.toDate();
      final expired =
          b['paymentStatus'] == 'awaiting_payment' &&
          expiry != null &&
          !expiry.isAfter(DateTime.now());
      Widget body(int? refunded) {
        final remaining = refunded == null
            ? null
            : (b['amountMinor'] as int) - refunded;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Booking: ${expired ? 'expired' : b['status']} · Payment: ${expired ? 'expired' : b['paymentStatus']}',
            ),
            if (expiry != null)
              Text(
                'Reservation expiry: ${expiry.toLocal()} (device local time)',
              ),
            if (b['paymentStatus'] == 'paid')
              Text(
                'Original payment: ${facilityMoney(b['amountMinor'] as int)}\nRefunded: ${refunded == null ? 'Unavailable' : facilityMoney(refunded)}\nRemaining refundable: ${remaining == null ? 'Unavailable' : facilityMoney(remaining)}',
              ),
            if (b['paymentStatus'] == 'awaiting_payment' && !expired)
              TextButton(
                onPressed: busy ? null : () => run('verify', b, remaining),
                child: const Text('Verify payment'),
              ),
            if (['pending', 'confirmed', 'approved'].contains(b['status']))
              TextButton(
                onPressed: busy ? null : () => run('cancel', b, remaining),
                child: const Text('Cancel booking'),
              ),
            if (b['paymentStatus'] == 'paid' &&
                remaining != null &&
                remaining > 0)
              TextButton(
                onPressed: busy ? null : () => run('refund', b, remaining),
                child: const Text('Record exceptional refund'),
              ),
          ],
        );
      }

      if (b['paymentStatus'] != 'paid') return body(0);
      final key = '${b['communityId']}/${b['facilityTransactionId']}';
      if (refundKey != key) {
        refundKey = key;
        refundStream = (widget.firestore ?? FirebaseFirestore.instance)
            .collection('facilityRefundTransactions')
            .where('communityId', isEqualTo: b['communityId'])
            .where('transactionId', isEqualTo: b['facilityTransactionId'])
            .snapshots();
      }
      return StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
        stream: refundStream,
        builder: (context, refunds) {
          if (refunds.hasError) {
            return Column(
              children: [
                body(null),
                const Text('Unable to verify refund history.'),
              ],
            );
          }
          if (!refunds.hasData) return body(null);
          int sum = 0;
          for (final doc in refunds.data!.docs) {
            final n = doc.data()['amountMinor'];
            if (n is! int || n <= 0) return body(null);
            sum += n;
          }
          return body(sum <= b['amountMinor'] ? sum : null);
        },
      );
    },
  );
}
