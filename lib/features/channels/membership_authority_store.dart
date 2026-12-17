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

/// The newest membership authority accepted for the channels the user has
/// joined or opened: from joined channels in list reads, the directory's copy
/// of a joined channel, and each channel's own metadata read.
///
/// A later, older copy (a directory-only merge keeping a joined channel's
/// entry, or the list dropping the channel when membership ends) never
/// brings back a manager the relay has since replaced or removed, and a
/// sheet opened from an older copy still sees what a conversation already
/// read. Unjoined directory channels are not kept: the held directory is
/// their copy. So it holds one small record per joined or opened channel,
/// in memory only, for one relay and signing identity, and never evicts.
class MembershipAuthorityStore {
  final _copies = <String, MembershipAuthorityCopy>{};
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

  /// [accept] with [channel]'s own copy.
  void acceptChannel(Channel channel) => accept(channel.id, (
    authority: channel.membershipAuthority,
    revision: channel.metadataRevision,
  ));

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

/// The [MembershipAuthorityStore] for the current relay and signing identity.
/// A new one starts empty when either changes.
final membershipAuthorityStoreProvider = Provider<MembershipAuthorityStore>((
  ref,
) {
  ref.watch(relayConfigProvider.select((config) => config.baseUrl));
  ref.watch(myPubkeyProvider);
  return MembershipAuthorityStore();
});
