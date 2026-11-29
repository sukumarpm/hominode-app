import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:resident_app/src/services/resident_billing_v2_receipt_service.dart';

void main() {
  test(
    'unchanged strict Resident parser accepts actual backend Resident output',
    () async {
      final result = await Process.run('node', [
        '../functions/test/exportResidentReceiptContract.cjs',
      ]);
      expect(result.exitCode, 0, reason: result.stderr.toString());
      final value =
          jsonDecode(result.stdout.toString()) as Map<String, dynamic>;
      expect(value.containsKey('resident'), false);
      final parsed = ResidentBillingV2Receipt.fromResponse(value);
      expect(parsed.transactionId, value['transactionId']);
      expect(parsed.moneyReceivedMinor, value['moneyReceivedMinor']);
    },
  );
}
