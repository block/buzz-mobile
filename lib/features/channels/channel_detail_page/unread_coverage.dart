part of '../channel_detail_page.dart';

extension on _MessageList {
  bool get _hasKnownUnreadTarget =>
      initialOldestOrdinaryUnreadMessageId != null ||
      initialForcedUnreadMessageIds.isNotEmpty;

  bool _hasLoadedUnreadTarget() {
    final ordinaryTarget = initialOldestOrdinaryUnreadMessageId;
    return entries.any((entry) {
      final id = entry.message.id;
      return ordinaryTarget != null
          ? id == ordinaryTarget
          : initialForcedUnreadMessageIds.contains(id);
    });
  }

  /// A missing forced unread may be earlier than the oldest cached unread.
  /// The preview can put down the line only once its position is known.
  bool _hasCachedUnreadBoundary() {
    if (!_hasLoadedUnreadTarget()) return false;
    if (initialForcedUnreadMessageIds.isEmpty) return true;
    final loadedForcedCount = entries
        .where(
          (entry) => initialForcedUnreadMessageIds.contains(entry.message.id),
        )
        .length;
    return loadedForcedCount == initialForcedUnreadMessageIds.length;
  }

  String? _loadedUnreadBoundary() {
    final ordinary = entries
        .where(
          (entry) => initialOrdinaryUnreadMessageIds.contains(entry.message.id),
        )
        .firstOrNull
        ?.message;
    final forced = entries
        .where(
          (entry) => initialForcedUnreadMessageIds.contains(entry.message.id),
        )
        .firstOrNull
        ?.message;
    if (ordinary == null ||
        (forced != null && forced.createdAt < ordinary.createdAt)) {
      return forced?.id;
    }
    return ordinary.id;
  }

  /// Whether [visible] holds every row newer than the channel's read
  /// position. Before relay history loads the list shows a saved page, whose
  /// bottom reads the rows above it only when they were all seen, and only
  /// when the page reaches back to the read position: a page that starts
  /// after it can have left out an unread message. A page with a removed row
  /// has no entry for it to check, so it never qualifies, nor does a page a
  /// catch-up extended once a prune lands, even before this list rebuilds.
  /// The reading effect re-runs when history loads, which can let the bottom
  /// read.
  bool _showsAllUnread(
    WidgetRef ref,
    ReadStateState readState,
    Iterable<TimelineMessage> visible,
  ) {
    final readAt = readState.effectiveTimestamp(channelId);
    final revision = savedPage.revision;
    if (!savedPage.gapless ||
        revision != null &&
            !identical(
              revision,
              ref.read(savedMessagePreviewRevisionProvider(channelId)),
            ) ||
        readAt == null ||
        !entries.any((entry) => entry.message.createdAt <= readAt)) {
      return false;
    }
    final shown = {for (final message in visible) message.id};
    final self = currentPubkey?.toLowerCase();
    return entries.every((entry) {
      final message = entry.message;
      return message.isSystem ||
          message.pubkey.toLowerCase() == self ||
          message.createdAt <= readAt ||
          shown.contains(message.id);
    });
  }
}
