// The notifier's own ref and state, used from its library-private extension.
// ignore_for_file: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member
part of 'channels_provider.dart';

/// Quiet messages in unread state: `audience: agents` messages, and agents'
/// messages in conversations an extension named quiet for agents (see
/// [QuietAgentMessages]). Neither is recorded as unread, so neither earns
/// attention, reaches Activity or the Home recap, or moves its conversation
/// up the list.
extension _ChannelQuietAgents on ChannelsNotifier {
  /// Whether [event], read in [channel] (null when not known), is quiet.
  bool _isQuiet(NostrEvent event, Channel? channel) => ref
      .read(quietAgentMessagesProvider)
      .isQuiet(
        event,
        channelType: channel?.channelType,
        channelId: channel?.id,
      );

  /// Asks for the profile of a sender in a named conversation whose agent
  /// status isn't known, so a later [_requiet] can tell. Its messages count
  /// meanwhile, as a person's.
  void _loadUnknownSender(NostrEvent event, Channel channel) {
    final sender = ref
        .read(quietAgentMessagesProvider)
        .unknownSender(
          event,
          channelType: channel.channelType,
          channelId: channel.id,
        );
    if (sender != null) _requestProfiles([sender]);
  }

  /// Asks the user cache for [senders]' profiles after the current build.
  void _requestProfiles(List<String> senders) {
    scheduleMicrotask(() {
      if (ref.mounted) {
        ref.read(userCacheProvider.notifier).requestLinked(senders);
      }
    });
  }

  void _listenQuietAgentMessages() =>
      ref.listen(quietAgentMessagesProvider, (_, next) => _requiet(next));

  /// Drops held unread events that are quiet now: a conversation was named
  /// after they arrived, or their sender turned out to be an agent. Only
  /// named channels are checked. The list position they already earned
  /// stays. A held event whose sender isn't known yet asks for its profile,
  /// as on arrival, so a conversation named after its messages arrived
  /// resolves them too. Each sender is asked for once per community and
  /// identity ([QuietAgentMessages.unknownSender]).
  void _requiet(QuietAgentMessages quiet) {
    final removed = <String>{};
    final unknown = <String>{};
    final channelTypes = {
      for (final channel in state.asData?.value ?? const <Channel>[])
        channel.id: channel.channelType,
    };
    for (final MapEntry(key: channelId, value: events)
        in _observedUnreadEventsByChannel.entries.toList()) {
      if (!quiet.names(channelId)) continue;
      final channelType = channelTypes[channelId];
      final before = events.length;
      events.removeWhere((id, observed) {
        // A backlog marker carries no event: it stands in for older unread
        // messages, not for its own.
        final event = observed.recapEvent;
        if (event == null) return false;
        if (!quiet.isQuiet(
          event,
          channelType: channelType,
          channelId: channelId,
        )) {
          if (quiet.unknownSender(
                event,
                channelType: channelType,
                channelId: channelId,
              )
              case final sender?) {
            unknown.add(sender);
          }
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
    if (unknown.isNotEmpty) _requestProfiles(unknown.toList());
    if (removed.isEmpty) return;
    pruneHomeFeedTargets(_lifecycleRef, removed);
    state = state.whenData((channels) => List<Channel>.of(channels));
  }
}
