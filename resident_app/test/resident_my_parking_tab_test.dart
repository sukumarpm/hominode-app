import 'package:resident_app/src/widgets/parking_slot_illustrations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:resident_app/src/services/resident_parking_service.dart';
import 'package:resident_app/src/widgets/resident_my_parking_tab.dart';

import 'localization_test_app.dart';

const _context = ResidentParkingContext(
  communityId: 'community-a',
  flatId: 'flat-n014',
  buildingId: 'building-a',
  flatLabel: 'N014',
  buildingLabel: 'Nova Residency',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(initializeTestLocalization);
  setUp(resetTestLocalizationPreferences);

  testWidgets('card reuses resolved building name from header', (tester) async {
    await _pumpTab(tester, slots: const [
      ResidentParkingSlotModel(
        id: 'building-name',
        slotNumber: 'C-12',
        slotType: 'Car',
        allocationStatus: 'assigned',
        status: 'occupied',
        allocatedFlatId: 'flat-n014',
        allocatedBuildingId: 'building-a',
        allocatedUnitLabel: 'N014',
      ),
    ]);
    final card = find.byKey(const Key('resident-parking-slot-building-name'));
    expect(find.descendant(of: card, matching: find.text('Nova Residency • N014')),
        findsOneWidget);
    expect(find.textContaining('building-a'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'renders assigned car and two-wheeler slots with summary counts',
    (tester) async {
      final slots = [
        const ResidentParkingSlotModel(
          id: 'slot-car',
          slotNumber: 'C-12',
          slotType: 'Car',
          allocationStatus: 'assigned',
          status: 'occupied',
          allocatedFlatId: 'flat-n014',
          allocatedBuildingId: 'building-a',
          allocatedUnitLabel: 'N014',
          vehicleId: 'vehicle-1',
          vehicleNumber: 'TN 01 AB 1234',
        ),
        const ResidentParkingSlotModel(
          id: 'slot-bike',
          slotNumber: 'TW-03',
          slotType: 'Bike',
          allocationStatus: 'assigned',
          status: 'occupied',
          allocatedFlatId: 'flat-n014',
          allocatedBuildingId: 'building-a',
          allocatedUnitLabel: 'N014',
          vehicleId: 'vehicle-2',
          vehicleNumber: 'TN 09 CD 5678',
        ),
      ];

      await _pumpTab(tester, slots: slots);

      expect(find.text('My Parking'), findsWidgets);
      expect(find.text('C-12'), findsOneWidget);
      expect(find.text('TW-03'), findsOneWidget);
      expect(find.text('Car'), findsOneWidget);
      expect(find.text('Two Wheeler'), findsOneWidget);
      expect(find.textContaining('TN 01 AB 1234'), findsOneWidget);
      expect(find.textContaining('TN 09 CD 5678'), findsOneWidget);
      expect(find.text('2'), findsWidgets);
    },
  );

  testWidgets(
    'renders assigned slot without associated vehicle and empty state',
    (tester) async {
      final slots = [
        const ResidentParkingSlotModel(
          id: 'slot-no-vehicle',
          slotNumber: 'TW-03',
          slotType: 'Scooter',
          allocationStatus: 'assigned',
          status: 'occupied',
          allocatedFlatId: 'flat-n014',
          allocatedBuildingId: 'building-a',
          allocatedUnitLabel: 'N014',
        ),
      ];

      await _pumpTab(tester, slots: slots);
      expect(find.text('TW-03'), findsOneWidget);
      expect(
        find.byWidgetPredicate(
          (w) =>
              w is ParkingSlotIllustration &&
              w.type == ParkingIllustrationType.twoWheeler,
        ),
        findsOneWidget,
      );
      expect(find.textContaining('Not associated'), findsOneWidget);

      await _pumpTab(tester, slots: const []);
      expect(
        find.byKey(const Key('resident-no-parking-state')),
        findsOneWidget,
      );
      expect(
        find.text(
          'No parking slots assigned to your flat yet. Please contact your Community Admin for assistance.',
        ),
        findsOneWidget,
      );
    },
  );

  testWidgets('tapping Manage My Vehicles triggers navigation callback', (
    tester,
  ) async {
    _setViewport(tester, 390, 900);
    var navigated = false;
    await _pumpTab(
      tester,
      slots: const [],
      onManageVehicles: () => navigated = true,
    );

    await tester.ensureVisible(
      find.byKey(const Key('resident-manage-my-vehicles')),
    );
    await tester.tap(
      find.byKey(const Key('resident-manage-my-vehicles')),
      warnIfMissed: false,
    );
    await tester.pumpAndSettle();

    expect(navigated, isTrue);
  });

  testWidgets('layout remains stable on narrow width with larger text scale', (
    tester,
  ) async {
    _setViewport(tester, 320, 760);
    final slots = [
      const ResidentParkingSlotModel(
        id: 'slot-car',
        slotNumber: 'C-12',
        slotType: 'Car',
        allocationStatus: 'assigned',
        status: 'occupied',
        allocatedFlatId: 'flat-n014',
        allocatedBuildingId: 'building-a',
        allocatedUnitLabel: 'N014',
        vehicleId: 'vehicle-1',
        vehicleNumber: 'TN 01 AB 1234',
      ),
      const ResidentParkingSlotModel(
        id: 'slot-bike',
        slotNumber: 'TW-03',
        slotType: 'Bike',
        allocationStatus: 'assigned',
        status: 'occupied',
        allocatedFlatId: 'flat-n014',
        allocatedBuildingId: 'building-a',
        allocatedUnitLabel: 'N014',
      ),
    ];

    await _pumpTab(tester, slots: slots, width: 320, textScale: 1.6);
    expect(find.byKey(const Key('resident-my-parking-header')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
  testWidgets('Resident associates and removes a registered vehicle', (
    tester,
  ) async {
    final calls = <String?>[];
    const slot = ResidentParkingSlotModel(
      id: 'editable',
      slotNumber: 'C-20',
      slotType: 'Car',
      allocationStatus: 'assigned',
      status: 'occupied',
    );
    await _pumpTab(
      tester,
      slots: [slot],
      vehicleLoader: (_, __, ___) async => [
        {'id': 'vehicle-new', 'vehicleNumber': 'NEW123'},
      ],
      associateVehicle: (_, v) async {
        calls.add(v);
      },
    );
    await tester.ensureVisible(find.text('Associate Vehicle'));
    await tester.tap(find.text('Associate Vehicle'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Select a registered vehicle'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('NEW123').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(calls, ['vehicle-new']);
    const associated = ResidentParkingSlotModel(
      id: 'editable2',
      slotNumber: 'C-21',
      slotType: 'Car',
      allocationStatus: 'assigned',
      status: 'occupied',
      vehicleId: 'vehicle-new',
    );
    await _pumpTab(
      tester,
      slots: [associated],
      vehicleLoader: (_, __, ___) async => [],
      associateVehicle: (_, v) async {
        calls.add(v);
      },
    );
    await tester.ensureVisible(find.text('Remove Association'));
    await tester.tap(find.text('Remove Association'));
    await tester.pumpAndSettle();
    expect(calls.last, isNull);
  });
}

Future<void> _pumpTab(
  WidgetTester tester, {
  required List<ResidentParkingSlotModel> slots,
  VoidCallback? onManageVehicles,
  double width = 390,
  double textScale = 1,
  Future<List<Map<String, dynamic>>> Function(
    ResidentParkingContext,
    ResidentParkingSlotModel,
    List<ResidentParkingSlotModel>,
  )?
  vehicleLoader,
  Future<void> Function(String, String?)? associateVehicle,
}) async {
  _setViewport(tester,width,760);
  await tester.pumpWidget(
    withEnglishLocalization(
      (context) => ScreenUtilInit(
        designSize: const Size(390, 844),
        builder: (_, __) => localizedMaterialApp(
          context,
          home: MediaQuery(
            data: MediaQueryData(
              size: Size(width, 760),
              textScaler: TextScaler.linear(textScale),
            ),
            child: Scaffold(
              body: ResidentMyParkingTab(
                onManageVehicles: onManageVehicles ?? () {},
                vehicleLoader: vehicleLoader,
                associateVehicle: associateVehicle,
                contextStream: Stream.value(_context).asBroadcastStream(),
                slotsStreamBuilder: (_) => Stream.value(slots),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void _setViewport(WidgetTester tester, double width, double height) {
  tester.view.physicalSize = Size(width, height);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}
