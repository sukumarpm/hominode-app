// Firestore query doubles let tests control network completion without production hooks.
// ignore_for_file: subtype_of_sealed_class

import 'dart:async';

import 'package:admin_app/models/admin_profile.dart';
import 'package:admin_app/services/admin_tenant_context.dart';
import 'package:admin_app/widgets/create_monthly_bill_modal.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/admin_test_localization.dart';

class _Store extends Fake implements FirebaseFirestore {
  final data = FakeFirebaseFirestore();
  Completer<void>? gate;
  @override
  CollectionReference<Map<String, dynamic>> collection(String path) =>
      path == 'flats' || path == 'users'
      ? _Collection(data.collection(path), () => gate?.future ?? Future.value())
      : data.collection(path);
}

class _Query extends Fake implements Query<Map<String, dynamic>> {
  _Query(this.query, this.wait);
  final Query<Map<String, dynamic>> query;
  final Future<void> Function() wait;
  @override
  dynamic noSuchMethod(Invocation call) {
    if (call.memberName == #where) {
      return _Query(
        query.where(
          call.positionalArguments.first,
          isEqualTo: call.namedArguments[#isEqualTo],
        ),
        wait,
      );
    }
    return super.noSuchMethod(call);
  }

  @override
  Future<QuerySnapshot<Map<String, dynamic>>> get([GetOptions? options]) async {
    await wait();
    return query.get(options);
  }
}

class _Collection extends _Query
    implements CollectionReference<Map<String, dynamic>> {
  _Collection(super.query, super.wait);
}

void main() {
  setUpAll(initializeAdminTestLocalization);
  Future<void> openPicker(WidgetTester tester, _Store db) async {
    tester.view.physicalSize = const Size(1000, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    AdminTenantContext.instance.initialize(
      const AdminProfile(
        uid: 'admin',
        phoneNumber: '+639171234567',
        role: 'admin',
        isActive: true,
        authorizedCommunityIds: ['A'],
      ),
    );
    await db.data.collection('buildings').doc('pulse').set({
      'communityId': 'A',
      'name': 'Pulse',
    });
    await tester.pumpWidget(
      localizedAdminTestApp(
        Scaffold(
          body: CreateMonthlyBillModal(firestore: db, onGenerate: (_) {}),
        ),
        designSize: const Size(1000, 1600),
      ),
    );
    await tester.pumpAndSettle();
    Future<void> tap(String label) async {
      final finder = find.text(label).last;
      await tester.ensureVisible(finder);
      await tester.tap(finder);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
    }

    await tap('All Residents');
    await tap('Specific Units');
    await tap('Choose building...');
    await tap('Pulse');
    await tap('Select units');
  }

  testWidgets('open unit picker updates from loading to scoped results', (
    tester,
  ) async {
    final db = _Store()..gate = Completer<void>();
    await db.data.collection('flats').doc('one').set({
      'communityId': 'A',
      'buildingId': 'pulse',
      'flatLabel': 'A-101',
      'floor': 1,
      'status': 'occupied',
      'residentUserId': 'resident-one',
    });
    await db.data.collection('flats').doc('foreign').set({
      'communityId': 'B',
      'buildingId': 'pulse',
      'flatLabel': 'B-101',
      'status': 'occupied',
      'residentUserId': 'foreign-resident',
    });
    await db.data.collection('flats').doc('other').set({
      'communityId': 'A',
      'buildingId': 'other',
      'flatLabel': 'A-201',
      'status': 'occupied',
      'residentUserId': 'resident-other',
    });
    await db.data.collection('users').doc('resident-one').set({
      'uid': 'resident-one',
      'role': 'resident',
      'communityId': 'A',
      'buildingId': 'pulse',
      'flatId': 'one',
      'name': 'Ada Resident',
      'phoneNumber': '+639171111111',
      'isActive': true,
      'approvalStatus': 'approved',
      'status': 'active',
    });
    await openPicker(tester, db);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    db.gate!.complete();
    await tester.pumpAndSettle();
    expect(find.text('A-101'), findsOneWidget);
    expect(find.text('one'), findsNothing);
    expect(find.text('foreign'), findsNothing);
    expect(find.text('other'), findsNothing);
    expect(find.byType(CircularProgressIndicator), findsNothing);
  });

  testWidgets('searches eligible units by label, name and registered phone', (
    tester,
  ) async {
    final db = _Store();
    await db.data.collection('flats').doc('one').set({
      'communityId': 'A',
      'buildingId': 'pulse',
      'unitNumber': 'Tower 1 / 101',
      'status': 'occupied',
      'residentUserId': 'resident-one',
    });
    await db.data.collection('users').doc('resident-one').set({
      'uid': 'resident-one',
      'role': 'resident',
      'communityId': 'A',
      'buildingId': 'pulse',
      'flatId': 'one',
      'name': 'Ada Lovelace',
      'phone': '+639171234567',
      'isActive': true,
      'approvalStatus': 'approved',
      'status': 'active',
    });
    await openPicker(tester, db);

    final search = find.byType(TextField).last;
    await tester.enterText(search, '101');
    await tester.pumpAndSettle();
    expect(find.text('Tower 1 / 101'), findsOneWidget);

    await tester.enterText(search, 'lovel');
    await tester.pumpAndSettle();
    expect(find.text('Tower 1 / 101'), findsOneWidget);

    await tester.enterText(search, '171234');
    await tester.pumpAndSettle();
    expect(find.text('Tower 1 / 101'), findsOneWidget);

    await tester.enterText(search, 'not-a-match');
    await tester.pumpAndSettle();
    expect(
      find.text('No eligible occupied units match your search.'),
      findsOneWidget,
    );
  });

  testWidgets('unnamed resident and missing unit label are safe', (
    tester,
  ) async {
    final db = _Store();
    await db.data.collection('flats').doc('internal-flat-doc-id').set({
      'communityId': 'A',
      'buildingId': 'pulse',
      'flatId': 'internal-flat-doc-id',
      'unitId': 'internal-unit-id',
      'status': 'occupied',
      'residentUserId': 'resident-no-name',
    });
    await db.data.collection('users').doc('resident-no-name').set({
      'uid': 'resident-no-name',
      'role': 'resident',
      'communityId': 'A',
      'buildingId': 'pulse',
      'flatId': 'internal-flat-doc-id',
      'phoneNumber': '+639179999999',
      'isActive': true,
      'approvalStatus': 'approved',
      'status': 'active',
    });
    await openPicker(tester, db);
    expect(find.text('Unit label unavailable'), findsWidgets);
    expect(find.text('Resident name unavailable'), findsOneWidget);
    expect(find.text('internal-flat-doc-id'), findsNothing);
    expect(find.text('internal-unit-id'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('vacant, ambiguous and unapproved units are not selectable', (
    tester,
  ) async {
    final db = _Store();
    await db.data.collection('flats').doc('vacant').set({
      'communityId': 'A',
      'buildingId': 'pulse',
      'flatLabel': 'V-100',
      'status': 'vacant',
    });
    await db.data.collection('flats').doc('ambiguous').set({
      'communityId': 'A',
      'buildingId': 'pulse',
      'flatLabel': 'A-200',
      'status': 'occupied',
      'residentUserId': 'resident-a',
      'residentUid': 'resident-b',
    });
    await db.data.collection('flats').doc('pending').set({
      'communityId': 'A',
      'buildingId': 'pulse',
      'flatLabel': 'P-300',
      'status': 'occupied',
      'residentUserId': 'resident-pending',
    });
    await db.data.collection('users').doc('resident-pending').set({
      'uid': 'resident-pending',
      'role': 'resident',
      'communityId': 'A',
      'buildingId': 'pulse',
      'flatId': 'pending',
      'name': 'Pending Resident',
      'isActive': true,
      'approvalStatus': 'pending',
      'status': 'active',
    });
    await openPicker(tester, db);
    expect(find.text('V-100'), findsNothing);
    expect(find.text('A-200'), findsNothing);
    expect(find.text('P-300'), findsNothing);
  });

  testWidgets('modal close dismissal releases keyboard focus', (tester) async {
    await tester.pumpWidget(
      localizedAdminTestApp(
        Scaffold(
          body: Builder(
            builder: (context) => ElevatedButton(
              onPressed: () =>
                  CreateMonthlyBillModal.show(context, onGenerate: (_) {}),
              child: const Text('Open bill modal'),
            ),
          ),
        ),
        designSize: const Size(1000, 1600),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Open bill modal'));
    await tester.pumpAndSettle();

    final fields = find.byType(TextFormField);
    expect(fields, findsWidgets);
    await tester.enterText(fields.first, '100');
    await tester.pump();
    expect(FocusManager.instance.primaryFocus?.hasFocus, isTrue);
    expect(tester.testTextInput.isVisible, isTrue);

    await tester.tap(find.bySemanticsLabel('Close').last);
    await tester.pumpAndSettle();
    expect(find.text('Create Monthly Bill'), findsNothing);
    expect(tester.testTextInput.isVisible, isFalse);
  });
  testWidgets(
    'unit query failure displays Retry and retry resolves to empty state',
    (tester) async {
      final db = _Store()..gate = Completer<void>();
      await openPicker(tester, db);
      db.gate!.completeError(
        FirebaseException(plugin: 'cloud_firestore', code: 'permission-denied'),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('Unable to load units'), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      db.gate = null;
      await tester.tap(find.text('Retry'));
      await tester.pumpAndSettle();
      expect(find.text('No flats found for this building'), findsOneWidget);
      expect(find.text('Retry'), findsNothing);
    },
  );
}
