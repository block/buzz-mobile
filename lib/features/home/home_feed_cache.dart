part of 'catch_up_feed.dart';

final _homeFeedCacheProvider = Provider((ref) {
  final viewer = ref.watch(myPubkeyProvider);
  final relay = ref.watch(relayConfigProvider).baseUrl;
  final storage = ref.watch(channelListSnapshotStorageProvider);
  if (viewer == null || storage == null) return null;
  return _HomeFeedCache(storage, storage.capture(viewer, relay));
});

/// Both the section index and card bodies use the same complete generation.
final presentedHomeFeedProvider = Provider((ref) {
  final cache = ref.watch(_homeFeedCacheProvider);
  if (ref.watch(catchUpCountReadyProvider)) {
    final entries = ref.watch(catchUpFeedProvider);
    cache?.save(entries);
    return (entries: entries, cached: false);
  }
  final saved = cache?.entries;
  if (saved == null) {
    return (entries: ref.watch(catchUpFeedProvider), cached: false);
  }
  final listed = ref.watch(channelsProvider).value;
  final memberIds = listed == null
      ? null
      : {
          for (final c in listed)
            if (c.isMember && !c.isArchived && !c.isEphemeral) c.id,
        };
  final reads = ref.watch(readStateProvider);
  final unread = ref.watch(inboxLocalStateProvider).unreadBaselines;
  bool stillUnread(CatchUpEntry item) =>
      item.marks.isEmpty ||
      unread.containsKey(item.id) ||
      item.marks.entries.any((m) {
        final context = msgContextKey(m.key);
        return unread.containsKey(m.key) ||
            reads.isForcedUnread(context) ||
            (reads.contexts[context] ?? -1) < m.value;
      });
  return (
    entries: [
      for (final item in saved)
        if ((memberIds == null || memberIds.contains(item.channel.id)) &&
            stillUnread(item))
          item,
    ],
    cached: true,
  );
});

class _HomeFeedCache {
  _HomeFeedCache(this.storage, this.token);
  final ChannelListSnapshotStorage storage;
  final ChannelListSnapshotToken token;
  late List<CatchUpEntry>? entries = _restore();

  List<CatchUpEntry>? _restore() {
    try {
      final raw = storage.readHomeRecord(token, HomeCacheRecord.feed);
      if (raw == null || raw.length > maxChannelListSnapshotBytes) return null;
      return [
        for (final row in jsonDecode(raw) as List)
          _decode(row as Map<String, dynamic>),
      ];
    } catch (_) {
      return null;
    }
  }

  void save(List<CatchUpEntry> rows) {
    if (identical(entries, rows)) return;
    entries = rows;
    // Don't retain an incomplete snapshot that could look like a complete feed.
    final cacheable =
        rows.length <= 500 &&
        rows.every(
          (r) =>
              !r.channel.isEphemeral &&
              !r.tags.any((t) => t.firstOrNull == 'expiration') &&
              !r.channelMessages.any(
                (e) => e.getTagValue('expiration') != null,
              ),
        );
    final raw = cacheable
        ? jsonEncode([for (final row in rows) _encode(row)])
        : null;
    if (!cacheable) entries = null;
    storage.writeHomeRecord(token, HomeCacheRecord.feed, raw).ignore();
  }

  Map<String, dynamic> _encode(CatchUpEntry e) => {
    'id': e.id,
    'channel': e.channel.toJson(),
    'messageId': e.messageId,
    'messageKind': e.messageKind,
    'threadId': e.threadId,
    'replyHeadId': e.replyHeadId,
    'replyRootId': e.replyRootId,
    'section': e.section,
    'source': e.source,
    'title': e.title,
    'channelMessages': [for (final event in e.channelMessages) event.toJson()],
    'message': e.message,
    'tags': e.tags,
    'author': e.author,
    'kind': e.kind,
    'at': e.at,
    'marks': e.marks,
  };

  CatchUpEntry _decode(Map<String, dynamic> r) => (
    id: r['id'] as String,
    channel: Channel.fromJson(r['channel']),
    messageId: r['messageId'] as String,
    messageKind: r['messageKind'] as int,
    threadId: r['threadId'] as String?,
    replyHeadId: r['replyHeadId'] as String,
    replyRootId: r['replyRootId'] as String,
    section: r['section'] as String,
    source: r['source'] as String,
    title: r['title'] as String,
    channelMessages: [
      for (final event in r['channelMessages'] as List)
        NostrEvent.fromJson(event),
    ],
    message: r['message'] as String,
    tags: [for (final t in r['tags'] as List) List<String>.from(t)],
    author: r['author'] as String,
    kind: r['kind'] as String,
    at: r['at'] as int,
    marks: Map<String, int>.from(r['marks']),
  );
}
