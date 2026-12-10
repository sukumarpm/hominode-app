import 'package:cloud_firestore/cloud_firestore.dart' show Timestamp;

int facilityAmount(String text) {
  if (!RegExp(r'^\d+(\.\d{1,2})?$').hasMatch(text.trim())) {
    throw const FormatException(
      'Enter a positive INR amount with at most two decimals.',
    );
  }
  final parts = text.trim().split('.');
  final value =
      BigInt.parse(parts.first) * BigInt.from(100) +
      BigInt.parse(parts.length == 1 ? '0' : parts.last.padRight(2, '0'));
  if (value <= BigInt.zero || value > BigInt.from(9007199254740991)) {
    throw const FormatException('Invalid amount.');
  }
  return value.toInt();
}

Map<String, dynamic>? parseFacilityRefundActivity(dynamic value) {
  if (value == null) return null;
  final v = Map<String, dynamic>.from(value as Map);
  final gross = v['grossReceivedMinor'],
      refunds = v['facilityRefundsMinor'],
      net = v['netCollectionsMinor'];
  if (gross is! int ||
      refunds is! int ||
      net is! int ||
      gross < 0 ||
      gross > 9007199254740991 ||
      refunds > 9007199254740991 ||
      net.abs() > 9007199254740991 ||
      refunds < 0 ||
      gross - refunds != net) {
    throw const FormatException('Invalid refund report.');
  }
  return v;
}

String facilityMoney(int value) =>
    '${value < 0 ? '-' : ''}₹${value.abs() ~/ 100}.${(value.abs() % 100).toString().padLeft(2, '0')}';

String facilityReportText(dynamic raw) {
  final v = parseFacilityRefundActivity(raw);
  return v == null
      ? 'Refund reporting unavailable'
      : 'Gross collections: ${facilityMoney(v['grossReceivedMinor'] as int)} · Facility refunds: ${facilityMoney(v['facilityRefundsMinor'] as int)} · Net collections: ${facilityMoney(v['netCollectionsMinor'] as int)}';
}

/// Payment evidence and reservation expiry are independent display states.
String? facilityPaymentStatus(Map<String, dynamic> booking, {required bool expired}) {
  final payment = booking['paymentStatus']?.toString();
  final report = booking['paymentReport'];
  final reportStatus = report is Map ? report['status'] : null;
  if (payment == 'paid') return 'paid';
  if (payment == 'report_rejected' || reportStatus == 'rejected') return 'report_rejected';
  if (reportStatus == 'reported' || payment == 'payment_reported') return 'payment_reported';
  if (expired && ['awaiting_payment', 'expired'].contains(payment)) return 'payment_not_reported';
  return payment;
}

String facilityStatus(dynamic value) => switch (value) {
  'payment_not_reported' => 'Not reported',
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
String facilityDate(DateTime value) {
  final v = value.toLocal();
  final hour = v.hour % 12 == 0 ? 12 : v.hour % 12;
  return '${v.day.toString().padLeft(2, '0')}/${v.month.toString().padLeft(2, '0')}/${v.year} '
      '$hour:${v.minute.toString().padLeft(2, '0')} ${v.hour >= 12 ? 'PM' : 'AM'}';
}

/// Formats a canonical YYYY-MM-DD booking day as DD/MM/YYYY without any
/// timezone conversion. Returns an empty string for anything else.
String facilityBookingDate(String? key) {
  final m = RegExp(r'^(\d{4})-(\d{2})-(\d{2})$').firstMatch(key?.trim() ?? '');
  return m == null ? '' : '${m[3]}/${m[2]}/${m[1]}';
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
  final hasPeriod = parts.map((p) => RegExp(r'[AP]M$', caseSensitive: false).hasMatch(p.trim()));
  if (hasPeriod.toSet().length != 1) return raw;
  final start = _facilityClock(parts[0]), end = _facilityClock(parts[1]);
  return start == null || end == null ? raw : '$start – $end';
}

String facilityPaymentMethod(dynamic value) {
  final method = value?.toString().trim().toLowerCase() ?? '';
  return switch (method) {
    '' => 'Not recorded',
    'upi' => 'UPI',
    'bank_transfer' => 'Bank transfer',
    'cash' => 'Cash',
    _ => method[0].toUpperCase() + method.substring(1).replaceAll('_', ' '),
  };
}

String facilityPeople(int count) => count == 1 ? '1 person' : '$count people';

/// Mirrors the Admin eligibility rule: reported payments hold the reservation
/// until booking start; otherwise the payment deadline applies.
bool facilityReservationExpired(Map<String, dynamic> b, [DateTime? now]) {
  final status = b['status']?.toString().toLowerCase();
  if (status == 'expired') return true;
  if (status != null && !['pending', 'approved', 'confirmed'].contains(status)) return false;
  final raw = b['paymentStatus'] == 'payment_reported'
      ? b['bookingStartAt']
      : b['reservationExpiresAt'];
  if (!['awaiting_payment', 'payment_reported'].contains(b['paymentStatus']) ||
      raw is! Timestamp) {
    return false;
  }
  return !raw.toDate().isAfter(now ?? DateTime.now());
}
