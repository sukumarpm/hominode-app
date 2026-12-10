import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:hominode_time/community_time.dart';
import 'facility_booking_info.dart';

DateTime? bookingInstant(Object? value) => value is Timestamp
    ? value.toDate()
    : value is DateTime
    ? value
    : null;

/// Classification uses community wall time, never the device's calendar day.
String bookingCategory(Map<String, dynamic> booking, DateTime now) {
  final status = (booking['status'] as String? ?? '').trim().toLowerCase();
  if (['cancelled', 'canceled', 'rejected'].contains(status)) {
    return 'cancelled';
  }
  if (facilityReservationExpired(booking, now)) return 'expired';
  if (status == 'completed') return 'completed';
  final zone = CommunityTime.canonical(booking['bookingTimeZone'] as String?);
  final date = bookingInstant(booking['date']);
  if (date == null) throw const FormatException('Booking date is missing.');
  final key =
      booking['bookingDateKey'] as String? ??
      CommunityTime.local(date, zone).substring(0, 10);
  final day = DateTime.parse('${key}T00:00:00Z');
  DateTime end;
  final package = [
    'weekly',
    'monthly',
    'yearly',
  ].contains(booking['bookingType']);
  if (package) {
    final expiry = bookingInstant(booking['subscriptionEndDate']);
    final days = booking['validityDays'] as int?;
    if (expiry == null && (days == null || days <= 0)) {
      throw const FormatException('Booking package validity is missing.');
    }
    final lastDay = day.add(Duration(days: days ?? 0));
    end =
        expiry ??
        CommunityTime.instant(
          '${lastDay.toIso8601String().substring(0, 10)}T00:00',
          zone,
        );
  } else {
    final times = RegExp(
      r'(\d{1,2}):(\d{2})\s*(AM|PM)?',
      caseSensitive: false,
    ).allMatches(booking['timeSlot'] as String? ?? '').toList();
    int minutes(RegExpMatch m) {
      var hour = int.parse(m[1]!);
      final minute = int.parse(m[2]!);
      final period = m[3]?.toUpperCase();
      if (minute > 59 ||
          hour > 24 ||
          (hour == 24 && minute != 0) ||
          (period != null && (hour < 1 || hour > 12))) {
        throw const FormatException('Invalid booking time slot.');
      }
      if (period != null) hour = hour % 12 + (period == 'PM' ? 12 : 0);
      return hour * 60 + minute;
    }

    // Legacy slots without a clock range remain active through the booking day.
    var endMinute = times.length >= 2 ? minutes(times.last) : 1440;
    if (times.length >= 2 && endMinute <= minutes(times.first)) {
      endMinute += 1440;
    }
    final wallEnd = day.add(Duration(minutes: endMinute));
    end = CommunityTime.instant(
      wallEnd.toIso8601String().substring(0, 16),
      zone,
    );
  }
  return now.isBefore(end) ? 'upcoming' : 'completed';
}

class MyBookingsReader {
  MyBookingsReader({
    FirebaseFirestore? firestore,
    String? Function()? currentUid,
  }) : _firestore = firestore ?? FirebaseFirestore.instance,
       _currentUid =
           currentUid ?? (() => FirebaseAuth.instance.currentUser?.uid);
  final FirebaseFirestore _firestore;
  final String? Function() _currentUid;

  Stream<List<Map<String, dynamic>>> watch() async* {
    final uid = _currentUid();
    if (uid == null) throw StateError('Sign in to load bookings.');
    final profile = await _firestore.collection('users').doc(uid).get();
    final communityId = profile.data()?['communityId'] as String?;
    if (communityId == null || communityId.isEmpty) {
      throw StateError('Unable to determine your community.');
    }
    final community = await _firestore
        .collection('communities')
        .doc(communityId)
        .get();
    final zone = CommunityTime.canonical(
      community.data()?['timeZone'] as String?,
    );
    if (_currentUid() != uid) throw StateError('Your booking session changed.');
    yield* _firestore
        .collection('bookings')
        .where('communityId', isEqualTo: communityId)
        .where('userId', isEqualTo: uid)
        .orderBy('date', descending: true)
        .snapshots()
        .map((snapshot) {
          if (_currentUid() != uid) {
            throw StateError('Your booking session changed.');
          }
          return snapshot.docs.map((doc) {
            final data = doc.data();
            final bookingZone = CommunityTime.canonical(
              data['bookingTimeZone'] as String? ?? zone,
            );
            final date = bookingInstant(data['date']);
            if (date == null) {
              throw const FormatException('Booking date is missing.');
            }
            final booking = <String, dynamic>{
              ...data,
              'id': doc.id,
              'bookingTimeZone': bookingZone,
              'date': CommunityTime.inZone(date, bookingZone),
              'amenityName': data['amenityName'] ?? 'Amenity',
              'numberOfPeople': data['numberOfPeople'] ?? 1,
              'status': data['status'] ?? 'pending',
              'bookingType': data['bookingType'] ?? 'daily',
              'timeSlot': data['timeSlot'] ?? '',
              'createdAt': CommunityTime.inZone(
                bookingInstant(data['createdAt']) ?? date,
                bookingZone,
              ),
            };
            // Surface malformed canonical timing as a retrieval error, not an empty tab.
            bookingCategory(booking, DateTime.now());
            return booking;
          }).toList();
        });
  }
}
