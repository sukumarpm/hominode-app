import 'package:flutter/material.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:resident_app/src/modals/add_edit_vehicle_modal.dart';
import 'package:resident_app/src/models/vehicle.dart';

void main() {
  testWidgets('registers without a photo or manual parking slot', (
    tester,
  ) async {
    Vehicle? saved;
    await _openModal(tester, onSave: (v) => saved = v);
    expect(find.text('Parking Slot'), findsNothing);
    final button = find.widgetWithText(ElevatedButton, 'Add Vehicle');
    expect(tester.widget<ElevatedButton>(button).onPressed, isNull);
    await tester.enterText(find.byType(TextField).at(0), 'Car');
    await tester.enterText(find.byType(TextField).at(1), 'TN 01 AB 1234');
    await tester.pump();
    expect(tester.widget<ElevatedButton>(button).onPressed, isNotNull);
    await tester.ensureVisible(button);
    await tester.tap(button);
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(saved?.plateNumber, 'TN 01 AB 1234');
    expect(saved?.photoUrl, isNull);
    expect(saved?.color, 'N/A');
    expect(tester.takeException(), isNull);
  });

  testWidgets('edits without photo and preserves stored legacy value', (
    tester,
  ) async {
    Vehicle? saved;
    await _openModal(
      tester,
      vehicle: Vehicle(
        id: 'v1',
        name: 'City',
        type: 'Car',
        plateNumber: 'TN123',
        color: 'Legacy A-101',
      ),
      onSave: (v) => saved = v,
    );
    expect(find.text('Parking Slot'), findsNothing);
    await tester.enterText(find.byType(TextField).at(2), 'Honda City');
    final button = find.widgetWithText(ElevatedButton, 'Update Vehicle');
    await tester.ensureVisible(button);
    await tester.tap(button);
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(saved?.id, 'v1');
    expect(saved?.name, 'Honda City');
    expect(saved?.color, 'Legacy A-101');
    expect(saved?.photoUrl, isNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'submit remains reachable on small screen with keyboard and safe area',
    (tester) async {
      Vehicle? saved;
      await _openModal(
        tester,
        onSave: (v) => saved = v,
        size: const Size(320, 568),
        keyboardHeight: 220,
      );
      await tester.enterText(find.byType(TextField).at(0), 'Bike');
      await tester.enterText(find.byType(TextField).at(1), 'BIKE123');
      await tester.pump();
      final button = find.widgetWithText(ElevatedButton, 'Add Vehicle');
      await tester.dragUntilVisible(
        button,
        find.byType(SingleChildScrollView),
        const Offset(0, -100),
      );
      await tester.pumpAndSettle();
      final rect = tester.getRect(button);
      expect(rect.top, greaterThanOrEqualTo(24));
      expect(rect.bottom, lessThanOrEqualTo(568 - 220 - 20));
      await tester.tap(button);
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();
      expect(saved?.plateNumber, 'BIKE123');
      expect(tester.takeException(), isNull);
    },
  );
}

Future<void> _openModal(
  WidgetTester tester, {
  Vehicle? vehicle,
  required void Function(Vehicle) onSave,
  Size size = const Size(390, 844),
  double keyboardHeight = 0,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    ScreenUtilInit(
      designSize: const Size(390, 844),
      builder: (_, __) => MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            padding: const EdgeInsets.only(top: 24, bottom: 20),
            viewInsets: EdgeInsets.only(bottom: keyboardHeight),
          ),
          child: child!,
        ),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => AddEditVehicleModal.show(
                context,
                vehicle: vehicle,
                onSave: onSave,
              ),
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('Open'));
  await tester.pumpAndSettle();
}
