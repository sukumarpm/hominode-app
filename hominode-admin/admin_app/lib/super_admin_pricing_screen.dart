import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import 'services/subscription_service.dart';

class SuperAdminPricingScreen extends StatefulWidget {
  const SuperAdminPricingScreen({super.key, this.service});
  final SubscriptionService? service;

  @override
  State<SuperAdminPricingScreen> createState() => _SuperAdminPricingScreenState();
}

class _SuperAdminPricingScreenState extends State<SuperAdminPricingScreen> {
  late final _service = widget.service ?? SubscriptionService();
  final _essential = TextEditingController();
  final _premium = TextEditingController();
  final _surcharge = TextEditingController();
  final _money = NumberFormat.currency(locale: 'en_IN', symbol: '₹');
  bool _busy = true;
  bool _loaded = false;
  bool _configured = false;
  String? _error;
  String? _message;
  int? _savedEssential, _savedPremium, _savedSurcharge;

  int? _minor(String text) {
    final raw = text.trim();
    if (!RegExp(r'^\d+(\.\d{1,2})?$').hasMatch(raw)) return null;
    final parts = raw.split('.');
    final whole = int.tryParse(parts.first);
    if (whole == null || whole > 90071992547409) return null;
    final result = whole * 100 +
        (parts.length == 2 ? int.parse(parts.last.padRight(2, '0')) : 0);
    return result <= 9007199254740991 ? result : null;
  }

  int? _total(int price, int surcharge) {
    final total = BigInt.from(price) +
        (BigInt.from(price) * BigInt.from(surcharge) + BigInt.from(5000)) ~/
            BigInt.from(10000);
    return total <= BigInt.from(9007199254740991) ? total.toInt() : null;
  }

  int? get _e => _minor(_essential.text);
  int? get _p => _minor(_premium.text);
  int? get _s => _minor(_surcharge.text);
  bool get _dirty => _e != _savedEssential || _p != _savedPremium || _s != _savedSurcharge;

  bool get _valid {
    final e = _e, p = _p, s = _s;
    return e != null && e > 0 && p != null && p > 0 &&
        s != null && s <= 10000 && _total(e, s) != null && _total(p, s) != null;
  }

  String _decimal(int value) {
    final fraction = value % 100;
    final whole = (value ~/ 100).toString();
    return fraction == 0 ? whole : whole + '.' + fraction.toString().padLeft(2, '0');
  }

  void _accept(Map<String, dynamic> result) {
    final prices = result['annualPricesMinor'] as Map;
    final e = prices['essential'] as int;
    final p = prices['premium'] as int;
    final s = result['halfYearlySurchargeBps'] as int;
    _savedEssential = e;
    _savedPremium = p;
    _savedSurcharge = s;
    _essential.text = _decimal(e);
    _premium.text = _decimal(p);
    _surcharge.text = _decimal(s);
    _configured = result['configured'] == true;
    _loaded = true;
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _essential.dispose();
    _premium.dispose();
    _surcharge.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() { _busy = true; _error = null; _message = null; });
    try {
      final result = await _service.getCommercialPricing();
      if (mounted) setState(() => _accept(result));
    } catch (_) {
      if (mounted) setState(() { _loaded = false; _error = 'Unable to load pricing. Please retry.'; });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<bool> _confirm(String title, String text) async =>
      await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(title),
          content: Text(text),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Confirm')),
          ],
        ),
      ) == true;

  Future<void> _refresh() async {
    if (_busy) return;
    if (_loaded && _dirty && !await _confirm('Discard changes?', 'Unsaved pricing changes will be lost.')) return;
    if (mounted && !_busy) await _load();
  }

  Future<void> _save() async {
    if (_busy || !_loaded || !_valid || (_configured && !_dirty)) return;
    if (!await _confirm('Save pricing?', 'Existing subscription contracts will not change.')) return;
    if (!mounted || _busy || !_valid) return;
    setState(() { _busy = true; _error = null; _message = null; });
    try {
      final result = await _service.updateCommercialPricing(
        essential: _e!, premium: _p!, surchargeBps: _s!,
      );
      if (mounted) setState(() { _accept(result); _message = 'Subscription pricing saved.'; });
    } catch (_) {
      if (mounted) setState(() => _error = 'Unable to save pricing. Please retry.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _field(String label, TextEditingController controller) => Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: TextField(
      controller: controller,
      enabled: !_busy,
      keyboardType: const TextInputType.numberWithOptions(decimal: true),
      decoration: InputDecoration(labelText: label, border: const OutlineInputBorder()),
      onChanged: (_) => setState(() { _message = null; }),
    ),
  );

  Widget _preview(String name, int price, int surcharge) {
    final total = _total(price, surcharge)!;
    final first = total ~/ 2 + total % 2;
    final rows = <String, String>{
      'Monthly equivalent': _money.format(price / 1200),
      'Yearly payment': _money.format(price / 100),
      'First installment': _money.format(first / 100),
      'Second installment': _money.format((total - first) / 100),
      'Half-yearly total': _money.format(total / 100),
    };
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(name, style: Theme.of(context).textTheme.titleMedium),
            const Divider(),
            for (final row in rows.entries)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 5),
                child: Row(
                  children: [
                    Expanded(child: Text(row.key)),
                    const SizedBox(width: 8),
                    Flexible(child: Text(row.value, textAlign: TextAlign.end,
                      style: const TextStyle(fontWeight: FontWeight.w600))),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Subscription Pricing')),
    body: ListView(
      padding: const EdgeInsets.all(16),
      children: [
        const Text('Manage standard annual pricing. Existing contracts are not changed.'),
        const SizedBox(height: 12),
        if (_busy) const LinearProgressIndicator(),
        if (_error != null) Padding(padding: const EdgeInsets.all(8), child: Text(_error!)),
        if (_message != null) Padding(padding: const EdgeInsets.all(8), child: Text(_message!)),
        if (_loaded) ...[
          if (!_configured) const Text('Save pricing to initialize the default configuration.'),
          const Card(child: ListTile(title: Text('Promotional'), subtitle: Text('No payment installments'), trailing: Text('Free (₹0)'))),
          const SizedBox(height: 12),
          _field('Essential annual price (₹)', _essential),
          _field('Premium annual price (₹)', _premium),
          _field('Half-yearly surcharge (%)', _surcharge),
          if (!_valid) const Text('Enter positive prices and a surcharge from 0 to 100%, up to two decimal places.'),
          if (_valid) ...[
            Text('Payment preview (before discounts)', style: Theme.of(context).textTheme.titleMedium),
            const Text('Monthly equivalents are informational only.'),
            _preview('Essential', _e!, _s!),
            _preview('Premium', _p!, _s!),
          ],
          const SizedBox(height: 12),
          FilledButton(onPressed: _busy || !_valid || (_configured && !_dirty) ? null : _save,
            child: const Text('Save pricing')),
        ],
        OutlinedButton.icon(onPressed: _busy ? null : _refresh,
          icon: const Icon(Icons.refresh), label: const Text('Refresh pricing')),
      ],
    ),
  );
}
