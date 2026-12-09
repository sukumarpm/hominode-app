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
    required this.invoke,
  });
  final String bookingId;
  final bool canPay;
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
            title: const Text('Report completed facility payment'),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text(
                    'Reporting does not verify payment. Community Admin must confirm receipt. A late report does not restore an expired reservation.',
                  ),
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
      if (widget.canPay)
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
      if (!widget.canPay)
        TextButton(
          onPressed: () => report(),
          child: const Text('I Have Paid — Report payment'),
        ),
    ],
  );
}
