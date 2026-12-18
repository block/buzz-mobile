// The notifier's own ref and state, used from its library-private extension.
// ignore_for_file: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member
part of 'channels_provider.dart';

/// Mentions the relay returned through its mentions filter
/// ([readerMentionsProvider]), which also returns a message that names only a
/// group the reader is in. The channel list keeps no roster of the reader's
/// groups and its own channel reads carry none, so such a message earns
/// attention here because the relay returned it as a mention, by its id.
extension _ChannelReaderMentions on ChannelsNotifier {
  /// Whether the relay returned the event [id] as a mention of the reader.
  bool _readerMentioned(String id) =>
      ref.read(readerMentionsProvider).contains(id);

  /// Judges again, as mentions, the messages the relay returns through its
  /// mentions filter from now on, and those it has returned already. Started
  /// with the thread follows, once the list has loaded.
  void _listenReaderMentions() {
    ref.listen(readerMentionsProvider, (previous, next) {
      if (identical(previous, next)) return;
      _noteReaderMentions([
        for (final event in next.events)
          if (previous == null || !previous.contains(event.id)) event,
      ]);
    });
    _noteReaderMentions(ref.read(readerMentionsProvider).events);
    // A relay document that arrives after the catch-up asks about what it
    // kept then.
    ref.listen(readerGroupMentionsProvider, (previous, next) {
      if (previous == null && next != null) {
        unawaited(_confirmReaderMentions(_subscriptionVersion));
      }
    });
  }

  /// Asks the relay which of the kept unread messages that name a group, and
  /// that it has not returned as mentions, mention the reader: Activity reads
  /// only the newest mentions, and a catch-up can keep older ones. One read
  /// of the mentions filter over the window those messages span, at most 200
  /// events, made only when there are such messages. What it returns is kept
  /// as mentions and judged again (see [_noteReaderMentions]).
  Future<void> _confirmReaderMentions(int subscriptionVersion) async {
    if (!ref.mounted || subscriptionVersion != _subscriptionVersion) return;
    final reader = ref.read(readerGroupMentionsProvider);
    final myPk = ref.read(myPubkeyProvider);
    if (reader == null || myPk == null) return;
    final mentioned = ref.read(readerMentionsProvider);
    int? since;
    int? until;
    final kinds = <int>{};
    for (final events in _observedUnreadEventsByChannel.values) {
      for (final observed in events.values) {
        final event = observed.recapEvent;
        if (observed.highPriority ||
            event == null ||
            mentioned.contains(event.id) ||
            !event.tags.any((tag) => tag.length > 1 && tag[0] == 'g')) {
          continue;
        }
        since = min(since ?? event.createdAt, event.createdAt);
        until = max(until ?? event.createdAt, event.createdAt);
        kinds.add(event.kind);
      }
    }
    if (since == null) return;
    final filter = reader.filter(
      myPk,
      kinds: kinds,
      limit: 200,
      since: since,
      until: until,
    );
    if (filter.kinds.isEmpty) return;
    try {
      final found = await ref.read(relaySessionProvider.notifier).queryRelay([
        filter,
      ]);
      if (!ref.mounted || subscriptionVersion != _subscriptionVersion) return;
      ref.read(readerMentionsProvider.notifier).add(found);
    } catch (error) {
      debugPrint('[Channels] mentions confirmation read failed: $error');
    }
  }

  /// Keeps each of [events] in a listed channel as a mention: one the list
  /// kept as ordinary unread is judged again, and an unread one it skipped
  /// (a muted channel keeps only what notifies) is kept now. One whose tags
  /// already address the reader was judged so when it arrived, and one at or
  /// before the channel's read marker is read. Publishes once, only when
  /// something changed. Bounded by [maxReaderMentions] events.
  void _noteReaderMentions(Iterable<NostrEvent> events) {
    final myPk = ref.read(myPubkeyProvider);
    final channels = state.asData?.value;
    if (myPk == null || channels == null) return;
    Map<String, Channel>? byId;
    late final reads = ref.read(readStateProvider);
    late final muted = _mutedChannelIds();
    final now = currentUnixSeconds();
    var changed = false;
    for (final event in events) {
      final channelId = event.channelId;
      if (channelId == null || tagsAddress(event.tags, myPk)) continue;
      final channel = (byId ??= {
        for (final channel in channels) channel.id: channel,
      })[channelId];
      if (channel == null) continue;
      if (_observedUnreadEventsByChannel[channelId]?[event.id] == null) {
        final readAt = reads.effectiveTimestamp(channelId, now: now);
        if ((readAt != null && event.createdAt <= readAt) ||
            !shouldNotifyForEvent(
              event,
              myPk,
              returnedAsMention: true,
              participatedRootIds: _participatedRootIds,
              followedRootIds: _followedRootIds(),
              authoredRootIds: _authoredRootIds,
              mutedRootIds: _unfollowedRootIdsIn(
                channel.isDm,
                muted.contains(channelId),
                _unfollowedRootIds(),
              ),
              mutedChannelIds: muted,
              channelId: channelId,
            )) {
          continue;
        }
      }
      if (_recordUnreadEvent(channel, event, myPk, rejudge: true).recorded) {
        // A muted DM's kept entry is high priority either way, yet whether
        // it counts is judged where it is read: always stamp.
        _observedUnreadRevisions.touch(channelId);
        changed = true;
      }
    }
    if (changed) state = state.whenData((list) => List<Channel>.of(list));
  }
}
