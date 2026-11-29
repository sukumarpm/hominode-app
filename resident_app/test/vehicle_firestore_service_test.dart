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
        activationLoader: (_) async => true,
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
        activationLoader: (_) async => true,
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
  test(
    'disabled gate preserves legacy own-vehicle CRUD schema without managed writes',
    () async {
      final calls = <String>[];
      final writes = <Map<String, dynamic>>[];
      final service = VehicleFirestoreService(
        communityLoader: () async => 'C',
        userId: () => 'resident',
        activationLoader: (_) async => false,
        recordLoader: (_) async => {'communityId': 'C', 'userId': 'resident'},
        mutate: (_) async =>
            throw StateError('Managed mutation must not be called'),
        legacyWrite: (action, fields, id) async {
          calls.add(action);
          writes.add(fields);
          return {'recordId': id ?? 'new'};
        },
      );
      expect(await service.addVehicle(vehicle), 'new');
      expect(await service.updateVehicle(vehicle), isTrue);
      expect(await service.deleteVehicle('v'), isTrue);
      expect(calls, ['create', 'edit', 'deactivate']);
      expect(writes[0]['userId'], 'resident');
      expect(writes[0]['communityId'], 'C');
      expect(writes[0].containsKey('version'), isFalse);
      expect(writes[0].containsKey('residentId'), isFalse);
      expect(writes[1].containsKey('userId'), isFalse);
    },
  );
  test(
    'disabled gate never falls back for managed or foreign records',
    () async {
      for (final record in [
        {'communityId': 'C', 'userId': 'resident', 'version': 1},
        {'communityId': 'D', 'userId': 'resident'},
        {'communityId': 'C', 'userId': 'other'},
      ]) {
        var wrote = false;
        final service = VehicleFirestoreService(
          communityLoader: () async => 'C',
          userId: () => 'resident',
          activationLoader: (_) async => false,
          recordLoader: (_) async => record,
          legacyWrite: (_, fields, id) async {
            wrote = true;
            return {};
          },
        );
        expect(await service.updateVehicle(vehicle), isFalse);
        expect(await service.deleteVehicle('v'), isFalse);
        expect(wrote, isFalse);
      }
    },
  );
}
