import 'package:admin_app/services/admin_service.dart';
import 'package:admin_app/services/billing_service.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';

class _Admin extends Fake implements AdminService {
  @override
  String requireCurrentCommunityId() => 'A';
}

void main() {
  test(
    'targets use display placeholders, preserve IDs and reject ineligible assignments',
    () async {
      final db = FakeFirebaseFirestore();
      final service = BillingService(firestore: db, adminService: _Admin());
      await db.collection('buildings').doc('internal-building').set({
        'communityId': 'A',
        'buildingName': ' ',
        'name': 'Tower A',
      });
      await db.collection('buildings').doc('missing-building').set({
        'communityId': 'A',
      });
      final buildings = await service.loadAdditionalBillBuildings('A');
      expect(
        buildings.map((b) => b.label),
        containsAll(['Tower A', 'Building name unavailable']),
      );
      expect(buildings.map((b) => b.id), contains('missing-building'));
      for (final id in [
        'valid',
        'conflict',
        'multi',
        'malformed',
        'vacant',
        'pending',
        'inactive',
        'foreign',
        'wrong-building',
      ]) {
        await db.collection('flats').doc(id).set({
          'communityId': id == 'foreign' ? 'B' : 'A',
          'buildingId': 'internal-building',
          'status': id == 'vacant' ? 'vacant' : 'occupied',
          'residentUserId': id,
          if (id == 'conflict') 'residentUid': 'someone-else',
          if (id == 'multi') 'residentIds': [id, 'someone-else'],
          if (id == 'malformed') 'residentIds': 'invalid',
          if (id == 'valid') 'flatLabel': ' ',
        });
        await db.collection('users').doc(id).set({
          'uid': id,
          'role': 'resident',
          'communityId': 'A',
          'flatId': id,
          'buildingId': id == 'wrong-building' ? 'other' : 'internal-building',
          'isActive': id != 'inactive',
          'approvalStatus': id == 'pending' ? 'pending' : 'approved',
          'status': 'active',
          'name': ' ',
          'fullName': 'Ada Resident',
          'phone': '+639171111111',
          'phoneNumber': '+639172222222',
          'mobileNumber': '+639173333333',
        });
      }
      final units = await service.loadAdditionalBillUnits('A');
      expect(units.map((u) => u.id), ['valid']);
      expect(units.single.label, 'Unit label unavailable');
      expect(units.single.residentName, 'Ada Resident');
      expect(units.single.residentPhones, hasLength(3));
      await expectLater(service.loadAdditionalBillUnits('B'), throwsStateError);
      await expectLater(
        service.loadAdditionalBillBuildings('B'),
        throwsStateError,
      );
    },
  );
}
