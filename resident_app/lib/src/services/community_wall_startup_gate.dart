import 'package:hominode_entitlements/hominode_entitlements.dart';

import 'community_wall_entitlement_policy.dart';

/// Resolves the subscription gate only for the identity and tenant that opened it.
/// A null result means the async response became stale and must not open the Wall.
Future<CommunityWallAccessStatus?> verifyCommunityWallStartup({
  required String communityId,
  required String uid,
  required String? Function() currentCommunityId,
  required String? Function() currentUid,
  required Future<HominodeEntitlement?> Function(String communityId)
  loadEntitlement,
  required void Function() onAllowed,
}) async {
  if (currentCommunityId() != communityId || currentUid() != uid) return null;

  final entitlement = await loadEntitlement(communityId);

  if (currentCommunityId() != communityId || currentUid() != uid) return null;
  final status = CommunityWallEntitlementPolicy.evaluate(entitlement);
  if (status == CommunityWallAccessStatus.allowed) onAllowed();
  return status;
}
