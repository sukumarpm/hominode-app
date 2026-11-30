import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:resident_app/src/services/resident_billing_v2_receipt_service.dart';
import 'package:resident_app/src/utils/bill_reference.dart';

Map<String, dynamic> _response({
  int money = 1250,
  int allocated = 1000,
  int excess = 250,
  Object? reference = 'UPI-REFERENCE-7',
  String status = 'verified',
}) => {
  'success': true,
  'schemaVersion': 1,
  'receiptId': 'HOMINODE-V2-tx-7',
  'transactionId': 'tx-7',
  'community': {
    'communityId': 'community-1',
    'name': 'Green Wave Residences',
    'address': 'Community Address',
  },
  'currency': 'INR',
  'method': 'upi',
  'paymentReference': reference,
  'receivedAt': 1785542400000,
  'moneyReceivedMinor': money,
  'confirmedAmountMinor': money,
  'claimedAmountMinor': 1200,
  'amountMismatch': money != 1200,
  'confirmation': <String, dynamic>{
    'status': status,
    'verifiedAt': 1785542401000,
    'verifiedBy': 'Community Admin',
  },
  'allocations': [
    {
      'billId': 'internal-bill-1',
      'amountMinor': allocated,
      'allocatedAt': 1785542400000,
    },
  ],
  'allocatedAmountMinor': allocated,
  'excessCreditMinor': excess,
  'reconciliation': {
    'confirmedAmountMinor': money,
    'allocatedAmountMinor': allocated,
    'excessCreditMinor': excess,
  },
  'accountingBasis': {
    'amountsAreMinorUnits': true,
    'allocationsAreFromThisPayment': true,
    'existingCreditApplicationsExcluded': true,
  },
  'snapshot': 'original_settlement',
  'laterAdjustments': {
    'reversedAllocationMinor': 100,
    'revisionCreditIssuedMinor': 100,
  },
};

void main() {
  test(
    'calls the receipt callable with the verified transaction ID only',
    () async {
      String? callableName;
      Map<String, dynamic>? payload;
      final service = ResidentBillingV2ReceiptService(
        callable: (name, request) async {
          callableName = name;
          payload = request;
          return _response();
        },
      );

      final receipt = await service.getReceipt('tx-7');

      expect(callableName, 'getResidentBillingV2Receipt');
      expect(payload, {'transactionId': 'tx-7'});
      expect(receipt.moneyReceivedMinor, 1250);
      expect(receipt.claimedAmountMinor, 1200);
      expect(receipt.paymentReference, 'UPI-REFERENCE-7');
      expect(receipt.communityName, 'Green Wave Residences');
      expect(receipt.receiptId, 'HOMINODE-V2-tx-7');
      expect(receipt.transactionId, 'tx-7');
      expect(receipt.verifiedBy, 'Community Admin');
      expect(receipt.allocations.single.amountMinor, 1000);
      expect(receipt.excessCreditMinor, 250);
      expect(receipt.reversedAllocationMinor, 100);
      expect(receipt.revisionCreditIssuedMinor, 100);
    },
  );

  test('accepts optional A-shaped identity without changing receipt data', () {
    for (final resident in [
      {'name': 'Resident Name', 'unit': 'A-101'},
      {'name': null, 'unit': null},
    ]) {
      final receipt = ResidentBillingV2Receipt.fromResponse(
        _response()..['resident'] = resident,
      );
      expect(receipt.moneyReceivedMinor, 1250);
      expect(
        receipt.allocations.single.displayBillReference,
        'internal-bill-1',
      );
      expect(receipt.verifiedBy, 'Community Admin');
      expect(receipt.paymentReference, 'UPI-REFERENCE-7');
    }
  });

  test(
    'missing identity and missing or null verifier metadata stay optional',
    () {
      for (final omitVerifier in [true, false]) {
        final response = _response();
        final confirmation = response['confirmation'] as Map<String, dynamic>;
        if (omitVerifier) {
          confirmation.remove('verifiedBy');
        } else {
          confirmation['verifiedBy'] = null;
        }
        final receipt = ResidentBillingV2Receipt.fromResponse(response);
        expect(receipt.verifiedBy, isNull);
        expect(receipt.verifiedAt, 1785542401000);
        expect(receipt.moneyReceivedMinor, 1250);
      }
    },
  );

  test(
    'retains supplied verifier metadata without inventing or replacing it',
    () {
      final response = _response();
      (response['confirmation'] as Map)['verifiedBy'] =
          'Recorded by Community Admin';
      expect(
        ResidentBillingV2Receipt.fromResponse(response).verifiedBy,
        'Recorded by Community Admin',
      );
    },
  );

  test(
    'preserves multi-bill order, display references and excess reconciliation',
    () {
      final response = _response(money: 2000, allocated: 1800, excess: 200);
      const longId = 'internal-bill-with-a-long-server-owned-identifier';
      response['allocations'] = [
        {'billId': longId, 'amountMinor': 1000, 'allocatedAt': 1785542400000},
        {
          'billId': 'additional-bill-2',
          'amountMinor': 800,
          'allocatedAt': 1785542400000,
        },
      ];
      final receipt = ResidentBillingV2Receipt.fromResponse(response);
      expect(receipt.allocations.map((a) => a.displayBillReference), [
        billDisplayReference(longId),
        'additional-bill-2',
      ]);
      expect(receipt.allocations.map((a) => a.amountMinor), [1000, 800]);
      expect(
        receipt.allocations.fold<int>(0, (sum, a) => sum + a.amountMinor) +
            receipt.excessCreditMinor,
        receipt.moneyReceivedMinor,
      );
    },
  );

  test(
    'parses actual B backend projections for every accepted payment method',
    () async {
      final result = await Process.run('node', [
        '../functions/test/helpers/export_resident_receipt_contract.cjs',
      ]);
      expect(result.exitCode, 0, reason: '${result.stderr}');
      final responses =
          jsonDecode(result.stdout as String) as Map<String, dynamic>;
      expect(responses.keys.toSet(), {
        'upi',
        'cash',
        'bank_transfer',
        'cheque',
      });
      for (final entry in responses.entries) {
        final receipt = ResidentBillingV2Receipt.fromResponse(entry.value);
        expect(receipt.method, entry.key);
        expect(receipt.moneyReceivedMinor, 2000);
        expect(receipt.allocatedAmountMinor, 1800);
        expect(receipt.excessCreditMinor, 200);
        expect(receipt.allocations.map((a) => a.amountMinor), [1000, 800]);
        expect(
          receipt.verifiedBy,
          entry.key == 'upi'
              ? 'Community Admin'
              : 'Recorded by Community Admin',
        );
        expect(
          receipt.paymentReference,
          entry.key == 'upi' ? 'BANK-REFERENCE' : null,
        );
        expect((entry.value as Map).containsKey('resident'), isFalse);
      }
    },
  );

  test('rejects malformed extensions, amounts and receipt payloads', () {
    final invalidResponses = <Map<String, dynamic>>[
      _response()..['resident'] = null,
      _response()..['resident'] = {'name': 42, 'unit': 'A-101'},
      _response()..['resident'] = {'name': 'Name', 'unit': []},
      _response()
        ..['resident'] = {'name': 'Name', 'unit': 'A-101', 'phone': 'private'},
      _response()..['unexpected'] = true,
      _response()..['method'] = 'razorpay',
      _response()..['moneyReceivedMinor'] = '1250',
      _response()..['confirmedAmountMinor'] = 1250.5,
      _response()..['allocatedAmountMinor'] = -1000,
      _response()..['moneyReceivedMinor'] = 9007199254740992,
      _response()..['amountMismatch'] = 'false',
    ];
    for (final value in [42, {}, []]) {
      final response = _response();
      (response['confirmation'] as Map)['verifiedBy'] = value;
      invalidResponses.add(response);
    }
    for (final amount in [0, -1, 1000.5, '1000', 9007199254740992]) {
      final response = _response();
      ((response['allocations'] as List).single as Map)['amountMinor'] = amount;
      invalidResponses.add(response);
    }
    final wrongAllocation = _response();
    ((wrongAllocation['allocations'] as List).single as Map)['amountMinor'] =
        999;
    invalidResponses.add(wrongAllocation);
    final wrongReconciliation = _response();
    (wrongReconciliation['reconciliation'] as Map)['confirmedAmountMinor'] =
        1249;
    invalidResponses.add(wrongReconciliation);
    for (final response in invalidResponses) {
      expect(
        () => ResidentBillingV2Receipt.fromResponse(response),
        throwsException,
      );
    }
  });

  test(
    'keeps missing references null and separates applied credit from received money',
    () async {
      final service = ResidentBillingV2ReceiptService(
        callable: (_, _) async => _response(reference: null),
      );
      final receipt = await service.getReceipt('tx-7');
      expect(receipt.paymentReference, isNull);
      expect(receipt.moneyReceivedMinor, 1250);
      expect(receipt.excessCreditMinor, 250);
    },
  );

  test(
    'rejects inconsistent totals and any response not marked verified',
    () async {
      for (final response in [
        _response()..['excessCreditMinor'] = 249,
        _response(status: 'pending'),
        _response()..['receiptId'] = 'invented-receipt',
      ]) {
        final service = ResidentBillingV2ReceiptService(
          callable: (_, _) async => response,
        );
        await expectLater(
          service.getReceipt('tx-7'),
          throwsA(isA<ResidentBillingV2ReceiptException>()),
        );
      }
    },
  );

  test(
    'callable authorization errors produce a safe retryable message',
    () async {
      final service = ResidentBillingV2ReceiptService(
        callable: (_, _) async =>
            throw StateError('private transaction details'),
      );
      await expectLater(
        service.getReceipt('tx-7'),
        throwsA(
          isA<ResidentBillingV2ReceiptException>().having(
            (error) => error.message,
            'safe message',
            ResidentBillingV2ReceiptService.safeErrorMessage,
          ),
        ),
      );
    },
  );
}
