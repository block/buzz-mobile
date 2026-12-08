part of 'catch_up_feed.dart';

typedef _SavedHomeCard = ({
  String id,
  String channelId,
  String section,
  String source,
  String primaryId,
  String? threadId,
  List<NostrEvent> events,
  Set<String> mentionIds,
});

_SavedHomeCard _decodeHomeCard(Object? value) {
  final json = value as Map<String, dynamic>;
  final events = [
    for (final event in json['events'] as List)
      NostrEvent.fromJson(event as Map<String, dynamic>),
  ];
  final primaryId = json['primary'] as String;
  if (!events.any((event) => event.id == primaryId)) {
    throw const FormatException('Missing Home card message');
  }
  return (
    id: json['id'] as String,
    channelId: json['channel'] as String,
    section: json['section'] as String,
    source: json['source'] as String,
    primaryId: primaryId,
    threadId: json['thread'] as String?,
    events: events,
    mentionIds: Set<String>.from(json['mentions'] as List),
  );
}

Map<String, Object?> _encodeHomeCard(_SavedHomeCard card) => {
  'id': card.id,
  'channel': card.channelId,
  'section': card.section,
  'source': card.source,
  'primary': card.primaryId,
  'thread': card.threadId,
  'events': [for (final event in card.events) event.toJson()],
  'mentions': card.mentionIds.toList()..sort(),
};

class _HomeSnapshot {
  _HomeSnapshot(this.storage, this.token)
    : cards = storage.read(token, _decodeHomeCard);

  final HomeFeedSnapshotStorage storage;
  final HomeFeedSnapshotToken token;
  List<_SavedHomeCard>? cards;
  List<CatchUpEntry>? lastFeed;
}

final _homeSnapshotProvider = Provider<_HomeSnapshot?>((ref) {
  final pubkey = ref.watch(myPubkeyProvider);
  final relay = ref.watch(
    relayConfigProvider.select((config) => config.baseUrl),
  );
  final storage = ref.watch(homeFeedSnapshotStorageProvider);
  if (pubkey == null || storage == null) return null;
  return _HomeSnapshot(storage, storage.capture(pubkey, relay));
});

final _homeSnapshotWriteProvider = Provider<VoidCallback?>((ref) {
  final snapshot = ref.watch(_homeSnapshotProvider);
  if (snapshot == null || !ref.watch(catchUpCountReadyProvider)) return null;
  final feed = ref.watch(catchUpFeedProvider);
  final directory = ref.read(channelsProvider.notifier);
  return () {
    if (identical(snapshot.lastFeed, feed)) return;
    snapshot.lastFeed = feed;
    late final observed = directory.observedUnreadEventsByChannel;
    snapshot.storage.write(snapshot.token, [
      for (final entry in feed)
        _encodeHomeCard(
          _saveHomeCard(
            entry,
            entry.section == 'Solo' ? observed[entry.channel.id] : null,
          ),
        ),
    ]).ignore();
  };
});

/// Saves settled Home changes while the feed is visible.
void useHomeFeedSnapshotWriter(WidgetRef ref, {required bool visible}) {
  useEffect(() {
    if (!visible) return null;
    return ref
        .listenManual(
          _homeSnapshotWriteProvider,
          (_, write) => write?.call(),
          fireImmediately: true,
        )
        .close;
  }, [visible]);
}

/// Saves settled changes from other tabs before the OS suspends the app.
void useHomeFeedSnapshotCheckpoint(WidgetRef ref) {
  useEffect(() {
    // A one-time read includes messages that arrived on another tab without
    // keeping Home's feed providers subscribed there.
    void checkpoint() => ref.read(_homeSnapshotWriteProvider)?.call();
    final lifecycle = AppLifecycleListener(
      onInactive: checkpoint,
      onHide: checkpoint,
    );
    return lifecycle.dispose;
  }, const []);
}

/// A saved feed bridges startup until live results can take over.
final homeCachedFeedProvider = Provider<List<CatchUpEntry>?>((ref) {
  final snapshot = ref.watch(_homeSnapshotProvider);
  if (snapshot == null) return null;
  if (ref.watch(catchUpCountReadyProvider)) snapshot.cards = null;
  final cards = snapshot.cards;
  if (cards == null) return null;
  if (ref.watch(catchUpIncompleteProvider) &&
      ref.watch(
        relaySessionProvider.select(
          (session) => session.status == SessionStatus.connected,
        ),
      )) {
    // Once live results are visible, a disconnect must not restore old cards.
    snapshot.cards = null;
    return null;
  }
  final channels = ref.watch(channelsProvider).asData?.value;
  if (channels == null) return null;
  if (cards.isEmpty) return const [];
  final joined = {
    for (final channel in channels)
      if (channel.isMember && !channel.isArchived) channel.id: channel,
  };
  final reads = ref.watch(readStateProvider);
  final local = ref.watch(inboxLocalStateProvider);
  final directory = ref.watch(channelsProvider.notifier);
  return [
    for (final card in cards)
      if (joined[card.channelId] case final channel?)
        ?_restoreHomeCard(card, channel, directory, reads, local),
  ]..sort(_compareHomeCards);
});

final homeVisibleFeedProvider = Provider<List<CatchUpEntry>>(
  (ref) => ref.watch(homeCachedFeedProvider) ?? ref.watch(catchUpFeedProvider),
);

_SavedHomeCard _saveHomeCard(
  CatchUpEntry entry,
  Map<String, ObservedUnreadEvent>? observed,
) {
  final events = {for (final event in entry.channelMessages) event.id: event};
  events.putIfAbsent(
    entry.messageId,
    () => NostrEvent(
      id: entry.messageId,
      pubkey: entry.author,
      createdAt: entry.at,
      kind: entry.messageKind,
      tags: entry.tags,
      content: entry.message,
      sig: '',
    ),
  );
  for (final id in entry.marks.keys) {
    if (observed?[id]?.recapEvent case final event?) {
      events.putIfAbsent(id, () => event);
    }
  }
  return (
    id: entry.id,
    channelId: entry.channel.id,
    section: entry.section,
    source: entry.source,
    primaryId: entry.messageId,
    threadId: entry.threadId,
    events: events.values.toList(),
    mentionIds: entry.mentionIds,
  );
}

CatchUpEntry? _restoreHomeCard(
  _SavedHomeCard card,
  Channel channel,
  ChannelsNotifier directory,
  ReadStateState reads,
  InboxLocalState local,
) {
  final solo = card.section == 'Solo';
  final sourceCard = solo || channel.isDm;
  final events = card.events.where((event) {
    if (directory.isUnreadDeleted(event.id, channelId: channel.id)) {
      return false;
    }
    final thread = event.threadReference;
    final broadcast = isBroadcastReply(event.tags);
    final root = broadcast ? null : thread.rootId;
    final keys = [
      channel.id,
      msgContextKey(event.id),
      if (root != null) ...[
        threadContextKey(root),
        threadActivityContextKey(root),
      ],
      if (solo && !broadcast && thread.parentId == null)
        activityContextKey(channel.id),
    ];
    final readAt = maxReadAt(keys.map(reads.effectiveTimestamp));
    if (readAt == null ||
        event.createdAt > readAt ||
        reads.isForcedUnread(keys[1])) {
      return true;
    }
    // A device-local Inbox override survives until a stored frontier moves.
    final baseline = local.unreadBaselines[event.id];
    return !solo &&
        baseline != null &&
        (maxReadAt(keys.map((key) => reads.contexts[key])) ?? 0) <= baseline;
  }).toList();
  if (events.isEmpty) return null;
  final primary =
      events.where((event) => event.id == card.primaryId).firstOrNull ??
      events.reduce((a, b) {
        if (card.mentionIds.contains(a.id) != card.mentionIds.contains(b.id)) {
          return card.mentionIds.contains(a.id) ? a : b;
        }
        return a.createdAt >= b.createdAt ? a : b;
      });
  final thread = primary.threadReference;
  final section = sourceCard
      ? card.section
      : card.mentionIds.contains(primary.id)
      ? 'Mentions'
      : 'Thread replies';
  final source = channel.isDm
      ? card.source
      : card.source.startsWith('#')
      ? '#${channel.name}'
      : channel.name;
  return (
    id: card.id,
    channel: channel,
    messageId: primary.id,
    messageKind: primary.kind,
    replyHeadId: thread.parentId ?? primary.id,
    replyRootId: thread.rootId ?? primary.id,
    threadId: primary.id == card.primaryId
        ? card.threadId
        : isBroadcastReply(primary.tags) && card.threadId == null
        ? null
        : thread.parentId,
    section: section,
    source: source,
    title: sourceCard ? source : primary.content,
    channelMessages: solo
        ? [primary]
        : channel.isDm
        ? events
        : [
            for (final event in events)
              if (event.parentEventId != null) event,
          ],
    message: primary.content,
    tags: primary.tags,
    author: primary.pubkey,
    kind: sourceCard
        ? 'Source'
        : section == 'Mentions'
        ? 'Mentions'
        : 'Threads',
    at: primary.createdAt,
    marks: {for (final event in events) event.id: event.createdAt},
    mentionIds: {
      for (final event in events)
        if (card.mentionIds.contains(event.id)) event.id,
    },
  );
}
