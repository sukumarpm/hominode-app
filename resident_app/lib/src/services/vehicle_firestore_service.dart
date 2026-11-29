import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:uuid/uuid.dart';
import '../models/vehicle.dart';

class VehicleFirestoreService {
  VehicleFirestoreService({
    Future<String?> Function()? communityLoader,
    String? Function()? userId,
    Future<Map<String, dynamic>> Function(Map<String, dynamic>)? mutate,
    Future<Map<String, dynamic>> Function(String)? recordLoader,
    Future<bool> Function(String)? activationLoader,
    Future<Map<String, dynamic>> Function(
      String,
      Map<String, dynamic>,
      String?,
    )?
    legacyWrite,
  }) : _communityLoader = communityLoader,
       _userIdLoader = userId,
       _mutate = mutate,
       _recordLoader = recordLoader,
       _activationLoader = activationLoader,
       _legacyWrite = legacyWrite;
  final Future<String?> Function()? _communityLoader;
  final String? Function()? _userIdLoader;
  final Future<Map<String, dynamic>> Function(Map<String, dynamic>)? _mutate;
  final Future<Map<String, dynamic>> Function(String)? _recordLoader;
  final Future<bool> Function(String)? _activationLoader;
  final Future<Map<String, dynamic>> Function(
    String,
    Map<String, dynamic>,
    String?,
  )?
  _legacyWrite;
  static const collectionName = 'vehicles';
  String? lastError;
  String? get _userId => _userIdLoader != null
      ? _userIdLoader()
      : FirebaseAuth.instance.currentUser?.uid;
  Future<String?> _communityId() async {
    if (_communityLoader != null) return _communityLoader();
    if (_userId == null) return null;
    return (await FirebaseFirestore.instance
                .collection('users')
                .doc(_userId)
                .get())
            .data()?['communityId']
        as String?;
  }

  Future<Map<String, dynamic>> _request(
    String action,
    Map<String, dynamic> fields, [
    String? recordId,
  ]) async {
    final communityId = await _communityId();
    if (_userId == null || communityId == null) {
      throw StateError('An active resident session is required.');
    }
    final record = recordId == null
        ? null
        : _recordLoader != null
        ? await _recordLoader(recordId)
        : (await FirebaseFirestore.instance
                  .collection(collectionName)
                  .doc(recordId)
                  .get())
              .data();
    final active = await _activation(communityId);
    if (!active) {
      if (recordId != null &&
          (record == null ||
              record['communityId'] != communityId ||
              record['userId'] != _userId ||
              record['version'] != null ||
              record['status'] == 'inactive')) {
        throw StateError(
          'Managed or foreign records cannot use legacy vehicle operations.',
        );
      }
      final legacyFields = <String, dynamic>{...fields}
        ..remove('residentId')
        ..remove('reason');
      if (action == 'create') {
        legacyFields.addAll({
          'userId': _userId,
          'communityId': communityId,
          'createdAt': FieldValue.serverTimestamp(),
        });
      }
      if (action != 'deactivate') {
        legacyFields['updatedAt'] = FieldValue.serverTimestamp();
      }
      if (_legacyWrite != null) {
        return _legacyWrite(action, legacyFields, recordId);
      }
      final collection = FirebaseFirestore.instance.collection(collectionName);
      if (action == 'create') {
        return {'recordId': (await collection.add(legacyFields)).id};
      }
      if (action == 'edit') {
        await collection.doc(recordId).update(legacyFields);
      } else {
        await collection.doc(recordId).delete();
      }
      return {'recordId': recordId};
    }
    final request = <String, dynamic>{
      'communityId': communityId,
      'module': 'vehicles',
      'action': action,
      'requestId': const Uuid().v4(),
      'fields': fields,
      if (recordId != null) 'recordId': recordId,
      if (recordId != null) 'expectedVersion': record?['version'] ?? 0,
    };
    if (_mutate != null) return _mutate(request);
    return Map<String, dynamic>.from(
      (await FirebaseFunctions.instanceFor(
            region: 'asia-southeast1',
          ).httpsCallable('manageCommunityOperation').call(request)).data
          as Map,
    );
  }

  Future<bool> _activation(String communityId) async {
    if (_activationLoader != null) return _activationLoader(communityId);
    try {
      final response =
          await FirebaseFunctions.instanceFor(region: 'asia-southeast1')
              .httpsCallable('getCommunityOperationsContext')
              .call({'communityId': communityId});
      return (response.data as Map)['operationsEnabled'] == true;
    } on FirebaseFunctionsException catch (error) {
      // Before the additive context endpoint is deployed, retain the legacy transport.
      // Other failures must not silently fall back after activation.
      if (error.code == 'not-found') return false;
      rethrow;
    }
  }

  Map<String, dynamic> _fields(Vehicle vehicle) => {
    'name': vehicle.name.trim(),
    'type': vehicle.type.trim(),
    'plateNumber': vehicle.plateNumber.trim(),
    'color': vehicle.color.trim(),
  };
  void _failed(Object error) {
    lastError = error is FirebaseFunctionsException
        ? error.message
        : 'Vehicle change could not be confirmed. Refresh and retry.';
  }

  Future<String?> addVehicle(Vehicle vehicle) async {
    lastError = null;
    try {
      return (await _request('create', {
            ..._fields(vehicle),
            'residentId': _userId,
          }))['recordId']
          as String;
    } catch (error) {
      _failed(error);
      return null;
    }
  }

  Future<bool> updateVehicle(Vehicle vehicle) async {
    lastError = null;
    try {
      await _request('edit', _fields(vehicle), vehicle.id);
      return true;
    } catch (error) {
      _failed(error);
      return false;
    }
  }

  /// Uses legacy removal during rollout; managed mode retains audited history.
  Future<bool> deleteVehicle(String vehicleId) async {
    lastError = null;
    try {
      await _request('deactivate', {
        'reason': 'Resident removed their vehicle registration',
      }, vehicleId);
      return true;
    } catch (error) {
      _failed(error);
      return false;
    }
  }

  Vehicle _vehicle(DocumentSnapshot<Map<String, dynamic>> doc) {
    final data = doc.data()!;
    return Vehicle(
      id: doc.id,
      name: data['name'] ?? '',
      type: data['type'] ?? data['vehicleType'] ?? '',
      plateNumber: data['plateNumber'] ?? data['vehicleNumber'] ?? '',
      color: data['color'] ?? '',
      photoUrl: data['photoUrl'],
    );
  }

  Future<List<Vehicle>> getVehicles() async {
    final communityId = await _communityId();
    if (_userId == null || communityId == null) return [];
    final snapshot = await FirebaseFirestore.instance
        .collection(collectionName)
        .where('communityId', isEqualTo: communityId)
        .where('userId', isEqualTo: _userId)
        .get();
    return snapshot.docs
        .where((doc) => doc.data()['status'] != 'inactive')
        .map(_vehicle)
        .toList();
  }

  Stream<List<Vehicle>> streamVehicles() async* {
    final communityId = await _communityId();
    if (_userId == null || communityId == null) {
      yield [];
      return;
    }
    yield* FirebaseFirestore.instance
        .collection(collectionName)
        .where('communityId', isEqualTo: communityId)
        .where('userId', isEqualTo: _userId)
        .snapshots()
        .map(
          (snapshot) => snapshot.docs
              .where((doc) => doc.data()['status'] != 'inactive')
              .map(_vehicle)
              .toList(),
        );
  }
}
