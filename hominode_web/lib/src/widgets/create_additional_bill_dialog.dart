import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../services/admin_additional_bill_service.dart';
import '../session/web_session.dart';

const _monthNames = [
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

String _monthLabel(String period) {
  final parts = period.split('-');
  final month = int.tryParse(parts.length == 2 ? parts[1] : '');
  if (month == null || month < 1 || month > 12) return period;
  return '${_monthNames[month - 1]} ${parts[0]}';
}

class CreateAdditionalBillDialog extends StatefulWidget {
  const CreateAdditionalBillDialog({
    super.key,
    required this.session,
    required this.gateway,
    required this.onCreated,
  });

  final WebSession session;
  final AdminAdditionalBillGateway gateway;
  final VoidCallback onCreated;

  static Future<void> show({
    required BuildContext context,
    required WebSession session,
    required AdminAdditionalBillGateway gateway,
    required VoidCallback onCreated,
  }) {
    return showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => CreateAdditionalBillDialog(
        session: session,
        gateway: gateway,
        onCreated: onCreated,
      ),
    );
  }

  @override
  State<CreateAdditionalBillDialog> createState() =>
      _CreateAdditionalBillDialogState();
}

class _AdditionalChargeDraft {
  _AdditionalChargeDraft(this.id)
    : code = 'maintenance',
      label = TextEditingController(),
      amount = TextEditingController();

  final String id;
  String code;
  final TextEditingController label;
  final TextEditingController amount;

  void dispose() {
    label.dispose();
    amount.dispose();
  }
}

class _CreateAdditionalBillDialogState
    extends State<CreateAdditionalBillDialog> {
  final _formKey = GlobalKey<FormState>();
  final _reasonController = TextEditingController();
  final _unitSearchController = TextEditingController();
  final _chargeLines = <_AdditionalChargeDraft>[
    _AdditionalChargeDraft('line_1'),
  ];
  final _months = <String>[];

  String? _billingPeriod;
  DateTime? _dueDate;
  String _buildingId = '';
  String _flatId = '';
  String _unitSearch = '';
  List<AdditionalBillBuildingTarget> _buildings = const [];
  List<AdditionalBillUnitTarget> _units = const [];
  bool _loadingTargets = true;
  bool _busy = false;
  bool _submissionInFlight = false;
  bool _restoring = true;
  bool _recoveryBlocked = false;
  String? _targetError;
  String? _error;
  Map<String, dynamic>? _savedAttempt;
  int _lineSequence = 1;

  String get _storageKey => additionalBillAttemptStorageKey(
    adminUid: widget.session.uid,
    communityId: widget.session.activeTenant!.communityId,
  );

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    for (var i = 0; i < 13; i++) {
      final month = DateTime(now.year, now.month + i, 1);
      _months.add('${month.year}-${month.month.toString().padLeft(2, '0')}');
    }
    _billingPeriod = _months.first;
    _restoreAttempt();
    _loadTargets();
  }

  @override
  void dispose() {
    _reasonController.dispose();
    _unitSearchController.dispose();
    for (final line in _chargeLines) {
      line.dispose();
    }
    super.dispose();
  }

  Future<void> _restoreAttempt() async {
    try {
      final preferences = await SharedPreferences.getInstance();
      final raw = preferences.getString(_storageKey);
      if (raw != null) {
        _savedAttempt = validateAdditionalBillRequest(jsonDecode(raw));
      }
    } catch (_) {
      _recoveryBlocked = true;
      _error =
          'A saved Additional Bill request could not be recovered. New creation is blocked to prevent duplicate submission.';
    }
    if (mounted) setState(() => _restoring = false);
  }

  Future<void> _loadTargets() async {
    setState(() {
      _loadingTargets = true;
      _targetError = null;
    });
    try {
      final communityId = widget.session.activeTenant!.communityId;
      final buildings = await widget.gateway.loadBuildings(communityId);
      final units = await widget.gateway.loadOccupiedUnits(communityId);
      if (!mounted) return;
      setState(() {
        _buildings = buildings;
        _units = units;
      });
    } catch (_) {
      if (mounted) {
        setState(() {
          _targetError = 'Buildings and occupied units could not be loaded.';
        });
      }
    } finally {
      if (mounted) setState(() => _loadingTargets = false);
    }
  }

  List<AdditionalBillUnitTarget> get _unitsInBuilding =>
      _units.where((unit) => unit.buildingId == _buildingId).toList();

  Future<void> _pickDueDate() async {
    final now = DateTime.now();
    final date = await showDatePicker(
      context: context,
      initialDate: _dueDate ?? now,
      firstDate: now,
      lastDate: DateTime(2100, 12, 31),
    );
    if (date != null && mounted) setState(() => _dueDate = date);
  }

  void _addChargeLine() {
    if (_chargeLines.length >= 20) return;
    setState(() {
      _lineSequence++;
      _chargeLines.add(_AdditionalChargeDraft('line_$_lineSequence'));
    });
  }

  int get _totalMinor {
    var total = 0;
    for (final line in _chargeLines) {
      total += parseAdditionalBillRupeesToMinorUnits(line.amount.text) ?? 0;
    }
    return total;
  }

  String get _formattedTotal => '₹${(_totalMinor / 100).toStringAsFixed(2)}';

  Map<String, dynamic> _buildRequest() {
    if (_flatId.isEmpty) {
      throw const FormatException('Select an occupied unit.');
    }
    if (_dueDate == null) {
      throw const FormatException('Select a due date.');
    }
    final today = DateTime.now();
    final todayDate = DateTime(today.year, today.month, today.day);
    if (_dueDate!.isBefore(todayDate)) {
      throw const FormatException('The due date cannot be before today.');
    }

    const labels = {
      'maintenance': 'Maintenance',
      'water': 'Water',
      'parking': 'Parking',
      'service': 'Service',
      'electricity': 'Electricity',
      'security': 'Security',
      'other': 'Other',
    };
    final chargeLines = <Map<String, dynamic>>[];
    for (final line in _chargeLines) {
      final amount = parseAdditionalBillRupeesToMinorUnits(line.amount.text);
      if (amount == null) {
        throw const FormatException(
          'Enter a positive INR amount with up to two decimal places.',
        );
      }
      final label = line.code == 'custom'
          ? line.label.text.replaceAll(RegExp(r'\s+'), ' ').trim()
          : labels[line.code]!;
      chargeLines.add({
        'lineId': line.id,
        'code': line.code,
        'label': label,
        'amountMinor': amount,
      });
    }

    final payload = {
      'communityId': widget.session.activeTenant!.communityId,
      'flatId': _flatId,
      'billingPeriod': _billingPeriod,
      'dueDate':
          '${_dueDate!.year}-${_dueDate!.month.toString().padLeft(2, '0')}-${_dueDate!.day.toString().padLeft(2, '0')}',
      'reason': _reasonController.text,
      'chargeLines': chargeLines,
      'idempotencyKey': createAdditionalBillIdempotencyKey(),
    };
    return validateAdditionalBillRequest(payload);
  }

  Future<void> _submitNew() async {
    if (_busy ||
        _submissionInFlight ||
        _recoveryBlocked ||
        _savedAttempt != null ||
        !_formKey.currentState!.validate()) {
      return;
    }
    _submissionInFlight = true;
    setState(() {
      _busy = true;
      _error = null;
    });

    Map<String, dynamic> payload;
    try {
      payload = _buildRequest();
    } on FormatException catch (failure) {
      setState(() {
        _error = failure.message;
        _busy = false;
      });
      _submissionInFlight = false;
      return;
    }

    try {
      final preferences = await SharedPreferences.getInstance();
      if (!await preferences.setString(_storageKey, jsonEncode(payload))) {
        throw StateError('Could not persist request.');
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _error =
              'The request could not be saved safely, so it was not submitted.';
          _busy = false;
        });
      }
      _submissionInFlight = false;
      return;
    }
    if (!mounted) {
      _submissionInFlight = false;
      return;
    }
    setState(() => _savedAttempt = payload);
    await _submitSaved(payload);
  }

  Future<void> _submitSaved(Map<String, dynamic> payload) async {
    if (_submissionInFlight && !_busy) return;
    if (!_busy) {
      _submissionInFlight = true;
      setState(() {
        _busy = true;
        _error = null;
      });
    }
    try {
      if (widget.gateway is AdminAdditionalBillService) {
        await (widget.gateway as AdminAdditionalBillService).createForSession(
          widget.session,
          payload,
        );
      } else {
        await widget.gateway.createAdditionalBill(payload);
      }
      final preferences = await SharedPreferences.getInstance();
      if (!await preferences.remove(_storageKey)) {
        throw StateError('Recovery marker remains.');
      }
      if (!mounted) return;
      widget.onCreated();
      Navigator.of(context).pop();
    } catch (_) {
      if (mounted) {
        setState(() {
          _error =
              'The result is unresolved. Retry the exact saved request; do not edit or reuse it as a new request.';
          _busy = false;
        });
      }
    } finally {
      _submissionInFlight = false;
    }
  }

  Widget _chargeLineEditor(_AdditionalChargeDraft line, int index) {
    return Card(
      margin: const EdgeInsets.only(top: 8),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          children: [
            DropdownButtonFormField<String>(
              initialValue: line.code,
              decoration: const InputDecoration(labelText: 'Charge type'),
              items: const [
                DropdownMenuItem(
                  value: 'maintenance',
                  child: Text('Maintenance'),
                ),
                DropdownMenuItem(value: 'water', child: Text('Water')),
                DropdownMenuItem(value: 'parking', child: Text('Parking')),
                DropdownMenuItem(value: 'service', child: Text('Service')),
                DropdownMenuItem(
                  value: 'electricity',
                  child: Text('Electricity'),
                ),
                DropdownMenuItem(value: 'security', child: Text('Security')),
                DropdownMenuItem(value: 'other', child: Text('Other')),
                DropdownMenuItem(value: 'custom', child: Text('Custom')),
              ],
              onChanged: (value) {
                setState(() => line.code = value ?? 'maintenance');
              },
            ),
            if (line.code == 'custom') ...[
              const SizedBox(height: 8),
              TextFormField(
                controller: line.label,
                decoration: const InputDecoration(
                  labelText: 'Custom charge label',
                ),
                validator: (value) {
                  final label = value?.trim() ?? '';
                  return label.isEmpty || label.length > 80
                      ? 'Enter 1 to 80 characters.'
                      : null;
                },
              ),
            ],
            const SizedBox(height: 8),
            TextFormField(
              key: ValueKey('additional-charge-${line.id}-amount'),
              controller: line.amount,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              decoration: const InputDecoration(
                labelText: 'Amount (INR)',
                prefixText: '₹ ',
              ),
              onChanged: (_) => setState(() {}),
              validator: (value) =>
                  parseAdditionalBillRupeesToMinorUnits(value ?? '') == null
                  ? 'Enter a positive amount with up to 2 decimals.'
                  : null,
            ),
            if (_chargeLines.length > 1)
              Align(
                alignment: Alignment.centerRight,
                child: TextButton(
                  onPressed: _busy
                      ? null
                      : () => setState(() => _chargeLines.removeAt(index)),
                  child: const Text('Remove'),
                ),
              ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final unitsInBuilding = _unitsInBuilding.where((unit) {
      final query = _unitSearch.trim().toLowerCase();
      if (query.isEmpty) return true;
      return unit.label.toLowerCase().contains(query) ||
          unit.residentName.toLowerCase().contains(query);
    }).toList();

    return AlertDialog(
      title: const Text('Create Additional Bill'),
      content: SizedBox(
        width: 620,
        child: _restoring
            ? const SizedBox(
                height: 120,
                child: Center(child: CircularProgressIndicator()),
              )
            : SingleChildScrollView(
                child: _recoveryBlocked
                    ? Text(
                        _error ??
                            'Saved Additional Bill request recovery is blocked.',
                      )
                    : _savedAttempt != null
                    ? Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Text(
                            'An earlier Additional Bill request has an unresolved result.',
                          ),
                          const SizedBox(height: 8),
                          const Text(
                            'Retry the exact saved request. New request creation is unavailable until this result is resolved.',
                          ),
                          if (_error != null) ...[
                            const SizedBox(height: 12),
                            Text(
                              _error!,
                              style: TextStyle(
                                color: Theme.of(context).colorScheme.error,
                              ),
                            ),
                          ],
                        ],
                      )
                    : Form(
                        key: _formKey,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (_loadingTargets)
                              const LinearProgressIndicator()
                            else if (_targetError != null)
                              Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    _targetError!,
                                    style: TextStyle(
                                      color: Theme.of(
                                        context,
                                      ).colorScheme.error,
                                    ),
                                  ),
                                  TextButton(
                                    onPressed: _loadTargets,
                                    child: const Text('Retry loading units'),
                                  ),
                                ],
                              )
                            else ...[
                              DropdownButtonFormField<String>(
                                key: const ValueKey('additional-building'),
                                initialValue: _buildingId.isEmpty
                                    ? null
                                    : _buildingId,
                                decoration: const InputDecoration(
                                  labelText: 'Building',
                                ),
                                items: _buildings
                                    .map(
                                      (building) => DropdownMenuItem(
                                        value: building.id,
                                        child: Text(building.label),
                                      ),
                                    )
                                    .toList(),
                                validator: (value) =>
                                    value == null || value.isEmpty
                                    ? 'Select a building.'
                                    : null,
                                onChanged: _busy
                                    ? null
                                    : (value) => setState(() {
                                        _buildingId = value ?? '';
                                        _flatId = '';
                                        _unitSearch = '';
                                        _unitSearchController.clear();
                                      }),
                              ),
                              if (_buildingId.isNotEmpty) ...[
                                const SizedBox(height: 8),
                                TextFormField(
                                  key: const ValueKey('additional-unit-search'),
                                  controller: _unitSearchController,
                                  decoration: const InputDecoration(
                                    labelText:
                                        'Search occupied unit or resident',
                                    prefixIcon: Icon(Icons.search),
                                  ),
                                  onChanged: (value) =>
                                      setState(() => _unitSearch = value),
                                ),
                                const SizedBox(height: 4),
                                if (unitsInBuilding.isEmpty)
                                  const Text(
                                    'No occupied eligible units match.',
                                  )
                                else
                                  RadioGroup<String>(
                                    groupValue: _flatId,
                                    onChanged: _busy
                                        ? (_) {}
                                        : (value) => setState(
                                            () => _flatId = value ?? '',
                                          ),
                                    child: Column(
                                      children: unitsInBuilding
                                          .map(
                                            (unit) => RadioListTile<String>(
                                              key: ValueKey(
                                                'additional-unit-${unit.id}',
                                              ),
                                              title: Text(unit.label),
                                              subtitle: Text(
                                                'Resident: ${unit.residentName}',
                                              ),
                                              value: unit.id,
                                            ),
                                          )
                                          .toList(),
                                    ),
                                  ),
                              ],
                            ],
                            const SizedBox(height: 8),
                            DropdownButtonFormField<String>(
                              initialValue: _billingPeriod,
                              decoration: const InputDecoration(
                                labelText: 'Billing period',
                              ),
                              items: _months
                                  .map(
                                    (period) => DropdownMenuItem(
                                      value: period,
                                      child: Text(_monthLabel(period)),
                                    ),
                                  )
                                  .toList(),
                              onChanged: (value) =>
                                  setState(() => _billingPeriod = value),
                              validator: (value) => value == null
                                  ? 'Select a billing period.'
                                  : null,
                            ),
                            const SizedBox(height: 8),
                            OutlinedButton.icon(
                              onPressed: _busy ? null : _pickDueDate,
                              icon: const Icon(Icons.calendar_today_outlined),
                              label: Text(
                                _dueDate == null
                                    ? 'Select due date'
                                    : 'Due date: ${_dueDate!.year}-${_dueDate!.month.toString().padLeft(2, '0')}-${_dueDate!.day.toString().padLeft(2, '0')}',
                              ),
                            ),
                            const SizedBox(height: 8),
                            TextFormField(
                              key: const ValueKey('additional-bill-reason'),
                              controller: _reasonController,
                              maxLength: 500,
                              maxLines: 3,
                              decoration: const InputDecoration(
                                labelText: 'Reason',
                              ),
                              validator: (value) {
                                final reason = value?.trim() ?? '';
                                return reason.isEmpty
                                    ? 'Enter a reason.'
                                    : reason.length > 500
                                    ? 'Reason must be 500 characters or fewer.'
                                    : null;
                              },
                            ),
                            const SizedBox(height: 8),
                            const Text(
                              'Charge lines',
                              style: TextStyle(fontWeight: FontWeight.w700),
                            ),
                            for (var i = 0; i < _chargeLines.length; i++)
                              _chargeLineEditor(_chargeLines[i], i),
                            if (_chargeLines.length < 20)
                              TextButton.icon(
                                onPressed: _busy ? null : _addChargeLine,
                                icon: const Icon(Icons.add),
                                label: const Text('Add charge line'),
                              ),
                            const SizedBox(height: 8),
                            Card(
                              child: Padding(
                                padding: const EdgeInsets.all(12),
                                child: Text(
                                  'Review total: $_formattedTotal',
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                              ),
                            ),
                            if (_error != null) ...[
                              const SizedBox(height: 8),
                              Text(
                                _error!,
                                style: TextStyle(
                                  color: Theme.of(context).colorScheme.error,
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
              ),
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        if (!_restoring && !_recoveryBlocked)
          FilledButton(
            onPressed: _busy
                ? null
                : _savedAttempt == null
                ? _submitNew
                : () => _submitSaved(_savedAttempt!),
            child: Text(
              _busy
                  ? 'Creating…'
                  : _savedAttempt == null
                  ? 'Create Additional Bill'
                  : 'Retry Saved Request',
            ),
          ),
      ],
    );
  }
}
