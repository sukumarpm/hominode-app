import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart'
    show TargetPlatform, debugDefaultTargetPlatformOverride;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdf/pdf.dart';
import 'package:printing/printing.dart';
import 'package:resident_app/resident_bill_invoice_screen.dart';
import 'package:resident_app/src/services/resident_billing_statement_service.dart';
import 'package:resident_app/src/utils/bill_reference.dart';

const octoberBill = ResidentStatementBill(
  billId: 'october-2026',
  sourceVersion: 'billing_v2',
  billingPeriod: '2026-10',
  amountMinor: 123456,
  paidAllocationMinor: 23456,
  creditAppliedMinor: 10000,
  outstandingMinor: 90000,
  status: 'partially_paid',
  dueDateKey: '2026-10-15',
  chargeLines: [
    ResidentStatementChargeLine(
      lineId: 'maintenance',
      code: 'maintenance',
      label: 'Maintenance',
      amountMinor: 123456,
    ),
  ],
  settlements: [],
);

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const files = MethodChannel('hominode/files');
  const printing = MethodChannel('net.nfet.printing');
  var printCalls = 0;
  var shareCalls = 0;

  setUp(() {
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    printCalls = 0;
    shareCalls = 0;
    binding.defaultBinaryMessenger.setMockMethodCallHandler(printing, (
      call,
    ) async {
      if (call.method == 'printingInfo') return <String, dynamic>{};
      if (call.method == 'printPdf') {
        printCalls++;
        binding.channelBuffers.push(
          printing.name,
          const StandardMethodCodec().encodeMethodCall(
            MethodCall('onCompleted', {
              'job': call.arguments['job'],
              'completed': true,
            }),
          ),
          (_) {},
        );
        return 1;
      }
      if (call.method == 'sharePdf') shareCalls++;
      return true;
    });
  });

  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    binding.defaultBinaryMessenger.setMockMethodCallHandler(files, null);
    binding.defaultBinaryMessenger.setMockMethodCallHandler(printing, null);
  });

  Future<Uint8List> openStatement(
    WidgetTester tester, {
    ResidentStatementBill bill = octoberBill,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) {
            return Scaffold(
              body: TextButton(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => ResidentBillInvoiceScreen(
                      bill: bill,
                      communityId: 'community-1',
                      residentId: 'resident-1',
                    ),
                  ),
                ),
                child: const Text('Billing'),
              ),
            );
          },
        ),
      ),
    );
    await tester.tap(find.text('Billing'));
    await tester.pumpAndSettle();
    final preview = tester.widget<PdfPreview>(find.byType(PdfPreview));
    final bytes = await preview.build(PdfPageFormat.a4);
    await tester.pumpAndSettle();
    return bytes;
  }

  const expectedReferences = {
    'recurring': 'B-1DYWENIPXHG45',
    'additional': 'B-1MTYUHIXA4SJD',
  };
  for (final type in expectedReferences.keys) {
    testWidgets('$type bill uses the short reference in preview and download', (
      tester,
    ) async {
      final billId = '${type}_${'0123456789abcdef' * 4}';
      final reference = billDisplayReference(billId);
      expect(reference, expectedReferences[type]);
      final bill = ResidentStatementBill(
        billId: billId,
        sourceVersion: octoberBill.sourceVersion,
        billingPeriod: octoberBill.billingPeriod,
        amountMinor: octoberBill.amountMinor,
        paidAllocationMinor: octoberBill.paidAllocationMinor,
        creditAppliedMinor: octoberBill.creditAppliedMinor,
        outstandingMinor: octoberBill.outstandingMinor,
        status: octoberBill.status,
        dueDateKey: octoberBill.dueDateKey,
        chargeLines: octoberBill.chargeLines,
        settlements: octoberBill.settlements,
        facilityRefunds: const [
          {
            'id': 'refund-1',
            'billId': 'bill-1',
            'amountMinor': 5000,
            'payoutMethod': 'cash',
            'payoutAtMs': 1792368000000,
          },
        ],
      );
      final previewBytes = await openStatement(tester, bill: bill);
      // The PDF writer stores page drawing commands in Flate streams.
      final pdf = latin1.decode(previewBytes);
      final drawingCommands =
          RegExp(
                r'/Filter\s*/FlateDecode[^>]*>>\s*stream\r?\n(.*?)\r?\nendstream',
                dotAll: true,
              )
              .allMatches(pdf)
              .map(
                (match) => latin1.decode(zlib.decode(latin1.encode(match[1]!))),
              )
              .join('\n');
      expect(drawingCommands, contains('(Exceptional)'));
      expect(drawingCommands, contains('(50.00)'));
      expect(bill.paidAllocationMinor, octoberBill.paidAllocationMinor);
      expect(drawingCommands, contains('(reference)'));
      expect(drawingCommands, contains('($reference)'));
      expect(drawingCommands, isNot(contains(billId)));

      Uint8List? downloaded;
      binding.defaultBinaryMessenger.setMockMethodCallHandler(files, (
        call,
      ) async {
        expect(call.arguments['filename'], 'bill_$reference.pdf');
        downloaded = call.arguments['bytes'] as Uint8List;
        return 'Downloads/bill_$reference.pdf';
      });
      await tester.tap(find.text('Download PDF'));
      await tester.pumpAndSettle();
      expect(downloaded, orderedEquals(previewBytes));
      expect(bill.billId, billId);
      expect(printCalls, 0);
    });
  }

  testWidgets(
    'Android downloads existing October PDF repeatedly without leaving preview',
    (tester) async {
      final writes = <Uint8List>[];
      binding.defaultBinaryMessenger.setMockMethodCallHandler(files, (
        call,
      ) async {
        expect(call.method, 'savePdfToDownloads');
        expect(call.arguments['filename'], 'bill_october-2026.pdf');
        writes.add(call.arguments['bytes'] as Uint8List);
        return 'Downloads/bill_october-2026${writes.length == 1 ? '' : ' (1)'}.pdf';
      });
      final generated = await openStatement(tester);
      for (var i = 0; i < 2; i++) {
        await tester.tap(find.text('Download PDF'));
        await tester.pumpAndSettle();
        expect(find.textContaining('PDF saved: Downloads/'), findsOneWidget);
        expect(find.byType(ResidentBillInvoiceScreen), findsOneWidget);
      }
      expect(writes, hasLength(2));
      for (final bytes in writes) {
        expect(bytes, orderedEquals(generated));
        expect(String.fromCharCodes(bytes.take(5)), '%PDF-');
        expect(
          String.fromCharCodes(bytes.skip(bytes.length - 20)),
          contains('%%EOF'),
        );
      }
      expect(printCalls, 0);
      expect(shareCalls, 0);
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.text('Billing'), findsOneWidget);
    },
  );

  testWidgets(
    'pending native save blocks duplicate callbacks and reports success only on confirmation',
    (tester) async {
      final saved = Completer<String?>();
      var calls = 0;
      binding.defaultBinaryMessenger.setMockMethodCallHandler(files, (_) {
        calls++;
        return saved.future;
      });
      await openStatement(tester);
      final action = tester
          .widget<FilledButton>(find.byType(FilledButton))
          .onPressed!;
      action();
      action();
      await tester.pump();
      expect(calls, 1);
      expect(find.textContaining('PDF saved:'), findsNothing);
      expect(
        tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
        isNull,
      );
      expect(
        tester.widget<OutlinedButton>(find.byType(OutlinedButton)).onPressed,
        isNull,
      );
      expect(
        tester
            .widget<TextButton>(find.widgetWithText(TextButton, 'Print'))
            .onPressed,
        isNull,
      );
      saved.complete('Downloads/bill_october-2026.pdf');
      await tester.pumpAndSettle();
      expect(find.textContaining('PDF saved:'), findsOneWidget);
      expect(find.text('Download PDF'), findsOneWidget);
    },
  );

  testWidgets(
    'native failure gives safe feedback and Retry saves successfully',
    (tester) async {
      var attempts = 0;
      binding.defaultBinaryMessenger.setMockMethodCallHandler(files, (_) async {
        if (++attempts == 1) {
          throw PlatformException(
            code: 'SAVE_FAILED',
            message: 'private internal detail',
          );
        }
        return 'Downloads/retry.pdf';
      });
      await openStatement(tester);
      await tester.tap(find.text('Download PDF'));
      await tester.pumpAndSettle();
      expect(
        find.text('Unable to download PDF. Please try again.'),
        findsOneWidget,
      );
      expect(find.textContaining('private internal detail'), findsNothing);
      expect(find.textContaining('PDF saved:'), findsNothing);
      expect(find.byType(ResidentBillInvoiceScreen), findsOneWidget);
      await tester.tap(find.text('Retry'));
      await tester.pumpAndSettle();
      expect(attempts, 2);
      expect(find.text('PDF saved: Downloads/retry.pdf'), findsOneWidget);
      expect(printCalls, 0);
    },
  );

  testWidgets('cancelled legacy document picker allows another download', (
    tester,
  ) async {
    var attempts = 0;
    binding.defaultBinaryMessenger.setMockMethodCallHandler(files, (_) async {
      return ++attempts == 1 ? null : 'Downloads/retry.pdf';
    });
    await openStatement(tester);
    await tester.tap(find.text('Download PDF'));
    await tester.pumpAndSettle();
    expect(find.text('PDF save cancelled.'), findsOneWidget);
    expect(find.textContaining('PDF saved:'), findsNothing);
    await tester.tap(find.text('Download PDF'));
    await tester.pumpAndSettle();
    expect(attempts, 2);
    expect(find.text('PDF saved: Downloads/retry.pdf'), findsOneWidget);
  });

  testWidgets(
    'Android Print stays separate from download and Share is preserved',
    (tester) async {
      binding.defaultBinaryMessenger.setMockMethodCallHandler(
        files,
        (_) async => fail('Unexpected save'),
      );
      await openStatement(tester);
      await tester.tap(find.text('Share'));
      await tester.pumpAndSettle();
      expect(shareCalls, 1);
      await tester.tap(find.text('Print'));
      await tester.pumpAndSettle();
      expect(printCalls, 1);
    },
  );

  testWidgets(
    'iOS keeps Save / Print and Share without invoking Android downloads',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      binding.defaultBinaryMessenger.setMockMethodCallHandler(
        files,
        (_) async => fail('Unexpected Android save'),
      );
      await openStatement(tester);
      expect(find.text('Download PDF'), findsNothing);
      expect(find.text('Save / Print'), findsOneWidget);
      await tester.tap(find.text('Share'));
      await tester.pumpAndSettle();
      expect(shareCalls, 1);
      debugDefaultTargetPlatformOverride = null;
    },
  );
}
