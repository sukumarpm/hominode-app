import 'dart:io';

import 'package:admin_app/models/admin_profile.dart';
import 'package:admin_app/models/tenant_config.dart';
import 'package:admin_app/services/admin_tenant_context.dart';
import 'package:admin_app/services/billing_service.dart';
import 'package:admin_app/services/invoice_generator_service.dart';
import 'package:admin_app/widgets/billing_statement_pdf_header.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

BillModel bill({String? number}) => BillModel(
  id: 'bill-reference-123',
  adminId: 'admin-1',
  communityId: 'community-1',
  invoiceNumber: number,
  flatId: 'flat-1',
  flatLabel: 'A101',
  residentId: 'resident-1',
  residentName: 'Resident',
  amount: 1234.56,
  month: 'November',
  year: '2026',
  type: 'maintenance',
  status: 'pending',
  billingPeriod: '2026-11',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const longName = 'Green Wave Residences and Riverside Community Association';
  final tenant = TenantConfig.fromMap('community-1', {
    'name': longName,
    'isActive': true,
  });

  test(
    'A4 header gives matching community priority and retains the official logo',
    () async {
      final logo = pw.MemoryImage(
        (await rootBundle.load(
          'assets/images/hominode-report-logo.png',
        )).buffer.asUint8List(),
      );
      for (final selected in [
        tenant,
        TenantConfig.fromMap('other', {'name': 'Wrong Community'}),
        null,
      ]) {
        final header =
            buildBillingStatementPdfHeader(
                  bill: bill(),
                  tenant: selected,
                  reportLogo: logo,
                )
                as pw.Container;
        final column = header.child! as pw.Column;
        final texts = column.children.whereType<pw.Text>().toList();
        expect(
          texts.first.text.toPlainText(),
          selected == tenant ? longName : 'HOMINODE',
        );
        expect(texts[1].text.toPlainText(), 'Billing Statement - 2026-11');
        final branding = column.children.last as pw.Row;
        expect(branding.children.whereType<pw.Image>(), hasLength(1));
        final platform = branding.children.whereType<pw.Text>().single;
        expect(platform.text.toPlainText(), 'Powered by HOMINODE');
        expect(
          texts.first.text.style!.fontSize,
          greaterThan(platform.text.style!.fontSize!),
        );
        final pdf = pw.Document();
        pdf.addPage(
          pw.Page(pageFormat: PdfPageFormat.a4, build: (_) => header),
        );
        expect(await pdf.save(), isNotEmpty);
        expect(pdf.document.pdfPageList.pages, hasLength(1));
      }
    },
  );

  test('complete legacy statement and numbered invoice still export', () async {
    final output = Platform.environment['BILLING_BRANDING_ARTIFACTS'];
    final directory = await Directory.systemTemp.createTemp(
      'billing_branding_',
    );
    addTearDown(() => directory.delete(recursive: true));
    const channel = MethodChannel('plugins.flutter.io/path_provider');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async => directory.path);
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null),
    );
    final context = AdminTenantContext.instance;
    context.configure(
      const AdminProfile(
        uid: 'admin-1',
        phoneNumber: '',
        role: 'admin',
        isActive: true,
        authorizedCommunityIds: ['community-1'],
      ),
      [tenant],
    );
    context.selectTenant(tenant);
    addTearDown(() => context.clear());
    for (final number in [null, 'INV-2026-001']) {
      final file = await InvoiceGeneratorService().generateInvoice(
        bill(number: number),
      );
      expect(await file.length(), greaterThan(1000));
      if (output != null) {
        await Directory(output).create(recursive: true);
        await file.copy(
          '$output/admin_${number == null ? 'statement' : 'invoice'}.pdf',
        );
      }
    }
  });
}
