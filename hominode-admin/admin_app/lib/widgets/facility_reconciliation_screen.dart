import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/material.dart';

class FacilityReconciliationScreen extends StatefulWidget {
  const FacilityReconciliationScreen({super.key, required this.communityId});
  final String communityId;

  @override
  State<FacilityReconciliationScreen> createState() =>
      _FacilityReconciliationScreenState();
}

class _FacilityReconciliationScreenState
    extends State<FacilityReconciliationScreen> {
  final _functions = FirebaseFunctions.instanceFor(region: 'asia-southeast1');
  List<Map<String, dynamic>> _rows = [];
  bool _loading = true;
  String? _error;

  Future<dynamic> _call(String name, Map<String, dynamic> data) async =>
      (await _functions.httpsCallable(name).call(data)).data;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    if (mounted) setState(() { _loading = true; _error = null; });
    try {
      final result = await _call('listUnreportedFacilityReceipts',
          {'communityId': widget.communityId});
      final rows = (result['receipts'] as List)
          .map((e) => Map<String, dynamic>.from(e as Map)).toList();
      if (mounted) setState(() => _rows = rows);
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  String _money(dynamic minor) =>
      '₹${((minor as num) / 100).toStringAsFixed(2)}';
  String _date(dynamic ms) => DateTime.fromMillisecondsSinceEpoch(ms as int)
      .toLocal().toString().substring(0, 16);

  Future<void> _edit([Map<String, dynamic>? receipt]) async {
    final result = await showDialog<bool>(
      context: context, barrierDismissible: false,
      builder: (_) => _ReconciliationDialog(receipt: receipt, invoke: _call),
    );
    if (result == true && mounted) await _load();
  }

  @override
  Widget build(BuildContext context) {
    final due = _rows.where((r) => r['refund'] == null)
        .fold<num>(0, (sum, r) => sum + (r['amountMinor'] as num));
    return Scaffold(
      appBar: AppBar(title: const Text('Facility reconciliation'),
        actions: [IconButton(onPressed: _loading ? null : _load,
          icon: const Icon(Icons.refresh))]),
      body: _loading ? const Center(child: CircularProgressIndicator())
        : ListView(padding: const EdgeInsets.all(16), children: [
          const Text('Record actual receipts and completed refunds only. Expired reservations cannot be restored.'),
          const SizedBox(height: 12),
          if (_error != null) Text(_error!, style: const TextStyle(color: Colors.red)),
          if (_error == null) Text('Outstanding refundable liability: ${_money(due)}'),
          const SizedBox(height: 12),
          FilledButton(onPressed: _error != null ? null : () => _edit(),
            child: const Text('Record unreported receipt')),
          const SizedBox(height: 16),
          const Text('Reconciliation history', style: TextStyle(fontWeight: FontWeight.bold)),
          if (_rows.isEmpty && _error == null) const Text('No reconciliation records.'),
          for (final row in _rows)
            Card(child: Padding(padding: const EdgeInsets.all(12), child: Column(
              crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('Booking: ${row['bookingId']}'),
                Text('Resident: ${row['residentId']}'),
                Text('${_money(row['amountMinor'])} · ${row['refund'] == null ? 'Refund due' : 'Refunded'}'),
                Text('Receipt: ${row['paymentReference']} · ${_date(row['receivedAtMs'])}'),
                if (row['refund'] != null)
                  Text('Refund: ${row['refund']['payoutReference']} · ${_date(row['refund']['payoutAtMs'])}')
                else
                  TextButton(onPressed: _error != null ? null : () => _edit(row),
                    child: const Text('Record full refund')),
              ],
            ))),
        ]),
    );
  }
}

class _ReconciliationDialog extends StatefulWidget {
  const _ReconciliationDialog({required this.receipt, required this.invoke});
  final Map<String, dynamic>? receipt;
  final Future<dynamic> Function(String, Map<String, dynamic>) invoke;
  @override
  State<_ReconciliationDialog> createState() => _ReconciliationDialogState();
}

class _ReconciliationDialogState extends State<_ReconciliationDialog> {
  final _booking = TextEditingController();
  final _amount = TextEditingController();
  final _reference = TextEditingController();
  final _reason = TextEditingController();
  String _method = 'upi';
  DateTime? _at;
  bool _confirmed = false, _busy = false;
  String? _error;
  bool get _refund => widget.receipt != null;

  @override
  void dispose() {
    _booking.dispose(); _amount.dispose(); _reference.dispose(); _reason.dispose();
    super.dispose();
  }

  Future<void> _pick() async {
    final now = DateTime.now();
    final day = await showDatePicker(context: context, initialDate: _at ?? now,
      firstDate: DateTime(2000), lastDate: now);
    if (day == null || !mounted) return;
    final time = await showTimePicker(context: context,
      initialTime: TimeOfDay.fromDateTime(_at ?? now));
    if (time != null && mounted) setState(() =>
      _at = DateTime(day.year, day.month, day.day, time.hour, time.minute));
  }

  Future<void> _save() async {
    if (_busy) return;
    final raw = _amount.text.trim();
    final parts = raw.split('.');
    final validAmount = RegExp(r'^\d+(\.\d{1,2})?$').hasMatch(raw);
    final whole = validAmount ? int.tryParse(parts[0]) : null;
    final minor = whole == null || whole > 90071992547409 ? null :
      whole * 100 + (parts.length == 2 ? int.parse(parts[1].padRight(2,'0')) : 0);
    if (!_confirmed || _at == null || _at!.isAfter(DateTime.now()) ||
        _reference.text.trim().isEmpty || _reason.text.trim().isEmpty ||
        (!_refund && (_booking.text.trim().isEmpty || minor == null || minor <= 0 || minor > 9007199254740991))) {
      setState(() => _error = 'Complete all fields and confirm the actual transaction.');
      return;
    }
    setState(() { _busy = true; _error = null; });
    try {
      if (_refund) {
        await widget.invoke('confirmUnreportedFacilityRefund', {
          'receiptId': widget.receipt!['id'], 'payoutMethod': _method,
          'payoutReference': _reference.text.trim(), 'payoutAtMs': _at!.millisecondsSinceEpoch,
          'payoutCompleted': true, 'reason': _reason.text.trim(),
        });
      } else {
        await widget.invoke('recordUnreportedFacilityReceipt', {
          'bookingId': _booking.text.trim(), 'amountMinor': minor,
          'paymentMethod': _method, 'paymentReference': _reference.text.trim(),
          'receivedAtMs': _at!.millisecondsSinceEpoch, 'paymentReceived': true,
          'reason': _reason.text.trim(),
        });
      }
      if (mounted) Navigator.of(context).pop(true);
    } catch (e) {
      if (mounted) setState(() { _error = e.toString(); _busy = false; });
    }
  }

  Widget _field(TextEditingController c, String label, {int? maxLength, bool decimal = false}) =>
      TextField(controller: c, enabled: !_busy, maxLength: maxLength,
        keyboardType: decimal ? const TextInputType.numberWithOptions(decimal: true) : TextInputType.text,
        decoration: InputDecoration(labelText: label));

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_busy,
    child: AlertDialog(
      title: Text(_refund ? 'Confirm full refund' : 'Record unreported receipt'),
      content: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [
        if (_refund)
          Text('Refund ₹${((widget.receipt!['amountMinor'] as num)/100).toStringAsFixed(2)}')
        else ...[
          _field(_booking, 'Full expired booking ID'),
          _field(_amount, 'Actual amount (INR)', decimal: true),
        ],
        DropdownButtonFormField<String>(initialValue: _method,
          decoration: const InputDecoration(labelText: 'Method'),
          items: const [
            DropdownMenuItem(value: 'upi', child: Text('UPI')),
            DropdownMenuItem(value: 'bank_transfer', child: Text('Bank transfer')),
            DropdownMenuItem(value: 'cash', child: Text('Cash')),
          ],
          onChanged: _busy ? null : (v) => setState(() => _method = v!)),
        _field(_reference, 'Actual transaction reference / voucher', maxLength: 200),
        TextButton(onPressed: _busy ? null : _pick,
          child: Text(_at == null ? 'Select actual date and time' : _at!.toString().substring(0,16))),
        _field(_reason, 'Reason', maxLength: 500),
        CheckboxListTile(value: _confirmed,
          onChanged: _busy ? null : (v) => setState(() => _confirmed = v ?? false),
          title: Text('I confirm the money was actually ${_refund ? 'refunded' : 'received'}.'), contentPadding: EdgeInsets.zero),
        if (_error != null) Text(_error!, style: const TextStyle(color: Colors.red)),
        if (_busy) const LinearProgressIndicator(),
      ])),
      actions: [
        TextButton(onPressed: _busy ? null : () => Navigator.of(context).pop(false), child: const Text('Cancel')),
        FilledButton(onPressed: _busy || !_confirmed ? null : _save,
          child: Text(_refund ? 'Confirm refund' : 'Record receipt')),
      ],
    ),
  );
}
