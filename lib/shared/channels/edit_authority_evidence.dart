import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:hooks_riverpod/misc.dart' show ProviderListenable;

import '../profile/verified_profile_owner.dart';
import '../relay/relay.dart';
import '../relay/relay_author_provider.dart';
import 'message_edit_rules.dart';
import 'saved_message_store.dart';

/// Inputs used to validate edits signed by someone other than the target
/// event's signer. `owners` maps author keys to verified owner keys.
/// `relayKey` is the trusted relay signing key. [watchEditAuthority] watches
/// these inputs when the supplied edits need them. Callers that need to
/// fetch missing profiles do that separately.
typedef EditAuthority = ({Map<String, String> owners, String? relayKey});

/// Watches through [ref] the evidence the cross-signer edits in [events]
/// need, so the provider is built again when the evidence changes.
///
/// Asks for no profiles. A page that shows the events does.
///
/// Nothing is watched for events without such edits, so the relay is not
/// asked for its key and unrelated profile changes build nothing again.
EditAuthority watchEditAuthority(Ref ref, List<NostrEvent> events) =>
    watchEditAuthorityFor(ref.watch, editAuthorityNeeds(events));

/// [watchEditAuthority] for [needs] already computed, through [watch]: a
/// provider's or a widget's `ref.watch`.
EditAuthority watchEditAuthorityFor(
  T Function<T>(ProviderListenable<T> provider) watch,
  EditAuthorityNeeds needs,
) {
  final authors = needs.authorKeysForOwnerLookup.join(',');
  return (
    owners: authors.isEmpty
        ? const <String, String>{}
        : watch(_editOwnersProvider(authors)),
    relayKey: needs.needsRelayKey ? watch(editRelayKeyProvider) : null,
  );
}

/// The relay key [editRelayKeyProvider] would give without asking the
/// relay: the key last read for this identity and relay, else the key the
/// saved-message store holds. [read] is `ref.read`.
String? readHeldEditRelayKey(
  T Function<T>(ProviderListenable<T> provider) read,
) =>
    read(_learnedRelayKeyProvider).value ??
    read(savedRelayAuthorProvider).value;

/// Verified owners for comma-joined [authors]. Rebuilt only when one of
/// their verified owners changes, so what watches it is built again only
/// then.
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
