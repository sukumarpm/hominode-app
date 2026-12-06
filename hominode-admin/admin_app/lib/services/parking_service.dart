import '../utils/resident_phone.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'admin_service.dart';
import 'notification_firestore_service.dart';
import '../models/notification_models.dart';

/// Parking Service - Complete parking management with Firestore integration
/// Firestore Structure:
/// vehicles: { vehicleId, userId, buildingId, vehicleNumber, vehicleType, color }
/// parkingSlots: {
///   slotId, buildingId, slotNumber, slotType, allocationStatus, allocatedFlatId,
///   vehicleId, userId, residentUserId
/// }
class ParkingService {
  final FirebaseFirestore _firestore = FirebaseFirestore.instance;
  final FirebaseFunctions _functions = FirebaseFunctions.instanceFor(
    region: 'asia-southeast1',
  );
  final AdminService _adminService = AdminService();
  final NotificationFirestoreService _notificationService =
      NotificationFirestoreService();

  // Collections
  static const String _parkingSlotsCollection = 'parkingSlots';
  static const String _vehiclesCollection = 'vehicles';
  static const String _parkingViolationsCollection = 'parking_violations';

  String _normalizeParkingCategory(String raw) {
    final normalized = raw.trim().toLowerCase();
    if (normalized == 'car') {
      return 'Car';
    }
    if (normalized == 'two wheeler' ||
        normalized == 'twowheeler' ||
        normalized == 'bike' ||
        normalized == 'scooter') {
      return 'Two Wheeler';
    }
    throw Exception('Parking category must be Car or Two Wheeler');
  }

  Map<String, dynamic> _callableResponse(dynamic response, String operationName) {
    if (response is Map) {
      return response.map(
        (key, value) => MapEntry(key.toString(), value),
      );
    }
    throw StateError('$operationName returned an invalid response.');
  }

  Future<String> _resolveResidentFlatId(String userId) async {
    final userDoc = await _firestore.collection('users').doc(userId).get();
    if (!userDoc.exists) {
      throw Exception('Resident not found for parking allocation');
    }
    final data = userDoc.data() ?? <String, dynamic>{};
    final flatId = (data['flatId'] ?? data['unitId'])?.toString().trim() ?? '';
    if (flatId.isEmpty) {
      throw Exception('Resident is not assigned to a flat');
    }
    return flatId;
  }

  // ============================================================================
  // PARKING SLOTS OPERATIONS
  // ============================================================================

  /// Create a new parking slot
  Future<String> createParkingSlot({
    required String slotNumber,
    required String slotType,
    required String buildingId,
    String? notes,
  }) async {
    try {
      print('🔵 PARKING SLOT CREATION: Starting...');

      // STEP 1: Validate Admin Authentication
      print('🔐 STEP 1: Validating admin authentication...');
      final adminId = _adminService.getCurrentAdminId();
      if (adminId == null) {
        throw Exception('Admin not logged in');
      }
      print('✅ STEP 1 PASSED: Admin authenticated');

      // STEP 2: Validate Input Data
      print('📋 STEP 2: Validating parking slot data...');
      if (slotNumber.isEmpty || slotType.isEmpty) {
        throw Exception('Slot number and slot type are required');
      }
      final normalizedSlotType = _normalizeParkingCategory(slotType);
      print('✅ STEP 2 PASSED: Data validated');

      // STEP 3: Create Parking Slot via trusted callable
      print('📝 STEP 3: Creating parking slot via backend callable...');
      final result = await _functions.httpsCallable('createParkingSlot').call({
        'slotNumber': slotNumber.trim(),
        'slotType': normalizedSlotType,
        'buildingId': buildingId,
        'notes': notes ?? '',
      });
      final payload = _callableResponse(result.data, 'createParkingSlot');
      final slotId = payload['slotId']?.toString().trim() ?? '';
      if (slotId.isEmpty) {
        throw StateError('Parking slot creation returned no slotId.');
      }
      print('✅ STEP 3 PASSED: Parking slot created');

      print('✅ PARKING SLOT CREATION: COMPLETE');
      return slotId;
    } catch (e) {
      print('❌ ERROR: $e');
      throw Exception('Failed to create parking slot: $e');
    }
  }

  /// Get all parking slots for admin's buildings
  Stream<List<ParkingSlotModel>> getParkingSlots() {
    final adminId = _adminService.getCurrentAdminId();
    if (adminId == null) return Stream.value([]);

    return _firestore
        .collection(_parkingSlotsCollection)
        .where(
          'communityId',
          isEqualTo: _adminService.requireCurrentCommunityId(),
        )
        .snapshots()
        .map((snapshot) {
          final slots = snapshot.docs
              .map((doc) => ParkingSlotModel.fromFirestore(doc))
              .toList();
          // Sort locally to avoid Firestore index requirement
          slots.sort((a, b) => a.slotNumber.compareTo(b.slotNumber));
          return slots;
        });
  }

  /// Get parking slot details with vehicle and user info
  Future<ParkingSlotDetailModel?> getParkingSlotDetails(String slotId) async {
    try {
      final slotDoc = await _firestore
          .collection(_parkingSlotsCollection)
          .doc(slotId)
          .get();

      if (!slotDoc.exists) return null;

      final slot = ParkingSlotModel.fromFirestore(slotDoc);
      VehicleModel? vehicle;
      Map<String, dynamic>? userDetails;
      final residentUserId = slot.userId ?? slot.residentUserId;

      if (slot.vehicleId != null) {
        final vehicleDoc = await _firestore
            .collection(_vehiclesCollection)
            .doc(slot.vehicleId!)
            .get();
        if (vehicleDoc.exists) {
          vehicle = VehicleModel.fromFirestore(vehicleDoc);
        }
      }

      if (residentUserId != null) {
        final userDoc = await _firestore
            .collection('users')
            .doc(residentUserId)
            .get();
        if (userDoc.exists) {
          userDetails = userDoc.data();
        }
      }

      return ParkingSlotDetailModel(
        slot: slot,
        vehicle: vehicle,
        userDetails: userDetails,
      );
    } catch (e) {
      print('❌ ERROR fetching slot details: $e');
      return null;
    }
  }

  /// Update parking slot
  Future<void> updateParkingSlot(
    String slotId, {
    String? slotNumber,
    String? slotType,
    String? status,
    String? vehicleId,
    String? userId,
    String? notes,
  }) async {
    try {
      print('🔵 PARKING SLOT UPDATE: Starting...');

      // STEP 1: Validate Admin
      print('🔐 STEP 1: Validating admin...');
      final adminId = _adminService.getCurrentAdminId();
      if (adminId == null) throw Exception('Admin not logged in');
      print('✅ STEP 1 PASSED');

      if (status != null || vehicleId != null || userId != null) {
        throw Exception(
          'Use allocation/unallocation operations to modify assignment fields.',
        );
      }

      final normalizedSlotType = slotType == null
          ? null
          : _normalizeParkingCategory(slotType);
      if (slotNumber == null && normalizedSlotType == null && notes == null) {
        throw Exception('No updatable parking slot metadata was provided.');
      }

      // STEP 2: Update parking slot metadata through trusted callable
      print('📋 STEP 2: Updating parking slot metadata...');
      await _functions.httpsCallable('updateParkingSlotMetadata').call({
        'slotId': slotId,
        if (slotNumber != null) 'slotNumber': slotNumber.trim(),
        if (normalizedSlotType != null) 'slotType': normalizedSlotType,
        if (notes != null) 'notes': notes,
      });
      print('✅ STEP 2 PASSED');

      print('✅ PARKING SLOT UPDATE: COMPLETE');
    } catch (e) {
      print('❌ ERROR: $e');
      throw Exception('Failed to update parking slot: $e');
    }
  }

  /// Delete parking slot
  Future<void> deleteParkingSlot(String slotId) async {
    try {
      print('🔵 PARKING SLOT DELETION: Starting...');

      // STEP 1: Validate Admin
      print('🔐 STEP 1: Validating admin...');
      final adminId = _adminService.getCurrentAdminId();
      if (adminId == null) throw Exception('Admin not logged in');
      print('✅ STEP 1 PASSED');

      // STEP 2: Delete slot through trusted callable
      print('📋 STEP 2: Deleting parking slot via backend callable...');
      await _functions.httpsCallable('deleteParkingSlot').call({
        'slotId': slotId,
      });
      print('✅ STEP 2 PASSED');

      print('✅ PARKING SLOT DELETION: COMPLETE');
    } catch (e) {
      print('❌ ERROR: $e');
      throw Exception('Failed to delete parking slot: $e');
    }
  }

  // ============================================================================
  // VEHICLE REGISTRATION OPERATIONS
  // ============================================================================

  /// Register a new vehicle
  Future<String> registerVehicle({
    required String vehicleNumber,
    required String vehicleType,
    required String userId,
    required String buildingId,
    String? color,
  }) async {
    try {
      print('🔵 VEHICLE REGISTRATION: Starting...');

      // STEP 1: Validate Admin
      print('🔐 STEP 1: Validating admin...');
      final adminId = _adminService.getCurrentAdminId();
      if (adminId == null) throw Exception('Admin not logged in');
      print('✅ STEP 1 PASSED');

      // STEP 2: Validate data
      print('📋 STEP 2: Validating vehicle data...');
      if (vehicleNumber.isEmpty || vehicleType.isEmpty) {
        throw Exception('Vehicle number and type are required');
      }
      final normalizedVehicleType = _normalizeParkingCategory(vehicleType);
      print('✅ STEP 2 PASSED');

      // STEP 3: Create vehicle
      print('📝 STEP 3: Registering vehicle...');
      final adminProfile = await _adminService.getAdminProfile();
      final buildingIds = await _adminService.getAdminBuildingIds();

      final docRef = await _firestore.collection(_vehiclesCollection).add({
        'vehicleNumber': vehicleNumber,
        'plateNumber': vehicleNumber,
        'vehicleType': normalizedVehicleType,
        'type': normalizedVehicleType,
        'userId': userId,
        'buildingId': buildingId,
        'color': color ?? '',
        'registrationDate': FieldValue.serverTimestamp(),
        // Multi-tenancy fields
        'adminId': adminId,
        'communityId': _adminService.requireCurrentCommunityId(),
        'buildingIds': buildingIds,
        'adminName': adminProfile?['name'] ?? '',
        'adminEmail': adminProfile?['email'] ?? '',
        'adminPhone': adminProfile?['phone'] ?? '',
        'organization': adminProfile?['organization'] ?? '',
        'createdAt': FieldValue.serverTimestamp(),
        'updatedAt': FieldValue.serverTimestamp(),
      });
      print('✅ STEP 3 PASSED');

      print('✅ VEHICLE REGISTRATION: COMPLETE');
      return docRef.id;
    } catch (e) {
      print('❌ ERROR: $e');
      throw Exception('Failed to register vehicle: $e');
    }
  }

  /// Get all registered vehicles
  Stream<List<VehicleModel>> getVehicles() {
    final adminId = _adminService.getCurrentAdminId();
    if (adminId == null) return Stream.value([]);

    return _firestore
        .collection(_vehiclesCollection)
        .where(
          'communityId',
          isEqualTo: _adminService.requireCurrentCommunityId(),
        )
        .snapshots()
        .map((snapshot) {
          return snapshot.docs
              .map((doc) => VehicleModel.fromFirestore(doc))
              .toList();
        });
  }

  /// Get vehicles for a specific user
  Stream<List<VehicleModel>> getUserVehicles(String userId) {
    return _firestore
        .collection(_vehiclesCollection)
        .where('userId', isEqualTo: userId)
        .snapshots()
        .map((snapshot) {
          return snapshot.docs
              .map((doc) => VehicleModel.fromFirestore(doc))
              .toList();
        });
  }

  /// Update vehicle
  Future<void> updateVehicle(
    String vehicleId, {
    String? vehicleNumber,
    String? color,
  }) async {
    try {
      final updates = <String, dynamic>{
        'updatedAt': FieldValue.serverTimestamp(),
      };
      if (vehicleNumber != null) {
        updates['vehicleNumber'] = vehicleNumber;
        updates['plateNumber'] = vehicleNumber;
      }
      if (color != null) updates['color'] = color;

      await _firestore
          .collection(_vehiclesCollection)
          .doc(vehicleId)
          .update(updates);
    } catch (e) {
      throw Exception('Failed to update vehicle: $e');
    }
  }

  /// Delete vehicle
  Future<void> deleteVehicle(String vehicleId) async {
    try {
      await _firestore.collection(_vehiclesCollection).doc(vehicleId).delete();
    } catch (e) {
      throw Exception('Failed to delete vehicle: $e');
    }
  }

  // ============================================================================
  // PARKING ASSIGNMENT OPERATIONS
  // ============================================================================

  Future<Map<String, dynamic>> allocateParkingSlotToFlat({
    required String slotId,
    required String flatId,
    String? vehicleId,
  }) async {
    final result = await _functions.httpsCallable('allocateParkingSlot').call({
      'slotId': slotId,
      'flatId': flatId,
      if (vehicleId != null && vehicleId.trim().isNotEmpty)
        'vehicleId': vehicleId.trim(),
    });
    return _callableResponse(result.data, 'allocateParkingSlot');
  }

  Future<Map<String, dynamic>> setParkingSlotVehicleAssociation({
    required String slotId,
    String? vehicleId,
  }) async {
    final result = await _functions
        .httpsCallable('setParkingSlotVehicleAssociation')
        .call({
          'slotId': slotId,
          if (vehicleId != null && vehicleId.trim().isNotEmpty)
            'vehicleId': vehicleId.trim(),
        });
    return _callableResponse(result.data, 'setParkingSlotVehicleAssociation');
  }

  Future<Map<String, dynamic>> unallocateParkingSlot(String slotId) async {
    final result = await _functions.httpsCallable('unallocateParkingSlot').call({
      'slotId': slotId,
    });
    return _callableResponse(result.data, 'unallocateParkingSlot');
  }

  /// Assign vehicle to parking slot
  Future<void> assignVehicleToSlot({
    required String slotId,
    required String vehicleId,
    required String userId,
  }) async {
    try {
      print('🔵 PARKING ASSIGNMENT: Starting...');

      // STEP 1: Validate Admin
      print('🔐 STEP 1: Validating admin...');
      final adminId = _adminService.getCurrentAdminId();
      if (adminId == null) throw Exception('Admin not logged in');
      print('✅ STEP 1 PASSED');

      // STEP 2: Resolve resident flat for flat-based allocation
      print('📋 STEP 2: Resolving resident unit...');
      final flatId = await _resolveResidentFlatId(userId);
      print('✅ STEP 2 PASSED');

      // STEP 3: Allocate slot to flat with optional vehicle association
      print('📝 STEP 3: Allocating slot via backend callable...');
      final payload = await allocateParkingSlotToFlat(
        slotId: slotId,
        flatId: flatId,
        vehicleId: vehicleId,
      );
      final slotNumber = payload['slotNumber']?.toString() ?? 'Unknown';
      final vehicleNumber = payload['vehicleNumber']?.toString() ?? 'Unknown';
      final recipientId =
          payload['userId']?.toString() ?? payload['residentUserId']?.toString();
      print('✅ STEP 3 PASSED');

      // STEP 4: Notify Resident (best effort)
      print('🔔 STEP 4: Notifying resident...');
      try {
        if (recipientId != null && recipientId.trim().isNotEmpty) {
          await _notificationService.createNotification(
            title: 'Parking Slot Assigned',
            message:
                'Your vehicle $vehicleNumber has been assigned to slot $slotNumber',
            type: NotificationType.security,
            priority: NotificationPriority.high,
            recipientId: recipientId,
            metadata: {
              'slotId': slotId,
              'vehicleId': vehicleId,
              'slotNumber': slotNumber,
              'vehicleNumber': vehicleNumber,
            },
          );
          print('✅ STEP 4 PASSED: Resident notified');
        }
      } catch (notificationError) {
        print(
          '⚠️ STEP 4 WARNING: Failed to send notification: $notificationError',
        );
      }

      print('✅ PARKING ASSIGNMENT: COMPLETE');
    } catch (e) {
      print('❌ ERROR: $e');
      throw Exception('Failed to assign vehicle: $e');
    }
  }

  /// Remove vehicle from parking slot
  Future<void> removeVehicleFromSlot(String slotId) async {
    try {
      print('🔵 REMOVE VEHICLE FROM SLOT: Starting...');

      // STEP 1: Validate Admin
      print('🔐 STEP 1: Validating admin...');
      final adminId = _adminService.getCurrentAdminId();
      if (adminId == null) throw Exception('Admin not logged in');
      print('✅ STEP 1 PASSED');

      // STEP 2: Unallocate slot from flat
      print('📋 STEP 2: Clearing slot allocation...');
      final payload = await unallocateParkingSlot(slotId);
      final slotNumber = payload['slotNumber']?.toString() ?? 'Unknown';
      final userId = payload['previousResidentUserId']?.toString();
      print('✅ STEP 2 PASSED');

      // STEP 3: Notify Resident (best effort)
      print('🔔 STEP 3: Notifying resident...');
      if (userId != null && userId.trim().isNotEmpty) {
        try {
          await _notificationService.createNotification(
            title: 'Parking Slot Cleared',
            message: 'Your vehicle has been removed from slot $slotNumber',
            type: NotificationType.security,
            priority: NotificationPriority.medium,
            recipientId: userId,
            metadata: {'slotId': slotId, 'slotNumber': slotNumber},
          );
          print('✅ STEP 3 PASSED: Resident notified');
        } catch (notificationError) {
          print(
            '⚠️ STEP 3 WARNING: Failed to send notification: $notificationError',
          );
        }
      }

      print('✅ REMOVE VEHICLE FROM SLOT: COMPLETE');
    } catch (e) {
      print('❌ ERROR: $e');
      throw Exception('Failed to remove vehicle: $e');
    }
  }

  // ============================================================================
  // PARKING VIOLATION OPERATIONS
  // ============================================================================

  /// Report parking violation
  Future<String> reportViolation({
    required String slotId,
    required String vehicleNumber,
    required String violationType,
    required String buildingId,
    String? description,
    double? fineAmount,
  }) async {
    try {
      print('🔵 PARKING VIOLATION REPORT: Starting...');

      // STEP 1: Validate Admin
      print('🔐 STEP 1: Validating admin...');
      final adminId = _adminService.getCurrentAdminId();
      if (adminId == null) throw Exception('Admin not logged in');
      print('✅ STEP 1 PASSED');

      // STEP 2: Validate data
      print('📋 STEP 2: Validating violation data...');
      if (vehicleNumber.isEmpty || violationType.isEmpty) {
        throw Exception('Vehicle number and violation type are required');
      }
      print('✅ STEP 2 PASSED');

      // STEP 3: Create violation record
      print('📝 STEP 3: Creating violation record...');
      final adminProfile = await _adminService.getAdminProfile();
      final buildingIds = await _adminService.getAdminBuildingIds();

      final docRef = await _firestore
          .collection(_parkingViolationsCollection)
          .add({
            'slotId': slotId,
            'vehicleNumber': vehicleNumber,
            'violationType': violationType,
            'buildingId': buildingId,
            'description': description ?? '',
            'fineAmount': fineAmount ?? 0.0,
            'status': 'pending',
            'reportedAt': FieldValue.serverTimestamp(),
            // Multi-tenancy fields
            'adminId': adminId,
            'communityId': _adminService.requireCurrentCommunityId(),
            'buildingIds': buildingIds,
            'adminName': adminProfile?['name'] ?? '',
            'adminEmail': adminProfile?['email'] ?? '',
            'adminPhone': adminProfile?['phone'] ?? '',
            'organization': adminProfile?['organization'] ?? '',
            'createdAt': FieldValue.serverTimestamp(),
            'updatedAt': FieldValue.serverTimestamp(),
          });
      print('✅ STEP 3 PASSED');

      // STEP 4: Notify Residents (if vehicle owner found)
      print('🔔 STEP 4: Notifying residents...');
      try {
        // Try to find vehicle owner
        final vehicleQuery = await _firestore
            .collection(_vehiclesCollection)
            .where('vehicleNumber', isEqualTo: vehicleNumber)
            .limit(1)
            .get();

        if (vehicleQuery.docs.isNotEmpty) {
          final vehicleData = vehicleQuery.docs.first.data();
          final userId = vehicleData['userId'];

          if (userId != null) {
            await _notificationService.createNotification(
              title: 'Parking Violation Reported',
              message:
                  'A parking violation has been reported for your vehicle $vehicleNumber. Fine: ₹${fineAmount?.toStringAsFixed(2) ?? '0.00'}',
              type: NotificationType.security,
              priority: NotificationPriority.high,
              recipientId: userId,
              metadata: {
                'violationId': docRef.id,
                'vehicleNumber': vehicleNumber,
                'violationType': violationType,
                'fineAmount': fineAmount ?? 0.0,
              },
            );
          }
        }
        print('✅ STEP 4 PASSED: Residents notified');
      } catch (notificationError) {
        print(
          '⚠️ STEP 4 WARNING: Failed to send notification: $notificationError',
        );
      }

      print('✅ PARKING VIOLATION REPORT: COMPLETE');
      return docRef.id;
    } catch (e) {
      print('❌ ERROR: $e');
      throw Exception('Failed to report violation: $e');
    }
  }

  /// Get parking violations
  Stream<List<ParkingViolationModel>> getViolations() {
    final adminId = _adminService.getCurrentAdminId();
    if (adminId == null) return Stream.value([]);

    return _firestore
        .collection(_parkingViolationsCollection)
        .where(
          'communityId',
          isEqualTo: _adminService.requireCurrentCommunityId(),
        )
        .where('status', isEqualTo: 'pending')
        .snapshots()
        .map((snapshot) {
          final violations = snapshot.docs
              .map((doc) => ParkingViolationModel.fromFirestore(doc))
              .toList();
          // Sort locally by reportedAt (newest first)
          violations.sort(
            (a, b) => (b.reportedAt ?? DateTime.now()).compareTo(
              a.reportedAt ?? DateTime.now(),
            ),
          );
          return violations;
        });
  }

  /// Resolve violation
  Future<void> resolveViolation(String violationId) async {
    try {
      await _firestore
          .collection(_parkingViolationsCollection)
          .doc(violationId)
          .update({
            'status': 'resolved',
            'updatedAt': FieldValue.serverTimestamp(),
          });
    } catch (e) {
      throw Exception('Failed to resolve violation: $e');
    }
  }
}

// ============================================================================
// MODELS
// ============================================================================

class ParkingSlotModel {
  final String id;
  final String slotNumber;
  final String slotType;
  final String buildingId;
  final String status; // Legacy alias: 'vacant' or 'occupied'
  final String allocationStatus; // Canonical: 'assigned' or 'unassigned'
  final String? allocatedFlatId;
  final String? allocatedUnitLabel;
  final String? allocatedBuildingId;
  final String? vehicleId;
  final String? vehicleNumber;
  final String? userId;
  final String? residentUserId;
  final String notes;
  final DateTime? createdAt;

  ParkingSlotModel({
    required this.id,
    required this.slotNumber,
    required this.slotType,
    required this.buildingId,
    required this.status,
    required this.allocationStatus,
    this.allocatedFlatId,
    this.allocatedUnitLabel,
    this.allocatedBuildingId,
    this.vehicleId,
    this.vehicleNumber,
    this.userId,
    this.residentUserId,
    this.notes = '',
    this.createdAt,
  });

  factory ParkingSlotModel.fromFirestore(DocumentSnapshot doc) {
    final data = doc.data() as Map<String, dynamic>;
    return ParkingSlotModel(
      id: doc.id,
      slotNumber: data['slotNumber'] ?? '',
      slotType: data['slotType'] ?? '',
      buildingId: data['buildingId'] ?? '',
      status: data['status'] ?? 'vacant',
      allocationStatus:
          (data['allocationStatus'] ?? (data['status'] == 'occupied'
                  ? 'assigned'
                  : 'unassigned'))
              .toString(),
      allocatedFlatId: data['allocatedFlatId'] ?? data['flatId'] ?? data['unitId'],
      allocatedUnitLabel: data['allocatedUnitLabel'],
      allocatedBuildingId: data['allocatedBuildingId'],
      vehicleId: data['vehicleId'],
      vehicleNumber: data['vehicleNumber'] ?? data['plateNumber'],
      userId: data['userId'],
      residentUserId: data['residentUserId'],
      notes: data['notes'] ?? '',
      createdAt: (data['createdAt'] as Timestamp?)?.toDate(),
    );
  }

  String get canonicalSlotType {
    final normalized = slotType.trim().toLowerCase();
    if (normalized == 'car') return 'Car';
    if (normalized == 'bike' ||
        normalized == 'scooter' ||
        normalized == 'two wheeler' ||
        normalized == 'twowheeler') {
      return 'Two Wheeler';
    }
    return slotType.trim().isEmpty ? 'Two Wheeler' : slotType.trim();
  }

  bool get isAssigned =>
      allocationStatus.toLowerCase() == 'assigned' ||
      status.toLowerCase() == 'occupied';

  bool get isOccupied =>
      allocationStatus.toLowerCase() == 'assigned' ||
      status.toLowerCase() == 'occupied';
}

class ParkingSlotDetailModel {
  final ParkingSlotModel slot;
  final VehicleModel? vehicle;
  final Map<String, dynamic>? userDetails;

  ParkingSlotDetailModel({required this.slot, this.vehicle, this.userDetails});

  String get ownerName => userDetails?['name'] ?? 'Unknown';
  String get ownerPhone => residentDisplayPhone(userDetails);
  String get ownerEmail => userDetails?['email'] ?? '';
}

class VehicleModel {
  final String id;
  final String vehicleNumber;
  final String vehicleType;
  final String userId;
  final String buildingId;
  final String? flatId;
  final String? unitId;
  final String? assignedFlatId;
  final List<String> authorizedFlatIds;
  final List<String> authorizedUnitIds;
  final List<String> authorizedFlats;
  final String color;
  final DateTime? registrationDate;

  VehicleModel({
    required this.id,
    required this.vehicleNumber,
    required this.vehicleType,
    required this.userId,
    required this.buildingId,
    this.flatId,
    this.unitId,
    this.assignedFlatId,
    this.authorizedFlatIds = const [],
    this.authorizedUnitIds = const [],
    this.authorizedFlats = const [],
    this.color = '',
    this.registrationDate,
  });

  factory VehicleModel.fromFirestore(DocumentSnapshot doc) {
    final data = doc.data() as Map<String, dynamic>;
    return VehicleModel(
      id: doc.id,
      vehicleNumber: data['vehicleNumber'] ?? data['plateNumber'] ?? '',
      vehicleType: data['vehicleType'] ?? data['type'] ?? '',
      userId: data['userId'] ?? '',
      buildingId: data['buildingId'] ?? '',
      flatId: data['flatId']?.toString(),
      unitId: data['unitId']?.toString(),
      assignedFlatId: data['assignedFlatId']?.toString(),
      authorizedFlatIds: _parseStringList(data['authorizedFlatIds']),
      authorizedUnitIds: _parseStringList(data['authorizedUnitIds']),
      authorizedFlats: _parseStringList(data['authorizedFlats']),
      color: data['color'] ?? '',
      registrationDate: (data['registrationDate'] as Timestamp?)?.toDate(),
    );
  }

  static List<String> _parseStringList(dynamic raw) {
    if (raw is! List) return const [];
    return raw
        .map((item) => item?.toString().trim() ?? '')
        .where((item) => item.isNotEmpty)
        .toList();
  }

  String get canonicalVehicleType {
    final normalized = vehicleType.trim().toLowerCase();
    if (normalized == 'car') return 'Car';
    if (normalized == 'bike' ||
        normalized == 'scooter' ||
        normalized == 'two wheeler' ||
        normalized == 'twowheeler') {
      return 'Two Wheeler';
    }
    return vehicleType.trim().isEmpty ? 'Two Wheeler' : vehicleType.trim();
  }
}

class ParkingViolationModel {
  final String id;
  final String slotId;
  final String vehicleNumber;
  final String violationType;
  final String buildingId;
  final String description;
  final double fineAmount;
  final String status;
  final DateTime? reportedAt;

  ParkingViolationModel({
    required this.id,
    required this.slotId,
    required this.vehicleNumber,
    required this.violationType,
    required this.buildingId,
    this.description = '',
    this.fineAmount = 0.0,
    this.status = 'pending',
    this.reportedAt,
  });

  factory ParkingViolationModel.fromFirestore(DocumentSnapshot doc) {
    final data = doc.data() as Map<String, dynamic>;
    return ParkingViolationModel(
      id: doc.id,
      slotId: data['slotId'] ?? '',
      vehicleNumber: data['vehicleNumber'] ?? '',
      violationType: data['violationType'] ?? '',
      buildingId: data['buildingId'] ?? '',
      description: data['description'] ?? '',
      fineAmount: (data['fineAmount'] as num?)?.toDouble() ?? 0.0,
      status: data['status'] ?? 'pending',
      reportedAt: (data['reportedAt'] as Timestamp?)?.toDate(),
    );
  }
}
