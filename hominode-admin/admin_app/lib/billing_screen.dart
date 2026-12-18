library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:excel/excel.dart' as xls;
import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:intl/intl.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import 'package:share_plus/share_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'desktop/admin_desktop_page_frame.dart';
import 'services/admin_tenant_context.dart';
import 'services/billing_service.dart';
import 'services/invoice_generator_service.dart';
import 'widgets/create_monthly_bill_modal.dart';
import 'widgets/facility_reconciliation_screen.dart';
import 'widgets/create_additional_bill_modal.dart';
import 'widgets/create_billing_schedule_v2_dialog.dart';
import 'widgets/standard_bottom_nav.dart';
import 'widgets/standard_header.dart';
import 'widgets/subscription_payment_card.dart';

bool isAdminBillingHistoryBill(BillModel bill) {
  if (!bill.isV2) return bill.status == 'paid';
  return bill.hasValidInrV2Financials && bill.isSettledV2;
}

bool isAdminBillingCurrentBill(BillModel bill) {
  if (!bill.isV2) {
    return bill.status == 'pending' || bill.status == 'overdue';
  }
  // Keep malformed V2 records visible so admins see an unavailable state.
  return !isAdminBillingHistoryBill(bill);
}

// Match the status shown on the bill card, not a stale V2 status field.
String adminBillingStatus(BillModel bill) {
  if (bill.isV2 && !bill.hasValidInrV2Financials) return 'unavailable';
  if (bill.isV2 && bill.isSettledV2) return 'settled';
  if (bill.isV2 && bill.status == 'partially_paid') return 'partially_paid';
  if (!bill.isV2 && bill.status == 'paid') return 'paid';
  if (bill.status == 'overdue') return 'overdue';
  return 'pending';
}

String adminBillingStatusLabel(BillModel bill) => const {
  'pending': 'Pending',
  'overdue': 'Overdue',
  'partially_paid': 'Partially Paid',
  'paid': 'Paid',
  'settled': 'Settled',
  'unavailable': 'Unavailable',
}[adminBillingStatus(bill)]!;

bool billMatchesBillingStatus(BillModel bill, String filter) =>
    filter == 'all' || adminBillingStatus(bill) == filter;

bool billMatchesBillingSearch(BillModel bill, String rawQuery) {
  final query = rawQuery.trim().toLowerCase();
  if (query.isEmpty) return true;

  final searchableText = [
    bill.residentName,
    bill.flatLabel,
    bill.id,
    bill.month,
    bill.year,
    bill.billingPeriod ?? '',
    bill.billingKind ?? '',
    bill.billingKindLabel,
    bill.normalizedAdditionalBillReason,
    bill.status,
  ].join(' ').toLowerCase();

  return searchableText.contains(query);
}

class BillKindBadge extends StatelessWidget {
  const BillKindBadge({super.key, required this.bill});

  final BillModel bill;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
          decoration: BoxDecoration(
            color: bill.isAdditionalBill
                ? const Color(0xFFFFF7ED)
                : const Color(0xFFEFF6FF),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: bill.isAdditionalBill
                  ? const Color(0xFFFDBA74)
                  : const Color(0xFFBFDBFE),
            ),
          ),
          child: Text(
            '${bill.billingKindLabel} Bill',
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w600,
              color: bill.isAdditionalBill
                  ? const Color(0xFFC2410C)
                  : const Color(0xFF0E4778),
            ),
          ),
        ),
        if (bill.normalizedAdditionalBillReason.isNotEmpty) ...[
          const SizedBox(height: 6),
          Text(
            bill.normalizedAdditionalBillReason,
            style: const TextStyle(
              fontSize: 12,
              color: Color(0xFF6B7280),
            ),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
        ],
      ],
    );
  }
}

const _maxSafeMinorAmount = 9007199254740991;

int? parseInrRupeesToMinorUnits(String input) {
  final match = RegExp(r'^(\d+)(?:\.(\d{1,2}))?$').firstMatch(input.trim());
  if (match == null) return null;
  final wholeRupees = int.tryParse(match.group(1)!);
  if (wholeRupees == null || wholeRupees > _maxSafeMinorAmount ~/ 100) {
    return null;
  }
  final paiseText = (match.group(2) ?? '').padRight(2, '0');
  final minorUnits = wholeRupees * 100 + (int.tryParse(paiseText) ?? 0);
  if (minorUnits <= 0 || minorUnits > _maxSafeMinorAmount) return null;
  return minorUnits;
}

String paymentVerificationErrorMessage(Object error) {
  final message = error.toString().toLowerCase();
  if (message.contains('duplicate_payment_reference') ||
      message.contains('reference is already recorded')) {
    return 'This payment reference is already recorded for the resident account. Check the bank record before retrying.';
  }
  if (message.contains('revision changed') ||
      message.contains('no longer an eligible liability') ||
      message.contains('outstanding liability')) {
    return 'The bill balance changed after this proof was submitted. Refresh billing and review the current balance before verifying.';
  }
  if (message.contains('only pending') ||
      message.contains('proof was not found')) {
    return 'This proof is no longer pending. Refresh the payment list.';
  }
  if (message.contains('receipt object does not exist') ||
      message.contains('receipt evidence')) {
    return 'Receipt evidence is missing or unavailable. Ask the resident to resubmit it.';
  }
  if (message.contains('idempotency_conflict') ||
      message.contains('immutable_financial_conflict') ||
      message.contains('settlement response could not be confirmed')) {
    return 'This proof may already have been reviewed with a different amount. Refresh its status and retry only with the same confirmed amount.';
  }
  return 'Payment verification failed. Check the proof and current bill balance, then retry.';
}

String createOfflinePaymentIdempotencyKey({DateTime? now, Random? random}) {
  final source = random ?? Random.secure();
  final entropy = List<int>.generate(16, (_) => source.nextInt(256));
  final token = base64UrlEncode(entropy).replaceAll('=', '');
  return 'offline_${(now ?? DateTime.now()).microsecondsSinceEpoch}_$token';
}

class OfflinePaymentAttempt {
  final String communityId;
  final String residentId;
  final int amountMinor;
  final String paymentMethod;
  final String? paymentReference;
  final String idempotencyKey;

  const OfflinePaymentAttempt({
    required this.communityId,
    required this.residentId,
    required this.amountMinor,
    required this.paymentMethod,
    required this.paymentReference,
    required this.idempotencyKey,
  });

  static OfflinePaymentAttempt? tryParse(String value) {
    try {
      final raw = jsonDecode(value);
      if (raw is! Map<String, dynamic>) return null;
      final communityId = raw['communityId'];
      final residentId = raw['residentId'];
      final amountMinor = raw['amountMinor'];
      final paymentMethod = raw['paymentMethod'];
      final paymentReference = raw['paymentReference'];
      final idempotencyKey = raw['idempotencyKey'];
      if (communityId is! String ||
          communityId.trim().isEmpty ||
          communityId != communityId.trim()) {
        return null;
      }
      if (residentId is! String ||
          residentId.trim().isEmpty ||
          residentId != residentId.trim()) {
        return null;
      }
      if (amountMinor is! int ||
          amountMinor <= 0 ||
          amountMinor > _maxSafeMinorAmount) {
        return null;
      }
      if (!const {'cash', 'bank_transfer', 'cheque'}.contains(paymentMethod)) {
        return null;
      }
      if (paymentReference != null &&
          (paymentReference is! String ||
              paymentReference.trim().isEmpty ||
              paymentReference != paymentReference.trim() ||
              paymentReference.length > 200)) {
        return null;
      }
      if (idempotencyKey is! String ||
          !RegExp(r'^[A-Za-z0-9_-]{1,128}$').hasMatch(idempotencyKey)) {
        return null;
      }
      return OfflinePaymentAttempt(
        communityId: communityId,
        residentId: residentId,
        amountMinor: amountMinor,
        paymentMethod: paymentMethod as String,
        paymentReference: paymentReference as String?,
        idempotencyKey: idempotencyKey,
      );
    } catch (_) {
      return null;
    }
  }

  Map<String, dynamic> toJson() => {
    'communityId': communityId,
    'residentId': residentId,
    'amountMinor': amountMinor,
    'paymentMethod': paymentMethod,
    'paymentReference': paymentReference,
    'idempotencyKey': idempotencyKey,
  };
}

class FlexiblePaymentProofReviewDialog extends StatefulWidget {
  const FlexiblePaymentProofReviewDialog({
    required this.claimedAmountMinor,
    this.previousConfirmedAmountMinor,
    super.key,
  });

  final int claimedAmountMinor;
  final int? previousConfirmedAmountMinor;

  @override
  State<FlexiblePaymentProofReviewDialog> createState() =>
      _FlexiblePaymentProofReviewDialogState();
}

class _FlexiblePaymentProofReviewDialogState
    extends State<FlexiblePaymentProofReviewDialog> {
  late final TextEditingController _amountController = TextEditingController(
    text: widget.previousConfirmedAmountMinor == null
        ? ''
        : '${widget.previousConfirmedAmountMinor! ~/ 100}.${(widget.previousConfirmedAmountMinor! % 100).toString().padLeft(2, '0')}',
  );
  bool _independentlyConfirmed = false;

  @override
  void dispose() {
    _amountController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final receivedMinor = parseInrRupeesToMinorUnits(_amountController.text);
    final mismatch =
        receivedMinor != null && receivedMinor != widget.claimedAmountMinor;
    return AlertDialog(
      title: const Text('Confirm Amount Received'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Resident claim: ${formatInrMinorUnits(widget.claimedAmountMinor)}',
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _amountController,
              autofocus: true,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              decoration: InputDecoration(
                labelText: 'Amount received (INR)',
                hintText: 'Enter the amount shown in bank records',
                helperText: widget.previousConfirmedAmountMinor == null
                    ? 'Enter the amount independently received by the community.'
                    : 'Previous confirmation attempt. Review or correct it before retrying.',
              ),
              onChanged: (_) => setState(() => _independentlyConfirmed = false),
            ),
            if (_amountController.text.isNotEmpty && receivedMinor == null)
              const Padding(
                padding: EdgeInsets.only(top: 8),
                child: Text(
                  'Enter a valid INR amount with up to two decimal places.',
                  style: TextStyle(color: Colors.red),
                ),
              ),
            if (receivedMinor != null) ...[
              const SizedBox(height: 12),
              Text('Amount received: ${formatInrMinorUnits(receivedMinor)}'),
              if (mismatch)
                const Padding(
                  padding: EdgeInsets.only(top: 8),
                  child: Text(
                    'This differs from the resident claim. The confirmed amount will determine settlement.',
                    style: TextStyle(color: Color(0xFFB45309)),
                  ),
                ),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                value: _independentlyConfirmed,
                controlAffinity: ListTileControlAffinity.leading,
                title: const Text(
                  'I independently confirmed this amount against community bank records.',
                ),
                onChanged: (value) =>
                    setState(() => _independentlyConfirmed = value == true),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        ElevatedButton(
          onPressed: receivedMinor == null || !_independentlyConfirmed
              ? null
              : () => Navigator.of(context).pop(receivedMinor),
          child: const Text('Confirm Received Amount'),
        ),
      ],
    );
  }
}

class _OfflinePaymentInput {
  final int amountMinor;
  final String paymentMethod;
  final String? paymentReference;

  const _OfflinePaymentInput({
    required this.amountMinor,
    required this.paymentMethod,
    required this.paymentReference,
  });
}

class PaymentSubmissionActions extends StatefulWidget {
  const PaymentSubmissionActions({
    super.key,
    required this.label,
    required this.onSubmit,
    required this.onCancel,
    this.onSavingChanged,
  });

  final String label;
  final Future<void> Function() onSubmit;
  final VoidCallback onCancel;
  final ValueChanged<bool>? onSavingChanged;

  @override
  State<PaymentSubmissionActions> createState() =>
      _PaymentSubmissionActionsState();
}

class _PaymentSubmissionActionsState extends State<PaymentSubmissionActions> {
  bool _saving = false;
  String? _error;

  Future<void> _submit() async {
    if (_saving) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    widget.onSavingChanged?.call(true);
    try {
      await widget.onSubmit();
      if (mounted) Navigator.of(context).pop(true);
    } catch (_) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = 'Payment could not be recorded. Check the bill status and retry.';
        });
        widget.onSavingChanged?.call(false);
      }
    }
  }

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.fromLTRB(24.w, 0, 24.w, 24.h),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_error != null) ...[
          Container(
            key: const ValueKey('cash-payment-save-error'),
            margin: EdgeInsets.only(bottom: 12.h),
            padding: EdgeInsets.all(12.w),
            decoration: BoxDecoration(
              color: const Color(0xFFFEF2F2),
              borderRadius: BorderRadius.circular(10.r),
              border: Border.all(color: const Color(0xFFFECACA)),
            ),
            child: Text(
              _error!,
              style: const TextStyle(color: Color(0xFFB91C1C)),
            ),
          ),
        ],
        Row(
          children: [
            Expanded(
              child: OutlinedButton(
                onPressed: _saving ? null : widget.onCancel,
                child: const Text('Cancel'),
              ),
            ),
            SizedBox(width: 12.w),
            Expanded(
              child: ElevatedButton(
                onPressed: _saving ? null : _submit,
                style: ElevatedButton.styleFrom(
                  padding: EdgeInsets.symmetric(vertical: 14.h),
                  backgroundColor: const Color(0xFF10B981),
                  foregroundColor: Colors.white,
                  elevation: 0,
                ),
                child: _saving
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white,
                        ),
                      )
                    : Text(widget.label),
              ),
            ),
          ],
        ),
      ],
    ),
  );
}

Stream<T> withInitialLoadTimeout<T>(
  Stream<T> source, {
  Duration timeout = const Duration(seconds: 15),
}) {
  var receivedFirstEvent = false;
  return source
      .timeout(
        timeout,
        onTimeout: (sink) {
          if (!receivedFirstEvent) {
            sink.addError(TimeoutException('Billing status is taking too long.'));
          }
        },
      )
      .map((event) {
        receivedFirstEvent = true;
        return event;
      });
}

// ============================================================================
// MAIN BILLING SCREEN
// ============================================================================

class BillingScreen extends StatefulWidget {
  const BillingScreen({super.key});

  @override
  State<BillingScreen> createState() => _BillingScreenState();
}

class _BillingScreenState extends State<BillingScreen> {
  final BillingService _billingService = BillingService();
  int _selectedTab = 0;
  final Set<String> _viewedPaymentReceiptIds = {};
  final Set<String> _paymentVerificationBusyIds = {};
  final Map<String, int> _confirmedAmountRetryValues = {};
  final TextEditingController _billingSearchController =
      TextEditingController();
  final TextEditingController _paymentReferenceController =
      TextEditingController();

  String _billingSearchQuery = '';
  String _statusFilter = 'all';
  String _monthFilter = 'all';
  String _yearFilter = 'all';

  double? _minAmountFilter;
  double? _maxAmountFilter;

  DateTime? _dueDateFrom;
  DateTime? _dueDateTo;

  int? _monthNumber(String month) {
    const months = {
      'january': 1,
      'february': 2,
      'march': 3,
      'april': 4,
      'may': 5,
      'june': 6,
      'july': 7,
      'august': 8,
      'september': 9,
      'october': 10,
      'november': 11,
      'december': 12,
    };

    return months[month.toLowerCase()];
  }

  bool _showAdvancedSearch = false;
  late Stream<List<BillModel>> _billsStream;
  late String _billsCommunityId;
  int _billsStreamRevision = 0;

  // Get current admin ID
  String get _adminId => FirebaseAuth.instance.currentUser?.uid ?? '';
  Timer? _searchDebounce;
  final Map<String, Stream<Map<String, dynamic>?>> _paymentProofStreams = {};
  final Set<String> _offlinePaymentScopesInProgress = {};

  late String _exportRange = 'filtered';

  DateTime? _exportFromDate;
  DateTime? _exportToDate;

  Stream<Map<String, dynamic>?> _paymentProofStreamForBill(BillModel bill) {
    final version = bill.isV2 ? 'v2' : 'v1';
    final key = '$version:${bill.communityId}:${bill.id}';

    return _paymentProofStreams.putIfAbsent(
      key,
      () => withInitialLoadTimeout(
        bill.isV2
            ? _billingService.streamPendingV2PaymentProofForBill(
                communityId: bill.communityId,
                billId: bill.id,
              )
            : _billingService.streamPendingPaymentForBill(
                communityId: bill.communityId,
                billId: bill.id,
              ),
      ),
    );
  }

  void _retryPaymentProofLookup(BillModel bill) {
    final version = bill.isV2 ? 'v2' : 'v1';
    final key = '$version:${bill.communityId}:${bill.id}';
    setState(() => _paymentProofStreams.remove(key));
  }

  @override
  void initState() {
    super.initState();

    _billsCommunityId = AdminTenantContext.instance.requireCommunityId();
    _billsStream = withInitialLoadTimeout(
      _billingService.getBills(_billsCommunityId),
    );
  }

  Future<void> _refreshBills() async {
    setState(() {
      _billsStream = withInitialLoadTimeout(
        _billingService.getBills(_billsCommunityId),
      );
      _billsStreamRevision++;
    });
    await Future<void>.delayed(const Duration(milliseconds: 300));
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
    FocusManager.instance.primaryFocus?.unfocus();
    _billingSearchController.dispose();
    _paymentReferenceController.dispose();
    super.dispose();
  }

  Future<List<BillModel>?> _showExportOptions(List<BillModel> allBills) async {
    return showDialog<List<BillModel>>(
      context: context,
      builder: (dialogContext) {
        return StatefulBuilder(
          builder: (context, setDialogState) {
            final exportBills = _getBillsForExport(allBills);

            return AlertDialog(
              title: const Text('Export Billing Report'),
              content: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    DropdownButtonFormField<String>(
                      initialValue: _exportRange,
                      decoration: const InputDecoration(
                        labelText: 'Export Range',
                        border: OutlineInputBorder(),
                      ),
                      items: const [
                        DropdownMenuItem(
                          value: 'filtered',
                          child: Text('Current filtered results'),
                        ),
                        DropdownMenuItem(
                          value: 'this_month',
                          child: Text('This month'),
                        ),
                        DropdownMenuItem(
                          value: 'last_3_months',
                          child: Text('Last 3 months'),
                        ),
                        DropdownMenuItem(
                          value: 'last_6_months',
                          child: Text('Last 6 months'),
                        ),
                        DropdownMenuItem(
                          value: 'this_year',
                          child: Text('This year'),
                        ),
                        DropdownMenuItem(
                          value: 'custom',
                          child: Text('Custom range'),
                        ),
                      ],
                      onChanged: (value) {
                        if (value == null) return;

                        setDialogState(() {
                          _exportRange = value;
                        });
                      },
                    ),

                    if (_exportRange == 'custom') ...[
                      SizedBox(height: 16.h),

                      Row(
                        children: [
                          Expanded(
                            child: OutlinedButton.icon(
                              onPressed: () async {
                                final date = await showDatePicker(
                                  context: context,
                                  initialDate:
                                      _exportFromDate ?? DateTime.now(),
                                  firstDate: DateTime(2020),
                                  lastDate: DateTime.now().add(
                                    const Duration(days: 365),
                                  ),
                                );

                                if (date != null) {
                                  setDialogState(() {
                                    _exportFromDate = date;
                                  });
                                }
                              },
                              icon: const Icon(Icons.calendar_today),
                              label: Text(
                                _exportFromDate == null
                                    ? 'From'
                                    : DateFormat(
                                        'dd MMM yyyy',
                                      ).format(_exportFromDate!),
                                softWrap: true,
                                textAlign: TextAlign.center,
                              ),
                            ),
                          ),

                          SizedBox(width: 8.w),

                          Expanded(
                            child: OutlinedButton.icon(
                              onPressed: () async {
                                final date = await showDatePicker(
                                  context: context,
                                  initialDate: _exportToDate ?? DateTime.now(),
                                  firstDate: _exportFromDate ?? DateTime(2020),
                                  lastDate: DateTime.now().add(
                                    const Duration(days: 365),
                                  ),
                                );

                                if (date != null) {
                                  setDialogState(() {
                                    _exportToDate = date;
                                  });
                                }
                              },
                              icon: const Icon(Icons.calendar_today),
                              label: Text(
                                _exportToDate == null
                                    ? 'To'
                                    : DateFormat(
                                        'dd MMM yyyy',
                                      ).format(_exportToDate!),
                                softWrap: true,
                                textAlign: TextAlign.center,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],

                    SizedBox(height: 18.h),

                    Container(
                      width: double.infinity,
                      padding: EdgeInsets.all(12.w),
                      decoration: BoxDecoration(
                        color: const Color(0xFFF3F4F6),
                        borderRadius: BorderRadius.circular(10.r),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            exportBills.isEmpty
                                ? Icons.info_outline
                                : Icons.check_circle_outline,
                            size: 18.w,
                            color: exportBills.isEmpty
                                ? const Color(0xFFF59E0B)
                                : const Color(0xFF16A34A),
                          ),
                          SizedBox(width: 8.w),
                          Expanded(
                            child: Text(
                              exportBills.isEmpty
                                  ? 'No records match the selected filters.'
                                  : '${exportBills.length} record'
                                        '${exportBills.length == 1 ? '' : 's'} will be exported',
                              style: TextStyle(
                                fontSize: 13.sp,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(dialogContext),
                  child: const Text('Cancel'),
                ),
                ElevatedButton(
                  onPressed: exportBills.isEmpty
                      ? null
                      : () => Navigator.pop(dialogContext, exportBills),
                  child: const Text('Continue'),
                ),
              ],
            );
          },
        );
      },
    );
  }

  List<BillModel> _getBillsForExport(List<BillModel> allBills) {
    // First apply the same search / advanced filters shown on screen.
    // V2 reporting/export totals are deferred; keep these V1 decimal reports
    // from treating the V2 compatibility amount as financial data.
    var bills = _filterBills(
      allBills.where((bill) => !bill.isV2).toList(),
      paymentHistory: _selectedTab == 1,
    );

    final now = DateTime.now();

    DateTime? from;
    DateTime? to;

    switch (_exportRange) {
      case 'this_month':
        from = DateTime(now.year, now.month, 1);
        to = DateTime(now.year, now.month + 1, 0, 23, 59, 59);
        break;

      case 'last_3_months':
        from = DateTime(now.year, now.month - 2, 1);
        to = DateTime(now.year, now.month + 1, 0, 23, 59, 59);
        break;

      case 'last_6_months':
        from = DateTime(now.year, now.month - 5, 1);
        to = DateTime(now.year, now.month + 1, 0, 23, 59, 59);
        break;

      case 'this_year':
        from = DateTime(now.year, 1, 1);
        to = DateTime(now.year, 12, 31, 23, 59, 59);
        break;

      case 'custom':
        from = _exportFromDate;
        to = _exportToDate == null
            ? null
            : DateTime(
                _exportToDate!.year,
                _exportToDate!.month,
                _exportToDate!.day,
                23,
                59,
                59,
              );
        break;

      case 'filtered':
      default:
        return bills;
    }

    return bills.where((bill) {
      // Billing period is better than createdAt for billing reports.
      final monthNumber = _monthNumber(bill.month);

      if (monthNumber == null) {
        return false;
      }

      final year = int.tryParse(bill.year);

      if (year == null) {
        return false;
      }

      final billPeriod = DateTime(year, monthNumber, 1);

      if (from != null && billPeriod.isBefore(from)) {
        return false;
      }

      if (to != null && billPeriod.isAfter(to)) {
        return false;
      }

      return true;
    }).toList();
  }

  List<BillModel> _filterBills(
    List<BillModel> bills, {
    required bool paymentHistory,
  }) {
    final query = _billingSearchQuery.trim().toLowerCase();

    return bills.where((bill) {
      // Tab filter
      if (paymentHistory) {
        if (!isAdminBillingHistoryBill(bill)) {
          return false;
        }
      } else {
        if (!isAdminBillingCurrentBill(bill)) {
          return false;
        }
      }

      // Free text
      if (!billMatchesBillingSearch(bill, query)) {
        return false;
      }

      // Status
      if (!billMatchesBillingStatus(bill, _statusFilter)) {
        return false;
      }

      // Month
      if (_monthFilter != 'all' &&
          bill.month.toLowerCase() != _monthFilter.toLowerCase()) {
        return false;
      }

      // Year
      if (_yearFilter != 'all' && bill.year != _yearFilter) {
        return false;
      }

      // Minimum amount
      if (!bill.isV2 &&
          _minAmountFilter != null &&
          bill.amount < _minAmountFilter!) {
        return false;
      }

      // Maximum amount
      if (!bill.isV2 &&
          _maxAmountFilter != null &&
          bill.amount > _maxAmountFilter!) {
        return false;
      }

      // Due date from
      if (_dueDateFrom != null) {
        if (bill.dueDate == null ||
            bill.dueDate!.isBefore(
              DateTime(
                _dueDateFrom!.year,
                _dueDateFrom!.month,
                _dueDateFrom!.day,
              ),
            )) {
          return false;
        }
      }

      // Due date to
      if (_dueDateTo != null) {
        final inclusiveEnd = DateTime(
          _dueDateTo!.year,
          _dueDateTo!.month,
          _dueDateTo!.day,
          23,
          59,
          59,
        );

        if (bill.dueDate == null || bill.dueDate!.isAfter(inclusiveEnd)) {
          return false;
        }
      }

      return true;
    }).toList();
  }

  Widget _buildBillingSearch(List<BillModel> bills) {
    final years =
        bills
            .map((bill) => bill.year)
            .where((year) => year.trim().isNotEmpty)
            .toSet()
            .toList()
          ..sort((a, b) => b.compareTo(a));

    final activeFilters = [
      _billingSearchQuery.isNotEmpty,
      _statusFilter != 'all',
      _monthFilter != 'all',
      _yearFilter != 'all',
      _minAmountFilter != null,
      _maxAmountFilter != null,
      _dueDateFrom != null,
      _dueDateTo != null,
    ].where((active) => active).length;

    return Padding(
      padding: EdgeInsets.symmetric(horizontal: 16.w),
      child: Column(
        children: [
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _billingSearchController,
                  onChanged: (value) {
                    _searchDebounce?.cancel();

                    _searchDebounce = Timer(
                      const Duration(milliseconds: 300),
                      () {
                        if (!mounted) return;

                        setState(() {
                          _billingSearchQuery = value.trim();
                        });
                      },
                    );
                  },
                  decoration: InputDecoration(
                    hintText: 'Search resident, unit or bill ID',
                    prefixIcon: const Icon(Icons.search),
                    suffixIcon: _billingSearchQuery.isEmpty
                        ? null
                        : IconButton(
                            icon: const Icon(Icons.close),
                            onPressed: () {
                              _billingSearchController.clear();

                              setState(() {
                                _billingSearchQuery = '';
                              });
                            },
                          ),
                    filled: true,
                    fillColor: Colors.white,
                    contentPadding: EdgeInsets.symmetric(
                      horizontal: 14.w,
                      vertical: 12.h,
                    ),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12.r),
                      borderSide: const BorderSide(color: Color(0xFFE5E7EB)),
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12.r),
                      borderSide: const BorderSide(color: Color(0xFFE5E7EB)),
                    ),
                  ),
                ),
              ),

              SizedBox(width: 8.w),

              Stack(
                clipBehavior: Clip.none,
                children: [
                  IconButton.filledTonal(
                    onPressed: () {
                      setState(() {
                        _showAdvancedSearch = !_showAdvancedSearch;
                      });
                    },
                    icon: const Icon(Icons.tune),
                    tooltip: 'Advanced search',
                  ),

                  if (activeFilters > 0)
                    Positioned(
                      right: -2,
                      top: -3,
                      child: Container(
                        constraints: const BoxConstraints(
                          minWidth: 18,
                          minHeight: 18,
                        ),
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        decoration: const BoxDecoration(
                          color: Color(0xFF0E4778),
                          shape: BoxShape.circle,
                        ),
                        alignment: Alignment.center,
                        child: Text(
                          '$activeFilters',
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 10,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ],
          ),

          SizedBox(height: 10.h),
          DropdownButtonFormField<String>(
            key: ValueKey('billing-status-$_statusFilter'),
            initialValue: _statusFilter,
            isExpanded: true,
            decoration: const InputDecoration(
              labelText: 'Bill status',
              border: OutlineInputBorder(),
              filled: true,
              fillColor: Colors.white,
            ),
            items: const [
              DropdownMenuItem(value: 'all', child: Text('All statuses')),
              DropdownMenuItem(value: 'pending', child: Text('Pending')),
              DropdownMenuItem(value: 'overdue', child: Text('Overdue')),
              DropdownMenuItem(value: 'partially_paid', child: Text('Partially Paid')),
              DropdownMenuItem(value: 'paid', child: Text('Paid')),
              DropdownMenuItem(value: 'settled', child: Text('Settled')),
              DropdownMenuItem(value: 'unavailable', child: Text('Unavailable')),
            ],
            onChanged: (value) => setState(() {
              _statusFilter = value ?? 'all';
              // Paid/settled records live in history; all other statuses
              // are current bills. Move to the appropriate tab automatically.
              if (_statusFilter == 'paid' || _statusFilter == 'settled') {
                _selectedTab = 1;
              } else if (_statusFilter != 'all') {
                _selectedTab = 0;
              }
            }),
          ),
          AnimatedCrossFade(
            duration: const Duration(milliseconds: 200),
            crossFadeState: _showAdvancedSearch
                ? CrossFadeState.showSecond
                : CrossFadeState.showFirst,
            firstChild: const SizedBox.shrink(),
            secondChild: Padding(
              padding: EdgeInsets.only(top: 12.h),
              child: _buildAdvancedBillingFilters(years),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildAdvancedBillingFilters(List<String> years) {
    const months = [
      'January',
      'February',
      'March',
      'April',
      'May',
      'June',
      'July',
      'August',
      'September',
      'October',
      'November',
      'December',
    ];

    return Container(
      width: double.infinity,
      padding: EdgeInsets.all(14.w),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12.r),
        border: Border.all(color: const Color(0xFFE5E7EB)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(
                'Advanced Search',
                style: TextStyle(fontSize: 15.sp, fontWeight: FontWeight.w700),
              ),
              const Spacer(),
              TextButton(
                onPressed: _clearBillingFilters,
                child: const Text('Clear All'),
              ),
            ],
          ),

          SizedBox(height: 8.h),

          DropdownButtonFormField<String>(
            initialValue: _monthFilter,
            decoration: const InputDecoration(
              labelText: 'Month',
              border: OutlineInputBorder(),
            ),
            items: [
              const DropdownMenuItem(value: 'all', child: Text('All')),
              ...months.map(
                (month) => DropdownMenuItem(value: month, child: Text(month)),
              ),
            ],
            onChanged: (value) {
              setState(() {
                _monthFilter = value ?? 'all';
              });
            },
          ),

          SizedBox(height: 12.h),

          DropdownButtonFormField<String>(
            initialValue: _yearFilter,
            decoration: const InputDecoration(
              labelText: 'Year',
              border: OutlineInputBorder(),
            ),
            items: [
              const DropdownMenuItem(value: 'all', child: Text('All years')),
              ...years.map(
                (year) => DropdownMenuItem(value: year, child: Text(year)),
              ),
            ],
            onChanged: (value) {
              setState(() {
                _yearFilter = value ?? 'all';
              });
            },
          ),

          SizedBox(height: 12.h),

          Row(
            children: [
              Expanded(
                child: TextFormField(
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  decoration: const InputDecoration(
                    labelText: 'Min Amount',
                    prefixText: '₹ ',
                    border: OutlineInputBorder(),
                  ),
                  onChanged: (value) {
                    setState(() {
                      _minAmountFilter = double.tryParse(value.trim());
                    });
                  },
                ),
              ),

              SizedBox(width: 10.w),

              Expanded(
                child: TextFormField(
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  decoration: const InputDecoration(
                    labelText: 'Max Amount',
                    prefixText: '₹ ',
                    border: OutlineInputBorder(),
                  ),
                  onChanged: (value) {
                    setState(() {
                      _maxAmountFilter = double.tryParse(value.trim());
                    });
                  },
                ),
              ),
            ],
          ),

          SizedBox(height: 12.h),

          Row(
            children: [
              Expanded(
                child: _buildDateFilterButton(
                  label: 'Due From',
                  value: _dueDateFrom,
                  onTap: () async {
                    final date = await _selectBillingDate(_dueDateFrom);

                    if (date != null) {
                      setState(() {
                        _dueDateFrom = date;
                      });
                    }
                  },
                ),
              ),

              SizedBox(width: 10.w),

              Expanded(
                child: _buildDateFilterButton(
                  label: 'Due To',
                  value: _dueDateTo,
                  onTap: () async {
                    final date = await _selectBillingDate(_dueDateTo);

                    if (date != null) {
                      setState(() {
                        _dueDateTo = date;
                      });
                    }
                  },
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  String _getExportPeriodLabel(List<BillModel> bills) {
    if (bills.isEmpty) {
      return 'No records';
    }

    final periods = <DateTime>[];

    for (final bill in bills) {
      final month = _monthNumber(bill.month);
      final year = int.tryParse(bill.year);

      if (month != null && year != null) {
        periods.add(DateTime(year, month, 1));
      }
    }

    if (periods.isEmpty) {
      return 'Selected records';
    }

    periods.sort();

    final first = periods.first;
    final last = periods.last;

    if (first.year == last.year && first.month == last.month) {
      return DateFormat('MMMM yyyy').format(first);
    }

    return '${DateFormat('MMM yyyy').format(first)} - '
        '${DateFormat('MMM yyyy').format(last)}';
  }

  Widget _buildDateFilterButton({
    required String label,
    required DateTime? value,
    required VoidCallback onTap,
  }) {
    return OutlinedButton.icon(
      onPressed: onTap,
      icon: const Icon(Icons.calendar_month_outlined),
      label: Text(
        value == null ? label : DateFormat('dd MMM yyyy').format(value),
        softWrap: true,
        textAlign: TextAlign.center,
      ),
    );
  }

  Future<DateTime?> _selectBillingDate(DateTime? initialDate) {
    final now = DateTime.now();

    return showDatePicker(
      context: context,
      initialDate: initialDate ?? now,
      firstDate: DateTime(now.year - 5),
      lastDate: DateTime(now.year + 5),
    );
  }

  void _clearBillingFilters() {
    _billingSearchController.clear();

    setState(() {
      _billingSearchQuery = '';
      _statusFilter = 'all';
      _monthFilter = 'all';
      _yearFilter = 'all';
      _minAmountFilter = null;
      _maxAmountFilter = null;
      _dueDateFrom = null;
      _dueDateTo = null;
    });
  }

  Future<void> _onViewPaymentReceipt(
    BillModel bill,
    Map<String, dynamic> payment,
  ) async {
    final receiptPath = payment['receiptPath']?.toString() ?? '';

    if (receiptPath.isEmpty) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Receipt is not available.'),
            backgroundColor: Color(0xFFEF4444),
          ),
        );
      }
      return;
    }

    try {
      showDialog(
        context: context,
        barrierDismissible: false,
        builder: (_) => const Center(child: CircularProgressIndicator()),
      );

      final bytes = await _billingService.loadPaymentReceipt(receiptPath);
      final paymentId = payment['id']?.toString() ?? '';
      final viewedReceiptKey = '${bill.isV2 ? 'v2' : 'v1'}:$paymentId';

      if (paymentId.isNotEmpty) {
        setState(() {
          _viewedPaymentReceiptIds.add(viewedReceiptKey);
        });
      }
      if (!mounted) return;

      Navigator.of(context, rootNavigator: true).pop();

      await showDialog(
        context: context,
        builder: (dialogContext) {
          return Dialog(
            child: Padding(
              padding: EdgeInsets.all(16.w),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      const Expanded(
                        child: Text(
                          'Payment Receipt',
                          style: TextStyle(fontWeight: FontWeight.bold),
                        ),
                      ),
                      IconButton(
                        onPressed: () => Navigator.of(dialogContext).pop(),
                        icon: const Icon(Icons.close),
                      ),
                    ],
                  ),
                  SizedBox(height: 12.h),
                  ConstrainedBox(
                    constraints: BoxConstraints(
                      maxHeight: MediaQuery.of(context).size.height * 0.65,
                    ),
                    child: InteractiveViewer(
                      minScale: 0.5,
                      maxScale: 4,
                      child: Image.memory(bytes, fit: BoxFit.contain),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      );
    } catch (e) {
      if (!mounted) return;

      if (Navigator.of(context, rootNavigator: true).canPop()) {
        Navigator.of(context, rootNavigator: true).pop();
      }

      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Failed to load receipt: $e'),
          backgroundColor: const Color(0xFFEF4444),
        ),
      );
    }
  }

  Future<void> _onRejectPaymentProof(
    BillModel bill,
    Map<String, dynamic> payment,
  ) async {
    final paymentId = payment['id']?.toString() ?? '';

    if (paymentId.isEmpty) {
      return;
    }

    final controller = TextEditingController();

    final reason = await showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) {
        return AlertDialog(
          title: const Text('Reject Payment Proof'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Payment submitted by ${bill.residentName} will be rejected.',
              ),
              SizedBox(height: 16.h),
              TextField(
                controller: controller,
                maxLines: 3,
                maxLength: 250,
                decoration: const InputDecoration(
                  labelText: 'Reason for rejection',
                  hintText: 'Example: Receipt amount does not match the bill.',
                  border: OutlineInputBorder(),
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('Cancel'),
            ),
            ElevatedButton(
              onPressed: () {
                final text = controller.text.trim();

                if (text.isEmpty) {
                  return;
                }

                Navigator.of(dialogContext).pop(text);
              },
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFFEF4444),
                foregroundColor: Colors.white,
              ),
              child: const Text('Reject'),
            ),
          ],
        );
      },
    );

    if (reason == null || reason.trim().isEmpty) {
      return;
    }
    // Removed redundant check for empty reason as it's already handled above.

    try {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Rejecting payment proof...'),
            duration: Duration(seconds: 30),
            backgroundColor: Color(0xFF0E4778),
          ),
        );
      }

      if (bill.isV2) {
        await _billingService.rejectPaymentProofV2(
          paymentId: paymentId,
          rejectionReason: reason,
        );
      } else {
        await _billingService.rejectPaymentProof(
          paymentId: paymentId,
          rejectionReason: reason,
        );
      }

      if (!mounted) return;

      ScaffoldMessenger.of(context).clearSnackBars();

      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Payment proof rejected for ${bill.residentName}'),
          backgroundColor: const Color(0xFFF59E0B),
        ),
      );
    } catch (e) {
      if (!mounted) return;

      ScaffoldMessenger.of(context).clearSnackBars();

      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Failed to reject payment: $e'),
          backgroundColor: const Color(0xFFEF4444),
        ),
      );
    }
  }

  Widget _buildNormalPendingBillActions(BillModel bill) {
    if (bill.isV2) {
      if (!bill.hasValidInrV2Financials || !bill.isCurrentV2Liability) {
        return const Text('Offline payment recording unavailable');
      }
      return Column(
        children: [
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: () => _onSendReminder(bill),
                  icon: Icon(Icons.send_outlined, size: 16.w),
                  label: const Text('Remind'),
                ),
              ),
              SizedBox(width: 8.w),
              Expanded(
                child: ElevatedButton.icon(
                  onPressed: () => _onRecordOfflinePayment(bill),
                  icon: Icon(Icons.payments_outlined, size: 16.w),
                  label: const Text('Record Offline Payment'),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFF10B981),
                    foregroundColor: Colors.white,
                  ),
                ),
              ),
            ],
          ),
        ],
      );
    }
    return Column(
      children: [
        Row(
          children: [
            Expanded(
              child: Semantics(
                label: 'Send reminder button',
                button: true,
                child: OutlinedButton.icon(
                  onPressed: () => _onSendReminder(bill),
                  icon: Icon(Icons.send_outlined, size: 16.w),
                  label: const Text('Remind'),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: const Color(0xFF374151),
                    side: const BorderSide(color: Color(0xFFD1D5DB), width: 1),
                    backgroundColor: Colors.white,
                    padding: EdgeInsets.symmetric(vertical: 12.h),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(8.r),
                    ),
                  ),
                ),
              ),
            ),
            SizedBox(width: 8.w),
            Expanded(
              child: Semantics(
                label: 'Record payment button',
                button: true,
                child: ElevatedButton.icon(
                  onPressed:
                      bill.status == 'paid' ||
                          bill.paymentId?.trim().isNotEmpty == true ||
                          bill.paidAt != null
                      ? null
                      : () => _onRecordPayment(bill),
                  icon: Icon(Icons.check, size: 16.w),
                  label: const Text('Record Payment'),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFF10B981),
                    foregroundColor: Colors.white,
                    padding: EdgeInsets.symmetric(vertical: 12.h),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(8.r),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
        SizedBox(height: 8.h),
        Semantics(
          label: 'Delete bill button',
          button: true,
          child: SizedBox(
            width: double.infinity,
            child: OutlinedButton.icon(
              onPressed: () => _onDeleteBill(bill),
              icon: Icon(Icons.delete_outline, size: 18.w),
              label: const Text('Delete Bill'),
              style: OutlinedButton.styleFrom(
                foregroundColor: const Color(0xFFEF4444),
                side: const BorderSide(color: Color(0xFFEF4444), width: 1),
                backgroundColor: Colors.white,
                padding: EdgeInsets.symmetric(vertical: 12.h),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(8.r),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildPaymentProofActions(
    BillModel bill,
    Map<String, dynamic> payment,
  ) {
    final paymentId = payment['id']?.toString() ?? '';

    final reference =
        (bill.isV2 ? payment['paymentReference'] : payment['transactionId'])
            ?.toString()
            .trim() ??
        '';
    final viewedReceiptKey = '${bill.isV2 ? 'v2' : 'v1'}:$paymentId';
    final receiptViewed = _viewedPaymentReceiptIds.contains(viewedReceiptKey);
    final bankReported = bill.isV2 && payment['evidenceType'] == 'bank_credit_report';
    final submittedAmountMinor = payment['submittedAmountMinor'];
    final flexibleAmountProof =
        bill.isV2 && payment['amountContractVersion'] == 2;
    final validAmountContract =
        !bill.isV2 ||
        payment['amountContractVersion'] == null ||
        payment['amountContractVersion'] == 2;
    final verificationBusy = _paymentVerificationBusyIds.contains(paymentId);
    final provider = payment['provider']?.toString().trim().toLowerCase();
    final methodLabel = bill.isV2
        ? '${provider == 'direct_upi' ? 'Direct UPI' : formatPaymentMethod(provider)} / '
              '${formatPaymentMethod(payment['method'])}'
        : '${formatPaymentMethod(payment['method'])} / '
              '${provider == 'direct_upi' ? 'Direct UPI' : 'Not specified'}';
    final submittedAmountAvailable =
        !bill.isV2 ||
        (payment['currency'] == 'INR' &&
            validAmountContract &&
            submittedAmountMinor is int &&
            submittedAmountMinor > 0 &&
            submittedAmountMinor <= 9007199254740991);

    return Container(
      width: double.infinity,
      padding: EdgeInsets.all(14.w),
      decoration: BoxDecoration(
        color: const Color(0xFFF0FDF4),
        borderRadius: BorderRadius.circular(10.r),
        border: Border.all(color: const Color(0xFF86EFAC)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.receipt_long_outlined,
                color: const Color(0xFF15803D),
                size: 20.w,
              ),
              SizedBox(width: 8.w),
              Expanded(
                child: Text(
                  bankReported ? 'UPI Payment Reported — Bank Verification Needed' : 'Payment Proof Submitted',
                  style: TextStyle(
                    fontSize: 14.sp,
                    fontWeight: FontWeight.w700,
                    color: const Color(0xFF166534),
                  ),
                ),
              ),
            ],
          ),

          SizedBox(height: 6.h),
          Text(
            methodLabel,
            style: TextStyle(fontSize: 13.sp, color: const Color(0xFF374151)),
          ),

          if (bill.isV2) ...[
            SizedBox(height: 8.h),
            Text(
              'Bill: ${bill.month} ${bill.year} · ${bill.flatLabel}',
              style: TextStyle(fontSize: 13.sp, color: const Color(0xFF374151)),
            ),
            if (bill.hasValidInrV2Financials) ...[
              SizedBox(height: 4.h),
              Text(
                'Current outstanding: ${bill.formatV2MinorAmount(bill.outstandingAmountMinor)}',
                style: TextStyle(
                  fontSize: 13.sp,
                  color: const Color(0xFF374151),
                ),
              ),
            ],
            SizedBox(height: 4.h),
            Text(
              'Resident-claimed amount: ${submittedAmountAvailable ? formatInrMinorUnits(submittedAmountMinor as int) : 'Unavailable'}',
              style: TextStyle(fontSize: 13.sp, color: const Color(0xFF374151)),
            ),
            if (flexibleAmountProof) ...[
              SizedBox(height: 4.h),
              Text(
                'Flexible amount proof: Admin must confirm the amount received.',
                style: TextStyle(
                  fontSize: 12.sp,
                  color: const Color(0xFF92400E),
                ),
              ),
            ],
          ],

          if (bill.isV2 || reference.isNotEmpty) ...[
            SizedBox(height: 8.h),
            Text(
              'Reference: ${reference.isEmpty ? 'Not provided' : reference}',
              style: TextStyle(fontSize: 13.sp, color: const Color(0xFF374151)),
            ),
          ],
          if (bill.isV2) ...[
            SizedBox(height: 4.h),
            Text(
              bankReported
                  ? 'Evidence: Resident report — verify actual bank credit'
                  : 'Evidence: Uploaded receipt',
              style: TextStyle(fontSize: 13.sp, color: const Color(0xFF374151)),
            ),
          ],

          SizedBox(height: 12.h),

          if (!bankReported)
            SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                onPressed: () => _onViewPaymentReceipt(bill, payment),
                icon: const Icon(Icons.visibility_outlined),
                label: const Text('View Receipt'),
              ),
            ),

          SizedBox(height: 8.h),

          LayoutBuilder(
            builder: (context, constraints) {
              final stacked =
                  constraints.maxWidth < 380 ||
                  MediaQuery.textScalerOf(context).scale(1) > 1.3;
              final reject = OutlinedButton(
                onPressed: paymentId.isEmpty || verificationBusy
                    ? null
                    : () => _onRejectPaymentProof(bill, payment),
                style: OutlinedButton.styleFrom(
                  foregroundColor: const Color(0xFFDC2626),
                  minimumSize: Size(0, 48.h),
                ),
                child: const Text('Reject', textAlign: TextAlign.center),
              );
              final verify = ElevatedButton.icon(
                onPressed:
                    paymentId.isEmpty ||
                        verificationBusy ||
                        (!bankReported && !receiptViewed) ||
                        !submittedAmountAvailable
                    ? null
                    : () => _onVerifyPaymentProof(bill, payment),
                icon: verificationBusy
                    ? SizedBox(
                        width: 16.w,
                        height: 16.w,
                        child: const CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white,
                        ),
                      )
                    : const Icon(Icons.verified_outlined),
                label: Text(
                  verificationBusy
                      ? 'Verifying…'
                      : bankReported
                      ? 'Verify Bank Credit'
                      : receiptViewed
                      ? 'Verify'
                      : 'View Receipt First',
                  textAlign: TextAlign.center,
                  softWrap: true,
                ),
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFF10B981),
                  foregroundColor: Colors.white,
                  minimumSize: Size(0, 48.h),
                ),
              );

              if (stacked) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    reject,
                    SizedBox(height: 8.h),
                    verify,
                  ],
                );
              }
              return Row(
                children: [
                  Expanded(child: reject),
                  SizedBox(width: 8.w),
                  Expanded(child: verify),
                ],
              );
            },
          ),
        ],
      ),
    );
  }

  /// A reported UPI payment can only settle after a bank-statement check.
  Future<void> _onVerifyReportedUpi(BillModel bill, Map<String, dynamic> payment) async {
    final paymentId = payment['id']?.toString() ?? '';
    final claimed = payment['submittedAmountMinor'];
    if (paymentId.isEmpty || claimed is! int || claimed <= 0 ||
        _paymentVerificationBusyIds.contains(paymentId)) {
      return;
    }
    final referenceController = TextEditingController();
    final amountController = TextEditingController(
      text: '${claimed ~/ 100}.${(claimed % 100).toString().padLeft(2, '0')}',
    );
    DateTime selectedDate = DateTime.now();
    bool attested = false;
    ({String reference, String date, int amount})? result;
    try {
      result = await showDialog<({String reference, String date, int amount})>(
        context: context,
        barrierDismissible: false,
        builder: (dialogContext) => StatefulBuilder(
          builder: (dialogContext, setDialogState) => AlertDialog(
            title: const Text('Verify Community Bank Credit'),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Resident: ${bill.residentName}'),
                  Text('Claimed: ${formatInrMinorUnits(claimed)}'),
                  const SizedBox(height: 12),
                  const Text('Check the community bank statement. Amount and time alone do not identify the payer.'),
                  TextField(
                    controller: referenceController,
                    onChanged: (_) => setDialogState(() {}),
                    maxLength: 200,
                    decoration: const InputDecoration(labelText: 'Bank transaction ID / UTR / RRN'),
                  ),
                  TextField(
                    controller: amountController,
                    enabled: payment['amountContractVersion'] == 2,
                    onChanged: (_) => setDialogState(() {}),
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    decoration: const InputDecoration(labelText: 'Credited amount (INR)'),
                  ),
                  TextButton.icon(
                    onPressed: () async {
                      final next = await showDatePicker(
                        context: dialogContext,
                        initialDate: selectedDate,
                        firstDate: DateTime(2020),
                        lastDate: DateTime.now().add(const Duration(days: 1)),
                      );
                      if (next != null) setDialogState(() => selectedDate = next);
                    },
                    icon: const Icon(Icons.calendar_month),
                    label: Text('Bank credit date: ${DateFormat('yyyy-MM-dd').format(selectedDate)}'),
                  ),
                  CheckboxListTile(
                    value: attested,
                    onChanged: (value) => setDialogState(() => attested = value == true),
                    title: const Text('I verified this exact credit in the community bank account.'),
                    controlAffinity: ListTileControlAffinity.leading,
                    contentPadding: EdgeInsets.zero,
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Cancel')),
              FilledButton(
                onPressed: !attested || referenceController.text.trim().isEmpty ||
                        parseInrRupeesToMinorUnits(amountController.text) == null
                    ? null
                    : () => Navigator.pop(dialogContext, (
                        reference: referenceController.text.trim(),
                        date: DateFormat('yyyy-MM-dd').format(selectedDate),
                        amount: parseInrRupeesToMinorUnits(amountController.text)!,
                      )),
                child: const Text('Confirm Bank Credit'),
              ),
            ],
          ),
        ),
      );
    } finally {
      referenceController.dispose();
      amountController.dispose();
    }
    if (result == null || !mounted) return;
    setState(() => _paymentVerificationBusyIds.add(paymentId));
    try {
      await _billingService.verifyReportedDirectUpiV2(
        paymentId: paymentId,
        bankCreditReference: result.reference,
        bankCreditDate: result.date,
        confirmedAmountMinor: result.amount,
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Bank credit verified for ${bill.residentName}.')),
        );
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not verify bank credit. Check the bank transaction and retry.')),
        );
      }
    } finally {
      if (mounted) setState(() => _paymentVerificationBusyIds.remove(paymentId));
    }
  }

  Future<void> _onVerifyPaymentProof(
    BillModel bill,
    Map<String, dynamic> payment,
  ) async {
    if (bill.isV2 && payment['evidenceType'] == 'bank_credit_report') {
      await _onVerifyReportedUpi(bill, payment);
      return;
    }
    final paymentId = payment['id']?.toString() ?? '';

    if (paymentId.isEmpty) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Payment ID is missing.'),
            backgroundColor: Color(0xFFEF4444),
          ),
        );
      }
      return;
    }

    final submittedAmountMinor = payment['submittedAmountMinor'];
    if (bill.isV2 &&
        (payment['currency'] != 'INR' ||
            submittedAmountMinor is! int ||
            submittedAmountMinor <= 0 ||
            submittedAmountMinor > 9007199254740991 ||
            (payment['amountContractVersion'] != null &&
                payment['amountContractVersion'] != 2))) {
      return;
    }

    if (_paymentVerificationBusyIds.contains(paymentId)) return;
    setState(() => _paymentVerificationBusyIds.add(paymentId));

    try {
      int? confirmedAmountMinor;
      if (bill.isV2 && payment['amountContractVersion'] == 2) {
        confirmedAmountMinor = await showDialog<int>(
          context: context,
          barrierDismissible: false,
          builder: (context) => FlexiblePaymentProofReviewDialog(
            claimedAmountMinor: submittedAmountMinor as int,
            previousConfirmedAmountMinor:
                _confirmedAmountRetryValues[paymentId],
          ),
        );
        if (confirmedAmountMinor == null) return;
        _confirmedAmountRetryValues[paymentId] = confirmedAmountMinor;
      } else {
        final confirmation = bill.isV2
            ? 'Verify this submitted payment of '
                  '${formatInrMinorUnits(submittedAmountMinor as int)} '
                  'for ${bill.residentName}?'
            : 'Confirm payment of ₹${bill.amount.toStringAsFixed(2)} '
                  'for ${bill.residentName}?';
        final confirmed = await showDialog<bool>(
          context: context,
          barrierDismissible: false,
          builder: (context) => AlertDialog(
            title: const Text('Verify Payment'),
            content: Text(confirmation),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(context).pop(false),
                child: const Text('Cancel'),
              ),
              ElevatedButton(
                onPressed: () => Navigator.of(context).pop(true),
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFF10B981),
                  foregroundColor: Colors.white,
                ),
                child: const Text('Verify'),
              ),
            ],
          ),
        );
        if (confirmed != true) return;
      }

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Verifying payment...'),
            duration: Duration(seconds: 30),
            backgroundColor: Color(0xFF0E4778),
          ),
        );
      }

      if (bill.isV2) {
        await _billingService.verifyPaymentProofV2(
          paymentId,
          confirmedAmountMinor: confirmedAmountMinor,
        );
      } else {
        await _billingService.verifyPaymentProof(paymentId);
      }
      _confirmedAmountRetryValues.remove(paymentId);

      if (mounted) {
        ScaffoldMessenger.of(context).clearSnackBars();

        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Payment verified for ${bill.residentName}'),
            backgroundColor: const Color(0xFF10B981),
            duration: const Duration(seconds: 3),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).clearSnackBars();
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(paymentVerificationErrorMessage(e)),
            backgroundColor: const Color(0xFFEF4444),
            duration: const Duration(seconds: 4),
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _paymentVerificationBusyIds.remove(paymentId));
      } else {
        _paymentVerificationBusyIds.remove(paymentId);
      }
    }
  }

  // ============================================================================
  // ACTION HANDLERS
  // ============================================================================

  void _onAddBill() {
    CreateMonthlyBillModal.show(
      context,
      onGenerate: (config) async {
        try {
          // Show loading
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Row(
                children: [
                  SizedBox(
                    width: 20.w,
                    height: 20.h,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      valueColor: AlwaysStoppedAnimation<Color>(Colors.white),
                    ),
                  ),
                  SizedBox(width: 12.w),
                  Text('Generating bills...'),
                ],
              ),
              backgroundColor: Color(0xFF0E4778),
              duration: Duration(seconds: 30),
            ),
          );

          // Generate bills with charge breakdown
          final count = await _billingService.generateMonthlyBills(
            adminId: _adminId,
            month: config.monthName,
            year: config.year.toString(),
            totalAmount: config.totalAmount,
            chargeBreakdown: config.chargeBreakdown,
            dueDate: config.dueDate,
            specificFlatIds: config.selectedUnits,
          );

          // Show success
          if (mounted) {
            ScaffoldMessenger.of(context).clearSnackBars();
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(
                  '$count bills generated successfully (Total: ₹${config.totalAmount.toStringAsFixed(0)})',
                ),
                backgroundColor: const Color(0xFF10B981),
                duration: const Duration(seconds: 3),
              ),
            );
          }
        } catch (e) {
          if (mounted) {
            final isExistingBill = e.toString().contains('Existing bill for this unit');
            final message = e.toString().replaceFirst('Bad state: ', '');
            ScaffoldMessenger.of(context).clearSnackBars();
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(isExistingBill ? message : 'Failed to generate bills: $e'),
                backgroundColor: isExistingBill
                    ? const Color(0xFFD97706)
                    : const Color(0xFFEF4444),
                duration: const Duration(seconds: 7),
              ),
            );
          }
        }
      },
    );
  }

  Future<void> _onCreateAdditionalBill() async {
    final adminId = _adminId.trim();
    if (adminId.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Sign in as an administrator to create an Additional Bill.',
          ),
        ),
      );
      return;
    }
    String communityId;
    try {
      communityId = AdminTenantContext.instance.requireCommunityId();
    } catch (_) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Select an authorized community first.')),
      );
      return;
    }
    await CreateAdditionalBillModal.show(
      context,
      adminUid: adminId,
      communityId: communityId,
      gateway: _billingService,
      onCreated: () {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Additional Bill created successfully.'),
            backgroundColor: Color(0xFF10B981),
            duration: Duration(seconds: 3),
          ),
        );
      },
    );
  }

  Future<void> _onCreateRecurringScheduleV2() async {
    final adminId = _adminId.trim();
    if (adminId.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Sign in as an administrator to create a recurring schedule.',
          ),
        ),
      );
      return;
    }
    String communityId;
    try {
      communityId = AdminTenantContext.instance.requireCommunityId();
    } catch (_) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Select an authorized community first.')),
      );
      return;
    }
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => CreateBillingScheduleV2Dialog(
        adminUid: adminId,
        communityId: communityId,
        gateway: _billingService,
        onCreated: () {},
      ),
    );
  }

  void _onSendReminder(BillModel bill) async {
    // Simulate API call
    await Future.delayed(const Duration(milliseconds: 700));

    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Reminder sent to ${bill.residentName}'),
          backgroundColor: const Color(0xFF10B981),
          duration: const Duration(seconds: 2),
        ),
      );
    }

    // TODO: Integrate with push/SMS/WhatsApp APIs
    // - POST /api/bills/{id}/send-reminder
    // - Send notification via preferred channel
  }

  String _offlinePaymentAttemptKey(String communityId, String residentId) =>
      'admin_v2_offline_payment:${base64UrlEncode(utf8.encode(jsonEncode([communityId, residentId]))).replaceAll('=', '')}';

  Future<void> _onRecordOfflinePayment(BillModel bill) async {
    if (!bill.isV2 ||
        !bill.hasValidInrV2Financials ||
        !bill.isCurrentV2Liability ||
        bill.communityId.trim().isEmpty ||
        bill.residentId.trim().isEmpty) {
      return;
    }
    final scope = '${bill.communityId}:${bill.residentId}';
    if (!_offlinePaymentScopesInProgress.add(scope)) return;
    try {
      final preferences = await SharedPreferences.getInstance();
      final preferenceKey = _offlinePaymentAttemptKey(
        bill.communityId,
        bill.residentId,
      );
      final saved = preferences.getString(preferenceKey);
      if (saved != null) {
        final existingAttempt = OfflinePaymentAttempt.tryParse(saved);
        if (existingAttempt == null ||
            existingAttempt.communityId != bill.communityId ||
            existingAttempt.residentId != bill.residentId) {
          await _showOfflineAttemptStorageError();
          return;
        }
        final retry = await _confirmRetryOfflinePayment(existingAttempt);
        if (retry == true) {
          await _submitOfflinePaymentAttempt(
            existingAttempt,
            preferences,
            preferenceKey,
          );
        }
        return;
      }

      final input = await _showOfflinePaymentEntryDialog(bill);
      if (input == null) return;
      final attempt = OfflinePaymentAttempt(
        communityId: bill.communityId,
        residentId: bill.residentId,
        amountMinor: input.amountMinor,
        paymentMethod: input.paymentMethod,
        paymentReference: input.paymentReference,
        idempotencyKey: createOfflinePaymentIdempotencyKey(),
      );
      final persisted = await preferences.setString(
        preferenceKey,
        jsonEncode(attempt.toJson()),
      );
      if (!persisted) {
        await _showOfflineAttemptStorageError();
        return;
      }
      await _submitOfflinePaymentAttempt(attempt, preferences, preferenceKey);
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Offline payment could not be started: $error'),
          backgroundColor: const Color(0xFFEF4444),
        ),
      );
    } finally {
      _offlinePaymentScopesInProgress.remove(scope);
    }
  }

  Future<_OfflinePaymentInput?> _showOfflinePaymentEntryDialog(
    BillModel bill,
  ) async {
    final amountController = TextEditingController();
    final referenceController = TextEditingController();
    var paymentMethod = 'cash';
    var validationMessage = '';
    try {
      return await showDialog<_OfflinePaymentInput>(
        context: context,
        barrierDismissible: false,
        builder: (dialogContext) => StatefulBuilder(
          builder: (context, setDialogState) => AlertDialog(
            title: const Text('Record Offline Payment'),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Payment received for the resident account.'),
                  SizedBox(height: 12.h),
                  Text('Resident: ${bill.residentName}'),
                  Text('Flat / unit: ${bill.flatLabel}'),
                  Text(
                    'Selected bill outstanding (context only): '
                    '${bill.formatV2MinorAmount(bill.outstandingAmountMinor)}',
                  ),
                  SizedBox(height: 12.h),
                  const Text(
                    'This payment is applied to the resident\'s oldest eligible '
                    'outstanding bills first. It may not apply only to the bill '
                    'shown here. Any excess becomes resident credit.',
                  ),
                  SizedBox(height: 16.h),
                  TextField(
                    controller: amountController,
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                    ),
                    decoration: const InputDecoration(
                      labelText: 'Payment amount (₹)',
                      hintText: '0.00',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  SizedBox(height: 12.h),
                  DropdownButtonFormField<String>(
                    initialValue: paymentMethod,
                    decoration: const InputDecoration(
                      labelText: 'Payment method',
                      border: OutlineInputBorder(),
                    ),
                    items: const [
                      DropdownMenuItem(value: 'cash', child: Text('Cash')),
                      DropdownMenuItem(
                        value: 'bank_transfer',
                        child: Text('Bank Transfer'),
                      ),
                      DropdownMenuItem(value: 'cheque', child: Text('Cheque')),
                    ],
                    onChanged: (value) {
                      if (value != null) {
                        setDialogState(() => paymentMethod = value);
                      }
                    },
                  ),
                  SizedBox(height: 12.h),
                  TextField(
                    controller: referenceController,
                    maxLength: 200,
                    decoration: const InputDecoration(
                      labelText: 'Reference (optional)',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  if (validationMessage.isNotEmpty) ...[
                    SizedBox(height: 8.h),
                    Text(
                      validationMessage,
                      style: const TextStyle(color: Color(0xFFDC2626)),
                    ),
                  ],
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(),
                child: const Text('Cancel'),
              ),
              ElevatedButton(
                onPressed: () {
                  final amountMinor = parseInrRupeesToMinorUnits(
                    amountController.text,
                  );
                  if (amountMinor == null) {
                    setDialogState(
                      () => validationMessage =
                          'Enter a positive INR amount with at most two decimal places.',
                    );
                    return;
                  }
                  final reference = referenceController.text.trim();
                  if (reference.length > 200) {
                    setDialogState(
                      () => validationMessage =
                          'Reference must be 200 characters or fewer.',
                    );
                    return;
                  }
                  Navigator.of(dialogContext).pop(
                    _OfflinePaymentInput(
                      amountMinor: amountMinor,
                      paymentMethod: paymentMethod,
                      paymentReference: reference.isEmpty ? null : reference,
                    ),
                  );
                },
                child: const Text('Continue'),
              ),
            ],
          ),
        ),
      );
    } finally {
      amountController.dispose();
      referenceController.dispose();
    }
  }

  Future<bool?> _confirmRetryOfflinePayment(OfflinePaymentAttempt attempt) {
    return showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Unresolved Offline Payment'),
        content: Text(
          'A previous request for ${formatInrMinorUnits(attempt.amountMinor)} '
          '(${formatPaymentMethod(attempt.paymentMethod)}) has no confirmed result. '
          'Retry the exact saved request before starting another payment?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Close'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Retry Saved Payment'),
          ),
        ],
      ),
    );
  }

  Future<void> _showOfflineAttemptStorageError() => showDialog<void>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: const Text('Saved Payment Needs Review'),
      content: const Text(
        'The saved offline payment attempt could not be read or stored safely. '
        'No new payment was submitted.',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(dialogContext).pop(),
          child: const Text('Close'),
        ),
      ],
    ),
  );

  Future<void> _submitOfflinePaymentAttempt(
    OfflinePaymentAttempt attempt,
    SharedPreferences preferences,
    String preferenceKey,
  ) async {
    while (mounted) {
      try {
        final result = await _billingService.recordOfflinePaymentV2(
          communityId: attempt.communityId,
          residentId: attempt.residentId,
          amountMinor: attempt.amountMinor,
          paymentMethod: attempt.paymentMethod,
          paymentReference: attempt.paymentReference,
          idempotencyKey: attempt.idempotencyKey,
        );
        if (result['success'] != true) {
          throw StateError('The callable did not confirm a successful result.');
        }
        await preferences.remove(preferenceKey);
        await _showOfflinePaymentResult(attempt, result);
        return;
      } catch (error) {
        if (!mounted) return;
        final retry = await showDialog<bool>(
          context: context,
          barrierDismissible: false,
          builder: (dialogContext) => AlertDialog(
            title: const Text('Payment Result Unresolved'),
            content: Text(
              'The request may have reached the server. The exact payment '
              'attempt is saved and will not be replaced. Retry it to recover '
              'the result.\n\n$error',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(false),
                child: const Text('Close'),
              ),
              ElevatedButton(
                onPressed: () => Navigator.of(dialogContext).pop(true),
                child: const Text('Retry Saved Payment'),
              ),
            ],
          ),
        );
        if (retry != true) return;
      }
    }
  }

  Future<void> _showOfflinePaymentResult(
    OfflinePaymentAttempt attempt,
    Map<String, dynamic> result,
  ) {
    final alreadyCompleted = result['alreadyCompleted'] == true;
    final transactionId = result['transactionId'] is String
        ? result['transactionId'] as String
        : 'Unavailable';
    final allocations = result['allocations'] is List
        ? result['allocations'] as List
        : const [];
    final excessCreditMinor = result['excessCreditMinor'];
    final allocationLines = allocations
        .whereType<Map>()
        .map((raw) {
          final allocation = Map<String, dynamic>.from(raw);
          final billId = allocation['billId'];
          final amountMinor = allocation['amountMinor'];
          if (billId is! String ||
              billId.isEmpty ||
              amountMinor is! int ||
              amountMinor <= 0 ||
              amountMinor > _maxSafeMinorAmount) {
            return null;
          }
          return '$billId: ${formatInrMinorUnits(amountMinor)}';
        })
        .whereType<String>()
        .toList();
    return showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(
          alreadyCompleted ? 'Payment Recovered' : 'Payment Recorded',
        ),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                alreadyCompleted
                    ? 'Payment already recorded. The previous request was recovered safely.'
                    : 'Payment recorded for the resident account.',
              ),
              SizedBox(height: 12.h),
              Text('Transaction ID: $transactionId'),
              Text(
                'Payment amount: ${formatInrMinorUnits(attempt.amountMinor)}',
              ),
              Text('Allocations: ${allocations.length}'),
              if (allocationLines.isNotEmpty) ...[
                SizedBox(height: 8.h),
                for (final line in allocationLines) Text(line),
              ],
              if (excessCreditMinor is int &&
                  excessCreditMinor > 0 &&
                  excessCreditMinor <= _maxSafeMinorAmount) ...[
                SizedBox(height: 8.h),
                Text(
                  'Excess resident credit: '
                  '${formatInrMinorUnits(excessCreditMinor)}',
                ),
              ],
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('Done'),
          ),
        ],
      ),
    );
  }

  Future<void> _onRecordPayment(BillModel bill) async {
    if (bill.isV2) return;
    if (bill.status == 'paid' ||
        bill.paymentId?.trim().isNotEmpty == true ||
        bill.paidAt != null) {
      return;
    }

    _paymentReferenceController.clear();
    final recorded = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (context) => _buildConfirmPaymentDialog(bill),
    );
    _paymentReferenceController.clear();

    if (recorded == true && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Row(
              children: [
                Icon(Icons.check_circle, color: Colors.white, size: 20.w),
                SizedBox(width: 12.w),
                Expanded(
                  child: Text(
                    'Payment recorded for ${bill.residentName}.',
                  ),
                ),
              ],
            ),
            backgroundColor: const Color(0xFF10B981),
            duration: const Duration(seconds: 3),
            behavior: SnackBarBehavior.floating,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(10.r),
            ),
          ),
        );
    }
  }

  Widget _buildConfirmPaymentDialog(BillModel bill) {
    String selectedPaymentMethod = 'Cash';
    bool saving = false;
    const paymentMethods = offlinePaymentMethodOptions;

    return StatefulBuilder(
      builder: (context, setState) {
        return AlertDialog(
          backgroundColor: Colors.white,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20.r),
          ),
          contentPadding: EdgeInsets.zero,
          content: Container(
            width: MediaQuery.of(context).size.width * 0.85,
            constraints: BoxConstraints(maxWidth: 400.w),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  // Header
                  Container(
                    padding: EdgeInsets.all(24.w),
                    decoration: BoxDecoration(
                      color: Color(0xFFEFF6FF),
                      borderRadius: BorderRadius.only(
                        topLeft: Radius.circular(20.r),
                        topRight: Radius.circular(20.r),
                      ),
                    ),
                    child: Column(
                      children: [
                        Container(
                          width: 64.w,
                          height: 64.h,
                          decoration: BoxDecoration(
                            color: const Color(0xFF0E4778),
                            shape: BoxShape.circle,
                            boxShadow: [
                              BoxShadow(
                                color: const Color(0xFF0E4778).withOpacity(0.3),
                                blurRadius: 12,
                                offset: const Offset(0, 4),
                              ),
                            ],
                          ),
                          child: Icon(
                            Icons.payment,
                            color: Colors.white,
                            size: 32.w,
                          ),
                        ),
                        SizedBox(height: 16.h),
                        Text(
                          'Record Payment',
                          style: TextStyle(
                            fontSize: 22.sp,
                            fontWeight: FontWeight.w700,
                            color: Color(0xFF111111),
                          ),
                        ),
                        SizedBox(height: 6.h),
                        Text(
                          'Confirm the community received this payment.',
                          style: TextStyle(
                            fontSize: 14.sp,
                            color: Colors.grey[600],
                          ),
                        ),
                      ],
                    ),
                  ),

                  // Content
                  Padding(
                    padding: EdgeInsets.all(24.w),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        // Bill details
                        Container(
                          padding: EdgeInsets.all(16.w),
                          decoration: BoxDecoration(
                            color: const Color(0xFFF9FAFB),
                            borderRadius: BorderRadius.circular(12.r),
                            border: Border.all(color: const Color(0xFFE5E7EB)),
                          ),
                          child: Column(
                            children: [
                              _buildDialogDetailRow(
                                'Resident',
                                bill.residentName,
                                Icons.person_outline,
                              ),
                              SizedBox(height: 12.h),
                              _buildDialogDetailRow(
                                'Flat',
                                bill.flatLabel,
                                Icons.home_outlined,
                              ),
                              SizedBox(height: 12.h),
                              _buildDialogDetailRow(
                                'Amount',
                                '₹${bill.amount.toStringAsFixed(0).replaceAllMapped(RegExp(r'(\d{1,3})(?=(\d{3})+(?!\d))'), (Match m) => '${m[1]},')}',
                                Icons.currency_rupee,
                                isAmount: true,
                              ),
                              SizedBox(height: 12.h),
                              _buildDialogDetailRow(
                                'Date',
                                DateFormat(
                                  'dd MMM yyyy',
                                ).format(DateTime.now()),
                                Icons.calendar_today_outlined,
                              ),
                            ],
                          ),
                        ),

                        SizedBox(height: 16.h),

                        TextField(
                          controller: _paymentReferenceController,
                          enabled: !saving,
                          maxLength: 200,
                          decoration: const InputDecoration(
                            labelText: 'Reference / receipt number (optional)',
                            border: OutlineInputBorder(),
                          ),
                        ),

                        SizedBox(height: 20.h),

                        // Payment method
                        Text(
                          'Payment Method',
                          style: TextStyle(
                            fontSize: 14.sp,
                            fontWeight: FontWeight.w600,
                            color: Color(0xFF374151),
                          ),
                        ),
                        SizedBox(height: 10.h),
                        Container(
                          padding: EdgeInsets.symmetric(horizontal: 14.w),
                          decoration: BoxDecoration(
                            color: Colors.white,
                            borderRadius: BorderRadius.circular(12.r),
                            border: Border.all(color: const Color(0xFFE5E7EB)),
                          ),
                          child: DropdownButtonHideUnderline(
                            child: DropdownButton<String>(
                              value: selectedPaymentMethod,
                              isExpanded: true,
                              icon: const Icon(
                                Icons.keyboard_arrow_down,
                                color: Color(0xFF9CA3AF),
                              ),
                              style: TextStyle(
                                fontSize: 15.sp,
                                color: Color(0xFF111111),
                              ),
                              items: paymentMethods.map((method) {
                                return DropdownMenuItem(
                                  value: method,
                                  child: Row(
                                    children: [
                                      Icon(
                                        _getPaymentIcon(method),
                                        size: 20.w,
                                        color: const Color(0xFF6B7280),
                                      ),
                                      SizedBox(width: 10.w),
                                      Text(method),
                                    ],
                                  ),
                                );
                              }).toList(),
                              onChanged: saving
                                  ? null
                                  : (value) {
                                      if (value != null) {
                                        setState(() {
                                          selectedPaymentMethod = value;
                                        });
                                      }
                                    },
                            ),
                          ),
                        ),

                        SizedBox(height: 20.h),

                        // Warning
                        Container(
                          padding: EdgeInsets.all(12.w),
                          decoration: BoxDecoration(
                            color: const Color(0xFFFEF3C7),
                            borderRadius: BorderRadius.circular(10.r),
                          ),
                          child: Row(
                            children: [
                              Icon(
                                Icons.info_outline,
                                color: Color(0xFFF59E0B),
                                size: 20.w,
                              ),
                              SizedBox(width: 10.w),
                              Expanded(
                                child: Text(
                                  'This records that the community received payment and cannot be undone.',
                                  style: TextStyle(
                                    fontSize: 12.sp,
                                    color: Colors.grey[800],
                                    height: 1.4,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),

                  PaymentSubmissionActions(
                    label: selectedPaymentMethod == 'Cash'
                        ? 'Confirm Cash Received'
                        : 'Confirm $selectedPaymentMethod Received',
                    onSavingChanged: (isSaving) => setState(() {
                      saving = isSaving;
                    }),
                    onCancel: () => Navigator.of(context).pop(),
                    onSubmit: () => _billingService.recordPayment(
                      bill.id,
                      paymentMethod: offlinePaymentMethodValue(
                        selectedPaymentMethod,
                      ),
                      paymentReference: _paymentReferenceController.text.trim(),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildDialogDetailRow(
    String label,
    String value,
    IconData icon, {
    bool isAmount = false,
  }) {
    return Row(
      children: [
        Container(
          width: 32.w,
          height: 32.h,
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(8.r),
          ),
          child: Icon(icon, size: 18.w, color: const Color(0xFF6B7280)),
        ),
        SizedBox(width: 12.w),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                label,
                style: TextStyle(fontSize: 12.sp, color: Colors.grey[600]),
              ),
              SizedBox(height: 2.h),
              isAmount
                  ? Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(
                          Icons.currency_rupee,
                          size: 18.w,
                          color: const Color(0xFF10B981),
                        ),
                        Text(
                          value.replaceFirst('₹', ''),
                          style: TextStyle(
                            fontSize: 18.sp,
                            fontWeight: FontWeight.w700,
                            color: Color(0xFF10B981),
                          ),
                        ),
                      ],
                    )
                  : Text(
                      value,
                      style: TextStyle(
                        fontSize: 15.sp,
                        fontWeight: FontWeight.w600,
                        color: Color(0xFF111111),
                      ),
                    ),
            ],
          ),
        ),
      ],
    );
  }

  IconData _getPaymentIcon(String method) {
    switch (method) {
      case 'Cash':
        return Icons.money;
      case 'Bank Transfer':
        return Icons.account_balance;
      case 'Cheque':
        return Icons.receipt_long;
      case 'UPI':
        return Icons.qr_code_scanner;
      default:
        return Icons.payment;
    }
  }

  Future<void> _onDownloadBill(BillModel bill) async {
    // Generating a PDF in the app's temporary directory is not a user
    // download. Only the explicit Download action saves it to Downloads.
    var loadingDialogOpen = true;
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => Center(
        child: Card(
          child: Padding(
            padding: EdgeInsets.all(24.w),
            child: const Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                CircularProgressIndicator(),
                SizedBox(width: 16),
                Text('Preparing invoice preview…'),
              ],
            ),
          ),
        ),
      ),
    );

    try {
      final invoiceService = InvoiceGeneratorService();
      final pdfFile = await invoiceService.generateInvoice(bill);
      if (!mounted) return;
      Navigator.of(context).pop();
      loadingDialogOpen = false;

      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (previewContext) => Scaffold(
            appBar: AppBar(title: const Text('Invoice Preview')),
            body: PdfPreview(
              build: (_) => pdfFile.readAsBytes(),
              allowPrinting: false,
              allowSharing: false,
              canChangeOrientation: false,
              canChangePageFormat: false,
              useActions: false,
            ),
            bottomNavigationBar: SafeArea(
              minimum: const EdgeInsets.all(16),
              child: Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: () async {
                        try {
                          await invoiceService.shareInvoice(pdfFile, bill);
                        } catch (e) {
                          if (previewContext.mounted) {
                            ScaffoldMessenger.of(previewContext).showSnackBar(
                              SnackBar(content: Text('Unable to share invoice: $e')),
                            );
                          }
                        }
                      },
                      icon: const Icon(Icons.share_outlined),
                      label: const Text('Share'),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: FilledButton.icon(
                      onPressed: () async {
                        try {
                          final savedPath =
                              await invoiceService.downloadInvoice(pdfFile);
                          if (previewContext.mounted) {
                            ScaffoldMessenger.of(previewContext).showSnackBar(
                              SnackBar(
                                content: Text(
                                  'Invoice saved: ${savedPath.split('/').last}',
                                ),
                              ),
                            );
                          }
                        } catch (e) {
                          if (previewContext.mounted) {
                            ScaffoldMessenger.of(previewContext).showSnackBar(
                              SnackBar(content: Text('Unable to download invoice: $e')),
                            );
                          }
                        }
                      },
                      icon: const Icon(Icons.download_outlined),
                      label: const Text('Download'),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      if (loadingDialogOpen) Navigator.of(context).pop();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Failed to prepare invoice: $e')),
      );
    }
  }

  Future<void> _onDeleteBill(BillModel bill) async {
    // Show confirmation dialog
    final confirmed = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (context) => _buildDeleteConfirmationDialog(bill),
    );

    if (confirmed != true) return;

    try {
      // Delete bill from Firestore
      await _billingService.deleteBill(bill.id);

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Row(
              children: [
                Icon(Icons.check_circle, color: Colors.white, size: 20.w),
                SizedBox(width: 12.w),
                Expanded(child: Text('Bill deleted for ${bill.residentName}')),
              ],
            ),
            backgroundColor: const Color(0xFF10B981),
            duration: const Duration(seconds: 3),
            behavior: SnackBarBehavior.floating,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(10.r),
            ),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Row(
              children: [
                Icon(Icons.error_outline, color: Colors.white, size: 20.w),
                SizedBox(width: 12.w),
                Expanded(child: Text('Failed to delete bill: $e')),
              ],
            ),
            backgroundColor: const Color(0xFFEF4444),
            duration: const Duration(seconds: 4),
            behavior: SnackBarBehavior.floating,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(10.r),
            ),
          ),
        );
      }
    }
  }

  Widget _buildDeleteConfirmationDialog(BillModel bill) {
    return AlertDialog(
      backgroundColor: Colors.white,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20.r)),
      contentPadding: EdgeInsets.zero,
      content: Container(
        width: MediaQuery.of(context).size.width * 0.85,
        constraints: BoxConstraints(maxWidth: 400.w),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // Header
            Container(
              padding: EdgeInsets.all(24.w),
              decoration: BoxDecoration(
                color: Color(0xFFFEF2F2),
                borderRadius: BorderRadius.only(
                  topLeft: Radius.circular(20.r),
                  topRight: Radius.circular(20.r),
                ),
              ),
              child: Column(
                children: [
                  Container(
                    width: 64.w,
                    height: 64.h,
                    decoration: BoxDecoration(
                      color: const Color(0xFFEF4444),
                      shape: BoxShape.circle,
                      boxShadow: [
                        BoxShadow(
                          color: const Color(0xFFEF4444).withOpacity(0.3),
                          blurRadius: 12,
                          offset: const Offset(0, 4),
                        ),
                      ],
                    ),
                    child: Icon(
                      Icons.delete_outline,
                      color: Colors.white,
                      size: 32.w,
                    ),
                  ),
                  SizedBox(height: 16.h),
                  Text(
                    'Delete Bill?',
                    style: TextStyle(
                      fontSize: 22.sp,
                      fontWeight: FontWeight.w700,
                      color: Color(0xFF111111),
                    ),
                  ),
                  SizedBox(height: 6.h),
                  Text(
                    'This action cannot be undone',
                    style: TextStyle(fontSize: 14.sp, color: Colors.grey[600]),
                  ),
                ],
              ),
            ),

            // Content
            Padding(
              padding: EdgeInsets.all(24.w),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // Bill details
                  Container(
                    padding: EdgeInsets.all(16.w),
                    decoration: BoxDecoration(
                      color: const Color(0xFFF9FAFB),
                      borderRadius: BorderRadius.circular(12.r),
                      border: Border.all(color: const Color(0xFFE5E7EB)),
                    ),
                    child: Column(
                      children: [
                        _buildDialogDetailRow(
                          'Resident',
                          bill.residentName,
                          Icons.person_outline,
                        ),
                        SizedBox(height: 12.h),
                        _buildDialogDetailRow(
                          'Flat',
                          bill.flatLabel,
                          Icons.home_outlined,
                        ),
                        SizedBox(height: 12.h),
                        _buildDialogDetailRow(
                          'Amount',
                          '₹${bill.amount.toStringAsFixed(0).replaceAllMapped(RegExp(r'(\d{1,3})(?=(\d{3})+(?!\d))'), (Match m) => '${m[1]},')}',
                          Icons.currency_rupee,
                          isAmount: true,
                        ),
                        SizedBox(height: 12.h),
                        _buildDialogDetailRow(
                          'Period',
                          '${bill.month} ${bill.year}',
                          Icons.calendar_today_outlined,
                        ),
                      ],
                    ),
                  ),

                  SizedBox(height: 20.h),

                  // Warning
                  Container(
                    padding: EdgeInsets.all(12.w),
                    decoration: BoxDecoration(
                      color: const Color(0xFFFEF2F2),
                      borderRadius: BorderRadius.circular(10.r),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Icons.warning_amber_rounded,
                          color: Color(0xFFEF4444),
                          size: 20.w,
                        ),
                        SizedBox(width: 10.w),
                        Expanded(
                          child: Text(
                            'Deleting this bill will permanently remove it from the system.',
                            style: TextStyle(
                              fontSize: 12.sp,
                              color: Colors.grey[800],
                              height: 1.4,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),

            // Buttons
            Container(
              padding: EdgeInsets.fromLTRB(24.w, 0, 24.w, 24.h),
              child: Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      onPressed: () => Navigator.of(context).pop(false),
                      style: OutlinedButton.styleFrom(
                        padding: EdgeInsets.symmetric(vertical: 14.h),
                        side: const BorderSide(
                          color: Color(0xFFE5E7EB),
                          width: 1.5,
                        ),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12.r),
                        ),
                      ),
                      child: Text(
                        'Cancel',
                        style: TextStyle(
                          fontSize: 16.sp,
                          fontWeight: FontWeight.w600,
                          color: Color(0xFF6B7280),
                        ),
                      ),
                    ),
                  ),
                  SizedBox(width: 12.w),
                  Expanded(
                    child: ElevatedButton(
                      onPressed: () => Navigator.of(context).pop(true),
                      style: ElevatedButton.styleFrom(
                        padding: EdgeInsets.symmetric(vertical: 14.h),
                        backgroundColor: const Color(0xFFEF4444),
                        elevation: 0,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12.r),
                        ),
                      ),
                      child: Text(
                        'Delete',
                        style: TextStyle(
                          fontSize: 16.sp,
                          fontWeight: FontWeight.w600,
                          color: Colors.white,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  // Reconciliation is community-wide as of generation, not filtered by bill dates.
  Future<List<List<String>>> _facilityReconciliationExportRows(String communityId) async {
    final response = await FirebaseFunctions.instanceFor(region: 'asia-southeast1')
        .httpsCallable('listUnreportedFacilityReceipts')
        .call({'communityId': communityId});
    final data = response.data as Map;
    if (data['success'] != true || data['receipts'] is! List) {
      throw StateError('Facility reconciliation history unavailable.');
    }
    final receipts = (data['receipts'] as List).cast<Map>();
    int received = 0, refunded = 0;
    String money(int minor) => (minor / 100).toStringAsFixed(2);
    for (final row in receipts) {
      if (row['communityId'] != communityId || row['amountMinor'] is! int ||
          (row['amountMinor'] as int) <= 0) {
        throw StateError('Invalid facility reconciliation record.');
      }
      final amount = row['amountMinor'] as int;
      received += amount;
      if (row['refund'] != null) {
        final refund = row['refund'] as Map;
        if (refund['amountMinor'] != amount) {
          throw StateError('Invalid facility refund amount.');
        }
        refunded += amount;
      }
    }
    return [
      ['Actual receipts (INR)', money(received)],
      ['Completed refunds (INR)', money(refunded)],
      ['Outstanding refundable liability (INR)', money(received - refunded)],
    ];
  }

  Future<void> _onExportPDF(List<BillModel> bills) async {
    if (bills.isEmpty) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('No bills available to export'),
            backgroundColor: Color(0xFFF59E0B),
            duration: Duration(seconds: 3),
          ),
        );
      }
      return;
    }

    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Generating billing PDF...'),
          backgroundColor: Color(0xFF0E4778),
          duration: Duration(seconds: 30),
        ),
      );
    }

    try {
      final communityId = AdminTenantContext.instance.requireCommunityId();
      final generatedAt = DateTime.now();
      final currencyFormat = NumberFormat('#,##0.00');
      final reportPeriod = _getExportPeriodLabel(bills);
      final reconciliation = await _facilityReconciliationExportRows(communityId);
      final logoBytes = await rootBundle.load('assets/branding/admin_transparent.png');

      final hominodeLogo = pw.MemoryImage(logoBytes.buffer.asUint8List());

      final totalAmount = bills.fold<double>(
        0,
        (sum, bill) => sum + bill.amount,
      );
      final paidAmount = bills
          .where((bill) => bill.status == 'paid')
          .fold<double>(0, (sum, bill) => sum + bill.amount);
      final pendingAmount = bills
          .where((bill) => bill.status == 'pending')
          .fold<double>(0, (sum, bill) => sum + bill.amount);
      final overdueAmount = bills
          .where((bill) => bill.status == 'overdue')
          .fold<double>(0, (sum, bill) => sum + bill.amount);

      final pdf = pw.Document();

      pdf.addPage(
        pw.MultiPage(
          pageFormat: PdfPageFormat.a4.landscape,
          margin: const pw.EdgeInsets.all(28),
          header: (context) => pw.Container(
            padding: const pw.EdgeInsets.only(bottom: 12),
            decoration: const pw.BoxDecoration(
              border: pw.Border(
                bottom: pw.BorderSide(color: PdfColors.blue900, width: 1.5),
              ),
            ),
            child: pw.Row(
              mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
              crossAxisAlignment: pw.CrossAxisAlignment.center,
              children: [
                pw.Image(hominodeLogo, width: 38, height: 38),
                pw.SizedBox(width: 10),
                pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.start,
                  children: [
                    pw.Text(
                      'HOMINODE',
                      style: pw.TextStyle(
                        fontSize: 22,
                        fontWeight: pw.FontWeight.bold,
                        color: PdfColors.blue900,
                      ),
                    ),
                    pw.SizedBox(height: 2),
                    pw.Text(
                      'Billing & Collection Report',
                      style: pw.TextStyle(
                        fontSize: 13,
                        fontWeight: pw.FontWeight.bold,
                        color: PdfColors.grey800,
                      ),
                    ),
                  ],
                ),
                pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.end,
                  children: [
                    pw.Text(
                      'Community: $communityId',
                      style: pw.TextStyle(
                        fontSize: 9,
                        fontWeight: pw.FontWeight.bold,
                      ),
                    ),
                    pw.SizedBox(height: 3),
                    pw.Text(
                      'Report Period: $reportPeriod',
                      style: pw.TextStyle(
                        fontSize: 9,
                        fontWeight: pw.FontWeight.bold,
                        color: PdfColors.blue900,
                      ),
                    ),
                    pw.SizedBox(height: 3),
                    pw.Text(
                      'Generated: ${DateFormat('dd MMM yyyy, hh:mm a').format(generatedAt)}',
                      style: const pw.TextStyle(
                        fontSize: 8,
                        color: PdfColors.grey700,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          footer: (context) => pw.Align(
            alignment: pw.Alignment.centerRight,
            child: pw.Text(
              'Page ${context.pageNumber} of ${context.pagesCount}',
              style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey600),
            ),
          ),
          build: (context) => [
            pw.SizedBox(height: 12),
            pw.Wrap(
              spacing: 10,
              runSpacing: 10,
              children: [
                _buildPdfSummaryCard('Bills', bills.length.toString()),
                _buildPdfSummaryCard(
                  'Total',
                  'INR ${currencyFormat.format(totalAmount)}',
                ),
                _buildPdfSummaryCard(
                  'Paid',
                  'INR ${currencyFormat.format(paidAmount)}',
                ),
                _buildPdfSummaryCard(
                  'Pending',
                  'INR ${currencyFormat.format(pendingAmount)}',
                ),
                _buildPdfSummaryCard(
                  'Overdue',
                  'INR ${currencyFormat.format(overdueAmount)}',
                ),
              ],
            ),
            pw.SizedBox(height: 12),
            pw.Text('Facility reconciliation (all community history as of generation; separate from filtered billing totals)', style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 10)),
            for (final row in reconciliation) pw.Text('${row[0]}: ${row[1]}', style: const pw.TextStyle(fontSize: 9)),
            pw.SizedBox(height: 18),
            pw.Table.fromTextArray(
              headers: const [
                'Resident',
                'Flat',
                'Period',
                'Amount',
                'Status',
                'Due Date',
                'Paid Date',
              ],
              data: bills.map((bill) {
                return [
                  bill.residentName,
                  bill.flatLabel,
                  '${bill.month} ${bill.year}',
                  'INR ${currencyFormat.format(bill.amount)}',
                  bill.status.toUpperCase(),
                  bill.dueDate != null
                      ? DateFormat('dd MMM yyyy').format(bill.dueDate!)
                      : '-',
                  bill.paidAt != null
                      ? DateFormat('dd MMM yyyy').format(bill.paidAt!)
                      : '-',
                ];
              }).toList(),
              headerDecoration: const pw.BoxDecoration(
                color: PdfColors.blue900,
              ),
              headerStyle: pw.TextStyle(
                color: PdfColors.white,
                fontSize: 9,
                fontWeight: pw.FontWeight.bold,
              ),
              cellStyle: const pw.TextStyle(fontSize: 8),
              cellAlignment: pw.Alignment.centerLeft,
              cellPadding: const pw.EdgeInsets.symmetric(
                horizontal: 6,
                vertical: 6,
              ),
              border: pw.TableBorder.all(color: PdfColors.grey300, width: 0.5),
              rowDecoration: const pw.BoxDecoration(color: PdfColors.white),
              oddRowDecoration: const pw.BoxDecoration(
                color: PdfColors.grey100,
              ),
              columnWidths: {
                0: const pw.FlexColumnWidth(1.6),
                1: const pw.FlexColumnWidth(0.8),
                2: const pw.FlexColumnWidth(1.0),
                3: const pw.FlexColumnWidth(1.0),
                4: const pw.FlexColumnWidth(0.8),
                5: const pw.FlexColumnWidth(1.1),
                6: const pw.FlexColumnWidth(1.1),
              },
            ),
          ],
        ),
      );

      final bytes = await pdf.save();
      final fileName =
          'hominode_billing_report_${DateFormat('yyyyMMdd_HHmm').format(generatedAt)}.pdf';

      if (mounted) {
        ScaffoldMessenger.of(context).clearSnackBars();
      }

      await Printing.sharePdf(bytes: bytes, filename: fileName);

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Billing PDF generated successfully'),
            backgroundColor: Color(0xFF10B981),
            duration: Duration(seconds: 2),
          ),
        );
      }
    } catch (e, stackTrace) {
      debugPrint('Billing PDF export failed: $e');
      debugPrint('$stackTrace');

      if (mounted) {
        ScaffoldMessenger.of(context).clearSnackBars();
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Failed to export PDF: $e'),
            backgroundColor: const Color(0xFFEF4444),
            duration: const Duration(seconds: 4),
          ),
        );
      }
    }
  }

  pw.Widget _buildPdfSummaryCard(String label, String value) {
    return pw.Container(
      width: 125,
      padding: const pw.EdgeInsets.all(10),
      decoration: pw.BoxDecoration(
        color: PdfColors.grey100,
        borderRadius: pw.BorderRadius.circular(6),
        border: pw.Border.all(color: PdfColors.grey300, width: 0.5),
      ),
      child: pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.start,
        children: [
          pw.Text(
            label,
            style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey700),
          ),
          pw.SizedBox(height: 4),
          pw.Text(
            value,
            style: pw.TextStyle(
              fontSize: 11,
              fontWeight: pw.FontWeight.bold,
              color: PdfColors.blue900,
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _onExportExcel(List<BillModel> bills) async {
    if (bills.isEmpty) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('No billing records available to export.'),
            backgroundColor: Color(0xFFF59E0B),
          ),
        );
      }
      return;
    }
    if (mounted) {
      showDialog(
        context: context,
        barrierDismissible: false,
        builder: (_) => const Center(child: CircularProgressIndicator()),
      );
    }
    final reportPeriod = _getExportPeriodLabel(bills);
    try {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Generating Excel report...'),
            backgroundColor: Color(0xFF0E4778),
            duration: Duration(seconds: 2),
          ),
        );
      }

      final communityId = AdminTenantContext.instance.requireCommunityId();

      final reconciliation = await _facilityReconciliationExportRows(communityId);
      final excel = xls.Excel.createExcel();

      // Rename default sheet.
      final defaultSheet = excel.getDefaultSheet();
      if (defaultSheet != null && defaultSheet != 'Billing Report') {
        excel.rename(defaultSheet, 'Billing Report');
      }

      final sheet = excel['Billing Report'];

      // Report information.
      sheet.appendRow([xls.TextCellValue('HOMINODE BILLING REPORT')]);

      sheet.appendRow([
        xls.TextCellValue('Community'),
        xls.TextCellValue(communityId),
      ]);

      sheet.appendRow([
        xls.TextCellValue('Report Period'),
        xls.TextCellValue(reportPeriod),
      ]);

      sheet.appendRow([
        xls.TextCellValue('Generated'),
        xls.TextCellValue(
          DateFormat('dd MMM yyyy, hh:mm a').format(DateTime.now()),
        ),
      ]);

      sheet.appendRow([]);

      // Empty row.
      sheet.appendRow([]);

      // Column headers.
      sheet.appendRow([
        xls.TextCellValue('Resident'),
        xls.TextCellValue('Unit'),
        xls.TextCellValue('Period'),
        xls.TextCellValue('Amount (INR)'),
        xls.TextCellValue('Status'),
        xls.TextCellValue('Due Date'),
        xls.TextCellValue('Paid Date'),
      ]);
      final titleCell = sheet.cell(xls.CellIndex.indexByString('A1'));

      titleCell.cellStyle = xls.CellStyle(
        bold: true,
        fontSize: 18,
        fontColorHex: xls.ExcelColor.fromHexString('#0E4778'),
      );

      final headerStyle = xls.CellStyle(
        bold: true,
        fontColorHex: xls.ExcelColor.fromHexString('#FFFFFF'),
        backgroundColorHex: xls.ExcelColor.fromHexString('#0E4778'),
        horizontalAlign: xls.HorizontalAlign.Center,
        verticalAlign: xls.VerticalAlign.Center,
      );
      // Apply header style to column headers.
      for (var col = 0; col < 7; col++) {
        final cell = sheet.cell(
          xls.CellIndex.indexByColumnRow(columnIndex: col, rowIndex: 9),
        );
        cell.cellStyle = headerStyle;
      }
      for (final bill in bills) {
        sheet.appendRow([
          xls.TextCellValue(bill.residentName),
          xls.TextCellValue(bill.flatLabel),
          xls.TextCellValue('${bill.month} ${bill.year}'),
          xls.DoubleCellValue(bill.amount),
          xls.TextCellValue(bill.status.toUpperCase()),
          xls.TextCellValue(
            bill.dueDate == null
                ? ''
                : DateFormat('dd-MM-yyyy').format(bill.dueDate!),
          ),
          xls.TextCellValue(
            bill.paidAt == null
                ? ''
                : DateFormat('dd-MM-yyyy').format(bill.paidAt!),
          ),
        ]);
      }

      // Summary section.
      final totalAmount = bills.fold<double>(
        0,
        (sum, bill) => sum + bill.amount,
      );

      final paidAmount = bills
          .where((bill) => bill.status == 'paid')
          .fold<double>(0, (sum, bill) => sum + bill.amount);

      final pendingAmount = bills
          .where((bill) => bill.status == 'pending')
          .fold<double>(0, (sum, bill) => sum + bill.amount);

      final overdueAmount = bills
          .where((bill) => bill.status == 'overdue')
          .fold<double>(0, (sum, bill) => sum + bill.amount);

      sheet.appendRow([]);
      sheet.appendRow([xls.TextCellValue('SUMMARY')]);

      sheet.appendRow([
        xls.TextCellValue('Total Bills'),
        xls.IntCellValue(bills.length),
      ]);

      sheet.appendRow([
        xls.TextCellValue('Total Amount'),
        xls.DoubleCellValue(totalAmount),
      ]);

      sheet.appendRow([
        xls.TextCellValue('Paid Amount'),
        xls.DoubleCellValue(paidAmount),
      ]);

      sheet.appendRow([
        xls.TextCellValue('Pending Amount'),
        xls.DoubleCellValue(pendingAmount),
      ]);

      sheet.appendRow([
        xls.TextCellValue('Overdue Amount'),
        xls.DoubleCellValue(overdueAmount),
      ]);
      sheet.setColumnWidth(0, 24); // Resident
      sheet.setColumnWidth(1, 12); // Unit
      sheet.setColumnWidth(2, 16); // Period
      sheet.setColumnWidth(3, 16); // Amount
      sheet.setColumnWidth(4, 12); // Status
      sheet.setColumnWidth(5, 16); // Due Date
      sheet.setColumnWidth(6, 16); // Paid Date

      final reconciliationSheet = excel['Facility Reconciliation'];
      reconciliationSheet.appendRow([xls.TextCellValue('All community history as of generation; separate from filtered billing totals')]);
      reconciliationSheet.appendRow([]);
      for (final row in reconciliation) {
        reconciliationSheet.appendRow([xls.TextCellValue(row[0]), xls.DoubleCellValue(double.parse(row[1]))]);
      }
      reconciliationSheet.setColumnWidth(0, 48);
      reconciliationSheet.setColumnWidth(1, 20);

      final bytes = excel.encode();

      if (bytes == null) {
        throw StateError('Excel file could not be generated.');
      }

      final tempDir = await getTemporaryDirectory();

      final fileName =
          'hominode_billing_${communityId}_${DateFormat('yyyyMMdd_HHmm').format(DateTime.now())}.xlsx';

      final file = File('${tempDir.path}/$fileName');

      await file.writeAsBytes(bytes, flush: true);
      if (mounted) {
        Navigator.of(context, rootNavigator: true).pop();
      }
      await Share.shareXFiles(
        [XFile(file.path)],
        subject: 'Hominode Billing Report',
        text: 'Billing report for $communityId',
      );

      if (mounted) {
        ScaffoldMessenger.of(context).clearSnackBars();
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Excel report created successfully.'),
            backgroundColor: Color(0xFF10B981),
          ),
        );
      }
    } catch (e) {
      if (mounted && Navigator.of(context, rootNavigator: true).canPop()) {
        Navigator.of(context, rootNavigator: true).pop();
      }
      if (mounted) {
        ScaffoldMessenger.of(context).clearSnackBars();
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Failed to export Excel: $e'),
            backgroundColor: const Color(0xFFEF4444),
            duration: const Duration(seconds: 4),
          ),
        );
      }
    }
  }
  // ============================================================================
  // BUILD METHOD
  // ============================================================================

  void _openFacilityReconciliation() {
    try {
      final communityId = AdminTenantContext.instance.requireCommunityId();
      Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => FacilityReconciliationScreen(communityId: communityId)));
    } catch (e) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.toString())));
    }
  }

  @override
  Widget build(BuildContext context) {
    if (AdminDesktopPresentationScope.isActive(context)) {
      return GestureDetector(
        behavior: HitTestBehavior.translucent,
        onTap: () => FocusManager.instance.primaryFocus?.unfocus(),
        child: AdminDesktopPageFrame(
        title: 'Billing & Payments',
        subtitle: 'Review bills, payment history, and collection performance.',
        actions: [
          AdminDesktopPrimaryAction(
            label: 'Refresh',
            icon: Icons.refresh,
            onPressed: _refreshBills,
          ),
          AdminDesktopPrimaryAction(
            label: 'Facility reconciliation',
            icon: Icons.account_balance_wallet_outlined,
            onPressed: _openFacilityReconciliation,
          ),
          AdminDesktopPrimaryAction(
            label: 'Recurring Billing',
            icon: Icons.repeat,
            onPressed: _onCreateRecurringScheduleV2,
          ),
          AdminDesktopPrimaryAction(
            label: 'Create Monthly Bill',
            icon: Icons.calendar_month_outlined,
            onPressed: _onAddBill,
          ),
          AdminDesktopPrimaryAction(
            label: 'Create Additional Bill',
            icon: Icons.post_add_outlined,
            onPressed: _onCreateAdditionalBill,
          ),
        ],
        child: StreamBuilder<List<BillModel>>(
          key: ValueKey(_billsStreamRevision),
          stream: _billsStream,
          builder: (context, snapshot) {
            if (snapshot.connectionState == ConnectionState.waiting) {
              return const Center(child: CircularProgressIndicator());
            }
            if (snapshot.hasError) {
              return Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Text('Unable to load billing data.'),
                    TextButton.icon(
                      onPressed: _refreshBills,
                      icon: const Icon(Icons.refresh),
                      label: const Text('Retry'),
                    ),
                  ],
                ),
              );
            }
            final bills = snapshot.data ?? [];
            final kpiData = _billingService.calculateKPIs(
              bills.where((bill) => !bill.isV2).toList(),
            );
            return SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _buildKPICards(kpiData),
                  SizedBox(height: 16.h),
                  _buildBillingSearch(bills),
                  SizedBox(height: 16.h),
                  _buildTabs(),
                  SizedBox(height: 12.h),
                  _buildDesktopBillTable(
                    bills,
                    paymentHistory: _selectedTab == 1,
                  ),
                  SizedBox(height: 12.h),
                  _buildExportSection(bills),
                  const SizedBox(height: 24),
                ],
              ),
            );
          },
        ),
        ),
      );
    }

    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onTap: () => FocusManager.instance.primaryFocus?.unfocus(),
      child: Scaffold(
      backgroundColor: const Color(0xFFF7F7F7),
      body: StreamBuilder<List<BillModel>>(
        key: ValueKey(_billsStreamRevision),
        stream: _billsStream,
        builder: (context, snapshot) {
          if (snapshot.connectionState == ConnectionState.waiting) {
            return const Center(child: CircularProgressIndicator());
          }

          if (snapshot.hasError) {
            return Center(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(
                    Icons.error_outline,
                    size: 48.w,
                    color: Color(0xFFEF4444),
                  ),
                  SizedBox(height: 16.h),
                  Text(
                    'Unable to load bills.',
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: Color(0xFF6B7280)),
                  ),
                  TextButton.icon(
                    onPressed: _refreshBills,
                    icon: const Icon(Icons.refresh),
                    label: const Text('Retry'),
                  ),
                ],
              ),
            );
          }

          final bills = snapshot.data ?? [];
          final kpiData = _billingService.calculateKPIs(
            bills.where((bill) => !bill.isV2).toList(),
          );

          return RefreshIndicator(
            onRefresh: _refreshBills,
            child: CustomScrollView(
            physics: const AlwaysScrollableScrollPhysics(
              parent: BouncingScrollPhysics(),
            ),
            slivers: [
              const StandardHeader(title: 'Billing & Payments'),
              const SliverToBoxAdapter(child: SubscriptionPaymentCard()),
              SliverToBoxAdapter(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _buildSectionHeader(),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      child: OutlinedButton.icon(onPressed: _openFacilityReconciliation, icon: const Icon(Icons.account_balance_wallet_outlined), label: const Text('Facility reconciliation')),
                    ),
                    SizedBox(height: 12.h),
                    _buildKPICards(kpiData),
                    SizedBox(height: 16.h),

                    _buildBillingSearch(bills),

                    SizedBox(height: 16.h),
                    _buildTabs(),
                    SizedBox(height: 12.h),
                  ],
                ),
              ),
              _buildBillListSliver(bills, paymentHistory: _selectedTab == 1),
              SliverToBoxAdapter(
                child: Column(
                  children: [
                    SizedBox(height: 12.h),
                    _buildExportSection(bills),
                    SizedBox(height: 100.h), // Space for bottom nav
                  ],
                ),
              ),
            ],
          ),
          );
        },
      ),
      bottomNavigationBar: const StandardBottomNav(
        selectedIndex: 3, // Billing tab
      ),
      ),
    );
  }

  Widget _buildDesktopBillTable(
    List<BillModel> allBills, {
    required bool paymentHistory,
  }) {
    final bills = _filterBills(allBills, paymentHistory: paymentHistory);
    if (bills.isEmpty) {
      if (allBills.isEmpty) {
        return Padding(
          padding: const EdgeInsets.all(32),
          child: Center(
            child: Text(
              paymentHistory ? 'No payment history yet.' : 'No bills yet.',
            ),
          ),
        );
      }
      return const Padding(
        padding: EdgeInsets.all(32),
        child: Center(child: Text('No matching billing records')),
      );
    }

    Widget cell(
      String value, {
      int flex = 1,
      int? maxLines,
      FontWeight? weight,
    }) => Expanded(
      flex: flex,
      child: Text(
        value,
        maxLines: maxLines,
        overflow: maxLines == null ? null : TextOverflow.ellipsis,
        softWrap: true,
        style: TextStyle(
          color: const Color(0xFF334E68),
          fontSize: 12,
          fontWeight: weight,
        ),
      ),
    );

    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: const Color(0xFFE1E8EF)),
      ),
      child: Column(
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            color: const Color(0xFFF3F6F9),
            child: Row(
              children: [
                cell('Resident', flex: 2, weight: FontWeight.w700),
                cell('Unit', weight: FontWeight.w700),
                cell('Period', weight: FontWeight.w700),
                cell('Amount', weight: FontWeight.w700),
                cell('Status', weight: FontWeight.w700),
                const SizedBox(width: 250, child: Text('Actions')),
              ],
            ),
          ),
          for (final bill in bills)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
              decoration: const BoxDecoration(
                border: Border(top: BorderSide(color: Color(0xFFEDF1F5))),
              ),
              child: Row(
                children: [
                  cell(bill.residentName, flex: 2, weight: FontWeight.w600),
                  cell(bill.flatLabel),
                  cell('${bill.month} ${bill.year}'),
                  cell(
                    bill.isV2
                        ? _v2TableAmountLabel(bill)
                        : '₹${bill.amount.toStringAsFixed(0)}',
                    maxLines: bill.isV2 ? 4 : null,
                  ),
                  cell(adminBillingStatusLabel(bill)),
                  SizedBox(width: 250, child: _buildActionButtons(bill)),
                ],
              ),
            ),
        ],
      ),
    );
  }

  String _v2TableAmountLabel(BillModel bill) {
    if (!bill.hasValidInrV2Financials) return 'Billing details unavailable';
    return [
      'Total: ${bill.formatV2MinorAmount(bill.amountMinor)}',
      'Paid: ${bill.formatV2MinorAmount(bill.paidAmountMinor)}',
      'Credit applied: ${bill.formatV2MinorAmount(bill.creditAppliedMinor)}',
      'Outstanding: ${bill.formatV2MinorAmount(bill.outstandingAmountMinor)}',
    ].join('\n');
  }

  // ============================================================================
  // UI COMPONENTS
  // ============================================================================

  Widget _buildSectionHeader() {
    return Padding(
      padding: EdgeInsets.fromLTRB(16.w, 16.h, 16.w, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Maintenance & Billing',
            style: TextStyle(
              fontSize: 18.sp,
              fontWeight: FontWeight.w700,
              color: Color(0xFF111111),
            ),
          ),
          SizedBox(height: 8.h),
          Align(
            alignment: AlignmentDirectional.centerEnd,
            child: Wrap(
              spacing: 8.w,
              runSpacing: 6.h,
              alignment: WrapAlignment.end,
              children: [
                Semantics(
                  label: 'Create recurring billing schedule',
                  button: true,
                  child: InkWell(
                    onTap: _onCreateRecurringScheduleV2,
                    borderRadius: BorderRadius.circular(18.r),
                    child: Container(
                      padding: EdgeInsets.symmetric(
                        horizontal: 14.w,
                        vertical: 8.h,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xFF0E4778),
                        borderRadius: BorderRadius.circular(18.r),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.repeat, color: Colors.white, size: 16.w),
                          SizedBox(width: 4.w),
                          Text(
                            'Recurring Billing',
                            style: TextStyle(
                              color: Colors.white,
                              fontSize: 14.sp,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Semantics(
                      label: 'Create Monthly Bill',
                      button: true,
                      child: InkWell(
                        onTap: _onAddBill,
                        borderRadius: BorderRadius.circular(18.r),
                        child: Container(
                          padding: EdgeInsets.symmetric(
                            horizontal: 10.w,
                            vertical: 8.h,
                          ),
                          decoration: BoxDecoration(
                            color: const Color(0xFF0E4778),
                            borderRadius: BorderRadius.circular(18.r),
                          ),
                          child: Text(
                            'Monthly',
                            style: TextStyle(
                              color: Colors.white,
                              fontSize: 13.sp,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ),
                    ),
                    SizedBox(width: 6.w),
                    Semantics(
                      label: 'Create Additional Bill',
                      button: true,
                      child: InkWell(
                        onTap: _onCreateAdditionalBill,
                        borderRadius: BorderRadius.circular(18.r),
                        child: Container(
                          padding: EdgeInsets.symmetric(
                            horizontal: 10.w,
                            vertical: 8.h,
                          ),
                          decoration: BoxDecoration(
                            color: const Color(0xFFEA580C),
                            borderRadius: BorderRadius.circular(18.r),
                          ),
                          child: Text(
                            'Additional',
                            style: TextStyle(
                              color: Colors.white,
                              fontSize: 13.sp,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildKPICards(Map<String, dynamic> kpiData) {
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: 16.w),
      child: Column(
        children: [
          Row(
            children: [
              Expanded(
                child: _buildKPICard(
                  label: 'Total Revenue',
                  value:
                      '₹${(kpiData['totalRevenue'] / 100000).toStringAsFixed(1)}L',
                  valueColor: const Color(0xFF0E4778),
                ),
              ),
              SizedBox(width: 10.w),
              Expanded(
                child: _buildKPICard(
                  label: 'Collected',
                  value: '${kpiData['collected']}%',
                  valueColor: const Color(0xFF10B981),
                ),
              ),
            ],
          ),
          SizedBox(height: 10.h),
          Row(
            children: [
              Expanded(
                child: _buildKPICard(
                  label: 'Pending',
                  value: '₹${(kpiData['pending'] / 1000).toStringAsFixed(0)}K',
                  valueColor: const Color(0xFFF59E0B),
                ),
              ),
              SizedBox(width: 10.w),
              Expanded(
                child: _buildKPICard(
                  label: 'Overdue',
                  value: '₹${(kpiData['overdue'] / 1000).toStringAsFixed(0)}K',
                  valueColor: const Color(0xFF0E4778),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildKPICard({
    required String label,
    required String value,
    required Color valueColor,
  }) {
    return Container(
      constraints: BoxConstraints(minHeight: 85.h),
      padding: EdgeInsets.all(14.w),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12.r),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.06),
            blurRadius: 8,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            label,
            style: TextStyle(
              fontSize: 11.sp,
              fontWeight: FontWeight.w400,
              color: Color(0xFF9CA3AF),
              height: 1.2,
            ),
            softWrap: true,
          ),
          SizedBox(height: 8.h),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.currency_rupee, size: 20.w, color: valueColor),
              SizedBox(width: 4.w),
              Expanded(
                child: Text(
                  value.replaceFirst('₹', ''),
                  softWrap: true,
                  style: TextStyle(
                    fontSize: 24.sp,
                    fontWeight: FontWeight.w700,
                    color: valueColor,
                    height: 1.0,
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  void _selectBillingTab(int tab) {
    if (tab == _selectedTab) return;
    setState(() {
      _selectedTab = tab;
      _statusFilter = 'all';
    });
  }

  Widget _buildTabs() {
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: 16.w),
      child: Container(
        padding: EdgeInsets.all(3.w),
        decoration: BoxDecoration(
          color: const Color(0xFFF3F4F6),
          borderRadius: BorderRadius.circular(22.r),
        ),
        child: Row(
          children: [
            Expanded(
              child: _buildTabButton(
                label: 'Bills',
                isSelected: _selectedTab == 0,
                onTap: () => _selectBillingTab(0),
              ),
            ),
            Expanded(
              child: _buildTabButton(
                label: 'Payment History',
                isSelected: _selectedTab == 1,
                onTap: () => _selectBillingTab(1),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTabButton({
    required String label,
    required bool isSelected,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        padding: EdgeInsets.symmetric(vertical: 10.h),
        decoration: BoxDecoration(
          color: isSelected ? Colors.white : Colors.transparent,
          borderRadius: BorderRadius.circular(19.r),
          boxShadow: isSelected
              ? [
                  BoxShadow(
                    color: Colors.black.withOpacity(0.08),
                    blurRadius: 6,
                    offset: const Offset(0, 1),
                  ),
                ]
              : null,
        ),
        child: Text(
          label,
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 14.sp,
            fontWeight: isSelected ? FontWeight.w600 : FontWeight.w500,
            color: isSelected
                ? const Color(0xFF111111)
                : const Color(0xFF6B7280),
          ),
        ),
      ),
    );
  }

  Widget _buildBillsList(List<BillModel> allBills) {
    final bills = _filterBills(allBills, paymentHistory: false);

    if (bills.isEmpty) {
      return Padding(
        padding: EdgeInsets.all(32.w),
        child: Center(
          child: Column(
            children: [
              Icon(Icons.search_off, size: 56.w, color: Colors.grey[400]),
              SizedBox(height: 12.h),
              Text(
                'No matching bills',
                style: TextStyle(fontSize: 15.sp, color: Colors.grey[600]),
              ),
              SizedBox(height: 6.h),
              Text(
                'Try changing your search or filters.',
                style: TextStyle(fontSize: 13.sp, color: Colors.grey[500]),
              ),
            ],
          ),
        ),
      );
    }

    return Padding(
      padding: EdgeInsets.symmetric(horizontal: 16.w),
      child: Column(
        children: bills.map((bill) {
          return Padding(
            padding: EdgeInsets.only(bottom: 12.h),
            child: _buildBillCard(bill),
          );
        }).toList(),
      ),
    );
  }

  Widget _buildBillListSliver(
    List<BillModel> allBills, {
    required bool paymentHistory,
  }) {
    final bills = _filterBills(allBills, paymentHistory: paymentHistory);
    if (bills.isEmpty) {
      if (allBills.isEmpty) {
        return SliverToBoxAdapter(
          child: Padding(
            padding: EdgeInsets.all(32.w),
            child: Center(
              child: Text(
                paymentHistory ? 'No payment history yet.' : 'No bills yet.',
                key: const ValueKey('bills-empty-state'),
                style: TextStyle(fontSize: 15.sp, color: Colors.grey[600]),
              ),
            ),
          ),
        );
      }
      return SliverToBoxAdapter(
        child: paymentHistory
            ? _buildPaymentHistory(allBills)
            : _buildBillsList(allBills),
      );
    }

    return SliverPadding(
      padding: EdgeInsets.symmetric(horizontal: 16.w),
      sliver: SliverList(
        delegate: SliverChildBuilderDelegate((context, index) {
          final bill = bills[index];
          return Padding(
            key: ValueKey(bill.id),
            padding: EdgeInsets.only(bottom: 12.h),
            child: _buildBillCard(bill),
          );
        }, childCount: bills.length),
      ),
    );
  }

  Widget _buildDueDate(BillModel bill) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(
        'Due Date',
        style: TextStyle(fontSize: 13.sp, color: const Color(0xFF9CA3AF)),
      ),
      SizedBox(height: 6.h),
      Text(
        bill.dueDate != null
            ? DateFormat('yyyy-MM-dd').format(bill.dueDate!)
            : 'N/A',
        style: TextStyle(
          fontSize: 16.sp,
          fontWeight: FontWeight.w600,
          color: const Color(0xFF111111),
        ),
      ),
    ],
  );

  Widget _buildV2BillFinancials(BillModel bill) {
    if (!bill.hasValidInrV2Financials) {
      return Container(
        width: double.infinity,
        padding: EdgeInsets.all(14.w),
        decoration: BoxDecoration(
          color: const Color(0xFFF3F4F6),
          borderRadius: BorderRadius.circular(8.r),
        ),
        child: const Text('Billing details unavailable'),
      );
    }
    final rows = <(String, int?)>[
      ('Total', bill.amountMinor),
      ('Paid', bill.paidAmountMinor),
      ('Credit applied', bill.creditAppliedMinor),
      ('Outstanding', bill.outstandingAmountMinor),
    ];
    return Container(
      width: double.infinity,
      padding: EdgeInsets.all(14.w),
      decoration: BoxDecoration(
        color: const Color(0xFFF9FAFB),
        borderRadius: BorderRadius.circular(8.r),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final (label, amountMinor) in rows)
            Padding(
              padding: EdgeInsets.only(bottom: 4.h),
              child: Row(
                children: [
                  Expanded(child: Text(label)),
                  Text(bill.formatV2MinorAmount(amountMinor)),
                ],
              ),
            ),
          SizedBox(height: 6.h),
          _buildDueDate(bill),
        ],
      ),
    );
  }

  Widget _buildBillCard(BillModel bill) {
    final paymentAttribution = formatSettlementAttribution(bill.paymentMethod);
    final statusColor = bill.isV2 && !bill.hasValidInrV2Financials
        ? const Color(0xFF6B7280)
        : bill.isV2 && bill.isSettledV2 || bill.status == 'paid'
        ? const Color(0xFF10B981)
        : bill.status == 'overdue'
        ? const Color(0xFFEF4444)
        : const Color(0xFFF59E0B);

    final statusText = adminBillingStatusLabel(bill);

    final semanticAmount = !bill.isV2
        ? 'amount ₹${bill.amount.toStringAsFixed(0)}'
        : bill.hasValidInrV2Financials
        ? 'Total ${bill.formatV2MinorAmount(bill.amountMinor)}, '
              'Paid ${bill.formatV2MinorAmount(bill.paidAmountMinor)}, '
              'Credit applied ${bill.formatV2MinorAmount(bill.creditAppliedMinor)}, '
              'Outstanding ${bill.formatV2MinorAmount(bill.outstandingAmountMinor)}'
        : 'billing details unavailable';

    return Semantics(
      label:
          'Bill card for ${bill.residentName}, unit ${bill.flatLabel}, '
          '${bill.billingKindLabel} Bill, '
          '${bill.normalizedAdditionalBillReason.isEmpty ? '' : ', reason ${bill.normalizedAdditionalBillReason}'}, '
          'status $statusText, $semanticAmount',
      child: Container(
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(12.r),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withOpacity(0.06),
              blurRadius: 8,
              offset: const Offset(0, 2),
            ),
          ],
        ),
        child: Padding(
          padding: EdgeInsets.all(16.w),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Header: Name + Status
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          bill.residentName,
                          style: TextStyle(
                            fontSize: 17.sp,
                            fontWeight: FontWeight.w600,
                            color: Color(0xFF111111),
                          ),
                        ),
                        SizedBox(height: 4.h),
                        Text(
                          bill.flatLabel,
                          style: TextStyle(
                            fontSize: 14.sp,
                            color: Color(0xFF9CA3AF),
                          ),
                        ),
                      ],
                    ),
                  ),
                  Container(
                    padding: EdgeInsets.symmetric(
                      horizontal: 12.w,
                      vertical: 6.h,
                    ),
                    decoration: BoxDecoration(
                      color: statusColor.withOpacity(0.1),
                      borderRadius: BorderRadius.circular(12.r),
                    ),
                    child: Text(
                      statusText,
                      style: TextStyle(
                        fontSize: 12.sp,
                        fontWeight: FontWeight.w600,
                        color: statusColor,
                      ),
                    ),
                  ),
                ],
              ),
              SizedBox(height: 10.h),
              BillKindBadge(bill: bill),
              SizedBox(height: 14.h),
              // Amount & Due Date
              if (bill.isV2)
                _buildV2BillFinancials(bill)
              else
                Container(
                  padding: EdgeInsets.symmetric(
                    horizontal: 14.w,
                    vertical: 12.h,
                  ),
                  decoration: BoxDecoration(
                    color: const Color(0xFFF9FAFB),
                    borderRadius: BorderRadius.circular(8.r),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Amount',
                              style: TextStyle(
                                fontSize: 13.sp,
                                color: Color(0xFF9CA3AF),
                              ),
                            ),
                            SizedBox(height: 6.h),
                            Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Icon(
                                  Icons.currency_rupee,
                                  size: 16.w,
                                  color: Color(0xFF111111),
                                ),
                                Text(
                                  bill.amount
                                      .toStringAsFixed(0)
                                      .replaceAllMapped(
                                        RegExp(r'(\d{1,3})(?=(\d{3})+(?!\d))'),
                                        (Match m) => '${m[1]},',
                                      ),
                                  style: TextStyle(
                                    fontSize: 16.sp,
                                    fontWeight: FontWeight.w600,
                                    color: Color(0xFF111111),
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                      Expanded(child: _buildDueDate(bill)),
                    ],
                  ),
                ),
              // Paid status (if paid)
              if (!bill.isV2 &&
                  bill.status == 'paid' &&
                  bill.paidAt != null) ...[
                SizedBox(height: 10.h),
                Row(
                  children: [
                    Icon(
                      Icons.check_circle,
                      size: 16.w,
                      color: Color(0xFF16A34A),
                    ),
                    SizedBox(width: 6.w),
                    Text(
                      'Paid on ${DateFormat('yyyy-MM-dd').format(bill.paidAt!)}',
                      style: TextStyle(
                        fontSize: 13.sp,
                        fontWeight: FontWeight.w500,
                        color: Color(0xFF16A34A),
                      ),
                    ),
                  ],
                ),
              ],
              if (!bill.isV2 &&
                  bill.status == 'paid' &&
                  bill.paymentMethod != null) ...[
                SizedBox(height: 8.h),
                Text(
                  'Payment method: ${bill.normalizedPaymentMethod}'
                  '${paymentAttribution == null ? '' : ' / $paymentAttribution'}',
                  style: TextStyle(
                    fontSize: 13.sp,
                    fontWeight: FontWeight.w500,
                    color: Color(0xFF374151),
                  ),
                ),
              ],
              if (!bill.isV2 &&
                  bill.paymentReference?.trim().isNotEmpty == true) ...[
                SizedBox(height: 6.h),
                Text(
                  'Payment reference: ${bill.paymentReference!.trim()}',
                  style: TextStyle(fontSize: 12.sp, color: Color(0xFF6B7280)),
                ),
              ],
              if (!bill.isV2 && bill.paymentId?.trim().isNotEmpty == true) ...[
                SizedBox(height: 4.h),
                Text(
                  'Payment ID: ${bill.paymentId!.trim()}',
                  style: TextStyle(fontSize: 12.sp, color: Color(0xFF6B7280)),
                ),
              ],
              SizedBox(height: 12.h),
              // Action buttons
              // Action buttons
              _buildActionButtons(bill),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildActionButtons(BillModel bill) {
    if (bill.isV2 && !bill.hasValidInrV2Financials) {
      return const Text('Payment and proof review unavailable');
    }
    if (bill.isV2 && bill.isSettledV2) {
      return const Text('Settled bill');
    }
    if (bill.isV2 && !bill.isCurrentV2Liability) {
      return const Text('Payment and proof review unavailable');
    }

    if (!bill.isV2 && bill.status == 'paid') {
      // Download + Delete buttons for paid bills
      return Row(
        children: [
          Expanded(
            child: Semantics(
              label: 'View invoice button',
              button: true,
              child: OutlinedButton.icon(
                onPressed: () => _onDownloadBill(bill),
                icon: Icon(Icons.visibility_outlined, size: 18.w),
                label: const Text('View Invoice'),
                style: OutlinedButton.styleFrom(
                  foregroundColor: const Color(0xFF374151),
                  side: const BorderSide(color: Color(0xFFD1D5DB), width: 1),
                  backgroundColor: Colors.white,
                  padding: EdgeInsets.symmetric(vertical: 12.h),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(8.r),
                  ),
                ),
              ),
            ),
          ),
          SizedBox(width: 8.w),
          Semantics(
            label: 'Delete bill button',
            button: true,
            child: OutlinedButton(
              onPressed: () => _onDeleteBill(bill),
              style: OutlinedButton.styleFrom(
                foregroundColor: const Color(0xFFEF4444),
                side: const BorderSide(color: Color(0xFFEF4444), width: 1),
                backgroundColor: Colors.white,
                padding: EdgeInsets.symmetric(horizontal: 16.w, vertical: 12.h),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(8.r),
                ),
              ),
              child: Icon(Icons.delete_outline, size: 18.w),
            ),
          ),
        ],
      );
    } else {
      return StreamBuilder<Map<String, dynamic>?>(
        stream: _paymentProofStreamForBill(bill),
        builder: (context, snapshot) {
          if (snapshot.hasError) {
            print('❌ ADMIN PAYMENT PROOF STREAM ERROR: ${snapshot.error}');
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Payment status could not be checked.'),
                TextButton.icon(
                  onPressed: () => _retryPaymentProofLookup(bill),
                  icon: const Icon(Icons.refresh),
                  label: const Text('Retry check'),
                ),
              ],
            );
          }

          if (snapshot.connectionState == ConnectionState.waiting) {
            return Padding(
              padding: EdgeInsets.symmetric(vertical: 12.h),
              child: const Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    CircularProgressIndicator(),
                    SizedBox(height: 8),
                    Text('Checking payment status…'),
                  ],
                ),
              ),
            );
          }

          final payment = snapshot.data;

          if (payment != null) {
            return _buildPaymentProofActions(bill, payment);
          }

          return _buildNormalPendingBillActions(bill);
        },
      );
    }
  }

  Widget _buildPaymentHistory(List<BillModel> allBills) {
    final paidBills = _filterBills(allBills, paymentHistory: true);

    if (paidBills.isEmpty) {
      return Padding(
        padding: EdgeInsets.all(32.w),
        child: Center(
          child: Column(
            children: [
              Icon(Icons.history, size: 56.w, color: Colors.grey[400]),
              SizedBox(height: 12.h),
              Text(
                'No payment history',
                style: TextStyle(fontSize: 15.sp, color: Colors.grey[600]),
              ),
            ],
          ),
        ),
      );
    }

    return Padding(
      padding: EdgeInsets.symmetric(horizontal: 16.w),
      child: Column(
        children: paidBills.map((bill) {
          return Padding(
            padding: EdgeInsets.only(bottom: 12.h),
            child: _buildBillCard(bill),
          );
        }).toList(),
      ),
    );
  }

  Widget _buildExportSection(List<BillModel> bills) {
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: 16.w),
      child: Container(
        padding: EdgeInsets.all(16.w),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(12.r),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withOpacity(0.06),
              blurRadius: 8,
              offset: const Offset(0, 2),
            ),
          ],
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Export Reports',
              style: TextStyle(
                fontSize: 17.sp,
                fontWeight: FontWeight.w600,
                color: Color(0xFF111111),
              ),
            ),
            SizedBox(height: 14.h),
            Row(
              children: [
                Expanded(
                  child: Semantics(
                    label: 'Export PDF',
                    button: true,
                    child: OutlinedButton.icon(
                      onPressed: () async {
                        final exportBills = await _showExportOptions(bills);

                        if (exportBills == null || exportBills.isEmpty) {
                          return;
                        }

                        await _onExportPDF(exportBills);
                      },
                      icon: Icon(Icons.download_outlined, size: 18.w),
                      label: const Text('Export PDF'),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: const Color(0xFF374151),
                        side: const BorderSide(
                          color: Color(0xFFD1D5DB),
                          width: 1,
                        ),
                        backgroundColor: Colors.white,
                        padding: EdgeInsets.symmetric(vertical: 12.h),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(8.r),
                        ),
                      ),
                    ),
                  ),
                ),
                SizedBox(width: 8.w),
                Expanded(
                  child: Semantics(
                    label: 'Export Excel',
                    button: true,
                    child: OutlinedButton.icon(
                      onPressed: () async {
                        final exportBills = await _showExportOptions(bills);

                        if (exportBills == null || exportBills.isEmpty) {
                          return;
                        }

                        await _onExportExcel(exportBills);
                      },
                      icon: Icon(Icons.download_outlined, size: 18.w),
                      label: const Text('Export Excel'),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: const Color(0xFF374151),
                        side: const BorderSide(
                          color: Color(0xFFD1D5DB),
                          width: 1,
                        ),
                        backgroundColor: Colors.white,
                        padding: EdgeInsets.symmetric(vertical: 12.h),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(8.r),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
