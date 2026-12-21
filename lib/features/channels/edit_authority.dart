import 'dart:async';

import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:hooks_riverpod/misc.dart' show ProviderListenable;

import '../../shared/channels/edit_authority_evidence.dart';
import '../../shared/channels/message_edit_rules.dart';
import '../../shared/profile/user_cache_provider.dart';
import '../../shared/profile/verified_profile_owner.dart';
import '../../shared/relay/relay.dart';

/// Watches the evidence the cross-signer edits in [events] need, and asks
/// the user cache for the profiles that supply it. Call from a hook build.
///
/// The profiles are asked for on each connect while the edits show, so a
/// request that failed is made again. The cache skips authors it already
/// has a current answer for, with or without an attestation.
///
/// Nothing is watched for a timeline without such edits, so the relay is not
/// asked for its key and unrelated profile changes do not reformat it.
EditAuthority useEditAuthority(WidgetRef ref, List<NostrEvent> events) {
  final needs = useMemoized(() => editAuthorityNeeds(events), [events]);
  final authors = needs.authorKeysForOwnerLookup.join(',');
  final connected =
      authors.isNotEmpty &&
      ref.watch(
        relaySessionProvider.select(
          (session) => session.status == SessionStatus.connected,
        ),
      );
  useEffect(() {
    if (connected) {
      ref
          .read(userCacheProvider.notifier)
          .requestLinked(needs.authorKeysForOwnerLookup);
    }
    return null;
  }, [authors, connected]);
  return watchEditAuthorityFor(ref.watch, needs);
}

/// [useEditAuthority] for code that formats once, such as a notifier or an
/// action handler: reads the evidence held now through [read] (`ref.read`),
/// requests missing profiles without waiting for them, and starts no relay
/// key lookup.
EditAuthority readEditAuthority(
  T Function<T>(ProviderListenable<T> provider) read,
  List<NostrEvent> events,
) {
  final needs = editAuthorityNeeds(events);
  if (needs.authorKeysForOwnerLookup.isNotEmpty) {
    unawaited(
      read(userCacheProvider.notifier).preload(needs.authorKeysForOwnerLookup),
    );
  }
  final profiles = read(userCacheProvider);
  return (
    owners: {
      for (final author in needs.authorKeysForOwnerLookup)
        if (profiles[author]?.ownerEvidence case final evidence?)
          author: ?verifiedEvidenceOwner(evidence, author),
    },
    relayKey: needs.needsRelayKey ? readHeldEditRelayKey(read) : null,
  );
}

/// Checks ownership for the Edit and Delete actions.
/// Returns true if [viewer] is [author], or if [author]'s signed profile
/// verifies [viewer] as its owner.
/// If a restored profile names [viewer] as owner and lacks a signed copy,
/// requests the profile again and returns false.
/// Call when actions open so the check reads the latest cached profile.
bool readCanManageMessage(WidgetRef ref, String author, String? viewer) {
  final key = author.toLowerCase();
  final me = viewer?.toLowerCase();
  if (me == null) return false;
  if (key == me) return true;
  final profile = ref.read(userCacheProvider)[key];
  final evidence = profile?.ownerEvidence;
  if (evidence == null) {
    // A restored profile without its signed copy names this viewer: fetch
    // the profile again so a later menu can verify the owner.
    if (profile?.ownerPubkey == me) {
      ref.read(userCacheProvider.notifier).get(key);
    }
    return false;
  }
  return verifiedEvidenceOwner(evidence, key) == me;
}
