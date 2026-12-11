// The notifier's own ref and state, used from its library-private extension.
// ignore_for_file: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member
part of 'channels_provider.dart';

/// Synced thread follow choices in unread admission and re-evaluation.
extension _ChannelThreadFollows on ChannelsNotifier {
  Set<String> _followedRootIds() =>
      ref.read(threadFollowsProvider).followedRootIds;

  // An unfollow quiets the thread wherever it is, a DM included.
  Set<String> _unfollowedRootIds() =>
      ref.read(threadFollowsProvider).unfollowedRootIds;

  /// Records the user's own thread interest and the thread's channel.
  void _noteThreadEvent(NostrEvent event, String channelId, String? myPk) {
    if (myPk != null &&
        event.pubkey.toLowerCase() == myPk.toLowerCase() &&
        _addSelfThreadInterest(event)) {
      _writeThreadInterestStores(myPk);
    }
    _noteThreadChannel(event, channelId);
  }

  void _noteThreadChannel(NostrEvent event, String channelId) {
    if (event.threadReference.rootId case final rootId?) {
      ref
          .read(threadFollowsProvider.notifier)
          .noteThreadChannel(rootId, channelId);
    }
  }

  /// Re-evaluates retained unread state when follow choices change. It
  /// starts once the channel list has loaded, so it never builds read state
  /// ahead of the community it belongs to.
  void _listenThreadFollows() {
    ref.listen(threadFollowsProvider, _onThreadFollowsChanged);
    ref.listen(channelMutesProvider.select(_mutedChannelKey), (previous, next) {
      if (previous == null) return;
      final newlyMuted =
          next.split(',').toSet().difference(previous.split(',').toSet())
            ..remove('');
      if (newlyMuted.isNotEmpty) _onMuted(newlyMuted);
    });
  }

  static String _mutedChannelKey(ChannelMutesState mutes) =>
      (mutedChannelIdsOf(mutes).toList()..sort()).join(',');

  /// A mute applies to what already arrived in [channelIds], as if it had
  /// arrived now. An unmute needs no work here: the channel's window no
  /// longer covers it, so its next catch-up reads it again.
  void _onMuted(Set<String> channelIds) {
    if (_dropUnadmitted(channelIds: channelIds)) {
      state = state.whenData((channels) => List<Channel>.of(channels));
    }
  }

  bool _admits(
    NostrEvent event,
    String channelId,
    String myPk,
    Set<String> muted,
    Set<String> followed,
    Set<String> unfollowed,
  ) => shouldNotifyForEvent(
    event,
    myPk,
    participatedRootIds: _participatedRootIds,
    followedRootIds: followed,
    authoredRootIds: _authoredRootIds,
    mutedRootIds: unfollowed,
    mutedChannelIds: muted,
    channelId: channelId,
  );

  /// Drops retained evidence in [channelIds], or in threads [rootIds], that
  /// the current mutes and thread follows no longer admit (see
  /// [shouldNotifyForEvent]), so Activity, the badge and Unreads apply a new
  /// mute or unfollow to messages already received. Evidence elsewhere was
  /// admitted under the same rules and isn't judged again. Quiet backlog
  /// markers carry no event and stay. Returns whether anything went.
  bool _dropUnadmitted({Set<String>? channelIds, Set<String>? rootIds}) {
    final myPk = ref.read(myPubkeyProvider);
    if (myPk == null) return false;
    final muted = _mutedChannelIds();
    final followed = _followedRootIds();
    final unfollowed = _unfollowedRootIds();
    var dropped = false;
    for (final MapEntry(key: channelId, value: events)
        in _observedUnreadEventsByChannel.entries) {
      if (channelIds != null && !channelIds.contains(channelId)) continue;
      final before = events.length;
      events.removeWhere((_, observed) {
        final event = observed.activityEvent ?? observed.recapEvent;
        return event != null &&
            (rootIds == null ||
                rootIds.contains(event.threadReference.rootId)) &&
            !_admits(event, channelId, myPk, muted, followed, unfollowed);
      });
      if (events.length != before) {
        _observedUnreadRevisions.touch(channelId);
        dropped = true;
      }
    }
    return dropped;
  }

  /// Re-evaluates retained unread evidence after merged follow choices
  /// change, from this device or another. A newly unfollowed thread drops its
  /// replies, in a DM too; mentions and broadcasts still count. A thread
  /// newly followed, or back to automatic, can count replies that were never
  /// retained, so those threads' channels catch up again over their whole
  /// window.
  /// No read frontier moves either way.
  void _onThreadFollowsChanged(
    ThreadFollowsState? previous,
    ThreadFollowsState next,
  ) {
    final unfollowed = next.unfollowedRootIds.difference(
      previous?.unfollowedRootIds ?? const {},
    );
    final widened = {
      ...next.followedRootIds.difference(previous?.followedRootIds ?? const {}),
      ...(previous?.unfollowedRootIds ?? const <String>{}).difference(
        next.unfollowedRootIds,
      ),
    };
    if (unfollowed.isEmpty && widened.isEmpty) return;
    if (unfollowed.isNotEmpty) _dropUnadmitted(rootIds: unfollowed);
    if (widened.isNotEmpty) {
      // Only the widened threads' channels catch up again; a root whose
      // channel is unknown could be in any of them.
      final widenedChannels = {
        for (final rootId in widened)
          next.channelByRoot[rootId] ?? previous?.channelByRoot[rootId],
      };
      if (widenedChannels.contains(null)) {
        _unreadCaughtUpByChannel.clear();
      } else {
        widenedChannels.forEach(_unreadCaughtUpByChannel.remove);
      }
      unawaited(_refreshInBackground(queueIfBusy: true));
    }
    state = state.whenData((channels) => List<Channel>.of(channels));
  }
}

/// Unread admission for surfaces that read events outside the channel list.
extension UnreadAdmission on ChannelsNotifier {
  /// Whether [event] in [channelId] counts as unread under the current mutes
  /// and thread follows, as it would if the channel list received it now.
  bool admitsUnread(NostrEvent event, String channelId) {
    final myPk = ref.read(myPubkeyProvider);
    if (myPk == null) return true;
    return _admits(
      event,
      channelId,
      myPk,
      _mutedChannelIds(),
      _followedRootIds(),
      _unfollowedRootIds(),
    );
  }
}
