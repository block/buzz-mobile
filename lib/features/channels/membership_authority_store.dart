import 'package:flutter/foundation.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../../shared/relay/relay.dart';
import 'channel.dart';

/// A channel's NIP-MA membership authority as one copy of its kind:39000
/// carried it, with that event's own `created_at` and id. A null authority
/// is a removal; a null revision is a copy restored from disk.
typedef MembershipAuthorityCopy = ({
  String? authority,
  ({int createdAt, String id})? revision,
});

/// Whether revision [a] is newer than [b], as NIP-01 picks a replaceable
/// event: the higher `created_at`, then the lower id. Any revision is newer
/// than none.
bool isNewerMetadataRevision(
  ({int createdAt, String id})? a,
  ({int createdAt, String id})? b,
) =>
    a != null &&
    (b == null ||
        a.createdAt > b.createdAt ||
        (a.createdAt == b.createdAt && a.id.compareTo(b.id) < 0));

/// Whether [MembershipAuthorityStore] keeps a channel of [channelType] with
/// [labels]. DMs and Solo chats have no manager settings shows.
bool keepsMembershipAuthority(String channelType, List<String> labels) =>
    channelType != 'dm' &&
    !(channelType == 'stream' && labels.contains('buzz.solo'));

/// The newest membership authority accepted for the channels the user has
/// joined or opened: from joined channels in list reads, the directory's copy
/// of a joined channel, each channel's own metadata read, and the copy a
/// conversation opened with (a Search row, a link's read).
///
/// A later, older copy (a directory-only merge keeping a joined channel's
/// entry, the list dropping the channel when membership ends, a list or
/// directory row older than what a conversation opened with, or cached
/// details older than a fresh link) never brings back a manager the relay
/// has since replaced or removed. Once a channel is held, every list and
/// directory row for it is offered too, so it keeps the newest. Unvisited
/// unjoined directory channels are not kept: the held directory is their
/// copy. So it holds one small record per joined or opened channel, in
/// memory only, for one relay and signing identity, and never evicts.
class MembershipAuthorityStore {
  // Rows carry just this token so they cannot retain the whole store.
  final scope = Object();

  void acceptMetadata(NostrEvent event, ChannelData data) {
    if (!keepsMembershipAuthority(data.channelType, data.labels)) return;
    accept(data.id, (
      authority: data.membershipAuthority,
      revision: (createdAt: event.createdAt, id: event.id),
    ));
  }

  // A null entry tracks an opened snapshot until its first signed revision.
  final _copies = <String, MembershipAuthorityCopy?>{};
  bool tracks(String id) => _copies.containsKey(id);
  final _listeners = <String, List<VoidCallback>>{};

  /// The newest copy accepted for [channelId], if any.
  MembershipAuthorityCopy? operator [](String channelId) => _copies[channelId];

  /// Keeps [copy] for [channelId] if its revision is newer than the one held.
  /// Tells [channelId]'s listeners only when the copy held changes.
  void accept(String channelId, MembershipAuthorityCopy copy) {
    if (copy.revision == null ||
        !isNewerMetadataRevision(copy.revision, _copies[channelId]?.revision)) {
      return;
    }
    _copies[channelId] = copy;
    final listeners = _listeners[channelId];
    if (listeners == null) return;
    for (final listener in [...listeners]) {
      listener();
    }
  }

  /// With [onlyTracked], skip unvisited directory rows before allocating a copy.
  void acceptChannel(Channel channel, {bool onlyTracked = false}) {
    if (onlyTracked && !tracks(channel.id)) return;
    if (!identical(channel.authorityScope, scope)) return;
    if (channel.isDm || channel.isSolo) return;
    if (channel.metadataRevision == null) {
      _copies.putIfAbsent(channel.id, () => null);
      return;
    }
    final copy = (
      authority: channel.membershipAuthority,
      revision: channel.metadataRevision,
    );
    accept(channel.id, copy);
  }

  /// Calls [listener] after each newer copy for [channelId]. Returns a
  /// function that stops it.
  VoidCallback listen(String channelId, VoidCallback listener) {
    (_listeners[channelId] ??= []).add(listener);
    return () {
      final listeners = _listeners[channelId];
      listeners?.remove(listener);
      if (listeners?.isEmpty ?? false) _listeners.remove(channelId);
    };
  }
}

/// Each relay and signer has its own revision history and details cache.
/// Returning to that pair reuses both for the life of the container.
final membershipAuthorityStoresProvider =
    Provider.family<MembershipAuthorityStore, (String, String?)>(
      (ref, _) => MembershipAuthorityStore(),
    );

final membershipAuthorityStoreProvider = Provider<MembershipAuthorityStore>((
  ref,
) {
  final relay = ref.watch(
    relayConfigProvider.select((config) => config.baseUrl),
  );
  final signer = ref.watch(myPubkeyProvider);
  return ref.watch(membershipAuthorityStoresProvider((relay, signer)));
});
