import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:hooks_riverpod/misc.dart' show ProviderListenable;

import '../../shared/channels/saved_message_store.dart';
import '../../shared/profile/user_cache_provider.dart';
import '../../shared/profile/verified_profile_owner.dart';
import '../../shared/relay/relay.dart';
import '../../shared/relay/relay_author_provider.dart';
import 'timeline_message.dart';

/// The signed evidence [formatTimeline] judges cross-signer edits with:
/// verified owners by author, and the relay's trusted signing key.
typedef EditAuthority = ({Map<String, String> owners, String? relayKey});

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
  final authors = needs.owners.join(',');
  final connected =
      authors.isNotEmpty &&
      ref.watch(
        relaySessionProvider.select(
          (session) => session.status == SessionStatus.connected,
        ),
      );
  useEffect(() {
    if (connected) {
      ref.read(userCacheProvider.notifier).requestLinked(needs.owners);
    }
    return null;
  }, [authors, connected]);
  return (
    owners: authors.isEmpty
        ? const <String, String>{}
        : ref.watch(_editOwnersProvider(authors)),
    relayKey: needs.relayKey ? ref.watch(editRelayKeyProvider) : null,
  );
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
  if (needs.owners.isNotEmpty) {
    unawaited(read(userCacheProvider.notifier).preload(needs.owners));
  }
  return _heldEditAuthority(read, needs);
}

EditAuthority _heldEditAuthority(
  T Function<T>(ProviderListenable<T> provider) read,
  EditAuthorityNeeds needs,
) {
  final profiles = read(userCacheProvider);
  return (
    owners: {
      for (final author in needs.owners)
        if (profiles[author]?.ownerEvidence case final evidence?)
          author: ?verifiedEvidenceOwner(evidence, author),
    },
    relayKey: needs.relayKey ? _heldRelayKey(read) : null,
  );
}

String? _heldRelayKey(T Function<T>(ProviderListenable<T> provider) read) =>
    read(_learnedRelayKeyProvider).value ??
    read(savedRelayAuthorProvider).value;

/// What is known about who may edit, for text that must not show until its
/// edits are settled: [unread] lists the authors whose profile the relay has
/// not given this session, or that could not be read, so an edit only their
/// owner could make is not settled. [authority] names no owner for them: a
/// profile restored at launch may name a former one.
typedef EditEvidence = ({EditAuthority authority, Set<String> unread});

/// The [EditEvidence] held now for the edits in [events]. Asks the relay for
/// nothing, and checks owner attestations off the UI isolate.
///
/// [absent] lists authors the relay just said it has no profile for. What is
/// held for them stands, as it does in their channel.
Future<EditEvidence> heldEditEvidence(
  Ref ref,
  List<NostrEvent> events, {
  Set<String> absent = const {},
}) async {
  final relayKey = _heldRelayKey(ref.read);
  final authors = editOwnerCandidates(events, relayKey);
  final profiles = ref.read(userCacheProvider);
  final cache = ref.read(userCacheProvider.notifier);
  final unread = {
    for (final author in authors)
      if (!cache.isCurrent(author) && !absent.contains(author)) author,
  };
  final read = authors.difference(unread);
  await ref.read(verifiedOwnersProvider.notifier).verify([
    for (final author in read) ?profiles[author]?.ownerEvidence,
  ]);
  return (
    authority: _heldEditAuthority(ref.read, (
      owners: read.toList(),
      relayKey: editAuthorityNeeds(events).relayKey,
    )),
    unread: unread,
  );
}

/// [heldEditEvidence] after loading what is not held yet: the relay's key
/// first, since it decides whose profiles can matter, then those profiles.
///
/// [query] reads the profiles. [whileWanted] runs the key lookup, which fails
/// once the future passed to it completes. The key stays null when it could
/// not be read or the relay names none.
Future<EditEvidence> loadEditEvidence(
  Ref ref,
  List<NostrEvent> events, {
  required Future<List<NostrEvent>> Function(NostrFilter filter) query,
  required Future<String?> Function(
    Future<String?> Function(Future<void> unwanted) lookUp,
  )
  whileWanted,
}) async {
  if (editAuthorityNeeds(events).relayKey && _heldRelayKey(ref.read) == null) {
    final learned = ref.read(_learnedRelayKeyProvider);
    try {
      learned.value = await whileWanted(
        (unwanted) => _lookUpRelayKey(ref, unwanted),
      );
    } catch (error) {
      debugPrint('Could not read the relay key an edit needs: $error');
    }
  }
  final held = await heldEditEvidence(ref, events);
  if (held.unread.isEmpty) return held;
  try {
    final found = await query(NostrFilters.profilesBatch([...held.unread]));
    if (await ref.read(userCacheProvider.notifier).admit(found)) {
      // A profile that came but could not be read stays unread: it may name
      // an owner.
      return await heldEditEvidence(
        ref,
        events,
        absent: held.unread.difference({
          for (final event in found) event.pubkey.toLowerCase(),
        }),
      );
    }
  } catch (error) {
    debugPrint('Could not read the profiles an edit needs: $error');
  }
  return held;
}

/// Asks the relay for its key. A failed lookup is retried, until [unwanted]
/// completes or for longer than a search should wait.
Future<String?> _lookUpRelayKey(Ref ref, Future<void> unwanted) async {
  final relay = ref.read(relayConfigProvider).baseUrl;
  final lookup = ref.listen(relayAuthorProvider(relay).future, (_, _) {});
  try {
    return await Future.any([
      lookup.read(),
      unwanted.then((_) => throw StateError('Relay key no longer wanted')),
    ]).timeout(const Duration(seconds: 8));
  } finally {
    lookup.close();
  }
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

/// Verified owners for comma-joined [authors]. Rebuilt only when one of
/// their verified owners changes, so a timeline reformats only then.
final _editOwnersProvider = Provider.autoDispose
    .family<Map<String, String>, String>(
      (ref, authors) => {
        for (final author in authors.split(','))
          author: ?ref.watch(verifiedProfileOwnerProvider(author)),
      },
    );

/// The relay key last read live for this identity and relay.
class _LearnedRelayKey {
  String? value;
}

/// One per identity and relay, so a key never outlives its community.
final _learnedRelayKeyProvider = Provider<_LearnedRelayKey>((ref) {
  ref.watch(
    relayConfigProvider.select((config) => (config.baseUrl, config.nsec)),
  );
  return _LearnedRelayKey();
});

/// The relay signing key trusted for edit attribution.
///
/// While connected, asks the relay (NIP-11); a key it returns replaces any
/// earlier one at once, as the saved-message store does on rotation. While
/// offline, reconnecting or reloading, keeps the key last read for this
/// identity and relay, else the key the saved-message store holds. Watch it
/// only when an edit needs it: watching while connected costs a request.
final editRelayKeyProvider = Provider.autoDispose<String?>((ref) {
  final learned = ref.watch(_learnedRelayKeyProvider);
  final saved = ref.watch(savedRelayAuthorProvider).value;
  final connected = ref.watch(
    relaySessionProvider.select(
      (session) => session.status == SessionStatus.connected,
    ),
  );
  if (connected) {
    final relay = ref.watch(
      relayConfigProvider.select((config) => config.baseUrl),
    );
    final live = ref.watch(relayAuthorProvider(relay)).value;
    if (live != null) learned.value = live;
  }
  return learned.value ?? saved;
});
