import 'package:admin_app/parking_management_screen.dart';
import 'package:admin_app/services/building_service.dart';
import 'package:admin_app/services/flat_service.dart';
import 'package:admin_app/services/parking_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:flutter_test/flutter_test.dart';

Widget _testApp({required Widget child, double textScale = 1}) =>
    ScreenUtilInit(
      designSize: const Size(390, 844),
      minTextAdapt: true,
      builder: (context, _) => MaterialApp(
        builder: (context, appChild) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: TextScaler.linear(textScale)),
          child: appChild!,
        ),
        home: child,
      ),
    );

List<ParkingSlotModel> _slotsFixture() => [
  ParkingSlotModel(
    id: 's1',
    slotNumber: 'A-01',
    slotType: 'Car',
    buildingId: 'b1',
    status: 'occupied',
    allocationStatus: 'assigned',
    allocatedFlatId: 'flat1',
    allocatedUnitLabel: 'A101',
    vehicleId: 'v1',
    vehicleNumber: 'MH01AA1111',
  ),
  ParkingSlotModel(
    id: 's2',
    slotNumber: 'B-01',
    slotType: 'Bike',
    buildingId: 'b1',
    status: 'occupied',
    allocationStatus: 'assigned',
    allocatedFlatId: 'flat2',
    allocatedUnitLabel: 'A102',
    vehicleId: 'v2',
    vehicleNumber: 'MH02BB2222',
  ),
  ParkingSlotModel(
    id: 's3',
    slotNumber: 'C-01',
    slotType: 'Car',
    buildingId: 'b1',
    status: 'vacant',
    allocationStatus: 'unassigned',
  ),
  ParkingSlotModel(
    id: 's4',
    slotNumber: 'D-01',
    slotType: 'Two Wheeler',
    buildingId: 'b1',
    status: 'occupied',
    allocationStatus: 'assigned',
    allocatedFlatId: 'flat3',
    allocatedUnitLabel: 'A103',
  ),
];

List<VehicleModel> _vehiclesFixture() => [
  VehicleModel(
    id: 'v1',
    vehicleNumber: 'MH01AA1111',
    vehicleType: 'Car',
    userId: 'u1',
    buildingId: 'b1',
    flatId: 'flat1',
  ),
  VehicleModel(
    id: 'v2',
    vehicleNumber: 'MH02BB2222',
    vehicleType: 'Scooter',
    userId: 'u2',
    buildingId: 'b1',
    flatId: 'flat2',
  ),
  VehicleModel(
    id: 'v3',
    vehicleNumber: 'MH03CC3333',
    vehicleType: 'Two Wheeler',
    userId: 'u3',
    buildingId: 'b1',
    flatId: 'flat3',
  ),
];

List<BuildingModel> _buildingsFixture() => [
  BuildingModel(
    id: 'b1',
    name: 'Tower A',
    floors: 12,
    flatsPerFloor: 4,
    totalFlats: 48,
    occupied: 30,
    vacant: 18,
    occupancyRate: 62,
  ),
];

List<FlatModel> _flatsFixture() => [
  FlatModel(
    id: 'flat1',
    flatId: 'A101',
    buildingId: 'b1',
    buildingName: 'Tower A',
    floor: 1,
    flatNumber: 1,
    type: '2BHK',
    area: '1200 Sqft',
    status: 'occupied',
    residentUserId: 'u1',
  ),
  FlatModel(
    id: 'flat2',
    flatId: 'A102',
    buildingId: 'b1',
    buildingName: 'Tower A',
    floor: 1,
    flatNumber: 2,
    type: '2BHK',
    area: '1200 Sqft',
    status: 'occupied',
    residentUserId: 'u2',
  ),
  FlatModel(
    id: 'flat3',
    flatId: 'A103',
    buildingId: 'b1',
    buildingName: 'Tower A',
    floor: 1,
    flatNumber: 3,
    type: '2BHK',
    area: '1200 Sqft',
    status: 'occupied',
    residentUserId: 'u3',
  ),
];

ParkingManagementScreenEnhanced _screenUnderTest({
  Future<dynamic> Function({
    required String slotId,
    required String flatId,
    String? vehicleId,
  })?
  allocateSlot,
  Future<dynamic> Function(String slotId)? unallocateSlot,
}) => ParkingManagementScreenEnhanced(
  parkingSlotsStream: Stream.value(_slotsFixture()),
  vehiclesStream: Stream.value(_vehiclesFixture()),
  violationsStream: Stream.value(const <ParkingViolationModel>[]),
  buildingsStream: Stream.value(_buildingsFixture()),
  flatsForBuildingStream: (_) => Stream.value(_flatsFixture()),
  flatsForBuildingFromServer: (_) async => _flatsFixture(),
  allocateSlot: allocateSlot,
  unallocateSlot: unallocateSlot,
);

void main() {
  testWidgets(
    'renders assigned car/two-wheeler, unassigned slot, assigned without vehicle and summary counts',
    (tester) async {
      await tester.pumpWidget(_testApp(child: _screenUnderTest()));
      await tester.pumpAndSettle();

      expect(find.text('Slot A-01'), findsOneWidget);
      expect(find.text('Slot B-01'), findsOneWidget);
      expect(find.text('Slot C-01'), findsOneWidget);
      expect(find.text('Slot D-01'), findsOneWidget);

      expect(
        find.descendant(
          of: find.byKey(const Key('parking-summary-Total Slots')),
          matching: find.text('4'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(const Key('parking-summary-Assigned')),
          matching: find.text('3'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(const Key('parking-summary-Unassigned')),
          matching: find.text('1'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(const Key('parking-summary-Car Slots')),
          matching: find.text('2'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(const Key('parking-summary-Two Wheeler')),
          matching: find.text('2'),
        ),
        findsOneWidget,
      );
      expect(find.text('Not associated'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('assignment modal is flat-only; Residents manage vehicle association', (
    tester,
  ) async {
    String? capturedFlatId;
    String? capturedVehicleId;

    await tester.pumpWidget(
      _testApp(
        child: _screenUnderTest(
          allocateSlot:
              ({
                required String slotId,
                required String flatId,
                String? vehicleId,
              }) async {
                capturedFlatId = flatId;
                capturedVehicleId = vehicleId;
              },
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.scrollUntilVisible(
      find.byKey(const Key('assign-slot-s3')),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('assign-slot-s3')));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('parking-assign-flat')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('A103 • Floor 1').last);
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('parking-assign-confirm')));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('parking-assign-vehicle')), findsNothing);
    expect(capturedFlatId, 'flat3');
    expect(capturedVehicleId, isNull);
  });

  testWidgets('shows backend assignment errors and unassign callable success', (
    tester,
  ) async {
    var unassignedSlotId = '';

    await tester.pumpWidget(
      _testApp(
        child: _screenUnderTest(
          allocateSlot:
              ({
                required String slotId,
                required String flatId,
                String? vehicleId,
              }) async {
                throw Exception(
                  'Flat cannot have more than 2 parking slot assignments.',
                );
              },
          unallocateSlot: (slotId) async {
            unassignedSlotId = slotId;
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.scrollUntilVisible(
      find.byKey(const Key('assign-slot-s3')),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('assign-slot-s3')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('parking-assign-flat')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('A103 • Floor 1').last);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('parking-assign-confirm')));
    await tester.pumpAndSettle();

    expect(
      find.text('Flat cannot have more than 2 parking slot assignments.'),
      findsOneWidget,
    );

    await tester.scrollUntilVisible(
      find.byKey(const Key('unassign-slot-s1')),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('unassign-slot-s1')));
    await tester.pumpAndSettle();
    expect(unassignedSlotId, 's1');
  });

  testWidgets('stays stable on narrow layout with large text scale', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      _testApp(textScale: 1.8, child: _screenUnderTest()),
    );
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('Slot D-01'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
  });
}
