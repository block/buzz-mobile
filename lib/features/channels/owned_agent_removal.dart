import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../../shared/profile/verified_profile_owner.dart';
import 'channel_management_provider.dart';

/// The roles from which the relay lets a person remove an agent they own,
/// outside a DM, and the roles that person must hold to do it.
const _eligibleRoles = {'owner', 'admin', 'member'};

/// [target]'s roster entry when [viewer] may remove it as an agent they own
/// outside a DM: both hold an eligible role in a loaded roster, and
/// [verifiedOwner], from [target]'s signed profile, is [viewer].
ChannelMember? ownedAgentRemovable(
  AsyncValue<List<ChannelMember>> roster, {
  required String? viewer,
  required String target,
  required String? verifiedOwner,
}) {
  final key = target.toLowerCase();
  if (viewer == null ||
      key == viewer ||
      verifiedOwner?.toLowerCase() != viewer ||
      roster.isLoading ||
      roster.hasError) {
    return null;
  }
  final members = roster.asData?.value ?? const <ChannelMember>[];
  ChannelMember? find(String pubkey) =>
      members.where((m) => m.pubkey.toLowerCase() == pubkey).firstOrNull;
  final viewerRole = find(viewer)?.role;
  final member = find(key);
  return _eligibleRoles.contains(viewerRole) &&
          _eligibleRoles.contains(member?.role)
      ? member
      : null;
}

/// Rechecks [ownedAgentRemovable] against fresh state after the person
/// confirms: the same signer, and [target] still removable in its role.
bool ownedAgentStillRemovable(
  WidgetRef ref, {
  required String channelId,
  required String viewer,
  required ChannelMember target,
}) {
  final key = target.pubkey.toLowerCase();
  return ref.read(currentPubkeyProvider)?.toLowerCase() == viewer &&
      ownedAgentRemovable(
            ref.read(channelMembersProvider(channelId)),
            viewer: viewer,
            target: key,
            verifiedOwner: ref.read(verifiedProfileOwnerProvider(key)),
          )?.role ==
          target.role;
}
