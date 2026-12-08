import 'dart:async';
import 'dart:convert';
import 'package:image_picker/image_picker.dart';
import '../services/firebase_image_upload_service.dart';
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
      text: mode.endsWith('verify')
          ? ((b['amountMinor'] as num) / 100).toStringAsFixed(2)
          : '',
    );
    final reference = TextEditingController(),
        reason = TextEditingController(),
        when = TextEditingController(
          text: mode.endsWith('verify') && b['paymentReport'] != null
              ? ''
              : '${DateTime.now().toUtc().toIso8601String().substring(0, 16)}Z',
        );
    final key = List.generate(
      24,
      (_) => Random.secure().nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
    String method =
            mode.endsWith('verify') &&
                b['paymentReport']?['paymentMethod'] is String
            ? b['paymentReport']['paymentMethod'] as String
            : 'cash',
        message = '';
    bool confirmed = false, saving = false;
    String? proof;
    final route = DialogRoute<void>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, update) => PopScope(
          canPop: !saving,
          child: AlertDialog(
            title: Text(
              mode == 'reject'
                  ? 'Reject payment report'
                  : mode.endsWith('refund')
                  ? 'Record exceptional refund'
                  : mode.endsWith('verify')
                  ? 'Verify payment'
                  : 'Cancel booking',
            ),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (mode == 'reject')
                    TextField(
                      controller: reason,
                      decoration: const InputDecoration(
                        labelText: 'Rejection reason',
                      ),
                    )
                  else if (mode == 'cancel')
                    const Text(
                      'Cancel booking? Original payments remain recorded. No refund is made.',
                    )
                  else ...[
                    Text(
                      mode.endsWith('refund')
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
                    if (mode.endsWith('refund'))
                      TextField(
                        controller: reason,
                        enabled: !saving,
                        decoration: const InputDecoration(labelText: 'Reason'),
                      ),
                    if (mode.endsWith('refund'))
                      TextButton(
                        onPressed: saving
                            ? null
                            : () async {
                                update(() => saving = true);
                                try {
                                  final file = await ImagePicker().pickImage(
                                    source: ImageSource.gallery,
                                  );
                                  if (file != null) {
                                    final asset =
                                        await FirebaseImageUploadService()
                                            .upload(
                                              feature: 'facility_refund',
                                              resourceId: widget.bookingId,
                                              contentType:
                                                  file.path
                                                      .toLowerCase()
                                                      .endsWith('.png')
                                                  ? 'image/png'
                                                  : 'image/jpeg',
                                              bytes: await file.readAsBytes(),
                                            );
                                    proof = asset.assetId;
                                  }
                                } catch (e) {
                                  message = e.toString();
                                }
                                if (context.mounted)
                                  update(() => saving = false);
                              },
                        child: Text(
                          proof == null
                              ? 'Attach optional private payout proof'
                              : 'Payout proof attached',
                        ),
                      ),
                    CheckboxListTile(
                      value: confirmed,
                      onChanged: saving
                          ? null
                          : (v) => update(() => confirmed = v!),
                      title: Text(
                        mode.endsWith('refund')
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
                          String callable = 'confirmFacilityCancellation';
                          if (mode == 'reject') {
                            callable = 'rejectFacilityPaymentReport';
                            payload['reason'] = reason.text.trim();
                          } else if (mode != 'cancel') {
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
                            if (mode.endsWith('verify')) {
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
                                if (mode == 'late_verify')
                                  'recordLateReceipt': true,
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
                                if (proof != null) 'proofAssetId': proof,
                              });
                            }
                          }
                          if (mode == 'cancel_refund') {
                            callable = 'confirmFacilityCancellation';
                            final refund = Map<String, dynamic>.from(payload)
                              ..remove('bookingId');
                            payload.clear();
                            payload.addAll({
                              'bookingId': widget.bookingId,
                              'refund': refund,
                            });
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
      if (b['facilityFinancialVersion'] != 1 &&
          b['cancellationStatus'] != 'requested')
        return const SizedBox.shrink();
      final expiry =
          ((b['paymentStatus'] == 'payment_reported'
                      ? b['bookingStartAt']
                      : b['reservationExpiresAt'])
                  as Timestamp?)
              ?.toDate();
      final expired =
          [
            'awaiting_payment',
            'payment_reported',
          ].contains(b['paymentStatus']) &&
          expiry != null &&
          !expiry.isAfter(DateTime.now());
      Widget body(int? refunded) {
        final remaining = refunded == null
            ? null
            : (b['amountMinor'] as int? ?? 0) - refunded;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Booking: ${facilityStatus(expired ? 'expired' : b['status'])} · Payment: ${facilityStatus(expired ? 'expired' : b['paymentStatus'])}',
            ),
            if (expiry != null && b['paymentStatus'] == 'awaiting_payment')
              Text(
                'Reservation expiry: ${facilityDate(expiry)} (device local time)',
              ),
            if (b['paymentStatus'] == 'paid' &&
                b['facilityFinancialVersion'] == 1)
              Text(
                'Original payment: ${facilityMoney(b['amountMinor'] as int)}\nRefunded: ${refunded == null ? 'Unavailable' : facilityMoney(refunded)}\nRemaining refundable: ${remaining == null ? 'Unavailable' : facilityMoney(remaining)}',
              ),
            if ([
                  'awaiting_payment',
                  'payment_reported',
                ].contains(b['paymentStatus']) &&
                b['facilityFinancialVersion'] == 1 &&
                b['status'] == 'pending' &&
                !expired)
              TextButton(
                onPressed: busy ? null : () => run('verify', b, remaining),
                child: const Text('Verify payment'),
              ),
            if (['pending', 'confirmed', 'approved'].contains(b['status']))
              TextButton(
                onPressed: busy ? null : () => run('cancel', b, remaining),
                child: const Text('Cancel booking'),
              ),
            if (b['cancellationStatus'] != null)
              Text(
                'Cancellation: ${facilityStatus(b['cancellationStatus'])} · ${b['cancellationReason'] ?? ''}',
              ),
            if (b['paymentReport']?['proofAssetId'] != null)
              TextButton(
                onPressed: () => showDialog<void>(
                  context: context,
                  builder: (context) {
                    final result =
                        FirebaseFunctions.instanceFor(
                          region: 'asia-southeast1',
                        ).httpsCallable('readStorageImage').call({
                          'assetId': b['paymentReport']['proofAssetId'],
                        });
                    return AlertDialog(
                      title: const Text('Private payment proof'),
                      content: FutureBuilder<dynamic>(
                        future: result,
                        builder: (context, s) {
                          if (s.hasError)
                            return const Text('Proof access unavailable.');
                          if (!s.hasData)
                            return const CircularProgressIndicator();
                          return Image.memory(
                            base64Decode(s.data.data['base64'] as String),
                            errorBuilder: (_, error, stack) =>
                                const Text('Proof could not be displayed.'),
                          );
                        },
                      ),
                      actions: [
                        TextButton(
                          onPressed: () => Navigator.pop(context),
                          child: const Text('Close'),
                        ),
                      ],
                    );
                  },
                ),
                child: const Text('View private payment proof'),
              ),
            if (b['paymentReport'] != null) ...[
              Text(
                'Reported payment: ${b['paymentReport']['status']} · ${b['paymentReport']['paymentMethod'] ?? 'Method not recorded'} · ${b['paymentReport']['transactionReference']}',
              ),
              Text(
                'Cancellation: ${b['cancellationStatus'] ?? 'Not requested'}',
              ),
            ],
            if (b['facilityFinancialVersion'] == 1 &&
                (b['amountMinor'] as num? ?? 0) > 0 &&
                b['paymentStatus'] != 'paid' &&
                (b['status'] == 'expired' ||
                    b['status'] == 'cancelled' ||
                    expired))
              TextButton(
                onPressed: busy ? null : () => run('late_verify', b, remaining),
                child: const Text(
                  'Record late receipt without restoring booking',
                ),
              ),
            if (b['paymentReport'] != null && b['paymentStatus'] != 'paid')
              TextButton(
                onPressed: busy ? null : () => run('reject', b, remaining),
                child: const Text(
                  'Reject payment report and release reservation',
                ),
              ),
            if (b['facilityFinancialVersion'] == 1 &&
                b['facilityTransactionId'] != null &&
                b['paymentStatus'] == 'paid' &&
                remaining != null &&
                remaining > 0)
              TextButton(
                onPressed: busy
                    ? null
                    : () => run('cancel_refund', b, remaining),
                child: const Text(
                  'Confirm cancellation with exceptional refund',
                ),
              ),
            if (b['facilityFinancialVersion'] == 1 &&
                b['facilityTransactionId'] != null &&
                b['paymentStatus'] == 'paid' &&
                remaining != null &&
                remaining > 0)
              TextButton(
                onPressed: busy ? null : () => run('refund', b, remaining),
                child: const Text('Record exceptional refund'),
              ),
          ],
        );
      }

      if (b['paymentStatus'] != 'paid' || b['facilityTransactionId'] == null)
        return body(0);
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
