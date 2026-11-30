import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../models/tenant_config.dart';
import '../services/billing_service.dart';

/// Branding is presentation only; the bill's period and financial data stay intact.
pw.Widget buildBillingStatementPdfHeader({
  required BillModel bill,
  required TenantConfig? tenant,
  required pw.ImageProvider reportLogo,
}) {
  final name = tenant?.communityId == bill.communityId
      ? tenant?.name.trim()
      : null;
  final period = bill.billingPeriod ?? '${bill.month} ${bill.year}'.trim();
  return pw.Container(
    padding: const pw.EdgeInsets.only(bottom: 20),
    decoration: const pw.BoxDecoration(
      border: pw.Border(
        bottom: pw.BorderSide(color: PdfColors.blue700, width: 2),
      ),
    ),
    child: pw.Column(
      crossAxisAlignment: pw.CrossAxisAlignment.start,
      children: [
        pw.Text(
          name == null || name.isEmpty ? 'HOMINODE' : name,
          style: pw.TextStyle(
            fontSize: 24,
            fontWeight: pw.FontWeight.bold,
            color: PdfColors.blue700,
          ),
        ),
        pw.SizedBox(height: 6),
        pw.Text(
          'Billing Statement - $period',
          style: const pw.TextStyle(fontSize: 14),
        ),
        pw.SizedBox(height: 8),
        pw.Row(
          children: [
            pw.Image(reportLogo, width: 28, height: 28, fit: pw.BoxFit.contain),
            pw.SizedBox(width: 8),
            pw.Text(
              'Powered by HOMINODE',
              style: pw.TextStyle(
                fontSize: 10,
                fontStyle: pw.FontStyle.italic,
                color: PdfColors.grey700,
              ),
            ),
          ],
        ),
      ],
    ),
  );
}
