part of 'catch_up_feed.dart';

/// Preserve the last icon value while a community is being hydrated.
final attentionBadgeProvider = Provider<int?>((ref) {
  final auth = ref.watch(authProvider);
  if (auth.isLoading) return null;
  switch (auth.asData?.value.status) {
    case AuthStatus.unauthenticated:
      return 0;
    case AuthStatus.authenticated:
      if (!ref.watch(catchUpCountReadyProvider)) return null;
      return ref.watch(catchUpCountProvider);
    default:
      return null;
  }
});

final attentionDotProvider = Provider<bool>((ref) {
  if (!ref.watch(catchUpCountReadyProvider)) {
    return ref.watch(unreadBadgeProvider) == UnreadBadge.unread;
  }
  return (ref.watch(catchUpCountProvider) ?? 0) > 0;
});

/// Keep the same conversation boundaries as Summary, including separate
/// DM threads and one latest preview per Solo chat.
final attentionGroupsProvider = Provider<List<AttentionGroup>?>((ref) {
  if (!ref.watch(catchUpCountReadyProvider) &&
      ref.watch(homeCachedFeedProvider) == null) {
    return null;
  }
  final entries = ref.watch(homeVisibleFeedProvider);
  final original = {
    for (final row in ref.watch(inboxItemsProvider))
      for (final event in row.groupItems) event.id: event,
  };
  return [
    for (final entry in entries)
      (
        soloMarks: entry.section == 'Solo'
            ? entry.marks
            : const <String, int>{},
        events: [
          for (final event in {
            entry.messageId: FeedItem(
              id: entry.messageId,
              kind: entry.messageKind,
              pubkey: entry.author,
              content: entry.message,
              createdAt: entry.at,
              channelId: entry.channel.id,
              channelName: entry.channel.name,
              tags: entry.tags,
              category: switch (entry.section) {
                'Solo' => 'solo',
                'Mentions' => 'mention',
                _ => 'activity',
              },
            ),
            if (entry.section != 'Solo') ...{
              for (final e in entry.channelMessages)
                e.id: FeedItem(
                  id: e.id,
                  kind: e.kind,
                  pubkey: e.pubkey,
                  content: e.content,
                  createdAt: e.createdAt,
                  channelId: entry.channel.id,
                  channelName: entry.channel.name,
                  tags: e.tags,
                  category: entry.mentionIds.contains(e.id)
                      ? 'mention'
                      : 'activity',
                ),
              for (final id in entry.marks.keys) id: ?original[id],
            },
          }.values)
            event,
        ],
      ),
  ];
});
