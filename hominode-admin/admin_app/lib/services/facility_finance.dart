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
