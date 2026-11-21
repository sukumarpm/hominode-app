import 'dart:io';

import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:admin_app/services/billing_service.dart';

Map<String, dynamic> validAdditionalBillRequest({
  String communityId = 'community-1',
  String flatId = 'flat-1',
  String idempotencyKey = 'additional_test_123',
}) {
  return {
    'communityId': communityId,
    'flatId': flatId,
    'billingPeriod': '2030-01',
    'dueDate': '2030-01-25',
    'reason': 'Lift repair',
    'idempotencyKey': idempotencyKey,
    'chargeLines': [
      {
        'lineId': 'lift-repair',
        'code': 'custom',
        'label': '  Lift   repair  ',
        'amountMinor': 250000,
      },
    ],
  };
}

void main() {
  group('Admin Billing V2 offline payment result validation', () {
    const submittedAmountMinor = 120050;
    final valid = {
      'success': true,
      'transactionId': 'transaction-1',
      'allocations': [
        {'billId': 'bill-1', 'amountMinor': 120000},
      ],
      'excessCreditMinor': 50,
      'alreadyCompleted': false,
    };

    test('normalizes a complete valid allocation result', () {
      expect(
        validateOfflinePaymentResultV2(
          valid,
          submittedAmountMinor: submittedAmountMinor,
        ),
        valid,
      );
    });

    test('rejects responses without an explicit success envelope', () {
      for (final response in [
        null,
        'success',
        {...valid, 'success': false},
      ]) {
        expect(
          () => validateOfflinePaymentResultV2(
            response,
            submittedAmountMinor: submittedAmountMinor,
          ),
          throwsFormatException,
        );
      }
    });

    test('accepts a fully allocated as resident credit result', () {
      final result = validateOfflinePaymentResultV2({
        ...valid,
        'allocations': <Map<String, dynamic>>[],
        'excessCreditMinor': submittedAmountMinor,
      }, submittedAmountMinor: submittedAmountMinor);
      expect(result['allocations'], isEmpty);
      expect(result['excessCreditMinor'], submittedAmountMinor);
    });

    test('rejects missing, blank, or malformed transaction IDs', () {
      for (final transactionId in [null, '', '  ', 'transaction/1']) {
        expect(
          () => validateOfflinePaymentResultV2({
            ...valid,
            'transactionId': transactionId,
          }, submittedAmountMinor: submittedAmountMinor),
          throwsFormatException,
        );
      }
    });

    test('rejects a missing or non-list allocations field', () {
      for (final allocations in [null, 'not a list']) {
        expect(
          () => validateOfflinePaymentResultV2({
            ...valid,
            'allocations': allocations,
          }, submittedAmountMinor: submittedAmountMinor),
          throwsFormatException,
        );
      }
    });

    test('rejects every malformed, unsafe, or duplicate allocation', () {
      final invalidAllocationLists = <List<Object?>>[
        [null],
        [
          {'billId': '', 'amountMinor': 120000},
        ],
        [
          {'billId': 'bill/1', 'amountMinor': 120000},
        ],
        [
          {'billId': 'bill-1', 'amountMinor': 0},
        ],
        [
          {'billId': 'bill-1', 'amountMinor': -1},
        ],
        [
          {'billId': 'bill-1', 'amountMinor': 1.5},
        ],
        [
          {'billId': 'bill-1', 'amountMinor': 9007199254740992},
        ],
        [
          {'billId': 'bill-1', 'amountMinor': 60000},
          {'billId': 'bill-1', 'amountMinor': 60000},
        ],
      ];
      for (final allocations in invalidAllocationLists) {
        expect(
          () => validateOfflinePaymentResultV2({
            ...valid,
            'allocations': allocations,
          }, submittedAmountMinor: submittedAmountMinor),
          throwsFormatException,
        );
      }
    });

    test('rejects invalid excess credit and alreadyCompleted values', () {
      for (final excess in [-1, 1.5, 9007199254740992]) {
        expect(
          () => validateOfflinePaymentResultV2({
            ...valid,
            'excessCreditMinor': excess,
          }, submittedAmountMinor: submittedAmountMinor),
          throwsFormatException,
        );
      }
      for (final alreadyCompleted in [null, 'false', 0]) {
        expect(
          () => validateOfflinePaymentResultV2({
            ...valid,
            'alreadyCompleted': alreadyCompleted,
          }, submittedAmountMinor: submittedAmountMinor),
          throwsFormatException,
        );
      }
    });

    test('uses exact integer arithmetic and requires the submitted total', () {
      expect(
        () => validateOfflinePaymentResultV2({
          ...valid,
          'excessCreditMinor': 49,
        }, submittedAmountMinor: submittedAmountMinor),
        throwsFormatException,
      );
      expect(
        () => validateOfflinePaymentResultV2({
          ...valid,
          'allocations': [
            {'billId': 'bill-1', 'amountMinor': 9007199254740991},
          ],
        }, submittedAmountMinor: submittedAmountMinor),
        throwsFormatException,
      );
    });
  });

  group('BillModel V2 foundation', () {
    test('classifies Monthly, Additional, Legacy, and Unknown bill kinds', () {
      final recurring = BillModel.fromMap('recurring', {
        'schemaVersion': 2,
        'billingKind': 'recurring',
        'billingPeriod': '2030-01',
        'dueDateKey': '2030-01-25',
        'amount': 2500,
        'amountMinor': 250000,
      });
      final additional = BillModel.fromMap('additional', {
        'schemaVersion': 2,
        'billingKind': 'ad_hoc',
        'billingPeriod': '2030-01',
        'dueDateKey': '2030-01-20',
        'additionalBillReason': '  Lift repair  ',
        'amount': 1500,
        'amountMinor': 150000,
      });
      final legacyAdditional = BillModel.fromMap('legacy-additional', {
        'billingKind': 'ad_hoc',
        'additionalBillReason': 'Generator charge',
        'amount': 900,
      });
      final legacy = BillModel.fromMap('legacy', {
        'status': 'paid',
        'amount': 1000,
      });
      final unknown = BillModel.fromMap('unknown', {
        'schemaVersion': 2,
        'billingKind': 'unexpected_kind',
        'amount': 777,
        'amountMinor': 77700,
      });
      final inconsistent = BillModel.fromMap('inconsistent', {
        'schemaVersion': 2,
        'amount': 444,
        'amountMinor': 44400,
      });

      expect(recurring.billingKind, 'recurring');
      expect(recurring.billingKindLabel, 'Monthly');
      expect(recurring.isAdditionalBill, isFalse);
      expect(recurring.billingPeriod, '2030-01');
      expect(recurring.dueDateKey, '2030-01-25');
      expect(recurring.amount, 2500);
      expect(recurring.amountMinor, 250000);

      expect(additional.billingKind, 'ad_hoc');
      expect(additional.billingKindLabel, 'Additional');
      expect(additional.isAdditionalBill, isTrue);
      expect(additional.normalizedAdditionalBillReason, 'Lift repair');
      expect(additional.amount, 1500);
      expect(additional.amountMinor, 150000);

      expect(legacyAdditional.isV2, isFalse);
      expect(legacyAdditional.billingKindLabel, 'Legacy');
      expect(legacyAdditional.normalizedAdditionalBillReason, '');
      expect(legacyAdditional.amount, 900);
      expect(legacy.isV2, isFalse);
      expect(legacy.billingKind, isNull);
      expect(legacy.billingKindLabel, 'Legacy');
      expect(legacy.amount, 1000);

      expect(unknown.isV2, isTrue);
      expect(unknown.billingKindLabel, 'Unknown');
      expect(unknown.amount, 777);
      expect(unknown.amountMinor, 77700);
      expect(inconsistent.isV2, isTrue);
      expect(inconsistent.billingKindLabel, 'Unknown');
      expect(inconsistent.amount, 444);
      expect(inconsistent.amountMinor, 44400);
    });

    test('detects only exact schemaVersion 2 and retains V1 behavior', () {
      final v2 = BillModel.fromMap('v2', {
        'schemaVersion': 2,
        'currency': 'INR',
        'amountMinor': 9007199254740991,
        'paidAmountMinor': 0,
        'creditAppliedMinor': 0,
        'outstandingAmountMinor': 9007199254740991,
        'currentRevisionId': 'revision-1',
        'amount': 123.45,
      });
      final v1 = BillModel.fromMap('v1', {
        'schemaVersion': '2',
        'amount': 123.45,
        'status': 'paid',
        'paymentId': 'legacy-payment',
      });

      expect(v2.isV2, isTrue);
      expect(v2.amountMinor, 9007199254740991);
      expect(v2.amount, 123.45); // Generic V1 amount remains independent.
      expect(v1.isV2, isFalse);
      expect(v1.amount, 123.45);
      expect(v1.paymentId, 'legacy-payment');
      expect(v1.toMap().containsKey('schemaVersion'), isFalse);
    });

    test('recognizes valid liabilities and settled projections', () {
      final partial = BillModel.fromMap('bill', {
        'schemaVersion': 2,
        'currency': 'INR',
        'amountMinor': 250000,
        'paidAmountMinor': 100000,
        'creditAppliedMinor': 30000,
        'outstandingAmountMinor': 120000,
        'currentRevisionId': 'revision-1',
        'status': 'partially_paid',
      });
      final zero = BillModel.fromMap('zero', {
        'schemaVersion': 2,
        'currency': 'INR',
        'amountMinor': 1000,
        'paidAmountMinor': 1000,
        'creditAppliedMinor': 0,
        'outstandingAmountMinor': 0,
        'currentRevisionId': 'revision-2',
        'status': 'partially_paid',
      });
      final paid = BillModel.fromMap('paid', {
        'schemaVersion': 2,
        'currency': 'INR',
        'amountMinor': 1000,
        'paidAmountMinor': 1000,
        'creditAppliedMinor': 0,
        'outstandingAmountMinor': 0,
        'currentRevisionId': 'revision-2',
        'status': 'paid',
      });

      expect(partial.hasValidInrV2Financials, isTrue);
      expect(partial.isCurrentV2Liability, isTrue);
      expect(partial.isSettledV2, isFalse);
      expect(zero.isCurrentV2Liability, isFalse);
      expect(zero.isSettledV2, isTrue);
      expect(paid.isSettledV2, isTrue);
    });

    test('fails closed for malformed or non-INR V2 financial data', () {
      for (final overrides in [
        {'currency': 'USD'},
        {'amountMinor': 1.5},
        {'outstandingAmountMinor': 9007199254740992},
        {'currentRevisionId': ''},
      ]) {
        final bill = BillModel.fromMap('bad', {
          'schemaVersion': 2,
          'currency': 'INR',
          'amountMinor': 1000,
          'paidAmountMinor': 0,
          'creditAppliedMinor': 0,
          'outstandingAmountMinor': 1000,
          'currentRevisionId': 'revision-1',
          'status': 'pending',
          ...overrides,
        });
        expect(bill.hasValidInrV2Financials, isFalse);
        expect(bill.isCurrentV2Liability, isFalse);
        expect(bill.formatV2MinorAmount(bill.amountMinor), 'Unavailable');
      }
    });

    test('formats safe integer minor units without double conversion', () {
      expect(formatInrMinorUnits(0), '₹0.00');
      expect(formatInrMinorUnits(123456), '₹1,234.56');
      expect(formatInrMinorUnits(123456789), '₹12,34,567.89');
      expect(formatInrMinorUnits(-1), 'Unavailable');
    });

    test('parses chargeLines safely and keeps V1 settlement fields', () {
      final bill = BillModel.fromMap('bill', {
        'schemaVersion': 2,
        'currency': 'INR',
        'amountMinor': 300,
        'paidAmountMinor': 0,
        'creditAppliedMinor': 0,
        'outstandingAmountMinor': 300,
        'currentRevisionId': 'revision-1',
        'chargeLines': [
          {'lineId': 'maintenance', 'label': 'Maintenance', 'amountMinor': 300},
          {'label': 'Malformed', 'amountMinor': 2.5},
          'not a line',
        ],
      });
      final v1 = BillModel.fromMap('legacy', {
        'status': 'paid',
        'paymentMethod': 'cash',
        'paymentReference': 'CASH-10',
        'paymentId': 'payment-1',
        'settledBy': 'admin-1',
      });

      expect(bill.chargeLines, hasLength(1));
      expect(bill.chargeLines.single.amountMinor, 300);
      expect(v1.normalizedPaymentMethod, 'Cash');
      expect(v1.paymentReference, 'CASH-10');
      expect(v1.paymentId, 'payment-1');
      expect(v1.settledBy, 'admin-1');
    });
  });

  group('Additional Bill callable V2', () {
    test('accepts a valid request and validates created response', () async {
      String? calledName;
      Map<String, dynamic>? calledPayload;
      final request = validAdditionalBillRequest();
      final service = BillingService(
        additionalBillAdminId: () => 'admin-1',
        additionalBillCommunityId: () => 'community-1',
        additionalBillCallable: (name, payload) async {
          calledName = name;
          calledPayload = Map<String, dynamic>.from(payload);
          calledPayload!['chargeLines'] = (payload['chargeLines'] as List)
              .map((line) => Map<String, dynamic>.from(line as Map))
              .toList();
          return {
            'success': true,
            'created': true,
            'existing': false,
            'billId': 'additional_${'a' * 64}',
          };
        },
      );

      final result = await service.createAdditionalBillV2(request);

      expect(calledName, 'createAdditionalBill');
      expect(calledPayload!['communityId'], 'community-1');
      expect(calledPayload!['flatId'], 'flat-1');
      expect(calledPayload!['billingPeriod'], '2030-01');
      expect(calledPayload!['dueDate'], '2030-01-25');
      expect(calledPayload!['reason'], 'Lift repair');
      expect(calledPayload!['idempotencyKey'], 'additional_test_123');
      expect(
        (calledPayload!['chargeLines'] as List).single['label'],
        'Lift repair',
      );
      expect(request['reason'], 'Lift repair');
      expect(request['chargeLines'].single['label'], '  Lift   repair  ');
      expect(result.created, isTrue);
      expect(result.existing, isFalse);
      expect(result.billId, 'additional_${'a' * 64}');
    });

    test('rejects invalid requests before invoking the callable', () async {
      for (final request in [
        {...validAdditionalBillRequest(), 'extra': true},
        validAdditionalBillRequest(communityId: ''),
        validAdditionalBillRequest(flatId: ''),
        {...validAdditionalBillRequest(), 'billingPeriod': '2030-13'},
        {...validAdditionalBillRequest(), 'dueDate': '2030-02-30'},
        {...validAdditionalBillRequest(), 'reason': ''},
        {...validAdditionalBillRequest(), 'idempotencyKey': 'short'},
        {
          ...validAdditionalBillRequest(),
          'chargeLines': [
            {
              'lineId': 'line-1',
              'code': 'custom',
              'label': 'Lift repair',
              'amountMinor': 1.5,
            },
          ],
        },
        {
          ...validAdditionalBillRequest(),
          'chargeLines': [
            {
              'lineId': 'line-1',
              'code': 'custom',
              'label': 'Lift repair',
              'amountMinor': 10000000001,
            },
          ],
        },
      ]) {
        var invoked = false;
        final service = BillingService(
          additionalBillAdminId: () => 'admin-1',
          additionalBillCommunityId: () => 'community-1',
          additionalBillCallable: (_, __) async {
            invoked = true;
            return const {};
          },
        );
        await expectLater(
          service.createAdditionalBillV2(request),
          throwsFormatException,
        );
        expect(invoked, isFalse);
      }
    });

    test('rejects malformed callable responses', () async {
      for (final response in [
        null,
        {'success': true, 'created': true, 'existing': false},
        {
          'success': true,
          'created': true,
          'existing': true,
          'billId': 'additional_${'a' * 64}',
        },
        {
          'success': true,
          'created': false,
          'existing': true,
          'billId': 'not-an-additional-bill-id',
        },
      ]) {
        final service = BillingService(
          additionalBillAdminId: () => 'admin-1',
          additionalBillCommunityId: () => 'community-1',
          additionalBillCallable: (_, __) async => response,
        );
        await expectLater(
          service.createAdditionalBillV2(validAdditionalBillRequest()),
          throwsFormatException,
        );
      }
    });

    test('idempotent replay reports existing without a fresh key', () async {
      final request = validAdditionalBillRequest();
      final firstPayload = validateAdditionalBillRequestV2(request);
      final secondPayload = validateAdditionalBillRequestV2(request);
      expect(secondPayload, firstPayload);

      final service = BillingService(
        additionalBillAdminId: () => 'admin-1',
        additionalBillCommunityId: () => 'community-1',
        additionalBillCallable: (_, payload) async {
          expect(payload, firstPayload);
          return {
            'success': true,
            'created': false,
            'existing': true,
            'billId': 'additional_${'b' * 64}',
          };
        },
      );

      final result = await service.createAdditionalBillV2(request);
      expect(result.created, isFalse);
      expect(result.existing, isTrue);
    });

    test(
      'ambiguous failure can be retried with the exact key and payload',
      () async {
        final request = validAdditionalBillRequest();
        final payloads = <Map<String, dynamic>>[];
        var attempts = 0;
        final service = BillingService(
          additionalBillAdminId: () => 'admin-1',
          additionalBillCommunityId: () => 'community-1',
          additionalBillCallable: (_, payload) async {
            attempts++;
            payloads.add(Map<String, dynamic>.from(payload));
            if (attempts == 1) {
              throw FirebaseFunctionsException(
                code: 'unavailable',
                message: 'Ambiguous connection failure',
              );
            }
            return {
              'success': true,
              'created': false,
              'existing': true,
              'billId': 'additional_${'c' * 64}',
            };
          },
        );

        await expectLater(
          service.createAdditionalBillV2(request),
          throwsA(isA<FirebaseFunctionsException>()),
        );
        final replay = await service.createAdditionalBillV2(request);
        expect(replay.existing, isTrue);
        expect(payloads, hasLength(2));
        expect(payloads.last, payloads.first);
        expect(
          payloads.last['idempotencyKey'],
          payloads.first['idempotencyKey'],
        );
      },
    );

    test(
      'changed payload with the same key remains a backend conflict',
      () async {
        final key = 'additional_test_123';
        final original = validAdditionalBillRequest(idempotencyKey: key);
        final changed = validAdditionalBillRequest(idempotencyKey: key);
        (changed['chargeLines'] as List).single['amountMinor'] = 300000;

        final service = BillingService(
          additionalBillAdminId: () => 'admin-1',
          additionalBillCommunityId: () => 'community-1',
          additionalBillCallable: (_, payload) async {
            if (payload['idempotencyKey'] == key &&
                payload['chargeLines'].single['amountMinor'] == 300000) {
              throw FirebaseFunctionsException(
                code: 'already-exists',
                message:
                    'This additional bill request identifier was already used for different details.',
              );
            }
            return {
              'success': true,
              'created': true,
              'existing': false,
              'billId': 'additional_${'d' * 64}',
            };
          },
        );

        await service.createAdditionalBillV2(original);
        await expectLater(
          service.createAdditionalBillV2(changed),
          throwsA(isA<FirebaseFunctionsException>()),
        );
      },
    );

    test(
      'rejects community mismatch without replacing backend authorization',
      () async {
        var invoked = false;
        final service = BillingService(
          additionalBillAdminId: () => 'admin-1',
          additionalBillCommunityId: () => 'community-2',
          additionalBillCallable: (_, __) async {
            invoked = true;
            return const {};
          },
        );

        await expectLater(
          service.createAdditionalBillV2(validAdditionalBillRequest()),
          throwsStateError,
        );
        expect(invoked, isFalse);
      },
    );
  });

  group('BillingService V2 callable/source contracts', () {
    final source = File('lib/services/billing_service.dart').readAsStringSync();

    test('keeps V1 proof and offline callable names unchanged', () {
      expect(source, contains("collection('payments')"));
      expect(source, contains("httpsCallable('verifyPaymentProof')"));
      expect(source, contains("httpsCallable('rejectPaymentProof')"));
      expect(source, contains("httpsCallable('recordManualPayment')"));
      expect(source, contains('Future<void> recordPayment('));
    });

    test(
      'V2 proof stream queries paymentProofsV2 scoped by community and bill',
      () {
        final start = source.indexOf(
          'Stream<Map<String, dynamic>?> streamPendingV2',
        );
        final end = source.indexOf(
          'Future<Uint8List> loadPaymentReceipt',
          start,
        );
        final method = source.substring(start, end);
        expect(method, contains("collection('paymentProofsV2')"));
        expect(
          method,
          contains("where('communityId', isEqualTo: communityId)"),
        );
        expect(method, contains("where('billId', isEqualTo: billId)"));
        expect(method, contains("data['status'] == 'pending'"));
        expect(method, contains("'id': pending.first.id"));
        expect(method, isNot(contains("collection('payments')")));
      },
    );

    test(
      'V2 verify and reject call only their V2 endpoints with validation',
      () {
        expect(source, contains("httpsCallable('verifyPaymentProofV2')"));
        expect(source, contains("httpsCallable('rejectPaymentProofV2')"));
        expect(
          source,
          contains("if (id.isEmpty) throw ArgumentError.value(paymentId"),
        );
        expect(source, contains('reason.length > 1000'));
      },
    );

    test(
      'offline V2 wrapper is resident scoped and preserves caller idempotency',
      () {
        final start = source.indexOf(
          'Future<Map<String, dynamic>> recordOfflinePaymentV2',
        );
        final end = source.indexOf('// Get all bills', start);
        final method = source.substring(start, end);
        expect(method, contains("httpsCallable('recordOfflinePaymentV2')"));
        expect(method, contains("'communityId': community"));
        expect(method, contains("'residentId': resident"));
        expect(method, contains("'amountMinor': amountMinor"));
        expect(method, contains("'paymentMethod': paymentMethod"));
        expect(method, contains("'paymentReference':"));
        expect(method, contains("'idempotencyKey': idempotencyKey"));
        expect(method, isNot(contains("'billId'")));
        expect(method, contains("{'cash', 'bank_transfer', 'cheque'}"));
        expect(method, contains('amountMinor > safeIntegerMax'));
        expect(method, contains('reference.length > 200'));
      },
    );

    test('adds no client-side V2 financial ledger writes', () {
      expect(source, isNot(contains("collection('paymentTransactions')")));
      expect(source, isNot(contains("collection('paymentAllocations')")));
      expect(source, isNot(contains("collection('residentCreditEntries')")));
      expect(
        source,
        isNot(contains("collection('residentFinancialAccounts')")),
      );
      expect(source, isNot(contains("collection('paymentSettlementsV2')")));
    });
  });
}
