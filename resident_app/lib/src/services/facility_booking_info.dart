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

String facilityStatus(dynamic value) => switch (value) {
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
  _ => value?.toString().replaceAll('_', ' ') ?? 'Not recorded',
};
String facilityDate(DateTime value) =>
    '${value.toLocal().day}/${value.toLocal().month}/${value.toLocal().year} ${value.toLocal().hour.toString().padLeft(2, '0')}:${value.toLocal().minute.toString().padLeft(2, '0')}';

/// Format a community calendar date without converting it to device time.
String facilityDayLabel(String key) {
  final match = RegExp(r'^(\d{4})-(\d{2})-(\d{2})$').firstMatch(key);
  return match == null ? key : '${match[3]}/${match[2]}/${match[1]}';
}

String facilityPeopleLabel(dynamic value) {
  final count = value ?? 1;
  return '$count ${count.toString() == '1' ? 'person' : 'people'}';
}
