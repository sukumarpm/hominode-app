import 'dart:convert';
import 'dart:math';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';

import '../session/web_session.dart';

class AdditionalBillBuildingTarget {
  const AdditionalBillBuildingTarget({
    required this.id,
    required this.label,
  });

  final String id;
  final String label;
}

class AdditionalBillUnitTarget {
  const AdditionalBillUnitTarget({
    required this.id,
    required this.label,
    required this.buildingId,
    required this.residentName,
  });

  final String id;
  final String label;
  final String buildingId;
  final String residentName;
}

class AdditionalBillCreated {
  const AdditionalBillCreated({
    required this.created,
    required this.existing,
    required this.billId,
  });

  final bool created;
  final bool existing;
  final String billId;
}

const int additionalBillSafeMinorUnitMax = 9007199254740991;

bool isAdditionalBillRecord(Map<String, dynamic> data) =>
    data['billingKind']?.toString().trim().toLowerCase() == 'ad_hoc';

String additionalBillKindLabel(Map<String, dynamic> data) =>
    isAdditionalBillRecord(data) ? 'Additional Bill' : 'Monthly Bill';

String additionalBillReasonLabel(Map<String, dynamic> data) =>
    isAdditionalBillRecord(data)
        ? (data['additionalBillReason']?.toString().trim() ?? '')
        : '';

double billMinorUnitsToRupees(Object? value) =>
    value is num ? value.toDouble() / 100 : 0;

int? parseAdditionalBillRupeesToMinorUnits(String input) {
  final match = RegExp(r'^(\d+)(?:\.(\d{1,2}))?$').firstMatch(input.trim());
  if (match == null) return null;
  final rupees = int.tryParse(match.group(1)!);
  if (rupees == null || rupees > 100000000) return null;
  final paise = int.tryParse(
    (match.group(2) ?? '').padRight(2, '0'),
  ) ?? 0;
  final minorUnits = rupees * 100 + paise;
  return minorUnits > 0 && minorUnits <= 10000000000
      ? minorUnits
      : null;
}

String createAdditionalBillIdempotencyKey({Random? random}) {
  final source = random ?? Random.secure();
  final bytes = List<int>.generate(24, (_) => source.nextInt(256));
  return bytes
      .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
      .join();
}

String additionalBillAttemptStorageKey({
  required String adminUid,
  required String communityId,
}) {
  final encoded = base64UrlEncode(
    utf8.encode(jsonEncode([adminUid, communityId])),
  ).replaceAll('=', '');
  return 'admin_additional_bill_v2_unresolved:$encoded';
}

Map<String, dynamic> validateAdditionalBillRequest(Object? raw) {
  if (raw is! Map) {
    throw const FormatException('Invalid additional bill request.');
  }
  final request = Map<String, dynamic>.from(raw);
  const allowed = {
    'communityId',
    'flatId',
    'billingPeriod',
    'dueDate',
    'chargeLines',
    'reason',
    'idempotencyKey',
  };
  if (request.keys.any((key) => !allowed.contains(key))) {
    throw const FormatException('Invalid additional bill request fields.');
  }

  bool validId(Object? value) =>
      value is String &&
      value.isNotEmpty &&
      value == value.trim() &&
      utf8.encode(value).length <= 128 &&
      !value.contains('/') &&
      value != '.' &&
      value != '..' &&
      !RegExp(r'^__.*__$').hasMatch(value);

  final communityId = request['communityId'];
  final flatId = request['flatId'];
  final idempotencyKey = request['idempotencyKey'];
  if (!validId(communityId) ||
      !validId(flatId) ||
      idempotencyKey is! String ||
      !RegExp(r'^[A-Za-z0-9_-]{8,128}$').hasMatch(idempotencyKey)) {
    throw const FormatException(
      'Additional bill community, unit, or request identifier is invalid.',
    );
  }

  final billingPeriod = request['billingPeriod'];
  if (billingPeriod is! String ||
      !RegExp(r'^(20\d{2}|2100)-(0[1-9]|1[0-2])$').hasMatch(billingPeriod)) {
    throw const FormatException('Select a valid billing month.');
  }

  final dueDate = request['dueDate'];
  if (dueDate is! String) {
    throw const FormatException('Enter a valid due date.');
  }
  final match = RegExp(r'^(\d{4})-(\d{2})-(\d{2})$').firstMatch(dueDate);
  if (match == null) {
    throw const FormatException('Enter a valid due date.');
  }
  final year = int.parse(match.group(1)!);
  final month = int.parse(match.group(2)!);
  final day = int.parse(match.group(3)!);
  final parsed = DateTime.utc(year, month, day);
  if (parsed.year != year || parsed.month != month || parsed.day != day) {
    throw const FormatException('Enter a valid due date.');
  }

  final reason = request['reason'];
  if (reason is! String ||
      reason.trim().isEmpty ||
      reason.trim().length > 500) {
    throw const FormatException(
      'An additional bill reason (1-500 characters) is required.',
    );
  }

  final rawLines = request['chargeLines'];
  if (rawLines is! List || rawLines.isEmpty || rawLines.length > 20) {
    throw const FormatException('Provide 1 to 20 charge lines.');
  }

  const standardLabels = {
    'maintenance': 'Maintenance',
    'water': 'Water',
    'parking': 'Parking',
    'service': 'Service',
    'electricity': 'Electricity',
    'security': 'Security',
    'other': 'Other',
  };
  final lineIds = <String>{};
  final labels = <String>{};
  final canonicalLines = <Map<String, dynamic>>[];
  var totalMinor = 0;

  for (final rawLine in rawLines) {
    if (rawLine is! Map) {
      throw const FormatException('A charge line is invalid.');
    }
    final line = Map<String, dynamic>.from(rawLine);
    if (line.keys.any(
      (key) => !const {'lineId', 'code', 'label', 'amountMinor'}
          .contains(key),
    )) {
      throw const FormatException('A charge line is invalid.');
    }

    final lineId = line['lineId'];
    if (!validId(lineId) || !lineIds.add(lineId as String)) {
      throw const FormatException('Each charge needs a unique stable lineId.');
    }

    final code = line['code'];
    final rawLabel = line['label'];
    String? canonicalLabel;
    if (code is String && code != 'custom') {
      canonicalLabel = standardLabels[code];
      if (canonicalLabel == null ||
          (rawLabel != null &&
              (rawLabel is! String ||
                  rawLabel.trim().toLowerCase() !=
                      canonicalLabel.toLowerCase()))) {
        throw const FormatException(
          'Standard charge labels must match their code.',
        );
      }
    } else if (code == 'custom') {
      if (rawLabel is! String) {
        throw const FormatException(
          'Custom charge labels must contain 1 to 80 characters.',
        );
      }
      canonicalLabel = rawLabel.replaceAll(RegExp(r'\s+'), ' ').trim();
      if (canonicalLabel.isEmpty ||
          canonicalLabel.length > 80 ||
          standardLabels.values.any(
            (label) => label.toLowerCase() == canonicalLabel!.toLowerCase(),
          )) {
        throw const FormatException(
          'Custom charge labels must contain 1 to 80 characters.',
        );
      }
    } else {
      throw const FormatException('Invalid charge code.');
    }

    final comparison = canonicalLabel.toLowerCase();
    if (!labels.add(comparison)) {
      throw const FormatException('Duplicate charge labels are not allowed.');
    }

    final amountMinor = line['amountMinor'];
    if (amountMinor is! int ||
        amountMinor < 0 ||
        amountMinor > additionalBillSafeMinorUnitMax) {
      throw const FormatException(
        'Charge amounts must be nonnegative safe integers in paise.',
      );
    }
    totalMinor += amountMinor;
    if (totalMinor > additionalBillSafeMinorUnitMax) {
      throw const FormatException('The total charge amount is too large.');
    }
    canonicalLines.add({
      'lineId': lineId,
      'code': code,
      'label': canonicalLabel,
      'amountMinor': amountMinor,
    });
  }

  canonicalLines.sort(
    (a, b) => (a['lineId'] as String).compareTo(b['lineId'] as String),
  );
  if (totalMinor <= 0 || totalMinor > 10000000000) {
    throw const FormatException(
      'Additional bill amount must be greater than zero and within the allowed range.',
    );
  }

  return {
    'communityId': communityId as String,
    'flatId': flatId as String,
    'billingPeriod': billingPeriod,
    'dueDate': dueDate,
    'reason': reason.toString().trim(),
    'chargeLines': canonicalLines,
    'idempotencyKey': idempotencyKey,
  };
}

abstract interface class AdminAdditionalBillGateway {
  Future<List<AdditionalBillBuildingTarget>> loadBuildings(
    String communityId,
  );

  Future<List<AdditionalBillUnitTarget>> loadOccupiedUnits(
    String communityId,
  );

  Future<AdditionalBillCreated> createAdditionalBill(
    Map<String, dynamic> request,
  );
}

class AdminAdditionalBillService implements AdminAdditionalBillGateway {
  AdminAdditionalBillService({
    FirebaseFirestore? firestore,
    FirebaseFunctions? functions,
  }) : _firestore = firestore ?? FirebaseFirestore.instance,
       _functions =
           functions ??
           FirebaseFunctions.instanceFor(region: 'asia-southeast1');

  final FirebaseFirestore _firestore;
  final FirebaseFunctions _functions;

  String _requireCommunity(WebSession session) {
    final communityId = session.activeTenant?.communityId.trim() ?? '';
    if (session.role != WebRole.admin ||
        session.uid.trim().isEmpty ||
        communityId.isEmpty) {
      throw StateError('An authenticated administrator is required.');
    }
    return communityId;
  }

  @override
  Future<List<AdditionalBillBuildingTarget>> loadBuildings(
    String communityId,
  ) async {
    final snapshot = await _firestore
        .collection('buildings')
        .where('communityId', isEqualTo: communityId)
        .get();
    final buildings = snapshot.docs.map((doc) {
      final data = doc.data();
      final label = data['buildingName'] ?? data['name'] ?? doc.id;
      return AdditionalBillBuildingTarget(
        id: doc.id,
        label: label is String && label.trim().isNotEmpty
            ? label.trim()
            : doc.id,
      );
    }).toList()
      ..sort(
        (a, b) => a.label.toLowerCase().compareTo(b.label.toLowerCase()),
      );
    return buildings;
  }

  @override
  Future<List<AdditionalBillUnitTarget>> loadOccupiedUnits(
    String communityId,
  ) async {
    final flatSnapshot = await _firestore
        .collection('flats')
        .where('communityId', isEqualTo: communityId)
        .get();
    final usersSnapshot = await _firestore
        .collection('users')
        .where('communityId', isEqualTo: communityId)
        .where('role', isEqualTo: 'resident')
        .get();

    final residentsByFlat = <String, Map<String, dynamic>>{};
    for (final doc in usersSnapshot.docs) {
      final resident = Map<String, dynamic>.from(doc.data());
      if (resident['isActive'] != true ||
          resident['approvalStatus'] != 'approved') {
        continue;
      }
      final status = resident['status'];
      if (status != null && status != 'active') continue;
      final flatId = resident['flatId'];
      if (flatId is String && flatId.isNotEmpty) {
        residentsByFlat.putIfAbsent(flatId, () => {
          ...resident,
          'uid': resident['uid'] is String &&
                  (resident['uid'] as String).trim().isNotEmpty
              ? (resident['uid'] as String).trim()
              : doc.id,
        });
      }
    }

    String? canonicalResidentId(Map<String, dynamic> flat) {
      String? clean(Object? value) =>
          value is String && value.trim().isNotEmpty ? value.trim() : null;
      final residentUserId = clean(flat['residentUserId']);
      final residentUid = clean(flat['residentUid']);
      final residentIds = flat['residentIds'];
      if (residentUserId != null) return residentUserId;
      if (residentUid != null) return residentUid;
      if (residentIds is List) {
        final ids = residentIds
            .whereType<String>()
            .map((id) => id.trim())
            .where((id) => id.isNotEmpty)
            .toSet()
            .toList();
        if (ids.length == 1) return ids.single;
      }
      return null;
    }

    final units = <AdditionalBillUnitTarget>[];
    for (final doc in flatSnapshot.docs) {
      final flat = doc.data();
      if (flat['communityId'] != communityId ||
          flat['status']?.toString().toLowerCase() != 'occupied') {
        continue;
      }
      final buildingId = flat['buildingId'];
      if (buildingId is! String || buildingId.isEmpty) continue;
      final residentId = canonicalResidentId(flat);
      final resident = residentId == null ? null : residentsByFlat[doc.id];
      if (residentId == null ||
          resident == null ||
          resident['uid'] != residentId ||
          resident['flatId'] != doc.id ||
          resident['buildingId'] != buildingId) {
        continue;
      }
      final labelRaw = flat['flatLabel'] ??
          flat['unitLabel'] ??
          flat['unitNumber'] ??
          flat['flatNumber'] ??
          doc.id;
      final nameRaw = resident['name'] ?? resident['fullName'];
      units.add(
        AdditionalBillUnitTarget(
          id: doc.id,
          label: labelRaw is String && labelRaw.trim().isNotEmpty
              ? labelRaw.trim()
              : doc.id,
          buildingId: buildingId,
          residentName: nameRaw is String && nameRaw.trim().isNotEmpty
              ? nameRaw.trim()
              : 'Resident name unavailable',
        ),
      );
    }
    units.sort(
      (a, b) => a.label.toLowerCase().compareTo(b.label.toLowerCase()),
    );
    return units;
  }

  Future<AdditionalBillCreated> createForSession(
    WebSession session,
    Map<String, dynamic> request,
  ) async {
    final communityId = _requireCommunity(session);
    final payload = validateAdditionalBillRequest(request);
    if (payload['communityId'] != communityId) {
      throw StateError(
        'Additional bill community does not match the selected community.',
      );
    }
    final response = await _functions
        .httpsCallable('createAdditionalBill')
        .call(payload);
    if (response.data is! Map) {
      throw const FormatException(
        'Additional bill response could not be validated.',
      );
    }
    final result = Map<String, dynamic>.from(response.data as Map);
    final created = result['created'];
    final existing = result['existing'];
    final billId = result['billId'];
    if (result['success'] != true ||
        created is! bool ||
        existing is! bool ||
        created == existing ||
        billId is! String ||
        !RegExp(r'^additional_[0-9a-f]{64}$').hasMatch(billId)) {
      throw const FormatException(
        'Additional bill response could not be validated.',
      );
    }
    return AdditionalBillCreated(
      created: created,
      existing: existing,
      billId: billId,
    );
  }

  @override
  Future<AdditionalBillCreated> createAdditionalBill(
    Map<String, dynamic> request,
  ) async {
    final payload = validateAdditionalBillRequest(request);
    final response = await _functions
        .httpsCallable('createAdditionalBill')
        .call(payload);
    if (response.data is! Map) {
      throw const FormatException(
        'Additional bill response could not be validated.',
      );
    }
    final result = Map<String, dynamic>.from(response.data as Map);
    final created = result['created'];
    final existing = result['existing'];
    final billId = result['billId'];
    if (result['success'] != true ||
        created is! bool ||
        existing is! bool ||
        created == existing ||
        billId is! String ||
        !RegExp(r'^additional_[0-9a-f]{64}$').hasMatch(billId)) {
      throw const FormatException(
        'Additional bill response could not be validated.',
      );
    }
    return AdditionalBillCreated(
      created: created,
      existing: existing,
      billId: billId,
    );
  }
}
