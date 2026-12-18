import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:intl/intl.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../services/admin_tenant_context.dart';

class SubscriptionPaymentCard extends StatefulWidget {
  const SubscriptionPaymentCard({
    super.key,
    this.loadContext,
    this.canLaunchPaymentApp,
    this.launchPayment,
    this.isIosOverride,
  });

  // Optional seams for focused widget tests without Firebase or a native UPI app.
  final Future<Map<String, dynamic>> Function()? loadContext;
  final Future<bool> Function(Uri)? canLaunchPaymentApp;
  final Future<bool> Function(Uri)? launchPayment;
  final bool? isIosOverride;
  @override
  State<SubscriptionPaymentCard> createState() => _SubscriptionPaymentCardState();
}

class _SubscriptionPaymentCardState extends State<SubscriptionPaymentCard> {
  FirebaseFunctions get _functions => FirebaseFunctions.instanceFor(region: 'asia-southeast1');
  final _reference = TextEditingController();
  final _picker = ImagePicker();
  Map<String, dynamic>? _context;
  int _installment = 1;
  String _method = 'upi';
  String _historyStatusFilter = 'all';
  String _historyYearFilter = 'all';
  XFile? _proof;
  bool _loading = true;
  bool _submitting = false;
  bool _openingUpi = false;
  bool _attemptedUpi = false;
  String _upiAttemptId = _newUpiAttemptId();
  String? _error;
  String? _message;

  @override
  void initState() { super.initState(); _load(); }
  @override
  void dispose() { _reference.dispose(); super.dispose(); }

  Future<void> _load() async {
    setState(() { _loading = true; _error = null; _context = null; });
    try {
      final Map<String, dynamic> loaded;
      if (widget.loadContext != null) {
        loaded = await widget.loadContext!();
      } else {
        final result = await _functions.httpsCallable('getAdminCommercialSubscriptionPaymentContext')
            .call(<String, dynamic>{'communityId': _communityId});
        loaded = Map<String, dynamic>.from(result.data as Map);
      }
      if (!mounted) return;
      _context = loaded;
      _upiAttemptId = _newUpiAttemptId();
      _attemptedUpi = false;
      final upiEnabled = (_context!['upi'] as Map)['enabled'] == true;
      final bankEnabled = (_context!['bank'] as Map)['enabled'] == true;
      _method = upiEnabled ? 'upi' : (bankEnabled ? 'bank_transfer' : 'upi');
      final obligations = List<Map<String, dynamic>>.from((_context!['obligations'] as List).map((e) => Map<String, dynamic>.from(e as Map)));
      final selected = obligations.where((e) => (e['outstandingMinor'] as num? ?? 0) > 0).toList();
      if (selected.isNotEmpty) {
        _installment = (selected.first['installment'] as num).toInt();
      }
    } catch (e) {
      if (mounted) {
        _context = null;
        _error = e is FirebaseFunctionsException &&
                e.code == 'failed-precondition' &&
                e.message == 'A paid commercial subscription is required.'
            ? 'No paid commercial subscription is available for this community.'
            : 'Unable to load subscription details. Please try again.';
      }
    } finally { if (mounted) setState(() => _loading = false); }
  }

  String get _communityId {
    // Resolve through the same tenant context used by the Admin app.
    return _tenantCommunityId;
  }

  Future<void> _pickProof() async {
    final file = await _picker.pickImage(source: ImageSource.gallery, imageQuality: 85);
    if (file != null && mounted) setState(() => _proof = file);
  }

  Future<void> _submit() async {
    final amountMinor = _outstandingMinor;
    if (amountMinor <= 0 || _openingUpi || _submitting || _pendingSelectedPayment) return;
    setState(() { _submitting = true; _error = null; _message = null; });
    try {
      String? proofPath;
      if (_proof != null) {
        final bytes = await _proof!.readAsBytes();
        if (bytes.length > 10 * 1024 * 1024) throw StateError('Payment proof must be 10 MB or smaller.');
        final mime = _proof!.mimeType ?? 'image/jpeg';
        if (!['image/jpeg', 'image/png', 'image/webp'].contains(mime)) {
          throw StateError('Choose a JPG, PNG, or WebP payment proof image.');
        }
        final suffix = mime == 'image/png' ? 'png' : (mime == 'image/webp' ? 'webp' : 'jpg');
        proofPath = 'subscription-payment-proofs/$_communityId/${_authUid}/${DateTime.now().microsecondsSinceEpoch}.$suffix';
        await FirebaseStorage.instance.ref(proofPath).putData(
          bytes,
          SettableMetadata(contentType: mime),
        );
      }
      final startsAt = (_context!['contractStartsAtMs'] as num).toInt();
      await _functions.httpsCallable('submitCommercialSubscriptionPayment').call({
        'communityId': _communityId, 'contractStartsAtMs': startsAt,
        'installment': _installment, 'amountMinor': amountMinor,
        'paidAtMs': DateTime.now().millisecondsSinceEpoch, 'method': _method,
        if (_reference.text.trim().isNotEmpty) 'reference': _reference.text.trim(),
        if (proofPath != null) 'proofStoragePath': proofPath,
      });
      if (!mounted) return;
      _proof = null; _reference.clear();
      setState(() => _message = 'Payment submitted. The balance will update after Super Admin approval.');
      await _load();
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    } finally { if (mounted) setState(() => _submitting = false); }
  }

  // Generate a fresh, compact correlation token for a prepared payment.
  // The memo is not a bank transaction reference or proof of payment.
  static String _newUpiAttemptId() {
    final random = Random.secure();
    return List.generate(10, (_) =>
      random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join().toUpperCase();
  }

  String get _upiNote =>
      'HN-SUB-${_context!['communityId']}-I$_installment-$_upiAttemptId';

  // Build the QR and all payment app links from the same selected server
  // obligation. A UPI app launch or callback is never proof of payment.
  Uri _upiUri(Map<String, dynamic> upi, int amountMinor) => Uri(
    scheme: 'upi', host: 'pay', queryParameters: {
      'pa': upi['vpa'].toString(),
      'pn': upi['payeeName'].toString(),
      'am': _rupees(amountMinor),
      'cu': 'INR',
      'tn': _upiNote,
    },
  );

  Future<Uri?> _chooseIosUpiApp(Uri genericUri) async {
    final isInstalled = widget.canLaunchPaymentApp ?? canLaunchUrl;
    final available = <(String, Uri)>[];
    // Same provider URL schemes and generic fallback as Resident bill payment.
    final candidates = [
      ('Google Pay', genericUri.replace(scheme: 'gpay', host: 'upi', path: '/pay')),
      ('PhonePe', genericUri.replace(scheme: 'phonepe')),
      ('Paytm', genericUri.replace(scheme: 'paytmmp')),
    ];
    for (final candidate in candidates) {
      try {
        if (await isInstalled(candidate.$2)) available.add(candidate);
      } catch (_) {
        // A failed availability query must not hide the other apps.
      }
      if (!mounted) return null;
    }
    if (!mounted) return null;
    return showDialog<Uri>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Choose UPI app'),
        content: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            for (final choice in available)
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(choice.$1),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => Navigator.pop(dialogContext, choice.$2),
              ),
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Other UPI app (iPhone default)'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.pop(dialogContext, genericUri),
            ),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Cancel')),
        ],
      ),
    );
  }

  Future<bool> _launchUpi(Uri uri) async {
    if (widget.launchPayment != null) return widget.launchPayment!(uri);
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
      try {
        // Reuse the Resident host's native UPI intent and system app resolver.
        await const MethodChannel('hominode/upi').invokeMethod<dynamic>(
          'launchPayment', {'uri': uri.toString()},
        );
        return true;
      } on MissingPluginException {
        // Standalone legacy Admin app: use the generic Android intent.
      }
    }
    return launchUrl(uri, mode: LaunchMode.externalApplication);
  }

  Future<void> _payUpi(Map<String, dynamic> upi) async {
    if (_openingUpi || _submitting || _outstandingMinor <= 0 || _pendingSelectedPayment) return;
    setState(() { _openingUpi = true; _error = null; });
    try {
      if (_attemptedUpi) {
        final retry = await showDialog<bool>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            title: const Text('Check previous payment'),
            content: const Text('Check your UPI app first. If you already paid, submit the payment reference or proof instead of paying again.'),
            actions: [
              TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Cancel')),
              TextButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('Pay again')),
            ],
          ),
        );
        if (!mounted || retry != true) return;
        setState(() => _upiAttemptId = _newUpiAttemptId());
      }
      final genericUri = _upiUri(upi, _outstandingMinor);
      final uri = (widget.isIosOverride ?? (!kIsWeb && defaultTargetPlatform == TargetPlatform.iOS))
          ? await _chooseIosUpiApp(genericUri)
          : genericUri;
      if (!mounted || uri == null) return;
      _attemptedUpi = true;
      final opened = await _launchUpi(uri);
      if (!mounted) return;
      setState(() {
        if (opened) {
          _message = 'If your payment succeeded, enter its transaction reference or upload proof, then tap I have paid. Super Admin must verify the payment.';
        } else {
          _error = 'No supported UPI app was found. You can scan the QR code instead.';
        }
      });
    } catch (_) {
      if (mounted) setState(() => _error = 'Could not open a UPI app. You can scan the QR code instead.');
    } finally {
      if (mounted) setState(() => _openingUpi = false);
    }
  }

  Future<void> _downloadReceipt(String submissionId) async {
    try {
      final response = await _functions.httpsCallable('getCommercialSubscriptionReceipt').call({'submissionId': submissionId});
      final data = Map<String, dynamic>.from(response.data as Map);
      final bytes = base64Decode(data['contentBase64'] as String);
      await Share.shareXFiles([XFile.fromData(Uint8List.fromList(bytes), mimeType: 'application/pdf', name: '${data['receiptNumber']}.pdf')], text: 'Hominode subscription receipt');
    } catch (e) { if (mounted) setState(() => _error = e.toString()); }
  }

  List<Map<String, dynamic>> get _obligations =>
      ((_context?['obligations'] as List?) ?? const [])
          .map((e) => Map<String, dynamic>.from(e as Map)).toList();

  int get _outstandingMinor {
    for (final item in _obligations) {
      if (item['installment'] == _installment) {
        return (item['outstandingMinor'] as num? ?? 0).toInt();
      }
    }
    return 0;
  }

  bool get _pendingSelectedPayment =>
      ((_context?['submissions'] as List?) ?? const []).any((item) =>
          item['status'] == 'pending' &&
          item['contractStartsAtMs'] == _context?['contractStartsAtMs'] &&
          item['installment'] == _installment);

  String _date(dynamic value) {
    if (value is! num) return '—';
    // Commercial contract dates use India local time.
    final date = DateTime.fromMillisecondsSinceEpoch(value.toInt(), isUtc: true)
        .add(const Duration(hours: 5, minutes: 30));
    return DateFormat('dd MMM yyyy').format(date);
  }

  String _label(dynamic value) {
    final words = (value ?? '').toString().replaceAll('_', ' ').split(' ');
    return words.where((word) => word.isNotEmpty)
        .map((word) => word[0].toUpperCase() + word.substring(1)).join(' ');
  }

  Widget _detail(String label, String value) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 4),
    child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Expanded(child: Text(label)),
      const SizedBox(width: 12),
      Expanded(child: Text(value, textAlign: TextAlign.end,
        style: const TextStyle(fontWeight: FontWeight.w600))),
    ]),
  );

  Widget _subscriptionDetails() {
    final data = _context!;
    final price = data['price'] is Map ? Map<String, dynamic>.from(data['price'] as Map) : <String, dynamic>{};
    final verified = _obligations.fold<int>(0, (sum, item) => sum + (item['verifiedPaidMinor'] as num? ?? 0).toInt());
    final outstanding = _obligations.fold<int>(0, (sum, item) => sum + (item['outstandingMinor'] as num? ?? 0).toInt());
    final total = (data['totalAmountMinor'] as num).toInt();
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      _detail('Plan', 'Hominode ${_label(data['planId'])}'),
      _detail('Contract total', _money(total)),
      _detail('Verified paid', _money(verified)),
      _detail('Total outstanding', _money(outstanding)),
      ExpansionTile(
        tilePadding: EdgeInsets.zero,
        childrenPadding: const EdgeInsets.only(bottom: 8),
        title: const Text('Subscription details', style: TextStyle(fontWeight: FontWeight.w600)),
        children: [
          if (data['status'] != null) _detail('Status', _label(data['status'])),
          _detail('Contract start', _date(data['contractStartsAtMs'])),
          _detail('Contract end', _date(data['contractEndsAtMs'])),
          _detail('Payment schedule', _label(data['paymentSchedule'])),
          if (price['annualPriceMinor'] is num)
            _detail('Annual plan price', _money((price['annualPriceMinor'] as num).toInt())),
          if (price['discountMinor'] is num && price['discountBps'] is num)
            _detail('Discount (${(price['discountBps'] as num) / 100}%)', _money((price['discountMinor'] as num).toInt())),
          if (price['surchargeMinor'] is num && price['surchargeBps'] is num)
            _detail('Payment schedule surcharge (${(price['surchargeBps'] as num) / 100}%)', _money((price['surchargeMinor'] as num).toInt())),
          const Divider(),
          for (final item in _obligations) ...[
            _detail('Installment ${item['installment']}', _money((item['amountMinor'] as num).toInt())),
            _detail('Due date', _date(item['dueAtMs'])),
            _detail('Status', _label(item['paymentStatus'])),
            _detail('Verified paid', _money((item['verifiedPaidMinor'] as num? ?? 0).toInt())),
            _detail('Outstanding', _money((item['outstandingMinor'] as num? ?? 0).toInt())),
            const Divider(),
          ],
        ],
      ),
    ]);
  }

  String _submissionContractYear(Map<String, dynamic> item) {
    final value = item['contractStartsAtMs'];
    if (value is! num || !value.isFinite || value <= 0) return 'unknown';
    // Match the Super Admin web filter: contract start year in India,
    // not the payment date or the device's local year.
    return DateTime.fromMillisecondsSinceEpoch(value.toInt(), isUtc: true)
        .add(const Duration(hours: 5, minutes: 30)).year.toString();
  }

  Widget _submissionHistory() {
    final submissions = ((_context?['submissions'] as List?) ?? const [])
        .map((item) => Map<String, dynamic>.from(item as Map)).toList()
      ..sort((a, b) => ((b['paidAtMs'] as num?) ?? 0)
          .compareTo((a['paidAtMs'] as num?) ?? 0));
    final contractYears = submissions.map(_submissionContractYear).toSet();
    final years = contractYears.where((year) => year != 'unknown').toList()
      ..sort((a, b) => b.compareTo(a));
    if (contractYears.contains('unknown')) years.add('unknown');
    final selectedYear = years.contains(_historyYearFilter)
        ? _historyYearFilter : 'all';
    final filtered = submissions.where((item) =>
        (_historyStatusFilter == 'all' || item['status'] == _historyStatusFilter) &&
        (selectedYear == 'all' || _submissionContractYear(item) == selectedYear)).toList();

    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      const Text('Payment submissions', style: TextStyle(fontWeight: FontWeight.w600)),
      const SizedBox(height: 12),
      Row(children: [
        Expanded(child: DropdownButtonFormField<String>(
          key: const ValueKey('subscription-history-status'),
          initialValue: _historyStatusFilter,
          isExpanded: true,
          decoration: const InputDecoration(labelText: 'Status', border: OutlineInputBorder()),
          items: const [
            DropdownMenuItem(value: 'all', child: Text('All statuses')),
            DropdownMenuItem(value: 'pending', child: Text('Pending')),
            DropdownMenuItem(value: 'approved', child: Text('Approved')),
            DropdownMenuItem(value: 'rejected', child: Text('Rejected')),
          ],
          onChanged: (value) => setState(() => _historyStatusFilter = value ?? 'all'),
        )),
        const SizedBox(width: 8),
        Expanded(child: DropdownButtonFormField<String>(
          key: ValueKey('subscription-history-year-$selectedYear'),
          initialValue: selectedYear,
          isExpanded: true,
          decoration: const InputDecoration(labelText: 'Contract year', border: OutlineInputBorder()),
          items: [
            const DropdownMenuItem(value: 'all', child: Text('All years')),
            for (final year in years)
              DropdownMenuItem(value: year, child: Text(year == 'unknown' ? 'Not recorded' : year)),
          ],
          onChanged: (value) => setState(() => _historyYearFilter = value ?? 'all'),
        )),
      ]),
      const SizedBox(height: 6),
      Text('Year is based on the subscription start date.',
        style: Theme.of(context).textTheme.bodySmall),
      if (filtered.isEmpty)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 12),
          child: Text(submissions.isEmpty
            ? 'No payment submissions yet.'
            : 'No payment submissions match the filters.'),
        ),
      for (final item in filtered) ...[
        const Divider(),
        _submissionRow(item),
      ],
    ]);
  }

  Widget _submissionRow(Map<String, dynamic> item) {
    final status = item['status'];
    final reference = (item['reference'] as String? ?? '').trim();
    final reason = (item['reviewReason'] as String? ?? '').trim();
    final year = _submissionContractYear(item);
    final statusColor = status == 'rejected' ? Theme.of(context).colorScheme.error
        : status == 'approved' ? Colors.green.shade700
        : Theme.of(context).colorScheme.onSurface;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(child: Text(
            'Installment ${item['installment']} · ${_money((item['amountMinor'] as num).toInt())}',
            style: const TextStyle(fontWeight: FontWeight.w600),
          )),
          const SizedBox(width: 8),
          Text(_label(status), style: TextStyle(color: statusColor, fontWeight: FontWeight.w600)),
        ]),
        const SizedBox(height: 4),
        Text('${_label(item['method'])} · ${_date(item['paidAtMs'])}'),
        Text('Contract year: ${year == 'unknown' ? 'Not recorded' : year}'),
        if (reference.isNotEmpty) Text('Reference: $reference'),
        if (status == 'rejected' && reason.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text('Rejection reason: $reason', style: TextStyle(color: statusColor)),
          ),
        if (status == 'approved' && item['submissionId'] is String)
          Align(alignment: Alignment.centerRight, child: TextButton(
            onPressed: () => _downloadReceipt(item['submissionId'] as String),
            child: const Text('Receipt'),
          )),
      ]),
    );
  }

  String _rupees(int minor) => (minor / 100).toStringAsFixed(2);
  String _money(int minor) => NumberFormat.currency(locale: 'en_IN', symbol: '₹').format(minor / 100);

  @override
  Widget build(BuildContext context) {
    if (_loading) return const Card(child: Padding(padding: EdgeInsets.all(20), child: Center(child: CircularProgressIndicator())));
    if (_context == null) {
      return Card(
        margin: const EdgeInsets.fromLTRB(16, 12, 16, 20),
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (_message != null) Text(_message!),
              Text(_error ?? 'Unable to load subscription details. Please try again.'),
              const SizedBox(height: 12),
              OutlinedButton.icon(
                onPressed: _submitting ? null : _load,
                icon: const Icon(Icons.refresh),
                label: const Text('Retry'),
              ),
            ],
          ),
        ),
      );
    }
    final obligations = _obligations;
    final payable = obligations.where((e) => (e['outstandingMinor'] as num? ?? 0) > 0).toList();
    final upi = Map<String, dynamic>.from(_context!['upi'] as Map);
    final bank = Map<String, dynamic>.from(_context!['bank'] as Map);
    final amountMinor = _outstandingMinor;
    final busy = _submitting || _openingUpi;
    final pending = _pendingSelectedPayment;
    final qrUri = upi['enabled'] == true && amountMinor > 0
        ? _upiUri(upi, amountMinor).toString() : null;
    return Card(
      margin: const EdgeInsets.fromLTRB(16, 12, 16, 20),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            const Expanded(child: Text('Hominode subscription payment', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700))),
            IconButton(
              tooltip: 'Refresh subscription',
              // Do not replace a prepared payment or its evidence mid-entry.
              onPressed: busy || _attemptedUpi || _reference.text.trim().isNotEmpty || _proof != null
                  ? null : _load,
              icon: const Icon(Icons.refresh),
            ),
          ]),
          const SizedBox(height: 6),
          Text('${_context!['communityName']}'),
          const SizedBox(height: 8),
          _subscriptionDetails(),
          const Divider(),
          if (payable.isEmpty) const Padding(padding: EdgeInsets.symmetric(vertical: 12), child: Text('No outstanding subscription installment.')),
          if (payable.isNotEmpty) ...[
            DropdownButtonFormField<int>(
              value: _installment,
              isExpanded: true,
              decoration: const InputDecoration(labelText: 'Installment'),
              items: payable.map((e) => DropdownMenuItem(
                value: (e['installment'] as num).toInt(),
                child: Text(
                  'Installment ${e['installment']} · Due ${_money((e['outstandingMinor'] as num).toInt())}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              )).toList(),
              onChanged: busy ? null : (value) => setState(() {
                if (value != _installment) _upiAttemptId = _newUpiAttemptId();
                _installment = value!;
                _reference.clear();
                _proof = null;
                _message = null;
              }),
            ),
            const SizedBox(height: 12),
            Text('Amount due', style: Theme.of(context).textTheme.labelLarge),
            Text(_money(amountMinor), key: const ValueKey('subscription-amount-due'),
              style: Theme.of(context).textTheme.headlineMedium?.copyWith(fontWeight: FontWeight.bold)),
            const Text('The full outstanding installment amount is required.'),
            const SizedBox(height: 12),
            if (upi['enabled'] == true || bank['enabled'] == true) DropdownButtonFormField<String>(
              value: _method,
              isExpanded: true,
              decoration: const InputDecoration(labelText: 'Payment method'),
              items: [if (upi['enabled'] == true) const DropdownMenuItem(value: 'upi', child: Text('UPI')), if (bank['enabled'] == true) const DropdownMenuItem(value: 'bank_transfer', child: Text('Bank transfer', maxLines: 1, overflow: TextOverflow.ellipsis))],
              onChanged: busy ? null : (value) => setState(() {
                _method = value ?? _method;
                _reference.clear();
                _proof = null;
                _message = null;
              }),
            ),
            if (pending) const Padding(padding: EdgeInsets.symmetric(vertical: 12),
              child: Text('Payment submitted. Awaiting Super Admin verification. Do not pay this installment again.')),
            if (!pending && _method == 'upi' && upi['enabled'] == true) ...[
              Text('Pay to ${upi['payeeName']} · ${upi['vpa']}'),
              SizedBox(width: double.infinity, child: FilledButton.icon(
                onPressed: busy || amountMinor <= 0 ? null : () => _payUpi(upi),
                icon: const Icon(Icons.payment),
                label: Text(_openingUpi ? 'Opening UPI…' : 'Pay now'),
              )),
              if (qrUri != null) ...[
                const Center(child: Text('Or scan the UPI QR code')),
                Center(child: QrImageView(data: qrUri, size: 180)),
              ],
            ],
            if (!pending && _method == 'bank_transfer' && bank['enabled'] == true) ...[
              Text('Account holder: ${bank['accountHolderName']}'),
              Text('Bank: ${bank['bankName']}'),
              SelectableText('Account number: ${bank['accountNumber']}'),
              Text('IFSC: ${bank['ifsc']}'),
              if ((bank['branchName'] as String? ?? '').isNotEmpty) Text('Branch: ${bank['branchName']}'),
            ],
            if (upi['enabled'] != true && bank['enabled'] != true)
              const Text('No subscription payment method is enabled. Contact Hominode support.'),
            if (!pending) ...[
              const Text('Provide a transaction reference, payment proof, or both.'),
              TextField(controller: _reference, enabled: !busy,
              decoration: const InputDecoration(labelText: 'Transaction reference'),
              onChanged: (_) => setState(() {})),
              const SizedBox(height: 8),
              OutlinedButton.icon(onPressed: busy ? null : _pickProof, icon: const Icon(Icons.upload_file), label: Text(_proof == null ? 'Upload payment proof' : _proof!.name)),
              const SizedBox(height: 12),
              FilledButton(onPressed: busy || amountMinor <= 0 || (upi['enabled'] != true && bank['enabled'] != true) || (_reference.text.trim().isEmpty && _proof == null) ? null : _submit, child: Text(_submitting ? 'Submitting…' : 'I have paid')),
            ],
          ],
          if (_error != null) Text(_error!, style: const TextStyle(color: Colors.red)),
          if (_message != null) Text(_message!, style: const TextStyle(color: Colors.green)),
          const Divider(),
          _submissionHistory(),
        ]),
      ),
    );
  }

  String get _tenantCommunityId => AdminTenantContext.instance.requireCommunityId();
  String get _authUid => FirebaseAuth.instance.currentUser?.uid ?? (throw StateError('Admin is not signed in.'));
}
