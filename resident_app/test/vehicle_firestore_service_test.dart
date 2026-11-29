import 'package:flutter_test/flutter_test.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:resident_app/src/models/vehicle.dart';
import 'package:resident_app/src/services/vehicle_firestore_service.dart';

void main() {
  final vehicle = Vehicle(
    id: 'v',
    name: 'Car',
    type: 'Car',
    plateNumber: 'ABC123',
    color: 'Blue',
  );
  test(
    'Resident create uses own UID; edit includes version and never reassigns ownership',
    () async {
      final requests = <Map<String, dynamic>>[];
      final service = VehicleFirestoreService(
        communityLoader: () async => 'C',
        userId: () => 'resident',
        recordLoader: (_) async => {'version': 7},
        mutate: (request) async {
          requests.add(request);
          return {'recordId': 'v'};
        },
      );
      expect(await service.addVehicle(vehicle), 'v');
      expect((requests[0]['fields'] as Map)['residentId'], 'resident');
      expect(await service.updateVehicle(vehicle), isTrue);
      expect(requests[1]['expectedVersion'], 7);
      expect((requests[1]['fields'] as Map).containsKey('residentId'), isFalse);
      expect(await service.deleteVehicle('v'), isTrue);
      expect(requests[2]['action'], 'deactivate');
      expect((requests[2]['fields'] as Map)['reason'], isNotEmpty);
    },
  );
  test(
    'Parking dependency rejection is exposed and never reported as successful removal',
    () async {
      final service = VehicleFirestoreService(
        communityLoader: () async => 'C',
        userId: () => 'resident',
        recordLoader: (_) async => {},
        mutate: (_) async => throw FirebaseFunctionsException(
          code: 'failed-precondition',
          message: 'Release the parking assignment first.',
        ),
      );
      expect(await service.deleteVehicle('v'), isFalse);
      expect(service.lastError, contains('parking assignment'));
    },
  );
  test('No resident session cannot create a vehicle', () async {
    var called = false;
    final service = VehicleFirestoreService(
      communityLoader: () async => 'C',
      userId: () => null,
      mutate: (_) async {
        called = true;
        return {};
      },
    );
    expect(await service.addVehicle(vehicle), isNull);
    expect(called, isFalse);
  });
}
