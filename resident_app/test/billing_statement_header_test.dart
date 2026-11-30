import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import 'package:resident_app/resident_bill_invoice_screen.dart';
import 'package:resident_app/src/services/resident_billing_statement_service.dart';
import 'package:resident_app/src/models/community_model.dart';
import 'package:resident_app/src/models/tenant_profile.dart';
import 'package:resident_app/src/services/tenant_resolution_service.dart';
import 'package:resident_app/src/widgets/billing_statement_header.dart';

TenantContext tenant(String name) => TenantContext(
  profile: const TenantProfile(
    userId: 'resident-1',
    communityId: 'community-1',
    role: 'resident',
    isActive: true,
  ),
  community: CommunityModel(
    id: 'community-1',
    name: name,
    slug: 'community',
    websitePath: 'community',
    brandName: name,
    isActive: true,
  ),
);

void main() {
  const longName = 'Green Wave Residences and Riverside Community Association';

  test('uses only the matching resolved community and preserves fallback', () {
    expect(statementCommunityName(tenant(longName), 'community-1'), longName);
    expect(
      statementCommunityName(tenant('Another Community'), 'community-2'),
      isNull,
    );
    expect(statementCommunityName(tenant('  '), 'community-1'), isNull);
    expect(statementCommunityName(null, 'community-1'), isNull);
  });

  testWidgets('statement and invoice previews still generate their PDF bytes', (
    tester,
  ) async {
    for (final number in [null, 'INV-2026-001']) {
      final bill = ResidentStatementBill(
        billId: 'bill-reference-123',
        invoiceNumber: number,
        sourceVersion: 'v2',
        billingPeriod: '2026-11',
        amountMinor: 123456,
        paidAllocationMinor: 23456,
        creditAppliedMinor: 10000,
        outstandingMinor: 90000,
        status: 'partially_paid',
        dueDateKey: '2026-11-15',
        chargeLines: const [
          ResidentStatementChargeLine(
            lineId: 'maintenance',
            code: 'maintenance',
            label: 'Maintenance',
            amountMinor: 123456,
          ),
        ],
        settlements: const [],
      );
      await tester.pumpWidget(
        MaterialApp(
          home: ResidentBillInvoiceScreen(
            key: ValueKey(number),
            bill: bill,
            communityId: 'community-1',
            residentId: 'resident-1',
            tenant: tenant(longName),
          ),
        ),
      );
      final preview = tester.widget<PdfPreview>(find.byType(PdfPreview));
      final bytes = await preview.build(PdfPageFormat.a4);
      expect(bytes, isNotEmpty);
      final output = Platform.environment['BILLING_BRANDING_ARTIFACTS'];
      if (output != null) {
        await tester.runAsync(() async {
          await Directory(output).create(recursive: true);
          await File(
            '$output/resident_${number == null ? 'statement' : 'invoice'}.pdf',
          ).writeAsBytes(bytes);
        });
      }
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('long details and large exact amounts fit V1 and V2 statement PDFs', (
    tester,
  ) async {
    for (final source in ['legacy_v1', 'billing_v2']) {
      final bill = ResidentStatementBill(
        billId:
            'canonical-bill-reference-with-a-very-long-opaque-identifier-1234567890',
        sourceVersion: source,
        billingPeriod: '2026-11',
        amountMinor: 9007199254740991,
        paidAllocationMinor: 23456,
        creditAppliedMinor: 10000,
        outstandingMinor: 9007199254707535,
        status: 'partially_paid',
        dueDateKey: '2026-11-15',
        chargeLines: const [
          ResidentStatementChargeLine(
            lineId: 'maintenance',
            code: 'maintenance',
            label:
                'Maintenance and shared community services for the Riverside residential buildings',
            amountMinor: 9007199254740991,
          ),
        ],
        settlements: const [],
      );
      await tester.pumpWidget(
        MaterialApp(
          home: ResidentBillInvoiceScreen(
            key: ValueKey(source),
            bill: bill,
            communityId: 'community-1',
            residentId: 'canonical-resident-identifier-1234567890',
            tenant: tenant(longName),
          ),
        ),
      );
      final bytes = await tester
          .widget<PdfPreview>(find.byType(PdfPreview))
          .build(PdfPageFormat.a4);
      expect(bytes, isNotEmpty);
      final output = Platform.environment['BILLING_BRANDING_ARTIFACTS'];
      if (output != null) {
        await tester.runAsync(() async {
          await Directory(output).create(recursive: true);
          await File('$output/statement_$source.pdf').writeAsBytes(bytes);
        });
      }
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    }
  });

  for (final width in [320.0, 375.0, 430.0, 768.0, 1440.0]) {
    testWidgets('community heading wraps without overflow at width $width', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(Size(width, 1000));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: MediaQuery(
                data: const MediaQueryData(textScaler: TextScaler.linear(1.8)),
                child: const BillingStatementHeader(
                  communityName: longName,
                  period: 'November 2026',
                ),
              ),
            ),
          ),
        ),
      );
      final heading = tester.widget<Text>(find.text(longName));
      final platform = tester.widget<Text>(find.text('Powered by HOMINODE'));
      expect(heading.style!.fontSize, greaterThan(platform.style!.fontSize!));
      expect(heading.maxLines, isNull);
      expect(find.text('Billing Statement — November 2026'), findsOneWidget);
      expect(
        tester.getBottomLeft(find.text(longName)).dy,
        lessThanOrEqualTo(
          tester.getTopLeft(find.text('Billing Statement — November 2026')).dy,
        ),
      );
      expect(tester.takeException(), isNull);
    });
  }

  test(
    'A4 PDF header retains dynamic name, period and secondary branding',
    () async {
      for (final name in [longName, 'Lake View Homes', null]) {
        final header =
            buildBillingStatementPdfHeader(
                  communityName: name,
                  period: '2026-11',
                )
                as pw.Column;
        final texts = header.children.whereType<pw.Text>().toList();
        expect(texts.map((text) => text.text.toPlainText()), [
          name ?? 'HOMINODE',
          'Billing Statement - 2026-11',
          'Powered by HOMINODE',
        ]);
        expect(
          texts.first.text.style!.fontSize,
          greaterThan(texts.last.text.style!.fontSize!),
        );
        final pdf = pw.Document();
        pdf.addPage(
          pw.MultiPage(
            pageFormat: PdfPageFormat.a4,
            margin: const pw.EdgeInsets.all(36),
            build: (_) => [header],
          ),
        );
        final bytes = await pdf.save();
        expect(pdf.document.pdfPageList.pages, hasLength(1));
        expect(bytes, isNotEmpty);
        final output = Platform.environment['BILLING_BRANDING_ARTIFACTS'];
        if (output != null && name == longName) {
          await Directory(output).create(recursive: true);
          await File(
            '$output/resident_statement_header.pdf',
          ).writeAsBytes(bytes);
        }
      }
    },
  );
}
