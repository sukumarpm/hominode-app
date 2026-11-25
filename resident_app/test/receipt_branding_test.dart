import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:resident_app/receipt_screen.dart';

const longName = 'Green Wave Residences and Riverside Community Association';

Receipt receipt({String name = longName, bool v2 = true}) => Receipt(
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
  totalAmountMinor: v2 ? 125000 : null,
  allocations: v2 ? const [ReceiptAllocation(amountMinor: 100000)] : const [],
  excessCreditMinor: v2 ? 25000 : 0,
);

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
            app(ReceiptScreen(receipt: receipt()), scale: scale),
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
