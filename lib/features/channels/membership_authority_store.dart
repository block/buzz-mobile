import 'package:flutter/foundation.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../../shared/relay/relay.dart';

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

/// The newest membership authority accepted for each channel, from the
/// channel list's kind:39000 reads and from each channel's own metadata read.
///
/// A later, older copy (the list falling back to a directory entry, or
/// dropping the channel when membership ends) never brings back a manager
/// the relay has since replaced or removed, and a sheet opened from an older
/// copy still sees what a conversation already read. Kept in memory only,
/// for one relay and signing identity.
class MembershipAuthorityStore {
  /// Holds at most [capacity] channels, dropping the least recently written.
  MembershipAuthorityStore({this.capacity = 4096});

  final int capacity;
  // In write order, so the first is the least recently written.
  final _copies = <String, MembershipAuthorityCopy>{};
  final _listeners = <String, List<VoidCallback>>{};

  /// The newest copy accepted for [channelId], if any.
  MembershipAuthorityCopy? operator [](String channelId) => _copies[channelId];

  /// Keeps [copy] for [channelId] if its revision is newer than the one held.
  /// Tells [channelId]'s listeners only when the copy held changes.
  void accept(String channelId, MembershipAuthorityCopy copy) {
    final held = _copies[channelId];
    if (copy.revision == null ||
        !isNewerMetadataRevision(copy.revision, held?.revision)) {
      return;
    }
    _copies.remove(channelId);
    _copies[channelId] = copy;
    if (_copies.length > capacity) _copies.remove(_copies.keys.first);
    for (final listener in [...?_listeners[channelId]]) {
      listener();
    }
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

/// The [MembershipAuthorityStore] for the current relay and signing identity.
/// A new one starts empty when either changes.
final membershipAuthorityStoreProvider = Provider<MembershipAuthorityStore>((
  ref,
) {
  ref.watch(relayConfigProvider.select((config) => config.baseUrl));
  ref.watch(myPubkeyProvider);
  return MembershipAuthorityStore();
});
