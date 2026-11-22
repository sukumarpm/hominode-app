import 'dart:convert';

/// Presentation-only bill reference.
/// Never use this value for Firestore, payment, proof or reconciliation logic.
String billDisplayReference(String billId) {
  if (billId.isEmpty) return 'Reference unavailable';
  if (billId.length <= 24) return billId;

  var hash = BigInt.parse('14695981039346656037');
  final prime = BigInt.parse('1099511628211');
  final mask = (BigInt.one << 64) - BigInt.one;

  for (final byte in utf8.encode(billId)) {
    hash = ((hash ^ BigInt.from(byte)) * prime) & mask;
  }

  final suffix = hash.toRadixString(36).toUpperCase().padLeft(13, '0');
  return 'B-$suffix';
}
