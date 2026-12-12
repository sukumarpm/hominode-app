import 'dart:convert';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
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
  List<Map<String, dynamic>> _requests = [];
  int _requestLimit = 5, _historyLimit = 5;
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
      final claims = await _call('listExpiredFacilityRefunds', {'communityId':widget.communityId});
      final requests = (claims['requests'] as List).map((e)=>Map<String,dynamic>.from(e as Map)).toList();
      if (mounted) setState(() { _rows = rows; _requests = requests; });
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

  Future<void> _edit([Map<String, dynamic>? receipt, Map<String,dynamic>? claim, String? bookingId]) async {
    final result = await showDialog<bool>(
      context: context, barrierDismissible: false,
      builder: (_) => _ReconciliationDialog(receipt: receipt, claim:claim, bookingId:bookingId, invoke: _call),
    );
    if (result == true && mounted) await _load();
  }

  Future<void> _chooseBooking() async {
    final selected=await showDialog<String>(context:context,builder:(_)=>_ExpiredBookingPicker(communityId:widget.communityId));
    if(selected!=null&&mounted) await _edit(null,null,selected);
  }
  @override
  Widget build(BuildContext context) {
    final pending=_requests.where((r)=>r['status']=='awaiting_verification').toList();
    final due = _rows.where((r) => r['refund'] == null)
        .fold<num>(0, (sum, r) => sum + (r['amountMinor'] as num));
    return Scaffold(
      appBar: AppBar(title: const Text('Expired booking refunds'),
        actions: [IconButton(onPressed: _loading ? null : _load,
          icon: const Icon(Icons.refresh))]),
      body: _loading ? const Center(child: CircularProgressIndicator())
        : ListView(padding: const EdgeInsets.all(16), children: [
          const Text('Review resident requests, verify money actually received, then confirm the completed external refund. Expired bookings cannot be restored.'),
          const SizedBox(height: 12),
          if (_error != null) Text(_error!, style: const TextStyle(color: Colors.red)),
          if (_error == null) Text('Outstanding refundable liability: ${_money(due)}'),
          const SizedBox(height: 12),
          const Divider(),
          Text('Requests awaiting verification (${pending.length})',style:const TextStyle(fontWeight:FontWeight.bold)),
          if(pending.isEmpty&&_error==null) const Text('No new refund requests.'),
          for(final claim in pending.take(_requestLimit))
            Card(child:ListTile(title:Text('Booking ${claim['bookingId']}'),
              subtitle:Text('Claimed: ${_money(claim['amountMinor'])}\n${claim['paymentReference']} · ${_date(claim['paidAtMs'])}'),
              trailing:const Icon(Icons.chevron_right),
              onTap:_error!=null?null:()=>_edit(null,claim))),
          if(pending.length>_requestLimit) TextButton(onPressed:()=>setState(()=>_requestLimit+=5),child:const Text('Show more requests')),
          const Divider(),
          FilledButton(onPressed: _error != null ? null : _chooseBooking,
            child: const Text('Manually record payment')),
          const SizedBox(height: 16),
          const Text('Reconciliation history', style: TextStyle(fontWeight: FontWeight.bold)),
          if (_rows.isEmpty && _error == null) const Text('No reconciliation records.'),
          for (final row in _rows.take(_historyLimit))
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
          if(_rows.length>_historyLimit) TextButton(onPressed:()=>setState(()=>_historyLimit+=5),child:const Text('Show more history')),
        ]),
    );
  }
}

class _ReconciliationDialog extends StatefulWidget {
  const _ReconciliationDialog({required this.receipt, this.claim,this.bookingId,required this.invoke});
  final Map<String,dynamic>? claim;
  final String? bookingId;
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
  bool get _review => widget.claim != null;
  @override
  void initState(){
    super.initState();
    _booking.text=widget.bookingId??widget.claim?['bookingId']?.toString()??'';
    if(_review){final c=widget.claim!;_amount.text=((c['amountMinor'] as num)/100).toStringAsFixed(2);_reference.text=c['paymentReference'].toString();_method=c['paymentMethod'].toString();_at=DateTime.fromMillisecondsSinceEpoch(c['paidAtMs'] as int);_reason.text='Verified resident refund request';}
  }
  Future<void> _reject() async {
    if(_busy)return;
    final reason=await showDialog<String>(context:context,builder:(_)=>const _RejectRefundDialog());
    if(reason==null||!mounted)return;
    setState(()=>_busy=true);
    try{await widget.invoke('rejectExpiredFacilityRefund',{'bookingId':_booking.text,'reason':reason});if(mounted)Navigator.of(context).pop(true);}catch(e){if(mounted)setState((){_busy=false;_error=e.toString();});}
  }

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

  Widget _field(TextEditingController c, String label, {int? maxLength, bool decimal = false, bool readOnly=false}) =>
      TextField(controller: c, enabled: !_busy, readOnly:readOnly,maxLength: maxLength,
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
          _field(_booking, 'Linked expired booking ID',readOnly:true),
          if(_review) const Text('Verify the actual payment before recording the receipt.'),
          if(_review&&widget.claim?['proofAssetId']!=null)
            OutlinedButton.icon(
              onPressed:_busy?null:()=>showDialog<void>(context:context,builder:(context){
                final result=widget.invoke('readStorageImage',{'assetId':widget.claim!['proofAssetId']});
                return AlertDialog(title:const Text('Private payment proof'),
                  content:FutureBuilder<dynamic>(future:result,builder:(context,snapshot){
                    if(snapshot.hasError)return const Text('Proof access unavailable.');
                    if(!snapshot.hasData)return const CircularProgressIndicator();
                    return SingleChildScrollView(child:Image.memory(base64Decode(snapshot.data['base64'] as String),errorBuilder:(_,e,s)=>const Text('Proof could not be displayed.')));
                  }),
                  actions:[TextButton(onPressed:()=>Navigator.pop(context),child:const Text('Close'))]);
              }),
              icon:const Icon(Icons.receipt_long_outlined),label:const Text('View payment proof')),
          if(_review&&widget.claim?['proofAssetId']==null)const Text('No payment proof attached.'),

          _field(_amount, 'Actual amount (INR)', decimal: true),
        ],
        DropdownButtonFormField<String>(initialValue: _method,
          decoration: const InputDecoration(labelText: 'Method'),
          items: const [
            DropdownMenuItem(value: 'upi', child: Text('UPI')),
            DropdownMenuItem(value: 'bank_transfer', child: Text('Bank transfer')),
            DropdownMenuItem(value: 'cash', child: Text('Cash')),
          ],
          onChanged: _busy||_review ? null : (v) => setState(() => _method = v!)),
        _field(_reference, 'Actual transaction reference / voucher', maxLength: 200,readOnly:_review),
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
        if(_review) TextButton(onPressed:_busy?null:_reject,child:const Text('Reject request')),
        TextButton(onPressed: _busy ? null : () => Navigator.of(context).pop(false), child: const Text('Cancel')),
        FilledButton(onPressed: _busy || !_confirmed ? null : _save,
          child: Text(_refund ? 'Confirm refund' : 'Record receipt')),
      ],
    ),
  );
}

class _RejectRefundDialog extends StatefulWidget {
  const _RejectRefundDialog();
  @override
  State<_RejectRefundDialog> createState()=>_RejectRefundDialogState();
}
class _RejectRefundDialogState extends State<_RejectRefundDialog>{
  final reason=TextEditingController();
  @override
  void dispose(){reason.dispose();super.dispose();}
  @override
  Widget build(BuildContext context)=>AlertDialog(title:const Text('Reject refund request'),content:TextField(controller:reason,maxLength:500,decoration:const InputDecoration(labelText:'Reason'),onChanged:(_)=>setState((){})),actions:[TextButton(onPressed:()=>Navigator.pop(context),child:const Text('Cancel')),TextButton(onPressed:reason.text.trim().isEmpty?null:()=>Navigator.pop(context,reason.text.trim()),child:const Text('Reject'))]);
}
class _ExpiredBookingPicker extends StatefulWidget{
  const _ExpiredBookingPicker({required this.communityId});
  final String communityId;
  @override
  State<_ExpiredBookingPicker> createState()=>_ExpiredBookingPickerState();
}
class _ExpiredBookingPickerState extends State<_ExpiredBookingPicker>{
  String search='';
  int page=0;
  late final future=FirebaseFirestore.instance.collection('bookings').where('communityId',isEqualTo:widget.communityId).get();
  bool eligible(Map<String,dynamic> d){
    if(d['facilityFinancialVersion']!=1||d['paymentStatus']=='paid'||d['facilityBillId']!=null||d['facilitySettlementId']!=null||d['facilityTransactionId']!=null)return false;
    if(d['status']=='expired')return true;
    if(d['status']!='pending')return false;
    final deadline=d[d['paymentStatus']=='payment_reported'?'bookingStartAt':'reservationExpiresAt'];
    return ['payment_reported','awaiting_payment'].contains(d['paymentStatus'])&&deadline is Timestamp&&deadline.millisecondsSinceEpoch<=DateTime.now().millisecondsSinceEpoch;
  }
  @override
  Widget build(BuildContext context)=>AlertDialog(title:const Text('Select expired booking'),content:SizedBox(width:420,child:Column(mainAxisSize:MainAxisSize.min,children:[
    TextField(decoration:const InputDecoration(labelText:'Booking, resident, unit or date'),onChanged:(v)=>setState((){search=v.toLowerCase().trim();page=0;})),
    Flexible(child:FutureBuilder<QuerySnapshot<Map<String,dynamic>>>(future:future,builder:(context,snapshot){
      if(snapshot.hasError)return Text(snapshot.error.toString());
      if(!snapshot.hasData)return const Center(child:CircularProgressIndicator());
      final rows=snapshot.data!.docs.where((b){
        final d=b.data();
        final text=[b.id,d['amenityName'],d['residentName'],d['userName'],d['flatLabel'],d['flatNumber'],d['unitLabel'],d['bookingDateKey']].join(' ').toLowerCase();
        return eligible(d)&&search.split(RegExp(r'\s+')).every(text.contains);
      }).toList()..sort((a,b)=>_compareDates(b.data()['bookingDateKey'],a.data()['bookingDateKey']));
      return ListView(shrinkWrap:true,children:[
        if(rows.isEmpty)const Text('No matching expired bookings.'),
        for(final row in rows.skip(page*5).take(5))ListTile(title:Text('${row.data()['amenityName']??'Facility'} · ${row.id.substring(0,row.id.length<8?row.id.length:8).toUpperCase()}'),subtitle:Text('${row.data()['residentName']??row.data()['userName']??'Resident'} · ${row.data()['flatLabel']??''}\n${row.data()['bookingDateKey']??''} · ${row.data()['timeSlot']??''}'),onTap:()=>Navigator.pop(context,row.id)),
        Row(mainAxisAlignment:MainAxisAlignment.spaceBetween,children:[TextButton(onPressed:page==0?null:()=>setState(()=>page--),child:const Text('Previous')),TextButton(onPressed:(page+1)*5>=rows.length?null:()=>setState(()=>page++),child:const Text('Next'))]),
      ]);
    })),
  ])),actions:[TextButton(onPressed:()=>Navigator.pop(context),child:const Text('Cancel'))]);
  int _compareDates(dynamic a,dynamic b)=>(a??'').toString().compareTo((b??'').toString());
}
