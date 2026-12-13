// The notifier's own ref and state, used from its library-private extension.
// ignore_for_file: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member
part of 'channels_provider.dart';

/// Quiet messages in unread state: `audience: agents` messages, and agents'
/// messages in conversations an extension named quiet for agents (see
/// [QuietAgentMessages]). Neither is recorded as unread, so neither earns
/// attention, reaches Activity or the Home recap, or moves its conversation
/// up the list.
extension _ChannelQuietAgents on ChannelsNotifier {
  bool _isQuiet(NostrEvent event, [String? channelId]) =>
      ref.read(quietAgentMessagesProvider).isQuiet(event, channelId: channelId);

  /// Asks for the profile of a sender in a named conversation whose agent
  /// status isn't known, so a later [_requiet] can tell. Its messages count
  /// meanwhile, as a person's.
  void _loadUnknownSender(NostrEvent event, String channelId) {
    final sender = ref
        .read(quietAgentMessagesProvider)
        .unknownSender(event, channelId: channelId);
    if (sender == null) return;
    scheduleMicrotask(() {
      if (ref.mounted) {
        ref.read(userCacheProvider.notifier).requestLinked([sender]);
      }
    });
  }

  void _listenQuietAgentMessages() =>
      ref.listen(quietAgentMessagesProvider, (_, next) => _requiet(next));

  /// Drops held unread events that are quiet now: a conversation was named
  /// after they arrived, or their sender turned out to be an agent. Only
  /// named channels are checked. The list position they already earned
  /// stays.
  void _requiet(QuietAgentMessages quiet) {
    final removed = <String>{};
    for (final MapEntry(key: channelId, value: events)
        in _observedUnreadEventsByChannel.entries.toList()) {
      if (!quiet.names(channelId)) continue;
      final before = events.length;
      events.removeWhere((id, observed) {
        // A backlog marker carries no event: it stands in for older unread
        // messages, not for its own.
        final event = observed.recapEvent;
        if (event == null || !quiet.isQuiet(event, channelId: channelId)) {
          return false;
        }
        removed.add(id);
        return true;
      });
      if (events.length == before) continue;
      // A window full of messages that turned quiet can hide an older unread
      // one, as after a deletion, so the next catch-up reads it whole.
      _unreadCaughtUpByChannel.remove(channelId);
      _observedUnreadRevisions.touch(channelId);
      if (events.isEmpty) {
        _observedUnreadEventsByChannel.remove(channelId);
        _latestObservedByChannel.remove(channelId);
      } else {
        _latestObservedByChannel[channelId] = events.values
            .map((event) => event.createdAt)
            .reduce(max);
      }
    }
    if (removed.isEmpty) return;
    pruneHomeFeedTargets(_lifecycleRef, removed);
    state = state.whenData((channels) => List<Channel>.of(channels));
  }
}
