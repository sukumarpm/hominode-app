import 'dart:typed_data';

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';

import 'receipt_screen.dart' show saveAndOpenPdf, saveReceiptPdf;
import 'src/services/resident_billing_statement_service.dart';
import 'src/services/tenant_resolution_service.dart';
import 'src/utils/bill_reference.dart';
import 'src/widgets/billing_statement_header.dart';

/// A read-only bill preview backed by the resident's authorized statement.
/// It is labelled an invoice only if issuance stored a real invoice number.
/// This screen never creates or allocates invoice numbers and never changes
/// payment status.
class ResidentBillInvoiceScreen extends StatefulWidget {
  const ResidentBillInvoiceScreen({
    super.key,
    required this.bill,
    required this.communityId,
    required this.residentId,
    this.tenant,
  });

  final ResidentStatementBill bill;
  final String communityId;
  final String residentId;
  final TenantContext? tenant;

  @override
  State<ResidentBillInvoiceScreen> createState() =>
      _ResidentBillInvoiceScreenState();
}

class _ResidentBillInvoiceScreenState extends State<ResidentBillInvoiceScreen> {
  late final Future<Uint8List> _bytes = _generatePdf();
  bool _busy = false;

  String get _documentTitle =>
      widget.bill.invoiceNumber == null ? 'Bill Statement' : 'Invoice';

  // Format the existing minor units exactly; never round through a double.
  String _amount(int minor) =>
      'INR ${NumberFormat('#,##0', 'en_US').format(minor ~/ 100)}.'
      '${(minor % 100).toString().padLeft(2, '0')}';

  pw.Widget _cell(
    String value, {
    bool right = false,
    bool bold = false,
    bool amount = false,
    PdfColor? color,
  }) {
    final text = pw.Text(
      value,
      textAlign: right ? pw.TextAlign.right : pw.TextAlign.left,
      maxLines: amount ? 1 : null,
      style: pw.TextStyle(
        fontSize: 10,
        fontWeight: bold ? pw.FontWeight.bold : pw.FontWeight.normal,
        color: color ?? PdfColors.grey900,
      ),
    );
    return pw.Padding(
      padding: const pw.EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      child: amount
          ? pw.Align(
              alignment: pw.Alignment.centerRight,
              child: pw.FittedBox(fit: pw.BoxFit.scaleDown, child: text),
            )
          : text,
    );
  }

  pw.TableRow _summaryRow(
    String label,
    String value, {
    bool highlight = false,
    bool amount = true,
  }) => pw.TableRow(
    decoration: pw.BoxDecoration(
      color: highlight ? PdfColors.blue50 : PdfColors.white,
    ),
    children: [
      _cell(
        label,
        bold: highlight,
        color: highlight ? PdfColors.blue800 : null,
      ),
      _cell(
        value,
        right: true,
        bold: highlight,
        amount: amount,
        color: highlight ? PdfColors.blue800 : null,
      ),
    ],
  );

  pw.Widget _detail(String label, String value) => pw.Padding(
    padding: const pw.EdgeInsets.only(bottom: 6),
    child: pw.Row(
      crossAxisAlignment: pw.CrossAxisAlignment.start,
      children: [
        pw.SizedBox(
          width: 88,
          child: pw.Text(
            label,
            style: const pw.TextStyle(fontSize: 10, color: PdfColors.grey700),
          ),
        ),
        pw.Expanded(
          child: pw.Text(value, style: const pw.TextStyle(fontSize: 10)),
        ),
      ],
    ),
  );

  Future<Uint8List> _generatePdf() async {
    final bill = widget.bill;
    final document = pw.Document();
    document.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.all(36),
        build: (_) => [
          if (bill.invoiceNumber == null)
            buildBillingStatementPdfHeader(
              communityName: statementCommunityName(
                widget.tenant,
                widget.communityId,
              ),
              period: bill.billingPeriod,
            )
          else
            pw.Row(
              mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
              children: [
                pw.Text(
                  'HOMINODE',
                  style: pw.TextStyle(
                    fontSize: 22,
                    fontWeight: pw.FontWeight.bold,
                    color: PdfColors.blue800,
                  ),
                ),
                pw.Text(
                  _documentTitle.toUpperCase(),
                  style: pw.TextStyle(
                    fontSize: 17,
                    fontWeight: pw.FontWeight.bold,
                  ),
                ),
              ],
            ),
          for (final refund in bill.facilityRefunds)
            pw.Text(
              'Exceptional refund paid externally: INR ${((refund['amountMinor'] as num) / 100).toStringAsFixed(2)} · ${refund['payoutMethod']} · ${DateTime.fromMillisecondsSinceEpoch(refund['payoutAtMs'] as int).toUtc().toIso8601String()}. Original invoice and paid allocation remain unchanged.',
            ),
          pw.Divider(color: PdfColors.blue700),
          pw.SizedBox(height: 14),
          _detail('Bill period', bill.billingPeriod),
          _detail('Due date', bill.dueDateKey),
          _detail(
            bill.invoiceNumber == null ? 'Bill reference' : 'Invoice number',
            bill.invoiceNumber ?? billDisplayReference(bill.billId),
          ),
          pw.SizedBox(height: 14),
          pw.Text(
            'Charge breakdown',
            style: pw.TextStyle(
              fontSize: 12,
              fontWeight: pw.FontWeight.bold,
              color: PdfColors.blue800,
            ),
          ),
          pw.SizedBox(height: 8),
          pw.Table(
            columnWidths: const {
              0: pw.FlexColumnWidth(3),
              1: pw.FlexColumnWidth(2),
            },
            border: pw.TableBorder.all(color: PdfColors.grey300, width: .5),
            children: [
              pw.TableRow(
                decoration: const pw.BoxDecoration(color: PdfColors.grey100),
                children: [
                  _cell('Charge', bold: true),
                  _cell('Amount', right: true, bold: true),
                ],
              ),
              ...bill.chargeLines.map(
                (line) => pw.TableRow(
                  children: [
                    _cell(line.label),
                    _cell(_amount(line.amountMinor), right: true, amount: true),
                  ],
                ),
              ),
            ],
          ),
          pw.SizedBox(height: 18),
          pw.Text(
            'Statement summary',
            style: pw.TextStyle(
              fontSize: 12,
              fontWeight: pw.FontWeight.bold,
              color: PdfColors.blue800,
            ),
          ),
          pw.SizedBox(height: 8),
          pw.Table(
            columnWidths: const {
              0: pw.FlexColumnWidth(3),
              1: pw.FlexColumnWidth(2),
            },
            border: pw.TableBorder.all(color: PdfColors.grey300, width: .5),
            children: [
              _summaryRow('Total billed', _amount(bill.amountMinor)),
              _summaryRow(
                'Payments applied',
                _amount(bill.paidAllocationMinor),
              ),
              _summaryRow('Credit applied', _amount(bill.creditAppliedMinor)),
              _summaryRow(
                'Outstanding',
                _amount(bill.outstandingMinor),
                highlight: true,
              ),
              _summaryRow(
                'Payment status',
                bill.status
                    .split('_')
                    .map(
                      (word) => word.isEmpty
                          ? word
                          : '${word[0].toUpperCase()}${word.substring(1)}',
                    )
                    .join(' '),
                amount: false,
              ),
            ],
          ),
          pw.SizedBox(height: 20),
          pw.Text(
            'This is a read-only bill document. Official payment receipts are available separately after verified settlement.',
            style: const pw.TextStyle(fontSize: 9, color: PdfColors.grey700),
          ),
          pw.SizedBox(height: 12),
          pw.Divider(color: PdfColors.grey300, thickness: .5),
          // Keep canonical IDs available for reconciliation without making them
          // the resident-facing identity. No display identity is in this payload.
          pw.Text(
            'Reconciliation details',
            style: const pw.TextStyle(fontSize: 7, color: PdfColors.grey600),
          ),
          pw.Text(
            'Community ID: ${widget.communityId}',
            style: const pw.TextStyle(fontSize: 7, color: PdfColors.grey600),
          ),
          pw.Text(
            'Resident ID: ${widget.residentId}',
            style: const pw.TextStyle(fontSize: 7, color: PdfColors.grey600),
          ),
        ],
      ),
    );
    return document.save();
  }

  String get _filename {
    final ref =
        widget.bill.invoiceNumber ?? billDisplayReference(widget.bill.billId);
    final safe = ref.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');
    return 'bill_$safe.pdf';
  }

  Future<void> _download() => _action((bytes) async {
    // The receipt bridge publishes to MediaStore on Android 10+ and uses
    // Android's permission-free document picker on older supported devices.
    final location = await saveReceiptPdf(bytes, _filename);
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(
            location == null ? 'PDF save cancelled.' : 'PDF saved: $location',
          ),
        ),
      );
  }, download: true);

  Future<void> _action(
    Future<void> Function(Uint8List) operation, {
    bool download = false,
  }) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await operation(await _bytes);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(
              content: Text(
                download
                    ? 'Unable to download PDF. Please try again.'
                    : 'Unable to complete the PDF action.',
              ),
              action: download
                  ? SnackBarAction(label: 'Retry', onPressed: _download)
                  : null,
            ),
          );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text('$_documentTitle Preview')),
    body: PdfPreview(
      build: (_) => _bytes,
      allowPrinting: false,
      allowSharing: false,
      canChangeOrientation: false,
      canChangePageFormat: false,
      useActions: false,
    ),
    bottomNavigationBar: SafeArea(
      minimum: const EdgeInsets.all(16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: _busy
                      ? null
                      : () => _action(
                          (bytes) => Printing.sharePdf(
                            bytes: bytes,
                            filename: _filename,
                          ),
                        ),
                  icon: const Icon(Icons.share_outlined),
                  label: const Text('Share'),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: FilledButton.icon(
                  onPressed: _busy
                      ? null
                      : defaultTargetPlatform == TargetPlatform.android
                      ? _download
                      : () => _action(
                          (bytes) => saveAndOpenPdf(bytes, _filename),
                        ),
                  icon: const Icon(Icons.download_outlined),
                  label: Text(
                    _busy
                        ? 'Working...'
                        : defaultTargetPlatform == TargetPlatform.android
                        ? 'Download PDF'
                        : 'Save / Print',
                  ),
                ),
              ),
            ],
          ),
          if (defaultTargetPlatform == TargetPlatform.android)
            TextButton.icon(
              onPressed: _busy
                  ? null
                  : () => _action((bytes) async {
                      await Printing.layoutPdf(onLayout: (_) async => bytes);
                    }),
              icon: const Icon(Icons.print_outlined),
              label: const Text('Print'),
            ),
        ],
      ),
    ),
  );
}
