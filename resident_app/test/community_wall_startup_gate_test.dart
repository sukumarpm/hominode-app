import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:hominode_entitlements/hominode_entitlements.dart';
import 'package:resident_app/src/services/community_wall_entitlement_policy.dart';
import 'package:resident_app/src/services/community_wall_startup_gate.dart';

void main() {
  test(
    'entitlement callable completes before allowed Wall startup proceeds',
    () async {
      final sequence = <String>[];
      final entitlementRead = Completer<HominodeEntitlement?>();
      var feedRequests = 0;
      var moderationSubscriptions = 0;
      final statusFuture = verifyCommunityWallStartup(
        communityId: 'community-1',
        uid: 'resident-1',
        currentCommunityId: () => 'community-1',
        currentUid: () => 'resident-1',
        onAllowed: () {
          sequence.add('feed');
          feedRequests++;
          sequence.add('moderation-subscription');
          moderationSubscriptions++;
        },
        loadEntitlement: (id) {
          expect(id, 'community-1');
          sequence.add('entitlement');
          return entitlementRead.future;
        },
      );

      await Future<void>.delayed(Duration.zero);
      expect(sequence, ['entitlement']);
      expect(feedRequests, 0);
      entitlementRead.complete(_entitlement(enabled: true));
      final status = await statusFuture;
      expect(status, CommunityWallAccessStatus.allowed);
      expect(sequence, ['entitlement', 'feed', 'moderation-subscription']);
      expect(feedRequests, 1);
      expect(moderationSubscriptions, 1);
    },
  );

  test('denied entitlement prevents the feed request', () async {
    var feedRequests = 0;
    final status = await verifyCommunityWallStartup(
      communityId: 'community-1',
      uid: 'resident-1',
      currentCommunityId: () => 'community-1',
      currentUid: () => 'resident-1',
      onAllowed: () => feedRequests++,
      loadEntitlement: (_) async => _entitlement(enabled: false),
    );
    expect(status, CommunityWallAccessStatus.featureUnavailable);
    expect(feedRequests, 0);
  });

  for (final changedIdentity in ['community', 'logout']) {
    test(
      'drops a stale entitlement response after $changedIdentity change',
      () async {
        var communityId = 'community-1';
        String? uid = 'resident-1';
        final pending = Completer<HominodeEntitlement?>();
        var feedRequests = 0;
        final gate = verifyCommunityWallStartup(
          communityId: 'community-1',
          uid: 'resident-1',
          currentCommunityId: () => communityId,
          currentUid: () => uid,
          onAllowed: () => feedRequests++,
          loadEntitlement: (_) => pending.future,
        );
        await Future<void>.delayed(Duration.zero);
        if (changedIdentity == 'community') {
          communityId = 'community-2';
        } else {
          uid = null;
        }
        pending.complete(_entitlement(enabled: true));
        final status = await gate;
        expect(status, isNull);
        expect(feedRequests, 0);
      },
    );
  }
}

HominodeEntitlement _entitlement({required bool enabled}) =>
    HominodeEntitlement(
      communityId: 'community-1',
      planId: 'plus',
      status: HominodeSubscriptionStatus.active,
      features: {'communityWall': enabled},
      limits: const {},
    );
