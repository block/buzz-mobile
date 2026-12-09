part of '../channel_detail_page.dart';

extension on _MessageList {
  /// Whether [visible] holds every row newer than the channel's read
  /// position. Before relay history loads the list shows a saved page, whose
  /// bottom reads the rows above it only when they were all seen, and only
  /// when the page reaches back to the read position: a page that starts
  /// after it can have left out an unread message. A page with a removed row
  /// has no entry for it to check, so it never qualifies. The reading
  /// effect re-runs when history loads, which can let the bottom read.
  bool _showsAllUnread(
    ReadStateState readState,
    Iterable<TimelineMessage> visible,
  ) {
    final readAt = readState.effectiveTimestamp(channelId);
    if (!savedPageGapless ||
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
