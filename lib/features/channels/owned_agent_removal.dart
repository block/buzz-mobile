import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../../shared/profile/user_cache_provider.dart';
import '../../shared/profile/verified_profile_owner.dart';
import 'channel_management_provider.dart';

/// The roles from which the relay lets a person remove an agent they own,
/// outside a DM, and the roles that person must hold to do it.
const _eligibleRoles = {'owner', 'admin', 'member'};

/// Whether [viewer] may remove [target] as an agent they own outside a DM:
/// both hold an eligible role, and [verifiedOwner], from [target]'s signed
/// profile, is [viewer]. It is read last, so no signature check is queued
/// for a pair the roles rule out.
bool ownedAgentRolesAllow(
  ChannelMember? viewer,
  ChannelMember? target, {
  required String? Function() verifiedOwner,
}) =>
    viewer != null &&
    target != null &&
    viewer.pubkey.toLowerCase() != target.pubkey.toLowerCase() &&
    _eligibleRoles.contains(viewer.role) &&
    _eligibleRoles.contains(target.role) &&
    verifiedOwner()?.toLowerCase() == viewer.pubkey.toLowerCase();

/// [target]'s entry in a loaded [roster] when [ownedAgentRolesAllow] lets
/// [viewer] remove it.
ChannelMember? ownedAgentRemovable(
  AsyncValue<List<ChannelMember>> roster, {
  required String? viewer,
  required String target,
  required String? Function() verifiedOwner,
}) {
  if (viewer == null || roster.isLoading || roster.hasError) return null;
  final members = roster.asData?.value ?? const <ChannelMember>[];
  ChannelMember? find(String pubkey) => members
      .where((m) => m.pubkey.toLowerCase() == pubkey.toLowerCase())
      .firstOrNull;
  final member = find(target);
  return ownedAgentRolesAllow(
        find(viewer),
        member,
        verifiedOwner: verifiedOwner,
      )
      ? member
      : null;
}

/// The owner that [agent]'s signed profile attests, when it names [viewer]
/// and the background check has confirmed it; null otherwise, including
/// while that check is pending. Only a profile whose `auth` tag names
/// [viewer] is queued, and nothing is verified on the UI isolate.
final checkedAgentOwnerProvider = Provider.autoDispose
    .family<String?, ({String agent, String viewer})>((ref, args) {
      ref.watch(verifiedOwnersProvider);
      final evidence = ref.watch(
        userCacheProvider.select((cache) => cache[args.agent]?.ownerEvidence),
      );
      final namesViewer =
          evidence?.tags.any(
            (tag) =>
                tag.length > 1 &&
                tag[0] == 'auth' &&
                tag[1].toLowerCase() == args.viewer,
          ) ??
          false;
      if (!namesViewer) return null;
      final checked = checkedEvidenceOwner(evidence!, args.agent);
      if (checked == null) {
        ref.read(verifiedOwnersProvider.notifier).verify([evidence]);
      }
      return checked?.owner;
    });

/// Rechecks [ownedAgentRemovable] against fresh state after the person
/// confirms: the same signer, and [target] still removable in its role.
/// [container] outlives the row that asked, which a roster reload may
/// unmount while the confirmation is open.
bool ownedAgentStillRemovable(
  ProviderContainer container, {
  required String channelId,
  required String viewer,
  required ChannelMember target,
}) {
  final key = target.pubkey.toLowerCase();
  return container.read(currentPubkeyProvider)?.toLowerCase() == viewer &&
      ownedAgentRemovable(
            container.read(channelMembersProvider(channelId)),
            viewer: viewer,
            target: key,
            verifiedOwner: () => container.read(
              checkedAgentOwnerProvider((agent: key, viewer: viewer)),
            ),
          )?.role ==
          target.role;
}
