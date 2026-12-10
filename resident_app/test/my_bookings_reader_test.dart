// Firebase SDK test doubles only.
// ignore_for_file: subtype_of_sealed_class

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:resident_app/src/services/my_bookings_reader.dart';

class _Db extends Fake implements FirebaseFirestore {
  final calls = <Object?>[];
  @override
  CollectionReference<Map<String, dynamic>> collection(String path) {
    calls.add(path);
    return _Collection(path, calls);
  }
}

class _Collection extends Fake
    implements CollectionReference<Map<String, dynamic>> {
  _Collection(this.collectionName, this.calls);
  final String collectionName;
  final List<Object?> calls;
  @override
  dynamic noSuchMethod(Invocation i) {
    if (i.memberName == #doc) {
      calls.add(i.positionalArguments.single);
      return _Doc(collectionName);
    }
    if (i.memberName == #where || i.memberName == #orderBy) {
      calls.add([
        i.positionalArguments.single,
        ...i.namedArguments.values.where((value) => value != null),
      ]);
      return this;
    }
    if (i.memberName == #snapshots) {
      return Stream<QuerySnapshot<Map<String, dynamic>>>.error(
        StateError('permission-denied'),
      );
    }
    return super.noSuchMethod(i);
  }
}

class _Doc extends Fake implements DocumentReference<Map<String, dynamic>> {
  _Doc(this.collectionName);
  final String collectionName;
  @override
  Future<DocumentSnapshot<Map<String, dynamic>>> get([
    GetOptions? options,
  ]) async => _Snapshot(collectionName);
}

class _Snapshot extends Fake implements DocumentSnapshot<Map<String, dynamic>> {
  _Snapshot(this.collectionName);
  final String collectionName;
  @override
  Map<String, dynamic> data() => collectionName == 'users'
      ? {'communityId': 'community'}
      : {'timeZone': 'Asia/Manila'};
}

void main() {
  Map<String, dynamic> booking([Map<String, dynamic> patch = const {}]) => {
    'date': DateTime.utc(2026, 12, 7, 16),
    'bookingDateKey': '2026-12-08',
    'bookingTimeZone': 'Asia/Manila',
    'timeSlot': '6:00 PM - 7:00 PM',
    'status': 'confirmed',
    'bookingType': 'daily',
    ...patch,
  };
  final noon = DateTime.utc(2026, 12, 8, 4);
  test('same-day future and ongoing slots remain upcoming until slot end', () {
    expect(bookingCategory(booking(), noon), 'upcoming');
    expect(
      bookingCategory(booking(), DateTime.utc(2026, 12, 8, 10, 30)),
      'upcoming',
    );
    expect(
      bookingCategory(booking(), DateTime.utc(2026, 12, 8, 11)),
      'completed',
    );
  });
  test('expiry classification uses the payment deadline or reported hold without mutating status', () {
    final b = booking({'status': 'pending', 'paymentStatus': 'awaiting_payment',
      'reservationExpiresAt': Timestamp.fromDate(noon)});
    expect(bookingCategory(b, noon.subtract(const Duration(milliseconds: 1))), 'upcoming');
    expect(bookingCategory(b, noon), 'expired');
    expect(bookingCategory({...b, 'status': 'expired'}, noon), 'expired');
    expect(bookingCategory({...b, 'status': 'confirmed', 'paymentStatus': 'paid'}, noon), 'upcoming');
    expect(bookingCategory({...b, 'status': 'cancelled'}, noon), 'cancelled');
    expect(bookingCategory({...b, 'paymentStatus': 'payment_reported',
      'bookingStartAt': Timestamp.fromDate(noon.add(const Duration(hours: 1)))}, noon), 'upcoming');
    expect(bookingCategory({...b, 'paymentStatus': 'payment_reported',
      'bookingStartAt': Timestamp.fromDate(noon)}, noon), 'expired');
    expect(b['status'], 'pending');
  });
  test('cancelled and completed never overlap regardless of date', () {
    for (final status in ['cancelled', 'canceled', 'rejected']) {
      expect(
        bookingCategory(
          booking({'status': status}),
          noon.add(const Duration(days: 2)),
        ),
        'cancelled',
      );
    }
    expect(
      bookingCategory(booking({'status': 'completed'}), noon),
      'completed',
    );
  });
  test(
    'community day differs from UTC day and overnight slots cross midnight',
    () {
      expect(
        bookingCategory(
          booking({'timeSlot': '01:00 - 02:00'}),
          DateTime.utc(2026, 12, 7, 16, 30),
        ),
        'upcoming',
      );
      expect(
        bookingCategory(
          booking({'timeSlot': '01:00 - 02:00'}),
          DateTime.utc(2026, 12, 7, 18),
        ),
        'completed',
      );
      expect(
        bookingCategory(
          booking({'timeSlot': '23:00 - 01:00'}),
          DateTime.utc(2026, 12, 8, 16, 30),
        ),
        'upcoming',
      );
      expect(
        bookingCategory(
          booking({'timeSlot': '23:00 - 01:00'}),
          DateTime.utc(2026, 12, 8, 17),
        ),
        'completed',
      );
    },
  );
  test(
    'packages use canonical expiry instead of their original daily slot',
    () {
      final package = booking({
        'bookingType': 'weekly',
        'subscriptionEndDate': Timestamp.fromDate(
          DateTime.utc(2026, 12, 14, 16),
        ),
        'validityDays': 7,
      });
      expect(
        bookingCategory(package, noon.add(const Duration(days: 5))),
        'upcoming',
      );
      expect(
        bookingCategory(package, DateTime.utc(2026, 12, 14, 16)),
        'completed',
      );
      package.remove('subscriptionEndDate');
      expect(
        bookingCategory(package, DateTime.utc(2026, 12, 14, 16)),
        'completed',
      );
    },
  );
  test('date-only legacy slots use day end; malformed timing is an error', () {
    expect(bookingCategory(booking({'timeSlot': 'Morning'}), noon), 'upcoming');
    expect(
      () => bookingCategory(booking({'date': null}), noon),
      throwsFormatException,
    );
    expect(
      () => bookingCategory(booking({'bookingTimeZone': null}), noon),
      throwsFormatException,
    );
  });
  test(
    'canonical query scopes authenticated UID and community and exposes stream errors',
    () async {
      final db = _Db();
      await expectLater(
        MyBookingsReader(firestore: db, currentUid: () => 'auth-uid').watch(),
        emitsError(isStateError),
      );
      expect(db.calls, [
        'users',
        'auth-uid',
        'communities',
        'community',
        'bookings',
        ['communityId', 'community'],
        ['userId', 'auth-uid'],
        ['date', true],
      ]);
    },
  );
  test('unauthenticated reads fail before accessing Firestore', () async {
    final db = _Db();
    await expectLater(
      MyBookingsReader(firestore: db, currentUid: () => null).watch(),
      emitsError(isStateError),
    );
    expect(db.calls, isEmpty);
  });
}
