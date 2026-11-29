import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:resident_app/src/modals/add_edit_vehicle_modal.dart';

void main() {
  testWidgets(
    'vehicle save enables after typing, awaits persistence, blocks duplicates and retains failed form',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      var calls = 0;
      var pending = Completer<bool>();
      await tester.pumpWidget(
        ScreenUtilInit(
          designSize: const Size(390, 844),
          builder: (_, child) => MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (context) => TextButton(
                  onPressed: () => AddEditVehicleModal.show(
                    context,
                    onSave: (_) {
                      calls++;
                      return pending.future;
                    },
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
      await tester.enterText(find.byType(TextField).at(0), 'Car');
      await tester.enterText(find.byType(TextField).at(1), 'ABC123');
      await tester.pump();
      await tester.ensureVisible(find.byType(ElevatedButton));
      await tester.tap(find.byType(ElevatedButton));
      await tester.pump();
      expect(calls, 1);
      expect(
        tester.widget<ElevatedButton>(find.byType(ElevatedButton)).onPressed,
        isNull,
      );
      pending.complete(false);
      await tester.pumpAndSettle();
      expect(find.text('Vehicle Number'), findsOneWidget);
      pending = Completer<bool>();
      await tester.tap(find.byType(ElevatedButton));
      await tester.pump();
      expect(calls, 2);
      pending.complete(true);
      await tester.pumpAndSettle();
      expect(find.text('Vehicle Number'), findsNothing);
      expect(find.text('Open'), findsOneWidget);
    },
  );
}
