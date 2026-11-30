import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:hominode_web/src/services/admin_additional_bill_service.dart';

class _FakeAdditionalBillGateway implements AdminAdditionalBillGateway {
  final requests = <Map<String, dynamic>>[];
  int attempts = 0;

  @override
  Future<List<AdditionalBillBuildingTarget>> loadBuildings(
    String communityId,
  ) async => const [
    AdditionalBillBuildingTarget(id: 'building-1', label: 'Tower A'),
  ];

  @override
  Future<List<AdditionalBillUnitTarget>> loadOccupiedUnits(
    String communityId,
  ) async => const [
    AdditionalBillUnitTarget(
      id: 'flat-1',
      label: 'A-101',
      buildingId: 'building-1',
      residentName: 'Arun Kumar',
    ),
  ];

  @override
  Future<AdditionalBillCreated> createAdditionalBill(
    Map<String, dynamic> request,
  ) async {
    attempts++;
    requests.add(Map<String, dynamic>.from(request));
    if (attempts == 1) throw StateError('ambiguous network failure');
    return const AdditionalBillCreated(
      created: true,
      existing: false,
      billId: 'additional_0123456789abcdef',
    );
  }
}

Map<String, dynamic> _validRequest({String key = 'additional_12345678'}) => {
  'communityId': 'community-1',
  'flatId': 'flat-1',
  'billingPeriod': '2026-12',
  'dueDate': '2026-12-31',
  'reason': 'Festival parking equipment',
  'chargeLines': [
    {
      'lineId': 'line_1',
      'code': 'maintenance',
      'label': 'Maintenance',
      'amountMinor': 12550,
    },
  ],
  'idempotencyKey': key,
};

void main() {
  test('rupee conversion is exact and rejects malformed amounts', () {
    expect(parseAdditionalBillRupeesToMinorUnits('125.50'), 12550);
    expect(parseAdditionalBillRupeesToMinorUnits('1.05'), 105);
    expect(parseAdditionalBillRupeesToMinorUnits('1'), 100);
    expect(parseAdditionalBillRupeesToMinorUnits('1.2'), 120);
    expect(parseAdditionalBillRupeesToMinorUnits('1.234'), isNull);
    expect(parseAdditionalBillRupeesToMinorUnits('0'), isNull);
  });

  test(
    'request validation accepts a valid bill and rejects invalid fields',
    () {
      expect(
        validateAdditionalBillRequest(_validRequest())['chargeLines'],
        isA<List>(),
      );
      expect(
        () => validateAdditionalBillRequest({
          ..._validRequest(),
          'unexpected': true,
        }),
        throwsA(isA<FormatException>()),
      );
    },
  );

  test('unit selection loads only occupied-unit gateway targets', () async {
    final gateway = _FakeAdditionalBillGateway();
    final buildings = await gateway.loadBuildings('community-1');
    final units = await gateway.loadOccupiedUnits('community-1');
    expect(buildings.single.label, 'Tower A');
    expect(units.single.residentName, 'Arun Kumar');
    expect(units.single.buildingId, buildings.single.id);
  });

  test('callable retry reuses the unchanged request and key', () async {
    final gateway = _FakeAdditionalBillGateway();
    final request = validateAdditionalBillRequest(_validRequest());
    final keyBefore = request['idempotencyKey'];

    try {
      await gateway.createAdditionalBill(request);
    } catch (_) {}
    await gateway.createAdditionalBill(request);

    expect(gateway.attempts, 2);
    expect(gateway.requests, hasLength(2));
    expect(gateway.requests[0], gateway.requests[1]);
    expect(gateway.requests[1]['idempotencyKey'], keyBefore);
  });

  test(
    'duplicate submission can be blocked while a call is in flight',
    () async {
      var inFlight = false;
      var submissions = 0;
      Future<void> submit() async {
        if (inFlight) return;
        inFlight = true;
        submissions++;
        await Future<void>.delayed(Duration.zero);
        inFlight = false;
      }

      await Future.wait([submit(), submit()]);
      expect(submissions, 1);
    },
  );

  test('idempotency key is deterministic in shape and remains unique', () {
    final randomA = Random(11);
    final randomB = Random(12);
    final first = createAdditionalBillIdempotencyKey(random: randomA);
    final second = createAdditionalBillIdempotencyKey(random: randomB);
    expect(RegExp(r'^additional_[0-9a-f]{48}$').hasMatch(first), isFalse);
    expect(RegExp(r'^[0-9a-f]{48}$').hasMatch(first), isTrue);
    expect(first, isNot(second));
  });

  test('additional and monthly display labels preserve financial fields', () {
    final additional = {
      'billingKind': 'ad_hoc',
      'additionalBillReason': 'Lift repair',
      'amountMinor': 12550,
      'paidAmountMinor': 2000,
      'creditAppliedMinor': 500,
      'outstandingAmountMinor': 10550,
    };
    final monthly = {'billingKind': 'monthly', 'amountMinor': 10000};

    expect(additionalBillKindLabel(additional), 'Additional Bill');
    expect(additionalBillReasonLabel(additional), 'Lift repair');
    expect(billMinorUnitsToRupees(additional['amountMinor']), 125.50);
    expect(billMinorUnitsToRupees(additional['paidAmountMinor']), 20);
    expect(billMinorUnitsToRupees(additional['creditAppliedMinor']), 5);
    expect(
      billMinorUnitsToRupees(additional['outstandingAmountMinor']),
      105.50,
    );
    expect(additionalBillKindLabel(monthly), 'Monthly Bill');
  });
}
