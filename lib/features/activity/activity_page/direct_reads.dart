part of '../activity_page.dart';

void _recordDirect(
  WidgetRef ref,
  String? myPk,
  InboxItem item, {
  required bool partial,
  Map<String, int>? selected,
}) {
  if (BuzzV1ActivitySwitch.enabled) {
    final shown = {
      for (final event in [item.item, ...item.groupItems])
        if (selected == null || selected.containsKey(event.id)) event.id: event,
    };
    final marks = <ReadIntent>[];
    final latest = <(String, String?), FeedItem>{};
    for (final event in shown.values) {
      final id = event.channelId;
      if (id == null) continue;
      final root = threadReferenceOf(event.tags).rootId;
      // A filtered group must not clear messages it hides.
      if (partial || readsByOwnMark(event)) {
        if (myPk != null && tagsAddress(event.tags, myPk)) {
          marks.add(ReadIntent.markRead(id, event.id, rootId: root));
        }
      } else {
        final key = (id, root);
        final old = latest[key];
        if (old == null || event.createdAt > old.createdAt) {
          latest[key] = event;
        }
      }
    }
    for (final entry in latest.entries) {
      marks.add(
        ReadIntent.markThrough(
          entry.key.$1,
          entry.value.id,
          rootId: entry.key.$2,
        ),
      );
    }
    ref.read(buzzV1ActivityProvider.notifier).recordMarks(marks);
  }
}

void _markFeedRead(
  WidgetRef ref,
  String? myPk,
  InboxItem item,
  bool rowsArePartial,
  void Function(InboxItem, String, {required bool isDmRow}) markPartialRowRead,
) {
  final notifier = ref.read(readStateProvider.notifier);
  final inbox = ref.read(inboxLocalStateProvider.notifier);
  _recordDirect(ref, myPk, item, partial: rowsArePartial);
  inbox.clearUnread(groupedInboxItemIds(item));
  notifier.clearCovered(displayed: groupedInboxItemIds(item));
  final isDmRow = item.conversationId.startsWith('dm:');
  final partialChannelId = rowsArePartial ? item.item.channelId : null;
  if (partialChannelId != null) {
    markPartialRowRead(item, partialChannelId, isDmRow: isDmRow);
    return;
  }
  // Replies also sent to the channel are read by their own marks; the
  // remaining events take the thread or channel marker as before.
  var latestRemaining = item.latestActivityAt;
  if (!isDmRow) {
    final events = {
      for (final e in [item.item, ...item.groupItems]) e.id: e,
    }.values;
    int? latest;
    for (final e in events) {
      if (readsByOwnMark(e)) {
        // A user's read, so it syncs like the partial row's marks.
        notifier.markContextRead(
          msgContextKey(e.id),
          e.createdAt,
          explicit: true,
        );
      } else if (latest == null || e.createdAt > latest) {
        latest = e.createdAt;
      }
    }
    if (latest == null) return;
    latestRemaining = latest;
  }
  // A DM row can group replies under several thread roots; its channel
  // marker reads all of them.
  final threadRootId = isDmRow ? null : item.threadRootId;
  if (threadRootId != null) {
    notifier.markContextRead(threadContextKey(threadRootId), latestRemaining);
    final channelRead = groupedChannelReadTimestamp(item);
    if (channelRead != null) {
      notifier.markContextRead(channelRead.channelId, channelRead.timestamp);
    }
    return;
  }
  final channelId = item.item.channelId;
  if (channelId != null) {
    notifier.markContextRead(channelId, latestRemaining);
    ref
        .read(channelsProvider.notifier)
        .clearObservedUnreadCoveredByRead(channelId, latestRemaining);
    return;
  }
  ref.read(inboxLocalStateProvider.notifier).markDone(item.id);
}

/// The local first-landing timestamp does not cover reads on other devices.
void _readPartialDm(WidgetRef ref, InboxItem source, Map<String, int> marks) {
  final notifier = ref.read(readStateProvider.notifier);
  final id = source.item.channelId;
  final through = id == null ? null : notifier.publishedThrough(id);
  notifier.clearCovered(displayed: marks.keys);
  final pending = {
    for (final entry in marks.entries)
      if (through == null || entry.value > through) entry.key: entry.value,
  };
  if (pending.isNotEmpty) notifier.markMessagesRead(pending);
}
