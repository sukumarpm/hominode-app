import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../services/billing_service.dart';

const _additionalBillMaxChargeLines = 20;
const _additionalBillAttemptPrefix = 'admin_additional_bill_v2_unresolved';

String additionalBillAttemptStorageKeyV2(String adminUid, String communityId) =>
    '$_additionalBillAttemptPrefix:${base64UrlEncode(utf8.encode(jsonEncode([adminUid, communityId]))).replaceAll('=', '')}';

class _AdditionalChargeDraft {
  final String id;
  String code;
  final TextEditingController label;
  final TextEditingController amount;

  _AdditionalChargeDraft(this.id)
    : code = 'maintenance',
      label = TextEditingController(),
      amount = TextEditingController();

  void dispose() {
    label.dispose();
    amount.dispose();
  }
}

class CreateAdditionalBillModal extends StatefulWidget {
  final String adminUid;
  final String communityId;
  final AdditionalBillV2Gateway gateway;
  final VoidCallback onCreated;

  const CreateAdditionalBillModal({
    super.key,
    required this.adminUid,
    required this.communityId,
    required this.gateway,
    required this.onCreated,
  });

  static Future<void> show(
    BuildContext context, {
    required String adminUid,
    required String communityId,
    required AdditionalBillV2Gateway gateway,
    required VoidCallback onCreated,
  }) async {
    FocusScope.of(context).unfocus();
    await showDialog<void>(
      context: context,
      barrierDismissible: true,
      builder: (context) => CreateAdditionalBillModal(
        adminUid: adminUid,
        communityId: communityId,
        gateway: gateway,
        onCreated: onCreated,
      ),
    );
    FocusManager.instance.primaryFocus?.unfocus();
  }

  @override
  State<CreateAdditionalBillModal> createState() =>
      _CreateAdditionalBillModalState();
}

class _CreateAdditionalBillModalState extends State<CreateAdditionalBillModal> {
  final _formKey = GlobalKey<FormState>();
  final _reasonController = TextEditingController();
  final _unitSearchController = TextEditingController();
  final _chargeLines = <_AdditionalChargeDraft>[
    _AdditionalChargeDraft('line_1'),
  ];

  final List<String> _months = [];
  String? _billingPeriod;
  DateTime? _dueDate;
  String _buildingId = '';
  String _flatId = '';
  String _unitSearch = '';
  List<AdditionalBillBuildingTargetV2> _buildings = const [];
  List<AdditionalBillUnitTargetV2> _units = const [];
  bool _loadingTargets = false;
  bool _targetsLoaded = false;
  bool _restoring = true;
  bool _busy = false;
  bool _submissionInFlight = false;
  bool _created = false;
  String? _error;
  String? _targetError;
  Map<String, dynamic>? _savedAttempt;
  bool _recoveryBlocked = false;
  int _lineSequence = 1;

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
    FocusManager.instance.primaryFocus?.unfocus();
    _reasonController.dispose();
    _unitSearchController.dispose();
    for (final line in _chargeLines) {
      line.dispose();
    }
    super.dispose();
  }

  String get _storageKey =>
      additionalBillAttemptStorageKeyV2(widget.adminUid, widget.communityId);

  Future<void> _restoreAttempt() async {
    try {
      final preferences = await SharedPreferences.getInstance();
      final raw = preferences.getString(_storageKey);
      if (raw != null) {
        _savedAttempt = validateAdditionalBillRequestV2(jsonDecode(raw));
      }
    } catch (_) {
      _recoveryBlocked = true;
      _error =
          'A saved Additional Bill request could not be recovered. New creation is blocked to prevent duplicate submission. Keep the saved data and contact support.';
    }
    if (mounted) setState(() => _restoring = false);
  }

  Future<void> _loadTargets() async {
    if (_targetsLoaded || _loadingTargets) return;
    setState(() {
      _loadingTargets = true;
      _targetError = null;
    });
    try {
      final buildings = await widget.gateway.loadAdditionalBillBuildings(
        widget.communityId,
      );
      final units = await widget.gateway.loadAdditionalBillUnits(
        widget.communityId,
      );
      if (!mounted) return;
      setState(() {
        _buildings = buildings;
        _units = units;
        _targetsLoaded = true;
      });
    } catch (_) {
      if (mounted) {
        setState(
          () => _targetError =
              'Buildings and eligible units could not be loaded.',
        );
      }
    } finally {
      if (mounted) setState(() => _loadingTargets = false);
    }
  }

  List<AdditionalBillUnitTargetV2> get _unitsInBuilding =>
      _units.where((unit) => unit.buildingId == _buildingId).toList();

  AdditionalBillUnitTargetV2? get _selectedUnit {
    for (final unit in _units) {
      if (unit.id == _flatId) return unit;
    }
    return null;
  }

  Future<void> _openUnitPicker() async {
    if (_busy || _buildingId.isEmpty) return;
    FocusManager.instance.primaryFocus?.unfocus();
    _unitSearchController.clear();
    _unitSearch = '';

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (sheetContext) {
        return StatefulBuilder(
          builder: (sheetContext, setSheetState) {
            final query = _unitSearch.trim().toLowerCase();
            final units = _unitsInBuilding.where((unit) {
              if (query.isEmpty) return true;
              return unit.label.toLowerCase().contains(query) ||
                  unit.residentName.toLowerCase().contains(query) ||
                  _buildingLabel(
                    unit.buildingId,
                  ).toLowerCase().contains(query) ||
                  unit.residentPhones.any(
                    (phone) => phone.toLowerCase().contains(query),
                  );
            }).toList();

            return GestureDetector(
              behavior: HitTestBehavior.translucent,
              onTap: () => FocusManager.instance.primaryFocus?.unfocus(),
              child: Padding(
                padding: EdgeInsets.only(
                  bottom: MediaQuery.viewInsetsOf(sheetContext).bottom,
                ),
                child: SizedBox(
                  height: MediaQuery.sizeOf(sheetContext).height * 0.68,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const SizedBox(height: 8),
                      Container(
                        width: 40,
                        height: 4,
                        decoration: BoxDecoration(
                          color: const Color(0xFFD1D5DB),
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                        child: Row(
                          children: [
                            const Expanded(
                              child: Text(
                                'Select Unit / Resident',
                                style: TextStyle(
                                  fontSize: 18,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                            IconButton(
                              tooltip: 'Close unit picker',
                              onPressed: () => Navigator.of(sheetContext).pop(),
                              icon: const Icon(Icons.close),
                            ),
                          ],
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                        child: TextField(
                          key: const ValueKey('additional-unit-picker-search'),
                          controller: _unitSearchController,
                          decoration: const InputDecoration(
                            labelText:
                                'Search building, unit, resident or phone',
                            prefixIcon: Icon(Icons.search),
                          ),
                          onChanged: (value) {
                            setSheetState(() {
                              _unitSearch = value;
                            });
                          },
                        ),
                      ),
                      Expanded(
                        child: units.isEmpty
                            ? const Center(
                                child: Text(
                                  'No occupied eligible units match.',
                                ),
                              )
                            : ListView.separated(
                                padding: const EdgeInsets.fromLTRB(
                                  16,
                                  4,
                                  16,
                                  16,
                                ),
                                itemCount: units.length,
                                separatorBuilder: (_, _) =>
                                    const Divider(height: 1),
                                itemBuilder: (context, index) {
                                  final unit = units[index];
                                  final selected = unit.id == _flatId;
                                  return ListTile(
                                    key: ValueKey(
                                      'additional-unit-option-${unit.id}',
                                    ),
                                    contentPadding: const EdgeInsets.symmetric(
                                      horizontal: 4,
                                    ),
                                    leading: Icon(
                                      selected
                                          ? Icons.radio_button_checked
                                          : Icons.radio_button_unchecked,
                                      color: selected
                                          ? const Color(0xFF0E4778)
                                          : const Color(0xFF9CA3AF),
                                    ),
                                    title: Text(unit.label),
                                    subtitle: Text(
                                      '${_buildingLabel(unit.buildingId)} — Resident: ${unit.residentName}',
                                    ),
                                    onTap: () {
                                      setState(() => _flatId = unit.id);
                                      Navigator.of(sheetContext).pop();
                                    },
                                  );
                                },
                              ),
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        );
      },
    );
    FocusManager.instance.primaryFocus?.unfocus();
  }

  String _buildingLabel(String id) =>
      _buildings
          .where((building) => building.id == id)
          .map((building) => building.label)
          .firstOrNull ??
      'Building name unavailable';

  void _addChargeLine() {
    if (_chargeLines.length >= _additionalBillMaxChargeLines) return;
    setState(() {
      _lineSequence++;
      _chargeLines.add(_AdditionalChargeDraft('line_$_lineSequence'));
    });
  }

  Map<String, dynamic> _buildRequest() {
    if (_flatId.isEmpty) {
      throw const FormatException('Select an occupied eligible unit.');
    }
    if (_billingPeriod == null) {
      throw const FormatException('Select a billing month.');
    }
    if (_dueDate == null) {
      throw const FormatException('Select a due date.');
    }
    final today = DateTime.now();
    final todayDate = DateTime(today.year, today.month, today.day);
    if (_dueDate!.isBefore(todayDate)) {
      throw const FormatException(
        'The due date cannot be before the current date.',
      );
    }

    final chargeLines = <Map<String, dynamic>>[];
    for (final line in _chargeLines) {
      const labels = {
        'maintenance': 'Maintenance',
        'water': 'Water',
        'parking': 'Parking',
        'service': 'Service',
        'electricity': 'Electricity',
        'security': 'Security',
        'other': 'Other',
      };
      final amount = parseAdditionalBillRupeesToMinorUnits(line.amount.text);
      if (amount == null) {
        throw const FormatException(
          'Enter a positive INR amount with up to two decimal places for each charge.',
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

    final payload = <String, dynamic>{
      'communityId': widget.communityId,
      'flatId': _flatId,
      'billingPeriod': _billingPeriod,
      'dueDate':
          '${_dueDate!.year}-${_dueDate!.month.toString().padLeft(2, '0')}-${_dueDate!.day.toString().padLeft(2, '0')}',
      'reason': _reasonController.text,
      'chargeLines': chargeLines,
      'idempotencyKey': createAdditionalBillIdempotencyKeyV2(),
    };
    return validateAdditionalBillRequestV2(payload);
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
      final saved = await preferences.setString(
        _storageKey,
        jsonEncode(payload),
      );
      if (!saved) {
        throw StateError('Additional Bill request persistence failed.');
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
    await _submitSaved(payload, alreadyBusy: true);
  }

  Future<void> _submitSaved(
    Map<String, dynamic> payload, {
    bool alreadyBusy = false,
  }) async {
    if (!alreadyBusy) {
      if (_busy || _submissionInFlight) return;
      _submissionInFlight = true;
      setState(() {
        _busy = true;
        _error = null;
      });
    }
    try {
      await widget.gateway.createAdditionalBillV2(payload);
      final preferences = await SharedPreferences.getInstance();
      final removed = await preferences.remove(_storageKey);
      if (!removed) {
        throw StateError('Additional Bill recovery marker remains.');
      }
      if (!mounted) return;
      setState(() {
        _savedAttempt = null;
        _created = true;
      });
      widget.onCreated();
      if (mounted) Navigator.of(context).pop();
    } catch (_) {
      if (mounted) {
        setState(
          () => _error =
              'The result is unresolved. Retry the exact saved request; do not edit or reuse it as a new request.',
        );
      }
    } finally {
      _submissionInFlight = false;
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _chargeLineEditor(_AdditionalChargeDraft line, int index) {
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          children: [
            Row(
              children: [
                Expanded(
                  child: DropdownButtonFormField<String>(
                    key: ValueKey('additional-charge-code-${line.id}'),
                    initialValue: line.code,
                    decoration: const InputDecoration(labelText: 'Charge type'),
                    items: const [
                      DropdownMenuItem(
                        value: 'maintenance',
                        child: Text('Maintenance'),
                      ),
                      DropdownMenuItem(value: 'water', child: Text('Water')),
                      DropdownMenuItem(
                        value: 'parking',
                        child: Text('Parking'),
                      ),
                      DropdownMenuItem(
                        value: 'service',
                        child: Text('Service'),
                      ),
                      DropdownMenuItem(
                        value: 'electricity',
                        child: Text('Electricity'),
                      ),
                      DropdownMenuItem(
                        value: 'security',
                        child: Text('Security'),
                      ),
                      DropdownMenuItem(value: 'other', child: Text('Other')),
                      DropdownMenuItem(value: 'custom', child: Text('Custom')),
                    ],
                    onChanged: _busy
                        ? null
                        : (value) {
                            if (value == null) return;
                            setState(() => line.code = value);
                          },
                  ),
                ),
                if (_chargeLines.length > 1)
                  IconButton(
                    tooltip: 'Remove charge line',
                    onPressed: _busy
                        ? null
                        : () {
                            setState(
                              () => _chargeLines.removeAt(index).dispose(),
                            );
                          },
                    icon: const Icon(Icons.delete_outline),
                  ),
              ],
            ),
            if (line.code == 'custom')
              TextFormField(
                controller: line.label,
                key: ValueKey('additional-charge-label-${line.id}'),
                maxLength: 80,
                decoration: const InputDecoration(
                  labelText: 'Custom charge label',
                ),
                validator: (value) => value == null || value.trim().isEmpty
                    ? 'Enter a charge label.'
                    : null,
              ),
            TextFormField(
              controller: line.amount,
              key: ValueKey('additional-charge-amount-${line.id}'),
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              onChanged: _busy ? null : (_) => setState(() {}),
              inputFormatters: [
                FilteringTextInputFormatter.allow(RegExp(r'[0-9.]')),
              ],
              decoration: const InputDecoration(
                labelText: 'Amount (INR)',
                prefixText: '₹ ',
              ),
              validator: (value) =>
                  parseAdditionalBillRupeesToMinorUnits(value ?? '') == null
                  ? 'Enter a positive amount with up to two decimals.'
                  : null,
            ),
          ],
        ),
      ),
    );
  }

  int get _totalMinor {
    var total = 0;
    for (final line in _chargeLines) {
      total += parseAdditionalBillRupeesToMinorUnits(line.amount.text) ?? 0;
    }
    return total;
  }

  String get _formattedTotal => formatInrMinorUnits(_totalMinor);

  Future<void> _pickDueDate() async {
    if (_busy) return;
    FocusScope.of(context).unfocus();
    final now = DateTime.now();
    final selected = await showDatePicker(
      context: context,
      initialDate: _dueDate != null && !_dueDate!.isBefore(now)
          ? _dueDate!
          : now,
      firstDate: now,
      lastDate: DateTime(now.year + 10),
    );
    if (selected != null && mounted) {
      setState(() => _dueDate = selected);
    }
  }

  @override
  Widget build(BuildContext context) {
    final title = _created
        ? 'Additional Bill Created'
        : 'Create Additional Bill';
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onTap: () => FocusManager.instance.primaryFocus?.unfocus(),
      child: AlertDialog(
        title: Text(title),
        insetPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 24),
        contentPadding: const EdgeInsets.fromLTRB(20, 8, 20, 8),
        content: SizedBox(
          width: 560,
          child: _restoring
              ? const SizedBox(
                  height: 120,
                  child: Center(child: CircularProgressIndicator()),
                )
              : SingleChildScrollView(
                  keyboardDismissBehavior:
                      ScrollViewKeyboardDismissBehavior.onDrag,
                  child: _created
                      ? const Padding(
                          padding: EdgeInsets.symmetric(vertical: 16),
                          child: Text('Additional Bill created successfully.'),
                        )
                      : _recoveryBlocked
                      ? Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text(
                              'Saved Additional Bill request recovery is blocked.',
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
                      : _savedAttempt != null
                      ? Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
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
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text('Community: ${widget.communityId}'),
                              const SizedBox(height: 12),
                              if (_targetError != null)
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
                                      onPressed: _busy ? null : _loadTargets,
                                      child: const Text('Retry loading units'),
                                    ),
                                  ],
                                )
                              else if (_loadingTargets)
                                const LinearProgressIndicator()
                              else ...[
                                DropdownButtonFormField<String>(
                                  key: ValueKey(
                                    'additional-building-$_buildingId',
                                  ),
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
                                          FocusManager.instance.primaryFocus
                                              ?.unfocus();
                                          _unitSearchController.clear();
                                        }),
                                ),
                                if (_buildingId.isNotEmpty) ...[
                                  const SizedBox(height: 8),
                                  InkWell(
                                    key: const ValueKey(
                                      'additional-unit-picker',
                                    ),
                                    onTap: _busy ? null : _openUnitPicker,
                                    child: InputDecorator(
                                      decoration: const InputDecoration(
                                        labelText: 'Select Unit / Resident',
                                        suffixIcon: Icon(
                                          Icons.keyboard_arrow_down,
                                        ),
                                      ),
                                      child: _selectedUnit == null
                                          ? const Text('Select a unit')
                                          : Text(
                                              '${_selectedUnit!.label} — ${_selectedUnit!.residentName}',
                                            ),
                                    ),
                                  ),
                                ],
                              ],
                              DropdownButtonFormField<String>(
                                key: const ValueKey('additional-billing-month'),
                                initialValue: _billingPeriod,
                                decoration: const InputDecoration(
                                  labelText: 'Billing month',
                                ),
                                items: _months
                                    .map(
                                      (period) => DropdownMenuItem(
                                        value: period,
                                        child: Text(
                                          DateFormat('MMMM yyyy').format(
                                            DateTime.parse('$period-01'),
                                          ),
                                        ),
                                      ),
                                    )
                                    .toList(),
                                onChanged: _busy
                                    ? null
                                    : (value) => setState(
                                        () => _billingPeriod = value,
                                      ),
                                validator: (value) => value == null
                                    ? 'Select a billing month.'
                                    : null,
                              ),
                              const SizedBox(height: 8),
                              OutlinedButton.icon(
                                key: const ValueKey('additional-due-date'),
                                onPressed: _busy ? null : _pickDueDate,
                                icon: const Icon(Icons.calendar_today_outlined),
                                label: Text(
                                  _dueDate == null
                                      ? 'Select due date'
                                      : 'Due date: ${DateFormat('yyyy-MM-dd').format(_dueDate!)}',
                                ),
                              ),
                              if (_dueDate != null &&
                                  _dueDate!.isBefore(
                                    DateTime(
                                      DateTime.now().year,
                                      DateTime.now().month,
                                      DateTime.now().day,
                                    ),
                                  ))
                                const Padding(
                                  padding: EdgeInsets.only(top: 4),
                                  child: Text(
                                    'The due date cannot be before today.',
                                    style: TextStyle(color: Colors.red),
                                  ),
                                ),
                              TextFormField(
                                controller: _reasonController,
                                key: const ValueKey('additional-bill-reason'),
                                maxLength: 500,
                                maxLines: 3,
                                decoration: const InputDecoration(
                                  labelText: 'Additional Bill reason',
                                ),
                                validator: (value) =>
                                    value == null || value.trim().isEmpty
                                    ? 'Enter a reason.'
                                    : value.trim().length > 500
                                    ? 'Reason must be 500 characters or fewer.'
                                    : null,
                              ),
                              const SizedBox(height: 12),
                              const Text(
                                'Charge lines',
                                style: TextStyle(fontWeight: FontWeight.w600),
                              ),
                              for (
                                var index = 0;
                                index < _chargeLines.length;
                                index++
                              )
                                _chargeLineEditor(_chargeLines[index], index),
                              if (_chargeLines.length <
                                  _additionalBillMaxChargeLines)
                                TextButton.icon(
                                  onPressed: _busy ? null : _addChargeLine,
                                  icon: const Icon(Icons.add),
                                  label: const Text('Add charge line'),
                                ),
                              Card(
                                color: const Color(0xFFF9FAFB),
                                child: Padding(
                                  padding: const EdgeInsets.all(12),
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      const Text(
                                        'Review summary',
                                        style: TextStyle(
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                      for (final line in _chargeLines)
                                        Builder(
                                          builder: (_) {
                                            const labels = {
                                              'maintenance': 'Maintenance',
                                              'water': 'Water',
                                              'parking': 'Parking',
                                              'service': 'Service',
                                              'electricity': 'Electricity',
                                              'security': 'Security',
                                              'other': 'Other',
                                            };
                                            final amount =
                                                parseAdditionalBillRupeesToMinorUnits(
                                                  line.amount.text,
                                                );
                                            final label = line.code == 'custom'
                                                ? line.label.text
                                                      .replaceAll(
                                                        RegExp(r'\s+'),
                                                        ' ',
                                                      )
                                                      .trim()
                                                : labels[line.code]!;
                                            if (amount == null ||
                                                label.isEmpty) {
                                              return const SizedBox.shrink();
                                            }
                                            return Padding(
                                              padding: const EdgeInsets.only(
                                                top: 6,
                                              ),
                                              child: Text(
                                                '$label: ${formatInrMinorUnits(amount)}',
                                              ),
                                            );
                                          },
                                        ),
                                      const SizedBox(height: 8),
                                      Text(
                                        'Total: $_formattedTotal',
                                        style: const TextStyle(
                                          fontWeight: FontWeight.w700,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                              if (_error != null)
                                Padding(
                                  padding: const EdgeInsets.only(top: 8),
                                  child: Text(
                                    _error!,
                                    style: TextStyle(
                                      color: Theme.of(
                                        context,
                                      ).colorScheme.error,
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                ),
        ),
        actions: [
          TextButton(
            onPressed: _busy ? null : () => Navigator.of(context).pop(),
            child: Text(_created ? 'Done' : 'Cancel'),
          ),
          if (!_created && !_restoring && !_recoveryBlocked)
            FilledButton.icon(
              onPressed: _busy
                  ? null
                  : _savedAttempt == null
                  ? _submitNew
                  : () => _submitSaved(_savedAttempt!),
              icon: _busy
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.add),
              label: Text(
                _busy
                    ? 'Creating…'
                    : _savedAttempt == null
                    ? 'Create Additional Bill'
                    : 'Retry Saved Request',
              ),
            ),
        ],
      ),
    );
  }
}
