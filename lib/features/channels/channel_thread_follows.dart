// The notifier's own ref and state, used from its library-private extension.
// ignore_for_file: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member
part of 'channels_provider.dart';

/// Synced thread follow choices in unread admission and re-evaluation.
extension _ChannelThreadFollows on ChannelsNotifier {
  Set<String> _followedRootIds() =>
      ref.read(threadFollowsProvider).followedRootIds;

  Set<String> _unfollowedRootIds() =>
      ref.read(threadFollowsProvider).unfollowedRootIds;

  /// The unfollowed threads that quiet replies in [channelId]. A DM's replies
  /// are read like messages, so an unfollow quiets them only while the DM is
  /// muted, as on desktop.
  Set<String> _unfollowedRootIdsIn(
    String channelId,
    Set<String> muted,
    Set<String> unfollowed,
  ) => !muted.contains(channelId) && (channelById(channelId)?.isDm ?? false)
      ? const {}
      : unfollowed;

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
      final before = previous.split(',').toSet();
      final after = next.split(',').toSet();
      final changed = before.difference(after).union(after.difference(before))
        ..remove('');
      if (changed.isEmpty) return;
      // Evidence is kept and judged where it is read, so a mute or unmute
      // only marks those channels' unread state as changed.
      changed.forEach(_observedUnreadRevisions.touch);
      state = state.whenData((channels) => List<Channel>.of(channels));
    });
  }

  static String _mutedChannelKey(ChannelMutesState mutes) =>
      (mutedChannelIdsOf(mutes).toList()..sort()).join(',');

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
    mutedRootIds: _unfollowedRootIdsIn(channelId, muted, unfollowed),
    mutedChannelIds: muted,
    channelId: channelId,
  );

  /// The rules every reader of retained evidence judges it by.
  _UnreadAdmissionRules _admissionRules() => (
    myPk: ref.read(myPubkeyProvider),
    muted: _mutedChannelIds(),
    followed: _followedRootIds(),
    unfollowed: _unfollowedRootIds(),
  );

  /// The retained evidence in [channelId] that the current mutes and thread
  /// follows admit (see [shouldNotifyForEvent]). A mute or unfollow drops
  /// nothing, so undoing it brings the unread state back; the row, Unreads,
  /// the badge and Activity all read through here instead. Markers that
  /// carry no event were admitted when they arrived and stay.
  Map<String, ObservedUnreadEvent> _admittedObserved(
    String channelId,
    Map<String, ObservedUnreadEvent> events,
    _UnreadAdmissionRules rules,
  ) {
    final myPk = rules.myPk;
    final muted = rules.muted.contains(channelId);
    if (myPk == null || (!muted && rules.unfollowed.isEmpty)) return events;
    final kept = <String, ObservedUnreadEvent>{};
    for (final MapEntry(key: id, value: observed) in events.entries) {
      final event = observed.activityEvent ?? observed.recapEvent;
      if (event == null ||
          (!muted &&
              !rules.unfollowed.contains(event.threadReference.rootId)) ||
          _admits(
            event,
            channelId,
            myPk,
            rules.muted,
            rules.followed,
            rules.unfollowed,
          )) {
        kept[id] = observed;
      }
    }
    return kept.length == events.length ? events : kept;
  }

  /// Re-evaluates retained unread evidence after merged follow choices
  /// change, from this device or another. An unfollowed thread's replies stop
  /// counting where they are read (in a DM only while it is muted); mentions
  /// and broadcasts still count, and following again brings them back. A
  /// thread newly followed, or back to automatic, can count replies that were
  /// never retained, so those threads' channels catch up again over their
  /// whole window.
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
    // Only channels holding a reply in a changed thread read differently.
    final changedRoots = {...unfollowed, ...widened};
    for (final MapEntry(key: channelId, value: events)
        in _observedUnreadEventsByChannel.entries) {
      if (events.values.any((observed) {
        final event = observed.activityEvent ?? observed.recapEvent;
        return event != null &&
            changedRoots.contains(event.threadReference.rootId);
      })) {
        _observedUnreadRevisions.touch(channelId);
      }
    }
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
    final rules = _admissionRules();
    final myPk = rules.myPk;
    if (myPk == null) return true;
    return _admits(
      event,
      channelId,
      myPk,
      rules.muted,
      rules.followed,
      rules.unfollowed,
    );
  }
}

typedef _UnreadAdmissionRules = ({
  String? myPk,
  Set<String> muted,
  Set<String> followed,
  Set<String> unfollowed,
});
