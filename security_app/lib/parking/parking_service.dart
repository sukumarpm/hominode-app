import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import '../models/security_user_model.dart';
import 'parking_data.dart';

class ParkingVerificationService {
  Stream<ParkingVerificationData> watch() => Stream.multi((out) {
    final auth = FirebaseAuth.instance, db = FirebaseFirestore.instance;
    StreamSubscription<dynamic>? profile, community;
    final reads = <StreamSubscription<dynamic>>[];
    var revision = 0, epoch = 0;
    var active = true;
    void clearReads() {
      epoch++;
      for (final s in reads) {
        unawaited(s.cancel());
      }
      reads.clear();
    }

    void fail(Object error) {
      if (!active) return;
      revision++;
      clearReads();
      out.addError(error);
    }

    final session = auth.userChanges().listen((user) async {
      final loginVersion = ++revision;
      clearReads();
      out.add(const ParkingVerificationData([], [], loading: true));
      await profile?.cancel();
      await community?.cancel();
      if (!active || loginVersion != revision) return;
      if (user == null) {
        fail(StateError('Sign in to verify parking.'));
        return;
      }
      profile = db.collection('securityStaff').doc(user.uid).snapshots().listen(
        (snapshot) async {
          final version = ++revision;
          clearReads();
          out.add(const ParkingVerificationData([], [], loading: true));
          await community?.cancel();
          try {
            final staff = SecurityUserModel.fromFirestore(snapshot);
            final token = await user.getIdTokenResult();
            if (!active || version != revision) return;
            if (!staff.isValidSecurityProfile ||
                !staff.matchesVerifiedPhone(
                  expectedUid: user.uid,
                  phone: user.phoneNumber ?? '',
                ) ||
                token.signInProvider != 'phone') {
              throw StateError('Security access could not be verified.');
            }
            community = db
                .collection('communities')
                .doc(staff.communityId)
                .snapshots()
                .listen((c) {
                  if (!active || version != revision) return;
                  clearReads();
                  final readEpoch = epoch;
                  if (c.data()?['isActive'] != true) {
                    fail(StateError('Community is unavailable.'));
                    return;
                  }
                  final results = <String, List<Map<String, dynamic>>>{};
                  var failed = false;
                  for (final name in ['parkingSlots', 'vehicles']) {
                    Query<Map<String, dynamic>> q = db
                        .collection(name)
                        .where('communityId', isEqualTo: staff.communityId);
                    if ((staff.buildingId ?? '').isNotEmpty) {
                      q = q.where('buildingId', isEqualTo: staff.buildingId);
                    }
                    reads.add(
                      q.snapshots().listen(
                        (snap) {
                          if (!active ||
                              failed ||
                              version != revision ||
                              readEpoch != epoch) {
                            return;
                          }
                          results[name] = snap.docs
                              .map((d) => {...d.data(), '_id': d.id})
                              .toList();
                          if (results.length == 2) {
                            out.add(
                              ParkingVerificationData(
                                results['parkingSlots']!
                                    .map(
                                      (d) => ParkingRecord(text(d['_id']), d),
                                    )
                                    .toList(),
                                results['vehicles']!,
                              ),
                            );
                          }
                        },
                        onError: (Object e) {
                          failed = true;
                          fail(e);
                        },
                      ),
                    );
                  }
                }, onError: fail);
          } catch (e) {
            if (version == revision) fail(e);
          }
        },
        onError: fail,
      );
    }, onError: fail);
    out.onCancel = () async {
      active = false;
      revision++;
      clearReads();
      await profile?.cancel();
      await community?.cancel();
      await session.cancel();
    };
  });
}
