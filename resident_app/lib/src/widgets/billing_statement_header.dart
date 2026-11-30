import 'package:flutter/material.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../services/tenant_resolution_service.dart';

/// Only reuse branding from the resolved tenant when it matches this statement.
String? statementCommunityName(TenantContext? tenant, String communityId) {
  if (tenant?.communityId != communityId) return null;
  final name = tenant?.name.trim();
  return name == null || name.isEmpty ? null : name;
}

class BillingStatementHeader extends StatelessWidget {
  const BillingStatementHeader({
    super.key,
    required this.communityName,
    required this.period,
  });

  final String? communityName;
  final String period;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Semantics(
        header: true,
        child: Text(
          communityName ?? 'HOMINODE',
          style: const TextStyle(
            fontSize: 24,
            fontWeight: FontWeight.w800,
            color: Color(0xFF0E2247),
          ),
        ),
      ),
      const SizedBox(height: 6),
      Text(
        'Billing Statement — $period',
        style: const TextStyle(fontSize: 16, color: Color(0xFF0E2247)),
      ),
      const SizedBox(height: 8),
      const Text(
        'Powered by HOMINODE',
        style: TextStyle(
          fontSize: 12,
          fontStyle: FontStyle.italic,
          color: Color(0xFF64748B),
        ),
      ),
    ],
  );
}

pw.Widget buildBillingStatementPdfHeader({
  required String? communityName,
  required String period,
}) => pw.Column(
  crossAxisAlignment: pw.CrossAxisAlignment.start,
  children: [
    pw.Text(
      communityName ?? 'HOMINODE',
      style: pw.TextStyle(
        fontSize: 24,
        fontWeight: pw.FontWeight.bold,
        color: PdfColors.blue800,
      ),
    ),
    pw.SizedBox(height: 6),
    // The built-in PDF font supports a hyphen; retain the source period verbatim.
    pw.Text(
      'Billing Statement - $period',
      style: const pw.TextStyle(fontSize: 14),
    ),
    pw.SizedBox(height: 8),
    pw.Text(
      'Powered by HOMINODE',
      style: pw.TextStyle(
        fontSize: 10,
        fontStyle: pw.FontStyle.italic,
        color: PdfColors.grey700,
      ),
    ),
  ],
);
