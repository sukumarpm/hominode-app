import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/material.dart';
import 'package:uuid/uuid.dart';

abstract class OperationsClient {
  Future<Map<String, dynamic>> context(String communityId);
  Stream<List<Map<String, dynamic>>> watch(
    String communityId,
    String module,
    String role,
    String uid,
  );
  Future<void> save(Map<String, dynamic> request);
}

class FirebaseOperationsClient implements OperationsClient {
  FirebaseOperationsClient({
    FirebaseFirestore? firestore,
    FirebaseFunctions? functions,
  }) : _firestore = firestore ?? FirebaseFirestore.instance,
       _functions =
           functions ??
           FirebaseFunctions.instanceFor(region: 'asia-southeast1');
  final FirebaseFirestore _firestore;
  final FirebaseFunctions _functions;
  @override
  Future<Map<String, dynamic>> context(String communityId) async =>
      Map<String, dynamic>.from(
        (await _functions.httpsCallable('getCommunityOperationsContext').call({
              'communityId': communityId,
            })).data
            as Map,
      );
  @override
  Stream<List<Map<String, dynamic>>> watch(
    String communityId,
    String module,
    String role,
    String uid,
  ) {
    Query<Map<String, dynamic>> query = _firestore
        .collection(module)
        .where('communityId', isEqualTo: communityId);
    if (role == 'resident')
      query = query.where(
        module == 'vehicles' ? 'userId' : 'residentId',
        isEqualTo: uid,
      );
    return query.snapshots().map(
      (snapshot) =>
          snapshot.docs.map((doc) => {...doc.data(), 'id': doc.id}).toList(),
    );
  }

  @override
  Future<void> save(Map<String, dynamic> request) async {
    await _functions.httpsCallable('manageCommunityOperation').call(request);
  }
}

/// Uses the server's role projection for controls; every mutation is authorized again by the callable.
class CommunityOperationsScreen extends StatefulWidget {
  const CommunityOperationsScreen({
    required this.communityId,
    required this.uid,
    required this.module,
    this.client,
    super.key,
  });
  final String communityId, uid, module;
  final OperationsClient? client;
  @override
  State<CommunityOperationsScreen> createState() =>
      _CommunityOperationsScreenState();
}

class _CommunityOperationsScreenState extends State<CommunityOperationsScreen> {
  late final OperationsClient _client =
      widget.client ?? FirebaseOperationsClient();
  Map<String, dynamic>? _context;
  Stream<List<Map<String, dynamic>>>? _stream;
  String? _error;
  String _search = '';
  bool get _vehicle => widget.module == 'vehicles';
  String get _role => _context?['role']?.toString() ?? '';
  bool get _enabled => _context?['operationsEnabled'] == true;
  bool get _canRead =>
      _enabled || _role == 'admin' || (_vehicle && _role == 'resident');
  bool get _canManage =>
      _enabled &&
      (_vehicle
          ? ['admin', 'resident'].contains(_role)
          : ['admin', 'security'].contains(_role));
  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _error = null;
      _context = null;
    });
    try {
      final value = await _client.context(widget.communityId);
      if (!mounted) return;
      setState(() {
        _context = value;
        _stream = !_canRead
            ? null
            : _client.watch(
                widget.communityId,
                widget.module,
                _role,
                widget.uid,
              );
      });
    } catch (_) {
      if (mounted)
        setState(() => _error = 'Management access could not be loaded.');
    }
  }

  Future<void> _edit(String action, [Map<String, dynamic>? record]) async {
    final saved = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _OperationDialog(
        client: _client,
        communityId: widget.communityId,
        module: widget.module,
        action: action,
        record: record,
        residents: (_context?['residents'] as List? ?? [])
            .map((value) => Map<String, dynamic>.from(value as Map))
            .toList(),
      ),
    );
    if (saved == true && mounted)
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('Saved successfully.')));
  }

  String _value(
    Map<String, dynamic> data,
    String primary, [
    String? fallback,
  ]) => (data[primary] ?? data[fallback] ?? '').toString();
  String _date(dynamic value) => value is Timestamp
      ? value.toDate().toLocal().toString().split('.').first
      : 'Not recorded';
  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: const Color(0xFFF6F8FB),
    appBar: AppBar(
      title: Text(_vehicle ? 'Resident vehicles' : 'Parcel deliveries'),
      backgroundColor: Colors.white,
    ),
    floatingActionButton: _canManage
        ? FloatingActionButton.extended(
            onPressed: () => _edit('create'),
            backgroundColor: const Color(0xFF0E4778),
            foregroundColor: Colors.white,
            icon: const Icon(Icons.add),
            label: Text(_vehicle ? 'Add vehicle' : 'Log parcel'),
          )
        : null,
    body: _error != null
        ? Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(_error!),
                TextButton(onPressed: _load, child: const Text('Retry')),
              ],
            ),
          )
        : _context == null
        ? const Center(child: CircularProgressIndicator())
        : !_canRead
        ? const Center(
            child: Text('Managed vehicle and parcel access is not activated.'),
          )
        : Column(
            children: [
              if (!_enabled)
                const Padding(
                  padding: EdgeInsets.all(16),
                  child: Text(
                    'Managed actions are not activated. Existing records are read only.',
                  ),
                ),
              Padding(
                padding: const EdgeInsets.all(16),
                child: TextField(
                  decoration: InputDecoration(
                    labelText: _vehicle ? 'Search vehicles' : 'Search parcels',
                    prefixIcon: const Icon(Icons.search),
                    filled: true,
                    fillColor: Colors.white,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                  onChanged: (value) =>
                      setState(() => _search = value.toLowerCase()),
                ),
              ),
              Expanded(
                child: StreamBuilder<List<Map<String, dynamic>>>(
                  stream: _stream,
                  builder: (context, snapshot) {
                    if (snapshot.hasError)
                      return const Center(
                        child: Text(
                          'Records could not be loaded. Check access and retry.',
                        ),
                      );
                    if (!snapshot.hasData)
                      return const Center(child: CircularProgressIndicator());
                    final records = snapshot.data!
                        .where(
                          (data) => data.values.any(
                            (value) =>
                                value is String &&
                                value.toLowerCase().contains(_search),
                          ),
                        )
                        .toList();
                    if (records.isEmpty)
                      return Center(
                        child: Text(
                          _search.isEmpty
                              ? 'No records yet.'
                              : 'No matching records.',
                        ),
                      );
                    return ListView.builder(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 100),
                      itemCount: records.length,
                      itemBuilder: (context, index) {
                        final record = records[index],
                            status =
                                record['status']?.toString() ?? 'Registered';
                        final editable = _vehicle
                            ? status != 'inactive'
                            : ['pending', 'overdue'].contains(status);
                        return Card(
                          margin: const EdgeInsets.only(bottom: 12),
                          color: Colors.white,
                          elevation: 0,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(16),
                            side: const BorderSide(color: Color(0xFFE5E7EB)),
                          ),
                          child: Padding(
                            padding: const EdgeInsets.all(16),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  _vehicle
                                      ? _value(
                                          record,
                                          'plateNumber',
                                          'vehicleNumber',
                                        )
                                      : _value(record, 'courier'),
                                  style: const TextStyle(
                                    fontSize: 17,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                const SizedBox(height: 8),
                                Text(
                                  '${_value(record, 'residentName', 'residentId')} · ${_value(record, 'flatLabel', 'flatId')}',
                                ),
                                if (!_vehicle &&
                                    _value(record, 'trackingId').isNotEmpty)
                                  Text('Tracking: ${record['trackingId']}'),
                                Chip(label: Text(status)),
                                if (!_vehicle)
                                  Text(
                                    'Received: ${_date(record['receivedAt'])}',
                                  ),
                                if (record['collectedAt'] != null)
                                  Text(
                                    'Collected: ${_date(record['collectedAt'])} · ${record['collectedBy']}',
                                  ),
                                if (record['cancellationReason'] != null)
                                  Text(
                                    'Cancellation reason: ${record['cancellationReason']}',
                                  ),
                                if (_canManage && editable)
                                  Wrap(
                                    spacing: 8,
                                    children: [
                                      TextButton(
                                        onPressed: () => _edit('edit', record),
                                        child: const Text('Edit'),
                                      ),
                                      if (!_vehicle)
                                        TextButton(
                                          onPressed: () =>
                                              _edit('collect', record),
                                          child: const Text('Mark collected'),
                                        ),
                                      TextButton(
                                        onPressed: () => _edit(
                                          _vehicle ? 'deactivate' : 'cancel',
                                          record,
                                        ),
                                        child: Text(
                                          _vehicle
                                              ? 'Deactivate'
                                              : 'Cancel entry',
                                        ),
                                      ),
                                    ],
                                  ),
                              ],
                            ),
                          ),
                        );
                      },
                    );
                  },
                ),
              ),
            ],
          ),
  );
}

class _OperationDialog extends StatefulWidget {
  const _OperationDialog({
    required this.client,
    required this.communityId,
    required this.module,
    required this.action,
    required this.residents,
    this.record,
  });
  final OperationsClient client;
  final String communityId, module, action;
  final List<Map<String, dynamic>> residents;
  final Map<String, dynamic>? record;
  @override
  State<_OperationDialog> createState() => _OperationDialogState();
}

class _OperationDialogState extends State<_OperationDialog> {
  final _form = GlobalKey<FormState>();
  final _controllers = <String, TextEditingController>{};
  final _requestId = const Uuid().v4();
  bool _busy = false;
  String? _error, _resident;
  bool get _vehicle => widget.module == 'vehicles';
  bool get _editing => ['create', 'edit'].contains(widget.action);
  @override
  void initState() {
    super.initState();
    final data = widget.record ?? {};
    final fields = _editing
        ? (_vehicle
              ? ['name', 'plateNumber', 'type', 'color']
              : ['courier', 'trackingId', 'notes'])
        : widget.action == 'collect'
        ? ['collectedBy']
        : ['reason'];
    for (final key in fields) {
      final value =
          data[key] ??
          data[{'plateNumber': 'vehicleNumber', 'type': 'vehicleType'}[key]] ??
          '';
      _controllers[key] = TextEditingController(text: value.toString());
    }
    if (widget.residents.length == 1)
      _resident = widget.residents.first['id'].toString();
  }

  @override
  void dispose() {
    for (final controller in _controllers.values) {
      controller.dispose();
    }
    super.dispose();
  }

  Future<void> _save() async {
    if (_busy || !_form.currentState!.validate()) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.client.save({
        'communityId': widget.communityId,
        'module': widget.module,
        'action': widget.action,
        'requestId': _requestId,
        if (widget.record != null) 'recordId': widget.record!['id'],
        if (widget.record != null)
          'expectedVersion': widget.record!['version'] ?? 0,
        'fields': {
          if (_editing && widget.action == 'create') 'residentId': _resident,
          for (final entry in _controllers.entries)
            entry.key: entry.value.text.trim(),
        },
      });
      if (mounted) Navigator.pop(context, true);
    } on FirebaseFunctionsException catch (error) {
      if (mounted)
        setState(
          () => _error = error.message ?? 'Unable to save. Refresh and retry.',
        );
    } catch (_) {
      if (mounted)
        setState(
          () => _error = 'Unable to confirm save. Retry with the same details.',
        );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_busy,
    child: AlertDialog(
      title: Text(
        widget.action == 'create'
            ? (_vehicle ? 'Add resident vehicle' : 'Log incoming parcel')
            : widget.action == 'edit'
            ? 'Correct details'
            : widget.action == 'collect'
            ? 'Record collection'
            : _vehicle
            ? 'Deactivate vehicle'
            : 'Cancel parcel entry',
      ),
      content: SizedBox(
        width: 460,
        child: SingleChildScrollView(
          child: Form(
            key: _form,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (_editing && widget.action == 'create')
                  DropdownButtonFormField<String>(
                    initialValue: _resident,
                    isExpanded: true,
                    decoration: const InputDecoration(
                      labelText: 'Resident / unit',
                    ),
                    items: widget.residents
                        .map(
                          (resident) => DropdownMenuItem(
                            value: resident['id'].toString(),
                            child: Text(
                              '${resident['name']} · ${resident['unit']}',
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        )
                        .toList(),
                    onChanged: _busy ? null : (value) => _resident = value,
                    validator: (value) =>
                        value == null ? 'Select a resident.' : null,
                  ),
                if (widget.action == 'deactivate')
                  const Text(
                    'Release any parking assignment first. Vehicle history is retained.',
                  ),
                if (widget.action == 'cancel')
                  const Text('The entry and its audit history are retained.'),
                for (final entry in _controllers.entries)
                  Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: TextFormField(
                      controller: entry.value,
                      enabled: !_busy,
                      maxLength: {
                        'name': 100,
                        'plateNumber': 40,
                        'type': 40,
                        'color': 60,
                        'courier': 100,
                        'trackingId': 120,
                        'notes': 1000,
                        'reason': 500,
                        'collectedBy': 120,
                      }[entry.key],
                      decoration: InputDecoration(
                        labelText: {
                          'name': 'Vehicle name',
                          'plateNumber': 'Registration number',
                          'type': 'Vehicle type',
                          'color': 'Color',
                          'courier': 'Courier',
                          'trackingId': 'Tracking reference',
                          'notes': 'Notes',
                          'reason': 'Reason',
                          'collectedBy': 'Collected by (name / relationship)',
                        }[entry.key],
                      ),
                      validator: (value) =>
                          [
                                'plateNumber',
                                'type',
                                'courier',
                                'reason',
                                'collectedBy',
                              ].contains(entry.key) &&
                              (value?.trim().isEmpty ?? true)
                          ? 'Required'
                          : null,
                    ),
                  ),
                if (_error != null)
                  Text(
                    _error!,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.pop(context),
          child: const Text('Close'),
        ),
        FilledButton(
          onPressed: _busy ? null : _save,
          child: Text(_busy ? 'Saving…' : 'Save'),
        ),
      ],
    ),
  );
}
