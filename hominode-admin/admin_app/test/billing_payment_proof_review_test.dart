import 'dart:async';

import 'package:admin_app/billing_screen.dart';
import 'package:admin_app/services/billing_service.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('flexible V2 payment proof review', () {
    test('maps expected settlement failures to actionable messages', () {
      expect(
        paymentVerificationErrorMessage(
          Exception('duplicate_payment_reference'),
        ),
        contains('already recorded'),
      );
      expect(
        paymentVerificationErrorMessage(Exception('Bill revision changed')),
        contains('balance changed'),
      );
      expect(
        paymentVerificationErrorMessage(Exception('Only pending proofs')),
        contains('no longer pending'),
      );
      expect(
        paymentVerificationErrorMessage(
          Exception('receipt object does not exist'),
        ),
        contains('evidence is missing'),
      );
      expect(
        paymentVerificationErrorMessage(Exception('idempotency_conflict')),
        contains('same confirmed amount'),
      );
    });

    testWidgets('requires an entered amount and explicit bank confirmation', (
      tester,
    ) async {
      int? confirmedMinor;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () async {
                  confirmedMinor = await showDialog<int>(
                    context: context,
                    builder: (_) => const FlexiblePaymentProofReviewDialog(
                      claimedAmountMinor: 123456,
                    ),
                  );
                },
                child: const Text('Open review'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open review'));
      await tester.pumpAndSettle();
      expect(find.text('Resident claim: ₹1,234.56'), findsOneWidget);
      expect(find.text('Confirm Received Amount'), findsOneWidget);
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        isEmpty,
      );
      final confirmButton = find.widgetWithText(
        ElevatedButton,
        'Confirm Received Amount',
      );
      expect(tester.widget<ElevatedButton>(confirmButton).onPressed, isNull);

      await tester.enterText(find.byType(TextField), '999.99');
      await tester.pumpAndSettle();
      expect(
        find.textContaining('This differs from the resident claim'),
        findsOneWidget,
      );
      expect(find.textContaining('₹999.99'), findsOneWidget);
      expect(tester.widget<ElevatedButton>(confirmButton).onPressed, isNull);

      await tester.tap(find.byType(CheckboxListTile));
      await tester.pumpAndSettle();
      expect(tester.widget<ElevatedButton>(confirmButton).onPressed, isNotNull);
      await tester.tap(confirmButton);
      await tester.pumpAndSettle();
      expect(confirmedMinor, 99999);
    });

    testWidgets(
      'review dialog remains readable at narrow width and large text',
      (tester) async {
        tester.view.physicalSize = const Size(320, 640);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(
          MaterialApp(
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: const TextScaler.linear(1.8)),
              child: child!,
            ),
            home: Scaffold(
              body: Builder(
                builder: (context) => TextButton(
                  onPressed: () => showDialog<void>(
                    context: context,
                    builder: (_) => const FlexiblePaymentProofReviewDialog(
                      claimedAmountMinor: 123456,
                    ),
                  ),
                  child: const Text('Open review'),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('Open review'));
        await tester.pumpAndSettle();
        expect(find.text('Resident claim: ₹1,234.56'), findsOneWidget);
        expect(find.byType(TextField), findsOneWidget);
        expect(find.text('Confirm Received Amount'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    test(
      'sends only the independently confirmed amount and stable proof ID',
      () async {
        final calls = <Map<String, dynamic>>[];
        final service = BillingService(
          paymentProofCallable: (name, payload) async {
            expect(name, 'verifyPaymentProofV2');
            calls.add(Map<String, dynamic>.from(payload));
            return {'success': true, 'transactionId': 'settlement-1'};
          },
        );

        final Future<String> first = service.verifyPaymentProofV2(
          'proof-1',
          confirmedAmountMinor: 99999,
        );
        expect(await first, 'settlement-1');
        final retry = await service.verifyPaymentProofV2(
          'proof-1',
          confirmedAmountMinor: 99999,
        );
        expect(retry, 'settlement-1');

        expect(calls, [
          {'paymentId': 'proof-1', 'confirmedAmountMinor': 99999},
          {'paymentId': 'proof-1', 'confirmedAmountMinor': 99999},
        ]);
      },
    );

    test(
      'legacy verification omits the confirmed amount and requires success response',
      () async {
        Map<String, dynamic>? sent;
        final service = BillingService(
          paymentProofCallable: (_, payload) async {
            sent = Map<String, dynamic>.from(payload);
            return {'success': true, 'transactionId': 'legacy-settlement'};
          },
        );
        expect(
          await service.verifyPaymentProofV2('legacy-proof'),
          'legacy-settlement',
        );
        expect(sent, {'paymentId': 'legacy-proof'});

        final unresolved = BillingService(
          paymentProofCallable: (_, __) async => {'success': false},
        );
        await expectLater(
          unresolved.verifyPaymentProofV2('legacy-proof'),
          throwsFormatException,
        );
      },
    );

    test(
      'returns the backend transaction ID for new and retried settlements',
      () async {
        for (final alreadyCompleted in [false, true]) {
          final service = BillingService(
            paymentProofCallable: (_, _) async => {
              'success': true,
              'transactionId': 'authoritative-transaction',
              'allocations': [
                {'billId': 'allocated-bill', 'amountMinor': 1000},
              ],
              'excessCreditMinor': 0,
              'alreadyCompleted': alreadyCompleted,
            },
          );
          expect(
            await service.verifyPaymentProofV2(
              'submitted-proof',
              confirmedAmountMinor: 1000,
            ),
            'authoritative-transaction',
          );
        }
      },
    );

    test(
      'rejects failed, pending and malformed responses without substituting identifiers',
      () async {
        for (final response in <Object?>[
          null,
          [],
          'authoritative-transaction',
          {},
          {'transactionId': 'unconfirmed-transaction'},
          {'success': false, 'transactionId': 'failed-transaction'},
          {'status': 'pending', 'paymentId': 'submitted-proof'},
          {'success': 'true', 'transactionId': 'unconfirmed-transaction'},
          {'success': true},
          {'success': true, 'transactionId': null},
          {'success': true, 'transactionId': 123},
          {'success': true, 'transactionId': {}},
          {'success': true, 'transactionId': ''},
          {'success': true, 'transactionId': '   '},
          {
            'success': true,
            'billId': 'allocated-bill',
            'paymentId': 'submitted-proof',
            'bankCreditReference': 'bank-reference',
            'invoiceNumber': 'HN-TEST-2026-000001',
            'receiptId': 'HOMINODE-V2-unconfirmed-transaction',
          },
        ]) {
          final service = BillingService(
            paymentProofCallable: (_, _) async => response,
          );
          await expectLater(
            service.verifyPaymentProofV2('submitted-proof'),
            throwsA(
              isA<FormatException>().having(
                (error) => error.message,
                'message',
                'The payment settlement response could not be confirmed.',
              ),
            ),
          );
        }
      },
    );

    test('preserves request validation before invoking verification', () async {
      var calls = 0;
      final service = BillingService(
        paymentProofCallable: (_, _) async {
          calls++;
          return {
            'success': true,
            'transactionId': 'authoritative-transaction',
          };
        },
      );
      for (final paymentId in ['', '   ']) {
        await expectLater(
          service.verifyPaymentProofV2(paymentId),
          throwsArgumentError,
        );
      }
      for (final amount in [0, -1, 9007199254740992]) {
        await expectLater(
          service.verifyPaymentProofV2(
            'submitted-proof',
            confirmedAmountMinor: amount,
          ),
          throwsArgumentError,
        );
      }
      expect(calls, 0);
      expect(
        await service.verifyPaymentProofV2(
          ' submitted-proof ',
          confirmedAmountMinor: 9007199254740991,
        ),
        'authoritative-transaction',
      );
      expect(calls, 1);
    });

    test(
      'propagates callable failures without converting them into success',
      () async {
        for (final code in [
          'permission-denied',
          'unauthenticated',
          'failed-precondition',
          'unavailable',
        ]) {
          final error = FirebaseFunctionsException(
            code: code,
            message: 'Verification failed',
          );
          final service = BillingService(
            paymentProofCallable: (_, _) async => throw error,
          );
          await expectLater(
            service.verifyPaymentProofV2('submitted-proof'),
            throwsA(same(error)),
          );
        }
      },
    );

    test(
      'await-only callers and Future<void> callbacks remain compatible',
      () async {
        final response = Completer<Object?>();
        final service = BillingService(
          paymentProofCallable: (_, _) => response.future,
        );
        Future<void> Function(String, {int? confirmedAmountMinor}) callback =
            service.verifyPaymentProofV2;
        var callerCompleted = false;
        Future<void> awaitOnlyCaller() async {
          await callback('submitted-proof', confirmedAmountMinor: 1000);
          callerCompleted = true;
        }

        final pending = awaitOnlyCaller();
        await Future<void>.delayed(Duration.zero);
        expect(callerCompleted, isFalse);
        response.complete({
          'success': true,
          'transactionId': 'authoritative-transaction',
        });
        await pending;
        expect(callerCompleted, isTrue);
      },
    );
  });
}
