import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:cloud_functions/cloud_functions.dart';

class ResidentParkingContext {
  const ResidentParkingContext({
    required this.communityId,
    required this.flatId,
    required this.buildingId,
    required this.flatLabel,
    required this.buildingLabel,
  });

  final String communityId;
  final String flatId;
  final String buildingId;
  final String flatLabel;
  final String buildingLabel;
}

class ResidentParkingSlotModel {
  const ResidentParkingSlotModel({
    required this.id,
    required this.slotNumber,
    required this.slotType,
    required this.allocationStatus,
    required this.status,
    this.allocatedFlatId,
    this.allocatedBuildingId,
    this.allocatedUnitLabel,
    this.vehicleId,
    this.vehicleNumber,
  });

  final String id;
  final String slotNumber;
  final String slotType;
  final String allocationStatus;
  final String status;
  final String? allocatedFlatId;
  final String? allocatedBuildingId;
  final String? allocatedUnitLabel;
  final String? vehicleId;
  final String? vehicleNumber;

  factory ResidentParkingSlotModel.fromFirestore(
    DocumentSnapshot<Map<String, dynamic>> doc,
  ) {
    final data = doc.data() ?? <String, dynamic>{};
    return ResidentParkingSlotModel(
      id: doc.id,
      slotNumber: _clean(data['slotNumber']),
      slotType: _clean(data['slotType']),
      allocationStatus: _clean(
        data['allocationStatus'] ??
            (_clean(data['status']).toLowerCase() == 'occupied'
                ? 'assigned'
                : 'unassigned'),
      ),
      status: _clean(data['status']),
      allocatedFlatId: _nullableClean(
        data['allocatedFlatId'] ?? data['flatId'] ?? data['unitId'],
      ),
      allocatedBuildingId: _nullableClean(data['allocatedBuildingId']),
      allocatedUnitLabel: _nullableClean(data['allocatedUnitLabel']),
      vehicleId: _nullableClean(data['vehicleId']),
      vehicleNumber: _nullableClean(data['vehicleNumber'] ?? data['plateNumber']),
    );
  }

  bool get isAssigned =>
      allocationStatus.toLowerCase() == 'assigned' ||
      status.toLowerCase() == 'occupied';

  bool get hasAssociatedVehicle =>
      (vehicleId?.trim().isNotEmpty ?? false) ||
      (vehicleNumber?.trim().isNotEmpty ?? false);

  String get canonicalSlotType {
    final normalized = slotType.trim().toLowerCase();
    if (normalized == 'car') {
      return 'Car';
    }
    if (normalized == 'bike' ||
        normalized == 'scooter' ||
        normalized == 'two wheeler' ||
        normalized == 'twowheeler') {
      return 'Two Wheeler';
    }
    return slotType.trim().isEmpty ? 'Two Wheeler' : slotType.trim();
  }
}

class ResidentParkingService {
  ResidentParkingService({
    FirebaseAuth? auth,
    FirebaseFirestore? firestore,
  }) : _auth = auth ?? FirebaseAuth.instance,
       _firestore = firestore ?? FirebaseFirestore.instance;

  final FirebaseAuth _auth;
  final FirebaseFirestore _firestore;

  Future<List<Map<String, dynamic>>> eligibleVehicles(
    ResidentParkingContext context,
    ResidentParkingSlotModel slot,
    List<ResidentParkingSlotModel> slots,
  ) async {
    final uid = _auth.currentUser?.uid;
    if (uid == null) {
      throw StateError('Sign in to manage parking associations.');
    }
    final snapshots = await Future.wait([
      _firestore
          .collection('vehicles')
          .where('communityId', isEqualTo: context.communityId)
          .where('userId', isEqualTo: uid)
          .get(),
      _firestore
          .collection('vehicles')
          .where('communityId', isEqualTo: context.communityId)
          .where('flatId', isEqualTo: context.flatId)
          .get(),
    ]);
    final vehicles = <String, Map<String, dynamic>>{};
    for (final snapshot in snapshots) {
      for (final doc in snapshot.docs) {
        final d = doc.data();
        final raw = _clean(d['vehicleType'] ?? d['type']).toLowerCase();
        final type = raw == 'car'
            ? 'Car'
            : ['bike', 'scooter', 'two wheeler', 'twowheeler'].contains(raw)
            ? 'Two Wheeler'
            : '';
        if (type != slot.canonicalSlotType ||
            slots.any(
              (s) => s.id != slot.id && s.isAssigned && s.vehicleId == doc.id,
            )) {
          continue;
        }
        final flat = _clean(d['flatId'] ?? d['unitId']);
        if (flat.isNotEmpty && flat != context.flatId) continue;
        vehicles[doc.id] = {...d, 'id': doc.id};
      }
    }
    return vehicles.values.toList();
  }

  Future<void> setVehicleAssociation(String slotId, String? vehicleId) async {
    await FirebaseFunctions.instanceFor(region: 'asia-southeast1')
        .httpsCallable('setParkingSlotVehicleAssociation')
        .call({'slotId': slotId, 'vehicleId': vehicleId});
  }

  Stream<ResidentParkingContext> watchAuthorizedContext() {
    final uid = _auth.currentUser?.uid;
    if (uid == null) {
      return Stream.error(StateError('Resident is not authenticated.'));
    }
    return _firestore
        .collection('users')
        .doc(uid)
        .snapshots()
        .map((snapshot) {
          if (!snapshot.exists) {
            throw StateError('Resident profile is unavailable.');
          }
          final data = snapshot.data() ?? <String, dynamic>{};
          final communityId = _clean(data['communityId']);
          final flatId = _clean(data['flatId']).isNotEmpty
              ? _clean(data['flatId'])
              : _clean(data['unitId']);
          final buildingId = _clean(data['buildingId']);
          if (communityId.isEmpty || flatId.isEmpty || buildingId.isEmpty) {
            throw StateError('Resident profile is missing flat assignment details.');
          }

          final flatLabel = _firstNonEmpty([
            data['flatLabel'],
            data['unitLabel'],
            data['flatNumber'],
            flatId,
          ]);
          final buildingLabel = _firstNonEmpty([
            data['buildingName'],
            data['buildingLabel'],
            buildingId,
          ]);

          return ResidentParkingContext(
            communityId: communityId,
            flatId: flatId,
            buildingId: buildingId,
            flatLabel: flatLabel,
            buildingLabel: buildingLabel,
          );
        });
  }

  Stream<List<ResidentParkingSlotModel>> watchAllocatedSlots({
    required String communityId,
    required String flatId,
  }) {
    const flatScopedFields = ['allocatedFlatId', 'flatId', 'unitId'];

    return Stream.multi((controller) {
      final scopedResults = <String, List<ResidentParkingSlotModel>>{};
      final subscriptions = <StreamSubscription<QuerySnapshot<Map<String, dynamic>>>>[];

      void emitMergedResult() {
        final deduped = <String, ResidentParkingSlotModel>{};
        for (final slots in scopedResults.values) {
          for (final slot in slots) {
            if (!slot.isAssigned) continue;
            deduped[slot.id] = slot;
          }
        }
        final merged = deduped.values.toList()
          ..sort(
            (left, right) => left.slotNumber.toLowerCase().compareTo(
              right.slotNumber.toLowerCase(),
            ),
          );
        controller.add(merged);
      }

      for (final field in flatScopedFields) {
        final subscription = _firestore
            .collection('parkingSlots')
            .where('communityId', isEqualTo: communityId)
            .where(field, isEqualTo: flatId)
            .snapshots()
            .listen(
              (snapshot) {
                scopedResults[field] = snapshot.docs
                    .map(ResidentParkingSlotModel.fromFirestore)
                    .toList();
                emitMergedResult();
              },
              onError: controller.addError,
            );
        subscriptions.add(subscription);
      }

      controller.onCancel = () async {
        for (final subscription in subscriptions) {
          await subscription.cancel();
        }
      };
    });
  }
}

String _clean(Object? value) => value?.toString().trim() ?? '';

String? _nullableClean(Object? value) {
  final normalized = _clean(value);
  return normalized.isEmpty ? null : normalized;
}

String _firstNonEmpty(List<Object?> values) {
  for (final value in values) {
    final normalized = _clean(value);
    if (normalized.isNotEmpty) {
      return normalized;
    }
  }
  return '';
}
