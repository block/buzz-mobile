part of 'catch_up_feed.dart';

final _homeFeedCacheProvider = Provider((ref) {
  final viewer = ref.watch(myPubkeyProvider);
  ref.watch(relayConfigProvider.select((config) => config.baseUrl));
  if (viewer == null) return null;
  return _HomeSessionFeed();
});

/// Both the section index and card bodies use the same complete generation.
final presentedHomeFeedProvider = Provider((ref) {
  final cache = ref.watch(_homeFeedCacheProvider);
  if (ref.watch(catchUpCountReadyProvider)) {
    final entries = ref.watch(catchUpFeedProvider);
    cache?.entries = entries;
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

// Hold confirmed cards through refreshes within this account session.
class _HomeSessionFeed {
  List<CatchUpEntry>? entries;
}
