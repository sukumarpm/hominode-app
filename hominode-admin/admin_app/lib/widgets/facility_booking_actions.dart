import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

import '../services/facility_finance.dart';
import '../services/firebase_image_upload_service.dart';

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

  String _normalizedText(dynamic value, {String fallback = 'Not recorded'}) {
    final text = value?.toString().trim() ?? '';
    if (text.isEmpty) return fallback;
    return text
        .replaceAll(RegExp(r'[_-]+'), ' ')
        .split(' ')
        .where((part) => part.trim().isNotEmpty)
        .map(
          (part) =>
              '${part.substring(0, 1).toUpperCase()}${part.substring(1).toLowerCase()}',
        )
        .join(' ');
  }

  String _paymentMethodLabel(dynamic value) {
    final method = (value?.toString().trim().toLowerCase() ?? '');
    return switch (method) {
      '' => 'Not recorded',
      'upi' => 'UPI',
      'bank_transfer' => 'Bank transfer',
      'cash' => 'Cash',
      _ => _normalizedText(method),
    };
  }

  DateTime? _dateTime(dynamic value) {
    if (value is Timestamp) return value.toDate();
    if (value is String) return DateTime.tryParse(value);
    return null;
  }

  Widget _statusTile(
    BuildContext context, {
    required String label,
    required String value,
  }) {
    final colors = Theme.of(context).colorScheme;
    return Container(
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
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: colors.primary,
            ),
          ),
        ],
      ),
    );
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
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16),
            ),
            insetPadding: const EdgeInsets.symmetric(
              horizontal: 20,
              vertical: 24,
            ),
            titlePadding: const EdgeInsets.fromLTRB(24, 20, 24, 0),
            contentPadding: const EdgeInsets.fromLTRB(24, 16, 24, 0),
            actionsPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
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
                            (v) => DropdownMenuItem(
                              value: v,
                              child: Text(_paymentMethodLabel(v)),
                            ),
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
                style: ElevatedButton.styleFrom(
                  minimumSize: const Size(130, 42),
                  backgroundColor:
                      mode == 'reject' ||
                          mode == 'cancel' ||
                          mode == 'cancel_refund'
                      ? const Color(0xFFDC2626)
                      : const Color(0xFF0E4778),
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
        final paymentReport = b['paymentReport'] is Map
            ? Map<String, dynamic>.from(b['paymentReport'] as Map)
            : null;
        final bookingStatus = facilityStatus(expired ? 'expired' : b['status']);
        final paymentStatus = facilityStatus(
          expired ? 'expired' : b['paymentStatus'],
        );
        final cancellationStatus = facilityStatus(
          b['cancellationStatus'] ?? 'Not requested',
        );
        final bookingDate =
            _dateTime(b['bookingStartAt']) ??
            _dateTime(b['date']) ??
            _dateTime(b['createdAt']);
        final updatedAt = _dateTime(b['updatedAt']);

        Widget detailTile(String label, String value) => Expanded(
          child: Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: const Color(0xFFE2E8F0)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  style: const TextStyle(
                    fontSize: 11,
                    color: Color(0xFF64748B),
                    fontWeight: FontWeight.w500,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  value,
                  style: const TextStyle(
                    fontSize: 13,
                    color: Color(0xFF0F172A),
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
        );

        Widget actionButton({
          required VoidCallback? onPressed,
          required String label,
          bool destructive = false,
          bool primary = false,
        }) {
          final style = primary
              ? ElevatedButton.styleFrom(
                  minimumSize: const Size(152, 42),
                  backgroundColor: const Color(0xFF0E4778),
                  foregroundColor: Colors.white,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                )
              : OutlinedButton.styleFrom(
                  minimumSize: const Size(152, 42),
                  foregroundColor: destructive
                      ? const Color(0xFFDC2626)
                      : const Color(0xFF0E4778),
                  side: BorderSide(
                    color: destructive
                        ? const Color(0xFFDC2626)
                        : const Color(0xFF0E4778).withOpacity(0.35),
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                );
          return SizedBox(
            height: 42,
            child: primary
                ? ElevatedButton(
                    onPressed: onPressed,
                    style: style,
                    child: Text(label),
                  )
                : OutlinedButton(
                    onPressed: onPressed,
                    style: style,
                    child: Text(label),
                  ),
          );
        }

        final amountMinor = b['amountMinor'] as int? ?? 0;
        final participants = (b['numberOfPeople'] as num?)?.toInt();
        final residentName = _normalizedText(
          b['residentName'] ?? b['userName'] ?? b['residentId'],
        );
        final building = _normalizedText(b['buildingName'] ?? b['buildingId']);
        final unit = _normalizedText(
          b['flatLabel'] ?? b['unitLabel'] ?? b['flatId'],
        );
        final bookingTime = _normalizedText(
          b['timeSlot'] ?? b['slotLabel'],
          fallback: 'Not recorded',
        );

        return SingleChildScrollView(
          child: Container(
            margin: const EdgeInsets.only(top: 6),
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: const Color(0xFFF8FAFC),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: const Color(0xFFE2E8F0)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Text(
                        _normalizedText(
                          b['amenityName'] ?? b['facilityName'],
                          fallback: 'Facility booking',
                        ),
                        style: const TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                          color: Color(0xFF0F172A),
                        ),
                      ),
                    ),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 6,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xFF0E4778).withOpacity(0.12),
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(
                        bookingStatus,
                        style: const TextStyle(
                          color: Color(0xFF0E4778),
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: _statusTile(
                        context,
                        label: 'Booking',
                        value: bookingStatus,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: _statusTile(
                        context,
                        label: 'Payment',
                        value: paymentStatus,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: _statusTile(
                        context,
                        label: 'Cancellation',
                        value: cancellationStatus,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    detailTile(
                      'Date',
                      bookingDate != null
                          ? facilityDate(bookingDate)
                          : 'Not recorded',
                    ),
                    const SizedBox(width: 8),
                    detailTile('Time slot', bookingTime),
                  ],
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    detailTile('Resident', residentName),
                    const SizedBox(width: 8),
                    detailTile('Building / Unit', '$building · $unit'),
                  ],
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    detailTile(
                      'Participants',
                      participants != null && participants > 0
                          ? '$participants participant${participants == 1 ? '' : 's'}'
                          : 'Not recorded',
                    ),
                    const SizedBox(width: 8),
                    detailTile('Booking ID', widget.bookingId),
                  ],
                ),
                const SizedBox(height: 12),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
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
                          const Icon(
                            Icons.account_balance_wallet_outlined,
                            size: 18,
                            color: Color(0xFF0E4778),
                          ),
                          const SizedBox(width: 8),
                          const Text(
                            'Payment',
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              color: Color(0xFF0F172A),
                            ),
                          ),
                          const Spacer(),
                          Text(
                            facilityMoney(amountMinor),
                            style: const TextStyle(
                              fontSize: 20,
                              color: Color(0xFF0E4778),
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Text(
                        'Method: ${_paymentMethodLabel(b['paymentMethod'])}',
                        style: const TextStyle(
                          fontSize: 12,
                          color: Color(0xFF334155),
                        ),
                      ),
                      if (paymentReport != null) ...[
                        const SizedBox(height: 4),
                        Text(
                          'Reported status: ${facilityStatus(paymentReport['status'])}',
                          style: const TextStyle(
                            fontSize: 12,
                            color: Color(0xFF334155),
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          'Reported method: ${_paymentMethodLabel(paymentReport['paymentMethod'])}',
                          style: const TextStyle(
                            fontSize: 12,
                            color: Color(0xFF334155),
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          'Transaction reference: ${paymentReport['transactionReference'] ?? 'Not provided'}',
                          style: const TextStyle(
                            fontSize: 12,
                            color: Color(0xFF334155),
                          ),
                        ),
                      ],
                      if (b['paymentStatus'] == 'paid' &&
                          b['facilityFinancialVersion'] == 1) ...[
                        const SizedBox(height: 8),
                        Text(
                          'Refunded: ${refunded == null ? 'Unavailable' : facilityMoney(refunded)}',
                          style: const TextStyle(
                            fontSize: 12,
                            color: Color(0xFF334155),
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          'Remaining refundable: ${remaining == null ? 'Unavailable' : facilityMoney(remaining)}',
                          style: const TextStyle(
                            fontSize: 12,
                            color: Color(0xFF334155),
                          ),
                        ),
                      ],
                      if (expiry != null &&
                          b['paymentStatus'] == 'awaiting_payment') ...[
                        const SizedBox(height: 4),
                        Text(
                          'Reservation expiry: ${facilityDate(expiry)} (device local time)',
                          style: const TextStyle(
                            fontSize: 12,
                            color: Color(0xFF334155),
                          ),
                        ),
                      ],
                      if (b['paymentReport']?['proofAssetId'] != null) ...[
                        const SizedBox(height: 8),
                        OutlinedButton.icon(
                          onPressed: () => showDialog<void>(
                            context: context,
                            builder: (context) {
                              final result =
                                  FirebaseFunctions.instanceFor(
                                    region: 'asia-southeast1',
                                  ).httpsCallable('readStorageImage').call({
                                    'assetId':
                                        b['paymentReport']['proofAssetId'],
                                  });
                              return AlertDialog(
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(16),
                                ),
                                title: const Text('Private payment proof'),
                                content: FutureBuilder<dynamic>(
                                  future: result,
                                  builder: (context, s) {
                                    if (s.hasError)
                                      return const Text(
                                        'Proof access unavailable.',
                                      );
                                    if (!s.hasData)
                                      return const CircularProgressIndicator();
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
                            foregroundColor: const Color(0xFF0E4778),
                            side: BorderSide(
                              color: const Color(0xFF0E4778).withOpacity(0.4),
                            ),
                            minimumSize: const Size(170, 40),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(10),
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    if ([
                          'awaiting_payment',
                          'payment_reported',
                        ].contains(b['paymentStatus']) &&
                        b['facilityFinancialVersion'] == 1 &&
                        b['status'] == 'pending' &&
                        !expired)
                      actionButton(
                        onPressed: busy
                            ? null
                            : () => run('verify', b, remaining),
                        label: 'Verify payment',
                        primary: true,
                      ),
                    if ([
                      'pending',
                      'confirmed',
                      'approved',
                    ].contains(b['status']))
                      actionButton(
                        onPressed: busy
                            ? null
                            : () => run('cancel', b, remaining),
                        label: 'Cancel booking',
                        destructive: true,
                      ),
                    if (b['facilityFinancialVersion'] == 1 &&
                        (b['amountMinor'] as num? ?? 0) > 0 &&
                        b['paymentStatus'] != 'paid' &&
                        (b['status'] == 'expired' ||
                            b['status'] == 'cancelled' ||
                            expired))
                      actionButton(
                        onPressed: busy
                            ? null
                            : () => run('late_verify', b, remaining),
                        label: 'Record late receipt',
                      ),
                    if (b['paymentReport'] != null &&
                        b['paymentStatus'] != 'paid')
                      actionButton(
                        onPressed: busy
                            ? null
                            : () => run('reject', b, remaining),
                        label: 'Reject report',
                        destructive: true,
                      ),
                    if (b['facilityFinancialVersion'] == 1 &&
                        b['facilityTransactionId'] != null &&
                        b['paymentStatus'] == 'paid' &&
                        remaining != null &&
                        remaining > 0)
                      actionButton(
                        onPressed: busy
                            ? null
                            : () => run('cancel_refund', b, remaining),
                        label: 'Cancel + refund',
                        destructive: true,
                      ),
                    if (b['facilityFinancialVersion'] == 1 &&
                        b['facilityTransactionId'] != null &&
                        b['paymentStatus'] == 'paid' &&
                        remaining != null &&
                        remaining > 0)
                      actionButton(
                        onPressed: busy
                            ? null
                            : () => run('refund', b, remaining),
                        label: 'Record refund',
                      ),
                  ],
                ),
                if (b['cancellationStatus'] != null &&
                    (b['cancellationReason']?.toString().trim().isNotEmpty ??
                        false)) ...[
                  const SizedBox(height: 8),
                  Text(
                    'Cancellation reason: ${b['cancellationReason']}',
                    style: const TextStyle(
                      fontSize: 12,
                      color: Color(0xFF7F1D1D),
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ],
                const SizedBox(height: 8),
                ExpansionTile(
                  tilePadding: EdgeInsets.zero,
                  childrenPadding: const EdgeInsets.only(bottom: 6),
                  title: const Text(
                    'More details',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: Color(0xFF0E4778),
                    ),
                  ),
                  children: [
                    if (bookingDate != null)
                      Text(
                        'Booking time: ${facilityDate(bookingDate)}',
                        style: const TextStyle(
                          fontSize: 12,
                          color: Color(0xFF334155),
                        ),
                      ),
                    if (updatedAt != null) ...[
                      const SizedBox(height: 4),
                      Text(
                        'Last updated: ${facilityDate(updatedAt)}',
                        style: const TextStyle(
                          fontSize: 12,
                          color: Color(0xFF334155),
                        ),
                      ),
                    ],
                    if (b['bookingType'] != null) ...[
                      const SizedBox(height: 4),
                      Text(
                        'Booking type: ${_normalizedText(b['bookingType'])}',
                        style: const TextStyle(
                          fontSize: 12,
                          color: Color(0xFF334155),
                        ),
                      ),
                    ],
                    if (b['notes'] != null &&
                        b['notes'].toString().trim().isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Text(
                        'Notes: ${b['notes']}',
                        style: const TextStyle(
                          fontSize: 12,
                          color: Color(0xFF334155),
                        ),
                      ),
                    ],
                  ],
                ),
              ],
            ),
          ),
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
