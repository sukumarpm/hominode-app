import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdf/pdf.dart';
import 'package:printing/printing.dart';
import 'package:resident_app/receipt_screen.dart';
import 'package:resident_app/resident_bill_invoice_screen.dart';
import 'package:resident_app/src/services/resident_billing_statement_service.dart';
import 'package:resident_app/src/utils/bill_reference.dart';

const longName = 'Green Wave Residences and Riverside Community Association';

Receipt receipt({String name = longName, bool v2 = true, String? verifiedBy}) =>
    Receipt(
      transactionId: 'TXN-ORIGINAL-123',
      dateTime: DateTime(2026, 11, 15, 10, 30),
      residentName: 'Resident Name',
      flatNumber: 'A101',
      paymentMethod: 'UPI',
      totalAmount: 1250,
      billPeriod: 'November 2026',
      billItems: [BillItem(label: 'Maintenance', amount: 1250)],
      societyName: name,
      societyAddress: 'Community Address',
      contactEmail: 'office@example.com',
      contactPhone: '1234567890',
      isBillingV2: v2,
      receiptNumber: v2 ? 'HOMINODE-V2-tx-123' : null,
      paymentReference: v2 ? 'UPI-REFERENCE-123' : null,
      verifiedBy: verifiedBy,
      totalAmountMinor: v2 ? 125000 : null,
      allocations: v2
          ? const [ReceiptAllocation(amountMinor: 100000)]
          : const [],
      excessCreditMinor: v2 ? 25000 : 0,
    );

String pdfDrawingCommands(Uint8List bytes) =>
    RegExp(
          r'/Filter\s*/FlateDecode[^>]*>>\s*stream\r?\n(.*?)\r?\nendstream',
          dotAll: true,
        )
        .allMatches(latin1.decode(bytes))
        .map((match) => latin1.decode(zlib.decode(latin1.encode(match[1]!))))
        .where((stream) => RegExp(r'/F\d+\s+[\d.]+\s+Tf').hasMatch(stream))
        .expand(
          (stream) => RegExp(r'BT (.*?) ET ', dotAll: true).allMatches(stream),
        )
        // A text object can split one word across kerning-adjusted string chunks.
        .map(
          (object) =>
              '(${RegExp(r'\(((?:\\.|[^\\)])*)\)').allMatches(object[1]!).map((part) => part[1]!).join()})',
        )
        .join('\n');

Widget app(Widget child, {double scale = 1}) => ScreenUtilInit(
  designSize: const Size(375, 812),
  builder: (_, _) => MaterialApp(
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(
        context,
      ).copyWith(textScaler: TextScaler.linear(scale)),
      child: child!,
    ),
    home: child,
  ),
);

void main() {
  test(
    'bundled report logo is the exact official admin report asset',
    () async {
      final data = await rootBundle.load('assets/hominode-report-logo.png');
      final official = await File(
        '../hominode-admin/admin_app/assets/images/hominode-report-logo.png',
      ).readAsBytes();
      expect(
        data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
        orderedEquals(official),
      );
    },
  );

  for (final width in [320.0, 375.0, 430.0, 768.0]) {
    for (final scale in [1.0, 1.8]) {
      testWidgets(
        'receipt branding wraps at width $width and text scale $scale',
        (tester) async {
          tester.view.devicePixelRatio = 1;
          tester.view.physicalSize = Size(width, 900);
          addTearDown(tester.view.resetDevicePixelRatio);
          addTearDown(tester.view.resetPhysicalSize);
          await tester.binding.setSurfaceSize(Size(width, 900));
          addTearDown(() => tester.binding.setSurfaceSize(null));
          await tester.pumpWidget(
            app(
              ReceiptScreen(receipt: receipt(verifiedBy: 'Auditor-42')),
              scale: scale,
            ),
          );
          await tester.pumpAndSettle();
          final heading = find.byKey(
            const ValueKey('receipt-community-heading'),
          );
          final headingText = tester.widget<Text>(heading);
          final branding = find.text('Powered by HOMINODE');
          final platform = tester.widget<Text>(branding);
          expect(headingText.data, longName);
          expect(
            headingText.style!.fontSize,
            greaterThan(platform.style!.fontSize!),
          );
          expect(headingText.maxLines, isNull);
          expect(
            tester.getBottomLeft(heading).dy,
            lessThan(
              tester
                  .getTopLeft(
                    find.descendant(
                      of: find.byType(SingleChildScrollView),
                      matching: find.text('Payment Receipt'),
                    ),
                  )
                  .dy,
            ),
          );
          expect(
            find.byWidgetPredicate(
              (widget) =>
                  widget is Image &&
                  widget.image is AssetImage &&
                  (widget.image as AssetImage).assetName ==
                      'lib/assets/branding/resident_transparent.png',
            ),
            findsOneWidget,
          );
          expect(find.text('UPI-REFERENCE-123'), findsOneWidget);
          expect(find.text('HOMINODE-V2-tx-123'), findsOneWidget);
          expect(find.text('Bill allocation 1'), findsOneWidget);
          expect(find.text('₹1000.00'), findsOneWidget);
          expect(find.text('₹250.00'), findsOneWidget);
          expect(find.text('Auditor-42'), findsOneWidget);
          expect(tester.takeException(), isNull);
        },
      );
    }
  }

  testWidgets(
    'community heading uses each receipt name and existing fallback',
    (tester) async {
      for (final name in ['Lake View Homes', 'Community']) {
        await tester.pumpWidget(
          app(
            ReceiptScreen(
              key: ValueKey(name),
              receipt: receipt(name: name),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          tester
              .widget<Text>(
                find.byKey(const ValueKey('receipt-community-heading')),
              )
              .data,
          name,
        );
      }
    },
  );

  testWidgets(
    'V2 PDF presents supplied verifier once and omits absent metadata',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(375, 812);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      await tester.binding.setSurfaceSize(const Size(375, 812));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(app(const Scaffold()));
      for (final v2 in [false, true]) {
        for (final verifier in <String?>[null, '  ', 'Auditor-42']) {
          final value = receipt(v2: v2, verifiedBy: verifier);
          final bytes = await tester.runAsync(
            () => generatePdf(
              value,
              communityName: value.societyName,
              communityAddress: value.societyAddress,
              communityEmail: value.contactEmail,
              communityPhone: value.contactPhone,
            ),
          );
          final commands = pdfDrawingCommands(bytes!);
          expect(
            RegExp(r'\(Auditor-42\)').allMatches(commands).length,
            v2 && verifier == 'Auditor-42' ? 1 : 0,
          );
          expect(
            RegExp(r'\(Verified\)').allMatches(commands).length,
            v2 && verifier == 'Auditor-42' ? 1 : 0,
          );
          expect(commands.contains('(System-generated)'), v2);
          expect(commands, isNot(contains('(digitally)')));
          expect(commands, isNot(contains('(certified)')));
          expect(
            RegExp(r'/Type\s*/Sig\b').hasMatch(latin1.decode(bytes)),
            isFalse,
          );
          expect(
            RegExp(r'/Subtype\s*/Image\b').hasMatch(latin1.decode(bytes)),
            isTrue,
          );
          expect(commands, contains('(HOMINODE)'));
          expect(commands, contains('(Green)'));
        }
      }
    },
  );

  testWidgets(
    'receipt PDF keeps allocation associations and distinct references',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(375, 812);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      await tester.binding.setSurfaceSize(const Size(375, 812));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(app(const Scaffold()));
      final value = Receipt(
        transactionId: 'tx-original',
        dateTime: DateTime(2026, 11, 29),
        residentName: 'Resident',
        flatNumber: '',
        paymentMethod: 'UPI',
        totalAmount: 0,
        billPeriod: '',
        billItems: const [],
        isBillingV2: true,
        societyName: longName,
        societyAddress: 'Community Address',
        receiptNumber: 'HOMINODE-V2-tx-original',
        paymentReference:
            'BANK-REFERENCE-WITH-A-LONG-IDENTIFIER-12345678901234567890',
        verifiedBy: 'Auditor-42',
        totalAmountMinor: 2000,
        billReferences: const ['B-FIRST', 'B-SECOND'],
        allocations: const [
          ReceiptAllocation(amountMinor: 1000, displayBillReference: 'B-FIRST'),
          ReceiptAllocation(amountMinor: 500, displayBillReference: 'B-FIRST'),
          ReceiptAllocation(amountMinor: 300, displayBillReference: 'B-SECOND'),
        ],
        excessCreditMinor: 200,
        reversedAllocationMinor: 100,
        revisionCreditIssuedMinor: 100,
      );
      final bytes = await tester.runAsync(
        () => generatePdf(
          value,
          communityName: value.societyName,
          communityAddress: value.societyAddress,
          communityEmail: 'receipt-office@example.com',
          communityPhone: '',
        ),
      );
      final commands = pdfDrawingCommands(bytes!);
      expect(commands, contains('(HOMINODE-V2-tx-original)'));
      final text = RegExp(r'\(((?:\\.|[^\\)])*)\)')
          .allMatches(commands)
          .map((match) => match[1]!)
          .join()
          .replaceAll(RegExp(r'\s'), '');
      expect(text.contains(value.paymentReference!), isTrue);
      expect(commands, isNot(contains('(Invoice)')));
      final secondAllocation = commands.lastIndexOf('(B-FIRST)');
      final thirdAllocation = commands.lastIndexOf('(B-SECOND)');
      expect(secondAllocation, greaterThan(0));
      expect(
        commands.indexOf('(5.00)', secondAllocation),
        lessThan(thirdAllocation),
      );
      expect(
        commands.indexOf('(3.00)', thirdAllocation),
        greaterThan(thirdAllocation),
      );
      expect(commands, contains('(2.00)'));
      expect(commands, contains('(20.00)'));
      expect(commands, contains('(Reversed)'));
      expect(commands, contains('(issued:)'));
      expect(RegExp(r'\(Auditor-42\)').allMatches(commands), hasLength(1));
      expect(commands, contains('(receipt-office@example.com)'));
      expect(
        RegExp(r'/Type\s*/Page\b').allMatches(latin1.decode(bytes)).length,
        greaterThan(1),
      );
      expect(
        RegExp(r'/Subtype\s*/Image\b').hasMatch(latin1.decode(bytes)),
        isTrue,
      );
    },
  );

  testWidgets(
    'official invoice numbers stay distinct from bill display references',
    (tester) async {
      const billId =
          'additional_0123456789abcdef0123456789abcdef0123456789abcdef';
      for (final number in <String?>[null, 'HN-GW-2026-000001']) {
        final bill = ResidentStatementBill(
          billId: billId,
          invoiceNumber: number,
          sourceVersion: 'billing_v2',
          billingPeriod: '2026-11',
          amountMinor: 1000,
          paidAllocationMinor: 0,
          creditAppliedMinor: 0,
          outstandingMinor: 1000,
          status: 'pending',
          dueDateKey: '2026-11-30',
          chargeLines: const [],
          settlements: const [],
        );
        await tester.pumpWidget(
          MaterialApp(
            home: ResidentBillInvoiceScreen(
              key: ValueKey(number),
              bill: bill,
              communityId: 'community-1',
              residentId: 'resident-1',
            ),
          ),
        );
        final preview = tester.widget<PdfPreview>(find.byType(PdfPreview));
        final bytes = await preview.build(PdfPageFormat.a4);
        final text = pdfDrawingCommands(bytes);
        expect(text.contains('(Invoice)'), number != null);
        expect(text, contains('(${number ?? billDisplayReference(billId)})'));
        expect(text, isNot(contains(billId)));
        expect(bill.invoiceNumber, number);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
      }
    },
  );

  testWidgets(
    'total amount stays on one line at a narrow width and enlarged text',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 900);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      await tester.binding.setSurfaceSize(const Size(320, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        app(ReceiptScreen(receipt: receipt()), scale: 1.8),
      );
      await tester.pumpAndSettle();
      final finder = find.byKey(const ValueKey('receipt-total-amount'));
      final text = tester.widget<Text>(finder);
      expect(text.data, '₹1250.00');
      final paragraph = tester.renderObject<RenderParagraph>(finder);
      final lines = paragraph.getBoxesForSelection(
        TextSelection(baseOffset: 0, extentOffset: text.data!.length),
      );
      expect(lines.map((box) => box.top).toSet(), hasLength(1));
    },
  );

  testWidgets(
    'V1 and V2 receipt PDFs generate with long dynamic community names',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(375, 812);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      await tester.binding.setSurfaceSize(const Size(375, 812));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(app(const Scaffold()));
      for (final v2 in [false, true]) {
        final value = receipt(v2: v2);
        final bytes = await tester.runAsync(
          () => generatePdf(
            value,
            communityName: value.societyName,
            communityAddress: value.societyAddress,
            communityEmail: value.contactEmail,
            communityPhone: value.contactPhone,
          ),
        );
        expect(bytes, isNotEmpty);
        final output = Platform.environment['RECEIPT_BRANDING_ARTIFACTS'];
        if (output != null) {
          await tester.runAsync(() async {
            await Directory(output).create(recursive: true);
            await File(
              '$output/receipt_${v2 ? 'v2' : 'v1'}.pdf',
            ).writeAsBytes(bytes!);
          });
        }
      }
    },
  );
}
