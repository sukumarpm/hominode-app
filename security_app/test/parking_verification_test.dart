import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:security_app/parking/parking_data.dart';
import 'package:security_app/parking/parking_verification_screen.dart';

void main() {
  final slots = [
    ParkingRecord('a', {
      'slotNumber': 'C-01',
      'slotType': 'Car',
      'allocationStatus': 'assigned',
      'flatId': 'N014',
      'vehicleId': 'v1',
      'vehicleNumber': 'TN01AB1234',
    }),
    ParkingRecord('b', {
      'slotNumber': 'TW-01',
      'slotType': 'Scooter',
      'allocationStatus': 'assigned',
    }),
    ParkingRecord('c', {
      'slotNumber': 'C-02',
      'slotType': 'Car',
      'allocationStatus': 'unassigned',
    }),
  ];
  final data = ParkingVerificationData(slots, [
    {'_id': 'v1', 'vehicleNumber': 'TN01AB1234'},
    {'_id': 'v2', 'vehicleNumber': 'TN02ZZ1111'},
  ]);
  test('search and association semantics', () {
    expect(slots[0].matches('N014'), true);
    expect(slots[0].matches('TN 01 AB 1234'), true);
    expect(slots[0].matches('C01'), true);
    expect(slots[1].type, 'Two Wheeler');
    expect(slots[1].assigned, true);
    expect(slots[1].associated, false);
    expect(data.vehicleResult('TN02ZZ1111'), contains('without an associated'));
    expect(data.vehicleResult('TN01AB1234'), contains('with an associated'));
    expect(data.vehicleResult('missing'), contains('not found'));
  });
  for (final width in [360.0, 900.0]) {
    testWidgets('cards fit $width', (tester) async {
      tester.view.physicalSize = Size(width, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          home: ParkingVerificationScreen(source: () => Stream.value(data)),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Total: 3'), findsOneWidget);
      expect(find.text('C-01'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.enterText(find.byType(TextField), 'TW-01');
      await tester.pumpAndSettle();
      expect(find.text('Two Wheeler'), findsWidgets);
      expect(find.text('Vehicle: Not associated'), findsOneWidget);
    });
  }
  testWidgets('loading and errors', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: ParkingVerificationScreen(source: () => const Stream.empty()),
      ),
    );
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    await tester.pumpWidget(
      MaterialApp(
        home: ParkingVerificationScreen(
          key: UniqueKey(),
          source: () => Stream.error(StateError('Permission denied')),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Retry'), findsOneWidget);
  });
  testWidgets('unassigned slots and registered vehicles without parking', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: ParkingVerificationScreen(source: () => Stream.value(data)),
      ),
    );
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'C-02');
    await tester.pumpAndSettle();
    expect(
      find.byWidgetPredicate((w) => w is Text && w.data == 'C-02'),
      findsOneWidget,
    );
    expect(find.text('Unassigned'), findsWidgets);
    await tester.enterText(find.byType(TextField), 'TN02ZZ1111');
    await tester.pumpAndSettle();
    expect(
      find.textContaining(
        'Registered vehicle without an associated parking slot.',
      ),
      findsOneWidget,
    );
    expect(
      find.textContaining('Parking association does not determine gate-entry'),
      findsOneWidget,
    );
  });
}
