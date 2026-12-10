import 'dart:async';
import 'dart:convert';
import 'package:image_picker/image_picker.dart';
import '../services/firebase_image_upload_service.dart';
import 'dart:math';
import 'package:flutter/material.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';

import '../services/facility_finance.dart';

const _primary = Color(0xFF0E4778);
const _danger = Color(0xFFDC2626);
const _methods = ['cash', 'bank_transfer', 'upi'];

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

/// A tappable date-and-time control. The value is a local wall-clock instant
/// converted to epoch milliseconds by the caller; no ISO text is typed.
class _DateTimeField extends StatelessWidget {
  const _DateTimeField({
    required this.label,
    required this.value,
    required this.onChanged,
    required this.enabled,
  });
  final String label;
  final DateTime? value;
  final ValueChanged<DateTime> onChanged;
  final bool enabled;

  Future<void> _pick(BuildContext context) async {
    final now = DateTime.now();
    final date = await showDatePicker(
      context: context,
      initialDate: value ?? now,
      firstDate: DateTime(now.year - 2),
      lastDate: now,
    );
    if (date == null || !context.mounted) return;
    final time = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.fromDateTime(value ?? now),
    );
    if (time == null) return;
    onChanged(DateTime(date.year, date.month, date.day, time.hour, time.minute));
  }

  @override
  Widget build(BuildContext context) => InkWell(
    onTap: enabled ? () => _pick(context) : null,
    borderRadius: BorderRadius.circular(10),
    child: InputDecorator(
      decoration: InputDecoration(
        labelText: label,
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
        suffixIcon: const Icon(Icons.event_outlined, size: 20),
      ),
      child: Text(
        value == null ? 'Select date & time' : facilityDate(value!),
        style: TextStyle(
          color: value == null ? const Color(0xFF64748B) : null,
        ),
      ),
    ),
  );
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

  DateTime? _millis(dynamic value) => value is int
      ? DateTime.fromMillisecondsSinceEpoch(value)
      : value is Timestamp
      ? value.toDate()
      : null;

  Widget _kv(String label, String value) => Padding(
    padding: const EdgeInsets.only(top: 6),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 120,
          child: Text(
            label,
            style: const TextStyle(fontSize: 12, color: Color(0xFF64748B)),
          ),
        ),
        Expanded(
          child: Text(
            value,
            style: const TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: Color(0xFF0F172A),
            ),
          ),
        ),
      ],
    ),
  );

  Future<void> run(String mode, Map<String, dynamic> b, int? remaining) async {
    if (busy) return;
    final isVerify = mode.endsWith('verify');
    final isRefund = mode.endsWith('refund');
    final report = b['paymentReport'] is Map
        ? Map<String, dynamic>.from(b['paymentReport'] as Map)
        : null;
    final reportedMethod = _methods.contains(report?['paymentMethod'])
        ? report!['paymentMethod'] as String
        : null;
    final reportedReference =
        (report?['transactionReference']?.toString() ?? '').trim();
    // A live resident report already carries the method and reference; the
    // Admin only confirms them. Anything else stays editable.
    final reuseReport =
        isVerify &&
        report?['status'] == 'reported' &&
        reportedMethod != null &&
        reportedReference.isNotEmpty;
    final amountMinor = (b['amountMinor'] as num?)?.toInt() ?? 0;
    final amount = TextEditingController();
    final reference = TextEditingController(
      text: isVerify ? reportedReference : '',
    );
    final reason = TextEditingController();
    final key = List.generate(
      24,
      (_) => Random.secure().nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
    String method = isVerify && reportedMethod != null
        ? reportedMethod
        : 'cash';
    String message = '';
    DateTime? receivedAt;
    bool confirmed = false, saving = false;
    String? proof;
    final route = DialogRoute<void>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, update) => PopScope(
          canPop: !saving,
          child: AlertDialog(
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16),
            ),
            insetPadding: const EdgeInsets.symmetric(
              horizontal: 20,
              vertical: 24,
            ),
            titlePadding: const EdgeInsets.fromLTRB(24, 20, 24, 0),
            contentPadding: const EdgeInsets.fromLTRB(24, 16, 24, 0),
            actionsPadding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
            title: Text(
              mode == 'reject'
                  ? 'Reject payment report'
                  : isRefund
                  ? mode == 'cancel_refund'
                        ? 'Cancel booking with refund'
                        : 'Record exceptional refund'
                  : isVerify
                  ? 'Verify payment'
                  : 'Cancel booking',
            ),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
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
                      isRefund
                          ? 'Payments are non-refundable by default. Record only a completed external payout from community funds.'
                          : 'Confirm the exact payment actually received.',
                    ),
                    const SizedBox(height: 12),
                    if (isVerify)
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: const Color(0xFFF8FAFC),
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: const Color(0xFFE2E8F0)),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text(
                              'Booking amount',
                              style: TextStyle(
                                fontSize: 12,
                                color: Color(0xFF64748B),
                              ),
                            ),
                            Text(
                              facilityMoney(amountMinor),
                              style: const TextStyle(
                                fontSize: 24,
                                fontWeight: FontWeight.w700,
                                color: _primary,
                              ),
                            ),
                            if (reuseReport) ...[
                              _kv(
                                'Reported method',
                                facilityPaymentMethod(reportedMethod),
                              ),
                              _kv('Transaction reference', reportedReference),
                              if (_millis(report?['reportedAtMs']) != null)
                                _kv(
                                  'Reported on',
                                  facilityDate(_millis(report?['reportedAtMs'])!),
                                ),
                            ],
                          ],
                        ),
                      )
                    else
                      TextField(
                        controller: amount,
                        enabled: !saving,
                        keyboardType: const TextInputType.numberWithOptions(
                          decimal: true,
                        ),
                        decoration: InputDecoration(
                          labelText: 'Refund amount (INR)',
                          helperText: remaining == null
                              ? null
                              : 'Remaining refundable: ${facilityMoney(remaining)}',
                        ),
                      ),
                    if (!reuseReport) ...[
                      const SizedBox(height: 12),
                      DropdownButtonFormField<String>(
                        initialValue: method,
                        isExpanded: true,
                        items: _methods
                            .map(
                              (v) => DropdownMenuItem(
                                value: v,
                                child: Text(facilityPaymentMethod(v)),
                              ),
                            )
                            .toList(),
                        onChanged: saving
                            ? null
                            : (v) => update(() => method = v!),
                        decoration: InputDecoration(
                          labelText: isRefund
                              ? 'Payout method'
                              : 'Payment method',
                        ),
                      ),
                      TextField(
                        controller: reference,
                        enabled: !saving,
                        decoration: InputDecoration(
                          labelText: isRefund
                              ? 'Payout reference'
                              : 'Transaction reference / cash voucher',
                        ),
                      ),
                    ],
                    if (isRefund)
                      TextField(
                        controller: reason,
                        enabled: !saving,
                        decoration: const InputDecoration(labelText: 'Reason'),
                      ),
                    const SizedBox(height: 14),
                    _DateTimeField(
                      label: isRefund
                          ? 'Actual payout date & time'
                          : 'Actual payment received (date & time)',
                      value: receivedAt,
                      enabled: !saving,
                      onChanged: (v) => update(() => receivedAt = v),
                    ),
                    if (isVerify)
                      const Padding(
                        padding: EdgeInsets.only(top: 6),
                        child: Text(
                          'Verification time is recorded automatically by the server.',
                          style: TextStyle(
                            fontSize: 12,
                            color: Color(0xFF64748B),
                          ),
                        ),
                      ),
                    if (isRefund)
                      OutlinedButton(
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
                                if (context.mounted) {
                                  update(() => saving = false);
                                }
                              },
                        child: Text(
                          proof == null
                              ? 'Attach optional private payout proof'
                              : 'Payout proof attached',
                        ),
                      ),
                    CheckboxListTile(
                      contentPadding: EdgeInsets.zero,
                      controlAffinity: ListTileControlAffinity.leading,
                      value: confirmed,
                      onChanged: saving
                          ? null
                          : (v) => update(() => confirmed = v!),
                      title: Text(
                        isRefund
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
              OutlinedButton(
                onPressed: saving ? null : () => Navigator.pop(context),
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size(110, 42),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
                child: const Text('Back'),
              ),
              ElevatedButton(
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
                            final n = isVerify
                                ? amountMinor
                                : facilityAmount(amount.text);
                            if (!confirmed) {
                              throw const FormatException(
                                'Confirm the completed payment.',
                              );
                            }
                            final picked = receivedAt;
                            if (picked == null) {
                              throw FormatException(
                                isRefund
                                    ? 'Select the actual payout date and time.'
                                    : 'Select when the payment was actually received.',
                              );
                            }
                            final at = picked.millisecondsSinceEpoch;
                            if (at > DateTime.now().millisecondsSinceEpoch) {
                              throw const FormatException(
                                'Actual date and time cannot be in the future.',
                              );
                            }
                            payload.addAll({
                              'amountMinor': n,
                              'idempotencyKey': key,
                            });
                            if (isVerify) {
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
                style: ElevatedButton.styleFrom(
                  minimumSize: const Size(130, 42),
                  backgroundColor:
                      mode == 'reject' ||
                          mode == 'cancel' ||
                          mode == 'cancel_refund'
                      ? _danger
                      : _primary,
                  foregroundColor: Colors.white,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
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
  }

  Widget _statusTile(String label, String value, Color color) => Expanded(
    child: Container(
      constraints: const BoxConstraints(minHeight: 64),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFFE2E8F0)),
        color: Colors.white,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: const TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w500,
              color: Color(0xFF64748B),
            ),
          ),
          const SizedBox(height: 4),
          Text(
            value,
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: color,
            ),
          ),
        ],
      ),
    ),
  );

  Color _tone(dynamic status) => switch (status) {
    'paid' || 'confirmed' => const Color(0xFF047857),
    'payment_reported' || 'reported' || 'requested' => const Color(0xFFB45309),
    'report_rejected' || 'expired' || 'cancelled' || 'rejected' => _danger,
    _ => _primary,
  };

  /// Two equal-width buttons per row; an odd final button spans the full row.
  Widget _actionGrid(List<Widget> buttons) {
    final rows = <Widget>[];
    for (var i = 0; i < buttons.length; i += 2) {
      final pair = buttons.skip(i).take(2).toList();
      rows.add(
        Row(
          children: [
            for (var j = 0; j < pair.length; j++) ...[
              if (j > 0) const SizedBox(width: 10),
              Expanded(child: pair[j]),
            ],
          ],
        ),
      );
    }
    return Column(
      children: [
        for (var i = 0; i < rows.length; i++) ...[
          if (i > 0) const SizedBox(height: 10),
          rows[i],
        ],
      ],
    );
  }

  Widget _action(
    String label,
    VoidCallback? onPressed, {
    bool primary = false,
    bool destructive = false,
  }) {
    final shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(10),
    );
    final text = Text(
      label,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      textAlign: TextAlign.center,
      style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
    );
    return SizedBox(
      height: 44,
      width: double.infinity,
      child: primary
          ? ElevatedButton(
              onPressed: onPressed,
              style: ElevatedButton.styleFrom(
                backgroundColor: _primary,
                foregroundColor: Colors.white,
                elevation: 0,
                shape: shape,
              ),
              child: text,
            )
          : OutlinedButton(
              onPressed: onPressed,
              style: OutlinedButton.styleFrom(
                foregroundColor: destructive ? _danger : _primary,
                side: BorderSide(
                  color: destructive ? _danger : _primary.withOpacity(0.4),
                ),
                shape: shape,
              ),
              child: text,
            ),
    );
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
          b['cancellationStatus'] != 'requested') {
        return const SizedBox.shrink();
      }
      final expiry =
          ((b['paymentStatus'] == 'payment_reported'
                      ? b['bookingStartAt']
                      : b['reservationExpiresAt'])
                  as Timestamp?)
              ?.toDate();
      final expired = facilityReservationExpired(b);
      Widget body(int? refunded) {
        final remaining = refunded == null
            ? null
            : (b['amountMinor'] as int? ?? 0) - refunded;
        final report = b['paymentReport'] is Map
            ? Map<String, dynamic>.from(b['paymentReport'] as Map)
            : null;
        final paymentKey = facilityPaymentStatus(b, expired: expired);
        final reportedAt = _millis(report?['reportedAtMs']);
        final verifiedAt = _millis(b['paymentVerifiedAt']);
        final cancellationReason = b['cancellationReason']?.toString().trim();
        final eligibleVerify =
            ['awaiting_payment', 'payment_reported'].contains(
              b['paymentStatus'],
            ) &&
            b['facilityFinancialVersion'] == 1 &&
            b['status'] == 'pending' &&
            !expired;
        final canRefund =
            b['facilityFinancialVersion'] == 1 &&
            b['facilityTransactionId'] != null &&
            b['paymentStatus'] == 'paid' &&
            remaining != null &&
            remaining > 0;
        final buttons = <Widget>[
          if (eligibleVerify)
            _action(
              'Verify payment',
              busy ? null : () => run('verify', b, remaining),
              primary: true,
            ),
          if ((!expired || b['cancellationStatus'] == 'requested') && ['pending', 'confirmed', 'approved'].contains(b['status']))
            _action(
              'Cancel booking',
              busy ? null : () => run('cancel', b, remaining),
              destructive: true,
            ),
          if (b['facilityFinancialVersion'] == 1 &&
              (b['amountMinor'] as num? ?? 0) > 0 &&
              b['paymentStatus'] != 'paid' &&
              (b['status'] == 'expired' ||
                  b['status'] == 'cancelled' ||
                  expired))
            _action(
              'Record late receipt',
              busy ? null : () => run('late_verify', b, remaining),
            ),
          if (report != null && report['status'] != 'rejected' && b['paymentStatus'] != 'paid' && b['paymentStatus'] != 'report_rejected')
            _action(
              'Reject report',
              busy ? null : () => run('reject', b, remaining),
              destructive: true,
            ),
          if (canRefund)
            _action(
              'Record refund',
              busy ? null : () => run('refund', b, remaining),
            ),
          if (canRefund)
            _action(
              'Cancel + refund',
              busy ? null : () => run('cancel_refund', b, remaining),
              destructive: true,
            ),
        ];
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _statusTile(
                    'Payment',
                    facilityStatus(paymentKey),
                    _tone(paymentKey),
                  ),
                  const SizedBox(width: 10),
                  _statusTile(
                    'Cancellation',
                    b['cancellationStatus'] == null
                        ? 'Not requested'
                        : facilityStatus(b['cancellationStatus']),
                    _tone(b['cancellationStatus']),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: const Color(0xFFE2E8F0)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      const Text(
                        'Booking amount',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: Color(0xFF0F172A),
                        ),
                      ),
                      const Spacer(),
                      Text(
                        facilityMoney((b['amountMinor'] as num?)?.toInt() ?? 0),
                        style: const TextStyle(
                          fontSize: 22,
                          fontWeight: FontWeight.w700,
                          color: _primary,
                        ),
                      ),
                    ],
                  ),
                  if (expiry != null && b['paymentStatus'] == 'awaiting_payment')
                    _kv(
                      'Reservation expiry',
                      '${facilityDate(expiry)} (device local time)',
                    ),
                  if (report != null) ...[
                    const Divider(height: 20),
                    const Text(
                      'Reported by resident',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: Color(0xFF64748B),
                      ),
                    ),
                    _kv(
                      'Method',
                      facilityPaymentMethod(report['paymentMethod']),
                    ),
                    _kv(
                      'Reference',
                      (report['transactionReference'] ?? 'Not provided')
                          .toString(),
                    ),
                    if (reportedAt != null)
                      _kv('Reported on', facilityDate(reportedAt)),
                    if (report['status'] == 'rejected')
                      _kv('Report status', 'Rejected'),
                    if (report['status'] == 'rejected' && report['rejectionReason'] != null)
                      _kv('Rejection reason', report['rejectionReason'].toString()),
                    if (report['proofAssetId'] != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 10),
                        child: OutlinedButton.icon(
                          onPressed: () => showDialog<void>(
                            context: context,
                            builder: (context) {
                              final result =
                                  FirebaseFunctions.instanceFor(
                                    region: 'asia-southeast1',
                                  ).httpsCallable('readStorageImage').call({
                                    'assetId': report['proofAssetId'],
                                  });
                              return AlertDialog(
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(16),
                                ),
                                title: const Text('Private payment proof'),
                                content: FutureBuilder<dynamic>(
                                  future: result,
                                  builder: (context, s) {
                                    if (s.hasError) {
                                      return const Text(
                                        'Proof access unavailable.',
                                      );
                                    }
                                    if (!s.hasData) {
                                      return const CircularProgressIndicator();
                                    }
                                    return Image.memory(
                                      base64Decode(
                                        s.data.data['base64'] as String,
                                      ),
                                      errorBuilder: (_, error, stack) =>
                                          const Text(
                                            'Proof could not be displayed.',
                                          ),
                                    );
                                  },
                                ),
                                actions: [
                                  OutlinedButton(
                                    onPressed: () => Navigator.pop(context),
                                    child: const Text('Close'),
                                  ),
                                ],
                              );
                            },
                          ),
                          icon: const Icon(
                            Icons.receipt_long_outlined,
                            size: 16,
                          ),
                          label: const Text('View payment proof'),
                          style: OutlinedButton.styleFrom(
                            foregroundColor: _primary,
                            minimumSize: const Size(170, 40),
                            side: BorderSide(
                              color: _primary.withOpacity(0.4),
                            ),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(10),
                            ),
                          ),
                        ),
                      ),
                  ],
                  if (b['paymentStatus'] == 'paid') ...[
                    const Divider(height: 20),
                    const Text(
                      'Verified payment',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: Color(0xFF64748B),
                      ),
                    ),
                    _kv('Method', facilityPaymentMethod(b['paymentMethod'])),
                    if (verifiedAt != null)
                      _kv('Verified on', facilityDate(verifiedAt)),
                    if (b['facilityFinancialVersion'] == 1) ...[
                      _kv(
                        'Refunded',
                        refunded == null
                            ? 'Unavailable'
                            : facilityMoney(refunded),
                      ),
                      _kv(
                        'Remaining refundable',
                        remaining == null
                            ? 'Unavailable'
                            : facilityMoney(remaining),
                      ),
                    ],
                  ],
                ],
              ),
            ),
            if (cancellationReason != null &&
                cancellationReason.isNotEmpty &&
                b['cancellationStatus'] != null) ...[
              const SizedBox(height: 10),
              Text(
                'Cancellation reason: $cancellationReason',
                style: const TextStyle(
                  fontSize: 12,
                  color: Color(0xFF7F1D1D),
                  fontWeight: FontWeight.w500,
                ),
              ),
            ],
            if (buttons.isNotEmpty) ...[
              const SizedBox(height: 12),
              _actionGrid(buttons),
            ],
          ],
        );
      }

      if (b['paymentStatus'] != 'paid' || b['facilityTransactionId'] == null) {
        return body(0);
      }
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
