import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:hominode_time/community_time.dart';

Map<String, dynamic>? facilityRefundActivity(dynamic raw) {
  if (raw == null) return null;
  if (raw is! Map) throw const FormatException('Invalid refund information.');
  final v = Map<String, dynamic>.from(raw);
  final g = v['grossReceivedMinor'],
      r = v['facilityRefundsMinor'],
      n = v['netCollectionsMinor'];
  if (g is! int || r is! int || n is! int || g < 0 || r < 0 || g - r != n) {
    throw const FormatException('Invalid refund totals.');
  }
  final rows = facilityRefundRows(v['refunds']);
  if (rows.fold<int>(0, (total, r) => total + (r['amountMinor'] as int)) != r) {
    throw const FormatException('Invalid refund details.');
  }
  return v;
}

String facilityMoney(num value) {
  final n = value.toInt();
  return '${n < 0 ? '-' : ''}₹${n.abs() ~/ 100}.${(n.abs() % 100).toString().padLeft(2, '0')}';
}

String facilityActivityText(dynamic raw) {
  final v = facilityRefundActivity(raw);
  return v == null
      ? 'Refund information unavailable'
      : 'Gross collections: ${facilityMoney(v['grossReceivedMinor'])} · Exceptional refunds: ${facilityMoney(v['facilityRefundsMinor'])} · Net collections: ${facilityMoney(v['netCollectionsMinor'])}';
}

DateTime? residentBookingStart(Map<String, dynamic> b, String? zone) {
  if (b['bookingStartAt'] is Timestamp) {
    return (b['bookingStartAt'] as Timestamp).toDate();
  }
  try {
    final stored = b['date'];
    final instant = stored is Timestamp
        ? stored.toDate()
        : stored is DateTime
        ? stored
        : null;
    final key =
        b['bookingDateKey'] as String? ??
        (instant == null
            ? null
            : CommunityTime.local(instant, zone).substring(0, 10));
    if (key == null) return null;
    final match = RegExp(
      r'^(\d{1,2})(?::(\d{2}))?\s*(AM|PM)?\s*[-–—]',
      caseSensitive: false,
    ).firstMatch(b['timeSlot'] as String? ?? '');
    int hour = match == null ? 0 : int.parse(match[1]!);
    final minute = match == null ? 0 : int.parse(match[2] ?? '0');
    final period = match?[3]?.toUpperCase();
    if (period != null) hour = hour % 12 + (period == 'PM' ? 12 : 0);
    return CommunityTime.instant(
      '$key'
      'T${hour.toString().padLeft(2, '0')}:${minute.toString().padLeft(2, '0')}',
      zone,
    );
  } catch (_) {
    return null;
  }
}

List<Map<String, dynamic>> facilityRefundRows(dynamic raw) {
  if (raw == null) return [];
  if (raw is! List) throw const FormatException('Invalid refund information.');
  final ids = <String>{};
  return raw.map((r) {
    if (r is! Map) throw const FormatException('Invalid refund information.');
    final v = Map<String, dynamic>.from(r);
    if (v['id'] is! String ||
        (v['id'] as String).isEmpty ||
        !ids.add(v['id']) ||
        v['billId'] is! String ||
        v['amountMinor'] is! int ||
        v['amountMinor'] <= 0 ||
        v['payoutAtMs'] is! int ||
        v['payoutAtMs'] < 0 ||
        !['cash', 'bank_transfer', 'upi'].contains(v['payoutMethod'])) {
      throw const FormatException('Invalid refund information.');
    }
    return v;
  }).toList();
}

List<Map<String, dynamic>> statementFacilityRefunds(
  Map<String, dynamic>? activity,
  Iterable<Map<String, dynamic>> linked,
) {
  final rows = <String, Map<String, dynamic>>{};
  for (final r in [...facilityRefundRows(activity?['refunds']), ...linked]) {
    rows[r['id'] as String] = r;
  }
  return rows.values.toList();
}

/// Display-only status; the underlying reservation remains active until Admin acts.
bool facilityReservationExpired(Map<String, dynamic> booking, [DateTime? now]) {
  final status = booking['status']?.toString().toLowerCase();
  if (status == 'expired') return true;
  if (!['pending', 'approved', 'confirmed'].contains(status)) return false;
  final payment = booking['paymentStatus'];
  if (!['awaiting_payment', 'payment_reported'].contains(payment)) return false;
  final raw = booking['reservationExpiresAt'];
  final deadline = raw is Timestamp ? raw.toDate() : raw is DateTime ? raw : null;
  return deadline != null && !deadline.isAfter(now ?? DateTime.now());
}

String facilityBookingStatus(Map<String, dynamic> booking, [DateTime? now]) {
  if (facilityReservationExpired(booking, now)) return 'expired';
  final status = (booking['status']?.toString() ?? 'pending').trim().toLowerCase();
  return booking['cancellationStatus'] == 'requested' &&
          ['pending', 'approved', 'confirmed'].contains(status)
      ? 'cancellation_requested'
      : status;
}

/// Payment evidence and reservation expiry are independent display states.
String? facilityPaymentStatus(Map<String, dynamic> booking, {required bool expired}) {
  final payment = booking['paymentStatus']?.toString();
  final report = booking['paymentReport'];
  final reportStatus = report is Map ? report['status'] : null;
  if (payment == 'paid') return 'paid';
  if (payment == 'report_rejected' || reportStatus == 'rejected') return 'report_rejected';
  if (reportStatus == 'reported' || payment == 'payment_reported') return expired ? 'report_expired' : 'payment_reported';
  if (expired && ['awaiting_payment', 'expired'].contains(payment)) return 'payment_not_reported';
  return payment;
}

String facilityStatus(dynamic value) => switch (value) {
  'payment_not_reported' => 'Not reported',
  'report_expired' => 'Reported — not verified before expiry',
  'cancellation_requested' => 'Cancellation requested',
  'pending' => 'Pending',
  'confirmed' => 'Confirmed',
  'approved' => 'Approved',
  'cancelled' => 'Cancelled',
  'expired' => 'Expired',
  'awaiting_payment' => 'Awaiting payment',
  'payment_reported' => 'Payment reported — awaiting Admin verification',
  'report_rejected' => 'Payment report rejected',
  'paid' => 'Payment verified',
  'not_required' => 'Not required',
  'requested' => 'Requested',
  'reported' => 'Reported — awaiting verification',
  'rejected' => 'Rejected',
  'upi' => 'UPI',
  'bank_transfer' => 'Bank transfer',
  'cash' => 'Cash',
  _ => value?.toString().replaceAll('_', ' ') ?? 'Not recorded',
};
String facilityDate(DateTime value) {
  final v = value.toLocal();
  final hour = v.hour % 12 == 0 ? 12 : v.hour % 12;
  return '${v.day.toString().padLeft(2, '0')}/${v.month.toString().padLeft(2, '0')}/${v.year} '
      '$hour:${v.minute.toString().padLeft(2, '0')} ${v.hour >= 12 ? 'PM' : 'AM'}';
}

/// Format a community calendar date without converting it to device time.
String facilityDayLabel(String key) {
  final match = RegExp(r'^(\d{4})-(\d{2})-(\d{2})$').firstMatch(key);
  return match == null ? key : '${match[3]}/${match[2]}/${match[1]}';
}

String facilityPeopleLabel(dynamic value) {
  final count = value ?? 1;
  return '$count ${count.toString() == '1' ? 'person' : 'people'}';
}

String? _facilityClock(String text) {
  final m = RegExp(
    r'^(\d{1,2})(?::(\d{2}))?\s*(AM|PM)?$',
    caseSensitive: false,
  ).firstMatch(text.trim());
  if (m == null) return null;
  final hour = int.parse(m[1]!);
  final minute = int.parse(m[2] ?? '0');
  final period = m[3]?.toUpperCase();
  if (minute > 59 ||
      (period != null && (hour < 1 || hour > 12)) ||
      (period == null && hour > 23)) {
    return null;
  }
  final h12 = period != null ? hour : (hour % 12 == 0 ? 12 : hour % 12);
  final suffix = period ?? (hour >= 12 ? 'PM' : 'AM');
  return '$h12:${minute.toString().padLeft(2, '0')} $suffix';
}

/// "6:00 AM – 7:00 AM". Unrecognised slot labels are returned unchanged.
String facilityTimeSlot(String? slot) {
  final raw = slot?.trim() ?? '';
  final parts = raw.split(RegExp(r'\s*[-–—]\s*'));
  if (parts.length != 2) return raw;
  final hasPeriod = parts.map(
    (p) => RegExp(r'[AP]M$', caseSensitive: false).hasMatch(p.trim()),
  );
  if (hasPeriod.toSet().length != 1) return raw;
  final start = _facilityClock(parts[0]), end = _facilityClock(parts[1]);
  return start == null || end == null ? raw : '$start – $end';
}
