part of 'catch_up_feed.dart';

/// Publish known updates immediately. Only a complete window can clear the icon.
final attentionBadgeProvider = Provider<int?>((ref) {
  final auth = ref.watch(authProvider);
  if (auth.isLoading) return null;
  switch (auth.asData?.value.status) {
    case AuthStatus.unauthenticated:
      return 0;
    case AuthStatus.authenticated:
      final count = ref.watch(catchUpCountProvider);
      if (count == 0 && !ref.watch(catchUpCountReadyProvider)) return null;
      return count;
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
final attentionGroupsProvider = Provider.autoDispose<List<AttentionGroup>?>((
  ref,
) {
  if (!ref.watch(catchUpCountReadyProvider) &&
      ref.watch(homeCachedFeedProvider) == null) {
    return null;
  }
  final cached = ref.watch(homeCachedFeedProvider);
  final live = cached == null ? ref.watch(_catchUpGroupsProvider) : null;
  final entries = cached ?? live!.entries;
  final original = {
    for (final row in ref.watch(inboxItemsProvider))
      for (final event in row.groupItems) event.id: event,
  };
  return [
    for (final dm in live?.dms ?? const <_DmGroup>[])
      (
        soloMarks: const <String, int>{},
        events: [
          for (final event in dm.messages)
            original[event.id] ??
                FeedItem(
                  id: event.id,
                  kind: event.kind,
                  pubkey: event.pubkey,
                  content: event.content,
                  createdAt: event.createdAt,
                  channelId: dm.channel.id,
                  channelName: dm.channel.name,
                  tags: event.tags,
                  category: 'activity',
                ),
        ],
      ),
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

/// Count distinct unread destinations, without building, sorting or naming
/// cards. A relay item and its observed copy share the same destination.
final _attentionInventoryProvider = Provider((ref) {
  final reads = ref.watch(readStateProvider);
  final local = ref.watch(inboxLocalStateProvider);
  final legacy = ref.watch(meGroupsProvider).asData?.value.channels ?? [];
  final joined = {
    for (final c
        in ref.watch(channelsProvider).asData?.value ?? const <Channel>[])
      if (c.isMember && !c.isArchived) c.id: c,
  };
  final scopes = <String?, Set<String>>{};
  void add(String? channel, String key) => (scopes[channel] ??= {}).add(key);
  final viewer = ref.watch(myPubkeyProvider);
  for (final row in ref.watch(_homeInboxProvider)) {
    final id = row.item.channelId;
    final channel = joined[id];
    if (id == null) {
      if (!local.doneIds.contains(row.id) ||
          local.unreadBaselines.containsKey(row.id)) {
        add(null, row.conversationId);
      }
      continue;
    }
    for (final e in _unreadRowEvents(row, reads, local)) {
      if (channel?.isDm == true && _dmMessage(e, viewer)) {
        add(id, 'dm:${threadReferenceOf(e.tags).rootId}');
      } else {
        add(id, row.conversationId);
      }
    }
  }
  final observed = ref
      .read(channelsProvider.notifier)
      .observedUnreadEventsByChannel;
  final forced = reads.locallyForcedChannelIds;
  final manual = <Channel>[];
  for (final c in joined.values) {
    // DM recaps already enter the inbox as Activity events. Only Solo
    // can contribute a recap that did not appear in those rows.
    if (!c.isDm && c.isSoloChat(legacy)) {
      for (final record
          in observed[c.id]?.values ?? const <ObservedUnreadEvent>[]) {
        if (record.activityEvent != null) continue;
        final e = record.recapEvent;
        if (e == null ||
            e.content.trim().isEmpty ||
            e.createdAt <=
                (observedUnreadEventReadAt(
                      record,
                      c.id,
                      reads.effectiveTimestamp,
                    ) ??
                    0)) {
          continue;
        }
        add(c.id, 'solo');
        break;
      }
    }
    if (forced.contains(c.id) && !scopes.containsKey(c.id)) manual.add(c);
  }
  return (
    count: scopes.values.fold<int>(
      manual.length,
      (sum, keys) => sum + keys.length,
    ),
    manual: manual,
  );
});

final manualInboxChannelsProvider = Provider.autoDispose<List<Channel>>(
  (ref) => ref.watch(catchUpCountReadyProvider)
      ? ref.watch(_attentionInventoryProvider).manual
      : const [],
);

bool _dmMessage(FeedItem e, String? viewer) =>
    EventKind.channelMessageEventKinds.contains(e.kind) &&
    e.pubkey != viewer &&
    e.displayContent.trim().isNotEmpty;

Iterable<FeedItem> _unreadRowEvents(
  InboxItem row,
  ReadStateState reads,
  InboxLocalState local,
) {
  late final raw = inboxItemReadAt(row, markerOf: (key) => reads.contexts[key]);
  return row.groupItems.where((e) {
    final manual = local.unreadBaselines[e.id];
    return reads.isForcedUnread(msgContextKey(e.id)) ||
        !isInboxEventRead(e, markerOf: reads.effectiveTimestamp) ||
        (manual != null && raw <= manual);
  });
}
