import 'dart:convert';
import 'dart:typed_data';

import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:intl/intl.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../services/admin_tenant_context.dart';

class SubscriptionPaymentCard extends StatefulWidget {
  const SubscriptionPaymentCard({super.key});
  @override
  State<SubscriptionPaymentCard> createState() => _SubscriptionPaymentCardState();
}

class _SubscriptionPaymentCardState extends State<SubscriptionPaymentCard> {
  final _functions = FirebaseFunctions.instanceFor(region: 'asia-southeast1');
  final _amount = TextEditingController();
  final _reference = TextEditingController();
  final _picker = ImagePicker();
  Map<String, dynamic>? _context;
  int _installment = 1;
  String _method = 'upi';
  XFile? _proof;
  bool _loading = true;
  bool _submitting = false;
  String? _error;
  String? _message;

  @override
  void initState() { super.initState(); _load(); }
  @override
  void dispose() { _amount.dispose(); _reference.dispose(); super.dispose(); }

  Future<void> _load() async {
    setState(() { _loading = true; _error = null; });
    try {
      final result = await _functions.httpsCallable('getAdminCommercialSubscriptionPaymentContext')
          .call(<String, dynamic>{'communityId': _communityId});
      if (!mounted) return;
      _context = Map<String, dynamic>.from(result.data as Map);
      final upiEnabled = (_context!['upi'] as Map)['enabled'] == true;
      final bankEnabled = (_context!['bank'] as Map)['enabled'] == true;
      _method = upiEnabled ? 'upi' : (bankEnabled ? 'bank_transfer' : 'upi');
      final obligations = List<Map<String, dynamic>>.from((_context!['obligations'] as List).map((e) => Map<String, dynamic>.from(e as Map)));
      final selected = obligations.where((e) => (e['outstandingMinor'] as num? ?? 0) > 0).toList();
      if (selected.isNotEmpty) {
        _installment = (selected.first['installment'] as num).toInt();
        _amount.text = _rupees((selected.first['outstandingMinor'] as num).toInt());
      }
    } catch (e) {
      if (mounted) _error = e.toString();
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
    final amountMinor = _parseMinor(_amount.text);
    if (amountMinor == null) { setState(() => _error = 'Enter a valid payment amount.'); return; }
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

  Future<void> _payUpi(Map<String, dynamic> upi, int amountMinor) async {
    final uri = Uri(scheme: 'upi', host: 'pay', queryParameters: {
      'pa': upi['vpa'].toString(), 'pn': upi['payeeName'].toString(),
      'am': (amountMinor / 100).toStringAsFixed(2), 'cu': 'INR',
      'tn': 'Hominode subscription $_communityId',
    });
    if (!await launchUrl(uri, mode: LaunchMode.externalApplication) && mounted) {
      setState(() => _error = 'No supported UPI app was found. You can scan the QR code instead.');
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

  int? _parseMinor(String raw) {
    final value = raw.trim();
    if (!RegExp(r'^\d+(?:\.\d{1,2})?$').hasMatch(value)) return null;
    final parts = value.split('.');
    final whole = int.tryParse(parts.first);
    final cents = int.tryParse((parts.length > 1 ? parts[1] : '').padRight(2, '0')) ?? 0;
    if (whole == null) return null;
    final minor = whole * 100 + cents;
    return minor > 0 ? minor : null;
  }
  String _rupees(int minor) => (minor / 100).toStringAsFixed(2);
  String _money(int minor) => NumberFormat.currency(locale: 'en_IN', symbol: '₹').format(minor / 100);

  @override
  Widget build(BuildContext context) {
    if (_loading) return const Card(child: Padding(padding: EdgeInsets.all(20), child: Center(child: CircularProgressIndicator())));
    if (_context == null) return const SizedBox.shrink();
    final obligations = List<Map<String, dynamic>>.from((_context!['obligations'] as List).map((e) => Map<String, dynamic>.from(e as Map)));
    final payable = obligations.where((e) => (e['outstandingMinor'] as num? ?? 0) > 0).toList();
    final upi = Map<String, dynamic>.from(_context!['upi'] as Map);
    final bank = Map<String, dynamic>.from(_context!['bank'] as Map);
    final amountMinor = _parseMinor(_amount.text) ?? 0;
    final qrUri = upi['enabled'] == true && amountMinor > 0 ? Uri(scheme: 'upi', host: 'pay', queryParameters: {
      'pa': upi['vpa'].toString(), 'pn': upi['payeeName'].toString(),
      'am': (amountMinor / 100).toStringAsFixed(2), 'cu': 'INR',
      'tn': 'Hominode subscription $_communityId',
    }).toString() : null;
    return Card(
      margin: const EdgeInsets.fromLTRB(16, 12, 16, 20),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('Hominode subscription payment', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
          const SizedBox(height: 6),
          Text('${_context!['communityName']} · ${_context!['planId']}'),
          if (payable.isEmpty) const Padding(padding: EdgeInsets.symmetric(vertical: 12), child: Text('No outstanding subscription installment.')),
          if (payable.isNotEmpty) ...[
            DropdownButtonFormField<int>(
              value: _installment,
              decoration: const InputDecoration(labelText: 'Installment'),
              items: payable.map((e) => DropdownMenuItem(value: (e['installment'] as num).toInt(), child: Text('Installment ${e['installment']} · Due ${_money((e['outstandingMinor'] as num).toInt())}'))).toList(),
              onChanged: _submitting ? null : (value) => setState(() {
                _installment = value!;
                final item = payable.firstWhere((e) => e['installment'] == value);
                _amount.text = _rupees((item['outstandingMinor'] as num).toInt());
              }),
            ),
            TextField(controller: _amount, keyboardType: const TextInputType.numberWithOptions(decimal: true), decoration: const InputDecoration(labelText: 'Amount paid (INR)'), onChanged: (_) => setState(() {})),
            const SizedBox(height: 12),
            if (upi['enabled'] == true || bank['enabled'] == true) DropdownButtonFormField<String>(
              value: _method,
              decoration: const InputDecoration(labelText: 'Payment method'),
              items: [if (upi['enabled'] == true) const DropdownMenuItem(value: 'upi', child: Text('UPI')), if (bank['enabled'] == true) const DropdownMenuItem(value: 'bank_transfer', child: Text('Bank transfer'))],
              onChanged: _submitting ? null : (value) => setState(() => _method = value ?? _method),
            ),
            if (_method == 'upi' && upi['enabled'] == true) ...[
              Text('Pay to ${upi['payeeName']} · ${upi['vpa']}'),
              if (qrUri != null) Center(child: QrImageView(data: qrUri, size: 180)),
              OutlinedButton.icon(onPressed: amountMinor > 0 ? () => _payUpi(upi, amountMinor) : null, icon: const Icon(Icons.open_in_new), label: const Text('Open UPI app')),
            ],
            if (_method == 'bank_transfer' && bank['enabled'] == true) ...[
              Text('Account holder: ${bank['accountHolderName']}'),
              Text('Bank: ${bank['bankName']}'),
              SelectableText('Account number: ${bank['accountNumber']}'),
              Text('IFSC: ${bank['ifsc']}'),
              if ((bank['branchName'] as String? ?? '').isNotEmpty) Text('Branch: ${bank['branchName']}'),
            ],
            TextField(controller: _reference, decoration: const InputDecoration(labelText: 'Transaction reference (optional)')),
            const SizedBox(height: 8),
            OutlinedButton.icon(onPressed: _submitting ? null : _pickProof, icon: const Icon(Icons.upload_file), label: Text(_proof == null ? 'Upload payment proof (optional)' : _proof!.name)),
            const SizedBox(height: 12),
            FilledButton(onPressed: _submitting || (upi['enabled'] != true && bank['enabled'] != true) || (_reference.text.trim().isEmpty && _proof == null) ? null : _submit, child: Text(_submitting ? 'Submitting…' : 'I have paid')),
          ],
          if (_error != null) Text(_error!, style: const TextStyle(color: Colors.red)),
          if (_message != null) Text(_message!, style: const TextStyle(color: Colors.green)),
          const Divider(),
          const Text('Payment submissions', style: TextStyle(fontWeight: FontWeight.w600)),
          ...List<Map<String, dynamic>>.from((_context!['submissions'] as List).map((e) => Map<String, dynamic>.from(e as Map))).map((item) => ListTile(
            dense: true, title: Text('Installment ${item['installment']} · ${_money((item['amountMinor'] as num).toInt())}'),
            subtitle: Text('${item['method']} · ${item['status']}'),
            trailing: item['status'] == 'approved' && item['submissionId'] is String ? TextButton(onPressed: () => _downloadReceipt(item['submissionId'] as String), child: const Text('Receipt')) : null,
          )),
        ]),
      ),
    );
  }

  String get _tenantCommunityId => AdminTenantContext.instance.requireCommunityId();
  String get _authUid => FirebaseAuth.instance.currentUser?.uid ?? (throw StateError('Admin is not signed in.'));
}
