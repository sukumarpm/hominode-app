import 'dart:async';
import 'dart:convert';

import 'package:admin_app/services/billing_service.dart';
import 'package:admin_app/widgets/create_additional_bill_modal.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeAdditionalBillGateway implements AdditionalBillV2Gateway {
  final requests = <Map<String, dynamic>>[];
  Future<AdditionalBillCreatedV2> Function(Map<String, dynamic>)? onCreate;

  @override
  Future<List<AdditionalBillBuildingTargetV2>> loadAdditionalBillBuildings(
    String communityId,
  ) async => const [
    AdditionalBillBuildingTargetV2(id: 'building-1', label: 'Tower A'),
  ];

  @override
  Future<List<AdditionalBillUnitTargetV2>> loadAdditionalBillUnits(
    String communityId,
  ) async => const [
    AdditionalBillUnitTargetV2(
      id: 'flat-1',
      buildingId: 'building-1',
      label: 'A-101',
      residentName: 'Arun Kumar',
    ),
  ];

  @override
  Future<AdditionalBillCreatedV2> createAdditionalBillV2(
    Map<String, dynamic> request,
  ) {
    requests.add(Map<String, dynamic>.from(request));
    return onCreate?.call(request) ??
        Future.value(
          const AdditionalBillCreatedV2(
            created: true,
            existing: false,
            billId:
                'additional_${''}aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa'
                'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
          ),
        );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('parses INR exactly and rejects invalid or over-limit amounts', () {
    expect(parseAdditionalBillRupeesToMinorUnits('1500'), 150000);
    expect(parseAdditionalBillRupeesToMinorUnits('1500.5'), 150050);
    expect(parseAdditionalBillRupeesToMinorUnits('0.01'), 1);
    for (final value in ['0', '-2', '1.001', '1,000', 'text', '100000000.01']) {
      expect(
        parseAdditionalBillRupeesToMinorUnits(value),
        isNull,
        reason: value,
      );
    }
  });

  testWidgets('selects a building, searches and selects an occupied unit', (
    tester,
  ) async {
    final gateway = _FakeAdditionalBillGateway();
    await _pumpDialog(tester, gateway);

    await tester.tap(find.byKey(const ValueKey('additional-building-')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Tower A').last);
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byKey(const ValueKey('additional-unit-search')),
      'Arun',
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('additional-unit-flat-1')));
    await tester.pumpAndSettle();

    expect(find.text('A-101'), findsOneWidget);
    expect(find.text('Resident: Arun Kumar'), findsOneWidget);
  });

  testWidgets('validates required fields and invalid charge amounts', (
    tester,
  ) async {
    final gateway = _FakeAdditionalBillGateway();
    await _pumpDialog(tester, gateway);

    await tester.tap(
      find.widgetWithText(FilledButton, 'Create Additional Bill'),
    );
    await tester.pumpAndSettle();
    expect(find.text('Select a building.'), findsOneWidget);

    await tester.enterText(
      find.byKey(const ValueKey('additional-charge-amount-line_1')),
      '1.001',
    );
    await tester.tap(
      find.widgetWithText(FilledButton, 'Create Additional Bill'),
    );
    await tester.pumpAndSettle();
    expect(
      find.text('Enter a positive amount with up to two decimals.'),
      findsOneWidget,
    );
  });

  testWidgets('supports multiple charge lines and review summary', (
    tester,
  ) async {
    final gateway = _FakeAdditionalBillGateway();
    await _pumpDialog(tester, gateway);

    await tester.enterText(
      find.byKey(const ValueKey('additional-charge-amount-line_1')),
      '1500.50',
    );
    await tester.ensureVisible(find.text('Add charge line'));
    await tester.tap(find.text('Add charge line'));
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byKey(const ValueKey('additional-charge-amount-line_2')),
      '499.50',
    );
    await tester.pumpAndSettle();

    expect(find.text('Total: ₹2,000.00'), findsOneWidget);
  });

  testWidgets('due-date validation and picker support', (tester) async {
    final gateway = _FakeAdditionalBillGateway();
    await _pumpDialog(tester, gateway);

    await tester.tap(find.byKey(const ValueKey('additional-due-date')));
    await tester.pumpAndSettle();
    expect(find.byType(DatePickerDialog), findsOneWidget);
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Due date:'), findsOneWidget);
  });

  testWidgets('blocks duplicate submissions while processing', (tester) async {
    final gateway = _FakeAdditionalBillGateway();
    final response = Completer<AdditionalBillCreatedV2>();
    gateway.onCreate = (_) => response.future;
    await _pumpDialog(tester, gateway);
    await _fillMinimumValidForm(tester);

    await tester.tap(
      find.widgetWithText(FilledButton, 'Create Additional Bill'),
    );
    await tester.pump();
    await tester.tap(find.text('Creating…'));
    await tester.pump();

    expect(gateway.requests, hasLength(1));
    response.complete(
      AdditionalBillCreatedV2(
        created: true,
        existing: false,
        billId: 'additional_${List.filled(64, 'e').join()}',
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
  });

  testWidgets('ambiguous failure retries the exact payload and key', (
    tester,
  ) async {
    final gateway = _FakeAdditionalBillGateway();
    var attempts = 0;
    gateway.onCreate = (_) async {
      attempts++;
      if (attempts == 1) throw StateError('ambiguous');
      return AdditionalBillCreatedV2(
        created: false,
        existing: true,
        billId: 'additional_${List.filled(64, 'f').join()}',
      );
    };
    await _pumpDialog(tester, gateway);
    await _fillMinimumValidForm(tester);

    await tester.tap(
      find.widgetWithText(FilledButton, 'Create Additional Bill'),
    );
    await tester.pumpAndSettle();
    expect(find.text('Retry Saved Request'), findsOneWidget);
    final first = Map<String, dynamic>.from(gateway.requests.single);

    await tester.tap(find.text('Retry Saved Request'));
    await tester.pumpAndSettle();
    expect(gateway.requests, hasLength(2));
    expect(gateway.requests.last, first);
    expect(gateway.requests.last['idempotencyKey'], first['idempotencyKey']);
  });

  testWidgets('unresolved request blocks a new submission', (tester) async {
    SharedPreferences.setMockInitialValues({
      additionalBillAttemptStorageKeyV2('admin-1', 'community-1'): jsonEncode({
        'communityId': 'community-1',
        'flatId': 'flat-1',
        'billingPeriod': '2030-01',
        'dueDate': '2030-01-25',
        'reason': 'Lift repair',
        'idempotencyKey': 'additional_saved_123',
        'chargeLines': [
          {
            'lineId': 'line_1',
            'code': 'maintenance',
            'label': 'Maintenance',
            'amountMinor': 100000,
          },
        ],
      }),
    });
    final gateway = _FakeAdditionalBillGateway();
    gateway.onCreate = (_) async => throw StateError('ambiguous');
    await _pumpDialog(tester, gateway);

    expect(find.text('Retry Saved Request'), findsOneWidget);
    expect(
      find.textContaining('New request creation is unavailable'),
      findsOneWidget,
    );
    expect(
      find.widgetWithText(FilledButton, 'Create Additional Bill'),
      findsNothing,
    );
  });

  testWidgets('unrecoverable saved request blocks creation without deletion', (
    tester,
  ) async {
    final key = additionalBillAttemptStorageKeyV2('admin-1', 'community-1');
    SharedPreferences.setMockInitialValues({key: '{not valid json'});
    final gateway = _FakeAdditionalBillGateway();
    await _pumpDialog(tester, gateway);

    expect(
      find.text('Saved Additional Bill request recovery is blocked.'),
      findsOneWidget,
    );
    expect(
      find.widgetWithText(FilledButton, 'Create Additional Bill'),
      findsNothing,
    );
    final preferences = await SharedPreferences.getInstance();
    expect(preferences.containsKey(key), isTrue);
  });

  testWidgets('fits a compact mobile viewport with keyboard inset', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(390, 640));
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    addTearDown(tester.view.resetViewInsets);
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final gateway = _FakeAdditionalBillGateway();
    await _pumpDialog(tester, gateway);
    await tester.pump();

    expect(find.byType(AlertDialog), findsOneWidget);
    expect(find.byType(SingleChildScrollView), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}

Future<void> _pumpDialog(
  WidgetTester tester,
  AdditionalBillV2Gateway gateway,
) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: CreateAdditionalBillModal(
          adminUid: 'admin-1',
          communityId: 'community-1',
          gateway: gateway,
          onCreated: () {},
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _fillMinimumValidForm(WidgetTester tester) async {
  await tester.ensureVisible(
    find.byKey(const ValueKey('additional-building-')),
  );
  await tester.tap(find.byKey(const ValueKey('additional-building-')));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Tower A').last);
  await tester.pumpAndSettle();
  await tester.ensureVisible(
    find.byKey(const ValueKey('additional-unit-flat-1')),
  );
  await tester.tap(find.byKey(const ValueKey('additional-unit-flat-1')));
  await tester.pumpAndSettle();
  await tester.ensureVisible(
    find.byKey(const ValueKey('additional-bill-reason')),
  );
  await tester.enterText(
    find.byKey(const ValueKey('additional-bill-reason')),
    'Lift repair',
  );
  await tester.ensureVisible(
    find.byKey(const ValueKey('additional-charge-amount-line_1')),
  );
  await tester.enterText(
    find.byKey(const ValueKey('additional-charge-amount-line_1')),
    '1000',
  );
  await tester.ensureVisible(find.byKey(const ValueKey('additional-due-date')));
  await tester.tap(find.byKey(const ValueKey('additional-due-date')));
  await tester.pumpAndSettle();
  await tester.tap(find.text('OK'));
  await tester.pumpAndSettle();
}
