import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import '../services/resident_direct_upi_service.dart';
import '../services/firebase_image_upload_service.dart';
import 'direct_upi_payment_card.dart';

class FacilityPaymentCard extends StatefulWidget {
  const FacilityPaymentCard({
    super.key,
    required this.bookingId,
    required this.canPay,
    this.expired = false,
    required this.invoke,
  });
  final String bookingId;
  final bool canPay;
  final bool expired;
  final Future<dynamic> Function(String, Map<String, dynamic>) invoke;
  @override
  State<FacilityPaymentCard> createState() => _FacilityPaymentCardState();
}

class _FacilityPaymentCardState extends State<FacilityPaymentCard> {
  Future<Map<String, dynamic>> call(String n, Map<String, dynamic> d) async {
    final r = await widget.invoke(n, d);
    return Map<String, dynamic>.from(r is Map ? r : r.data);
  }

  Future<void> report([String? returned]) async {
    if (widget.expired || !widget.canPay) return;
    final late = widget.expired;
    final reference = TextEditingController(text: returned);
    String method = 'upi';
    String error = '';
    String? proof;
    bool saving = false;
    final route = DialogRoute<void>(
      context: context,
      barrierDismissible: false,
      builder: (context) => StatefulBuilder(
        builder: (context, update) => PopScope(
          canPop: !saving,
          child: AlertDialog(
            title: Text(late ? 'Report previous payment' : 'Report completed facility payment'),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(late ? 'Only report money already transferred. Community Admin must reconcile the payment. This will not restore your reservation.' : 'Reporting does not verify payment. Community Admin must confirm receipt. A late report does not restore an expired reservation.'),
                  DropdownButtonFormField<String>(
                    initialValue: method,
                    items: ['upi', 'bank_transfer', 'cash']
                        .map(
                          (v) => DropdownMenuItem(
                            value: v,
                            child: Text(v.replaceAll('_', ' ')),
                          ),
                        )
                        .toList(),
                    onChanged: saving ? null : (v) => update(() => method = v!),
                    decoration: const InputDecoration(
                      labelText: 'Payment method',
                    ),
                  ),
                  TextField(
                    controller: reference,
                    decoration: const InputDecoration(
                      labelText: 'Transaction reference / cash voucher',
                    ),
                  ),
                  TextButton(
                    onPressed: saving
                        ? null
                        : () async {
                            update(() => saving = true);
                            try {
                              final file = await ImagePicker().pickImage(
                                source: ImageSource.gallery,
                              );
                              if (file != null) {
                                final asset = await FirebaseImageUploadService()
                                    .upload(
                                      feature: 'facility_payment',
                                      resourceId: widget.bookingId,
                                      contentType:
                                          file.path.toLowerCase().endsWith(
                                            '.png',
                                          )
                                          ? 'image/png'
                                          : 'image/jpeg',
                                      bytes: await file.readAsBytes(),
                                    );
                                proof = asset.assetId;
                              }
                            } catch (e) {
                              error = e.toString();
                            }
                            if (context.mounted) update(() => saving = false);
                          },
                    child: Text(
                      proof == null
                          ? 'Attach optional payment proof'
                          : 'Proof attached',
                    ),
                  ),
                  if (saving) const LinearProgressIndicator(),
                  if (error.isNotEmpty) Text(error),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: saving ? null : () => Navigator.pop(context),
                child: const Text('Back'),
              ),
              FilledButton(
                onPressed: saving
                    ? null
                    : () async {
                        update(() => saving = true);
                        try {
                          await call('reportFacilityPayment', {
                            'bookingId': widget.bookingId,
                            'transactionReference': reference.text.trim(),
                            'paymentMethod': method,
                            if (proof != null) 'proofAssetId': proof,
                          });
                          if (context.mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(
                                content: Text(
                                  'Payment reported. Community Admin verification is required.',
                                ),
                              ),
                            );
                            Navigator.pop(context);
                          }
                        } catch (e) {
                          if (context.mounted)
                            update(() {
                              saving = false;
                              error = e.toString();
                            });
                        }
                      },
                child: const Text('Report payment'),
              ),
            ],
          ),
        ),
      ),
    );
    await Navigator.of(context).push(route);
    await route.completed;
    reference.dispose();
  }

  @override
  Widget build(BuildContext context) => Column(
    children: [
      if (widget.canPay && !widget.expired)
        DirectUpiPaymentCard(
          billId: widget.bookingId,
          flexibleAmountsEnabled: false,
          isFacilityPayment: true,
          onSubmitProof: () => report(),
          onSubmitPreparedProof: (p) => report(p.callbackReference),
          preparePayment: (id, amount, flexible) async {
            final v = await call('prepareFacilityPayment', {'bookingId': id});
            return DirectUpiPaymentPreparation(
              billId: id,
              communityId: v['communityId'],
              amount: (v['amountMinor'] as num) / 100,
              vpa: v['vpa'],
              payeeName: v['payeeName'],
              paymentUri: Uri.parse(v['paymentUri']),
              schemaVersion: 2,
              amountMinor: v['amountMinor'],
              paymentAmountMinor: v['amountMinor'],
              outstandingAmountMinor: v['amountMinor'],
            );
          },
        ),
      if (widget.expired)
        _ExpiredRefundCard(key: ValueKey(widget.bookingId), bookingId: widget.bookingId, invoke: widget.invoke),
    ],
  );
}

String _refundDate(DateTime value) { final d=value.toLocal(); String p(int n)=>n.toString().padLeft(2,'0'); return '${p(d.day)}/${p(d.month)}/${d.year} ${p(d.hour)}:${p(d.minute)}'; }
class _ExpiredRefundCard extends StatefulWidget {
  const _ExpiredRefundCard({super.key, required this.bookingId, required this.invoke});
  final String bookingId;
  final Future<dynamic> Function(String, Map<String, dynamic>) invoke;
  @override
  State<_ExpiredRefundCard> createState() => _ExpiredRefundCardState();
}

class _ExpiredRefundCardState extends State<_ExpiredRefundCard> {
  Map<String, dynamic>? request;
  bool loading = true;
  String? error;

  Future<Map<String, dynamic>> call(String name, Map<String, dynamic> data) async {
    final result = await widget.invoke(name, data);
    return Map<String, dynamic>.from(result is Map ? result : result.data);
  }

  @override
  void initState() {
    super.initState();
    refresh();
  }

  Future<void> refresh() async {
    if (!mounted) return;
    setState(() { loading = true; error = null; });
    try {
      final result = await call('getExpiredFacilityRefund', {'bookingId': widget.bookingId});
      if (mounted) setState(() {
        request = result['request'] == null ? null : Map<String, dynamic>.from(result['request'] as Map);
      });
    } catch (e) {
      if (mounted) setState(() => error = e.toString());
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  Future<void> submitRequest() async {
    final submitted = await showDialog<bool>(
      context: context, barrierDismissible: false,
      builder: (_) => _ExpiredRefundDialog(bookingId: widget.bookingId, invoke: call),
    );
    if (submitted == true && mounted) await refresh();
  }

  @override
  Widget build(BuildContext context) {
    final r = request;
    const labels = {'awaiting_verification':'Awaiting Admin verification','refund_pending':'Refund pending','refunded':'Refunded','rejected':'Rejected'};
    final colors = Theme.of(context).colorScheme;
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(top: 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(border: Border.all(color: colors.outlineVariant), borderRadius: BorderRadius.circular(12)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text('Refund details', style: Theme.of(context).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.bold)),
      const SizedBox(height: 8),
      const Text('This reservation cannot be restored.'),
      if (loading) const LinearProgressIndicator()
      else if (error != null) Text(error!)
      else if (r == null)
        FilledButton(onPressed: submitRequest, child: const Text('Request refund'))
      else ...[
        const SizedBox(height: 8),
        Text('Refund request: ${labels[r['status']] ?? r['status']}', style: const TextStyle(fontWeight: FontWeight.bold)),
        const SizedBox(height: 6),
        Text('Amount: ₹${(((r['verifiedAmountMinor'] ?? r['amountMinor']) as num)/100).toStringAsFixed(2)}'),
        if (r['rejectionReason'] != null) Text('Reason: ${r['rejectionReason']}'),
        if (r['refund'] is Map) ...[
          Text('Refund reference: ${r['refund']['payoutReference']}'),
          Text('Refunded: ${_refundDate(DateTime.fromMillisecondsSinceEpoch(r['refund']['payoutAtMs'] as int))}'),
        ],
      ],
      if(!loading&&error==null) ...[
        const Divider(height: 20),
Text(r==null?'Already transferred money? Request a refund from Community Admin.':r['status']=='rejected'?'Contact Community Admin if you need clarification regarding the rejected refund request.':r['status']=='awaiting_verification'?'Community Admin is reviewing your request.':r['status']=='refund_pending'?'Your payment was verified. Community Admin will process the refund.':'Community Admin has recorded the completed refund.'),
      ],
      TextButton(onPressed: loading ? null : refresh, child: const Text('Refresh refund status')),
    ]),
    );
  }
}

class _ExpiredRefundDialog extends StatefulWidget {
  const _ExpiredRefundDialog({required this.bookingId, required this.invoke});
  final String bookingId;
  final Future<Map<String, dynamic>> Function(String, Map<String, dynamic>) invoke;
  @override
  State<_ExpiredRefundDialog> createState() => _ExpiredRefundDialogState();
}
class _ExpiredRefundDialogState extends State<_ExpiredRefundDialog> {
  final amount = TextEditingController();
  final reference = TextEditingController();
  String method = 'upi';
  DateTime? at;
  bool busy = false;
  String? error;
  XFile? proof;
  String? proofAssetId;
  Future<void> selectProof() async {
    try {
      final file=await ImagePicker().pickImage(source:ImageSource.gallery);
      if(file!=null&&mounted)setState((){proof=file;proofAssetId=null;});
    }catch(e){if(mounted)setState(()=>error=e.toString());}
  }

  @override
  void dispose() { amount.dispose(); reference.dispose(); super.dispose(); }

  Future<void> pick() async {
    final now = DateTime.now();
    final day = await showDatePicker(context: context, initialDate: at ?? now, firstDate: DateTime(2000), lastDate: now);
    if (day == null || !mounted) return;
    final time = await showTimePicker(context: context, initialTime: TimeOfDay.fromDateTime(at ?? now));
    if (time != null && mounted) setState(() => at = DateTime(day.year, day.month, day.day, time.hour, time.minute));
  }

  Future<void> submit() async {
    if (busy) return;
    final raw = amount.text.trim();
    final pieces = raw.split('.');
    final whole = RegExp(r'^\d+(\.\d{1,2})?$').hasMatch(raw) ? int.tryParse(pieces.first) : null;
    final minor = whole == null || whole > 90071992547409 ? null : whole * 100 + (pieces.length == 2 ? int.parse(pieces[1].padRight(2,'0')) : 0);
    if (minor == null || minor <= 0 || minor > 9007199254740991 || reference.text.trim().isEmpty || at == null || at!.isAfter(DateTime.now())) {
      setState(() => error = 'Enter the actual amount, transaction reference and past payment time.');
      return;
    }
    setState(() { busy = true; error = null; });
    try {
      if(proof!=null&&proofAssetId==null){
        final file=proof!;
        final name=file.name.toLowerCase();
        final asset=await FirebaseImageUploadService().upload(feature:'facility_payment',resourceId:widget.bookingId,contentType:name.endsWith('.png')?'image/png':name.endsWith('.webp')?'image/webp':'image/jpeg',bytes:await file.readAsBytes());
        proofAssetId=asset.assetId;
      }
      await widget.invoke('requestExpiredFacilityRefund', {
        'bookingId':widget.bookingId,'amountMinor':minor,'paymentMethod':method,
        'paymentReference':reference.text.trim(),'paidAtMs':at!.millisecondsSinceEpoch,
        if(proofAssetId!=null)'proofAssetId':proofAssetId,
      });
      if (mounted) Navigator.of(context).pop(true);
    } catch (e) {
      if (mounted) setState(() { busy = false; error = e.toString(); });
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(canPop: !busy, child: AlertDialog(
    title: const Text('Request refund'),
    content: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [
      const Text('Only request a refund for money actually transferred. Community Admin must verify receipt. Your booking remains expired.'),
      const SizedBox(height:16),
      TextField(controller: amount, enabled: !busy, keyboardType: const TextInputType.numberWithOptions(decimal:true), decoration: const InputDecoration(labelText:'Actual amount (INR)')),
      const SizedBox(height:12),
      DropdownButtonFormField<String>(initialValue: method, decoration: const InputDecoration(labelText:'Payment method'), items: const [
        DropdownMenuItem(value:'upi',child:Text('UPI')),DropdownMenuItem(value:'bank_transfer',child:Text('Bank transfer')),DropdownMenuItem(value:'cash',child:Text('Cash')),
      ], onChanged: busy ? null : (v)=>setState(()=>method=v!)),
      const SizedBox(height:12),
      TextField(controller: reference, enabled: !busy, maxLength: 200, decoration: const InputDecoration(labelText:'Transaction reference / cash voucher')),
      OutlinedButton.icon(onPressed: busy ? null : pick, icon:const Icon(Icons.calendar_today_outlined), label: Text(at == null ? 'Select actual payment date and time' : _refundDate(at!))),
      const Divider(height:24),
      const SizedBox(height:8),
      const Text('Payment proof (optional)'),
      TextButton(onPressed:busy?null:selectProof,child:Text(proof==null?'Attach payment proof':'Change payment proof')),
      if(proof!=null)...[
        FutureBuilder(future:proof!.readAsBytes(),builder:(context,snapshot)=>snapshot.hasData?Image.memory(snapshot.data!,height:140,fit:BoxFit.contain,errorBuilder:(_,e,s)=>const Text('Preview unavailable')):const Text('Payment proof selected')),
        TextButton(onPressed:busy?null:()=>setState((){proof=null;proofAssetId=null;}),child:const Text('Remove proof')),
      ],
      if (error != null) Text(error!,style:const TextStyle(color:Colors.red)),
      if (busy) const LinearProgressIndicator(),
    ])),
    actions: [
      TextButton(onPressed:busy?null:()=>Navigator.of(context).pop(false),child:const Text('Cancel')),
      FilledButton(onPressed:busy?null:submit,child:const Text('Submit refund request')),
    ],
  ));
}
