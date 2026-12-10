part of '../channel_detail_page.dart';

/// Built timeline rows, kept for reuse; see [useMessageRowCache].
MessageRowCache _useRowCache(_MessageList list, List<Object?> pageInputs) =>
    useMessageRowCache([
      ...pageInputs,
      list.channelId,
      list.currentPubkey,
      list.isMember,
      list.isArchived,
      list.composerFocusNode,
      list.restoreComposerFocus,
      list.welcomeAgent,
      list.initialMessageId,
      list.messageTarget,
      list.notifier.reachedOldest,
      TypingMotionPreview.enabled,
    ]);

typedef _RowDisplayFlags = ({
  bool showDayDivider,
  bool showAuthor,
  bool showAvatar,
  QuietRunSlot? quietRun,
  bool endsDay,
});

/// Derives the neighbor-dependent flags for a main-timeline row so [_rowInputs]
/// depends only on visual boundaries rather than neighbor object identity.
_RowDisplayFlags _rowDisplayFlags(
  List<List<MainTimelineEntry>> displayEntries,
  int chronIdx,
) {
  final message = displayEntries[chronIdx].first.message;
  final prevMessage = chronIdx > 0
      ? displayEntries[chronIdx - 1].first.message
      : null;
  final nextMessage = chronIdx + 1 < displayEntries.length
      ? displayEntries[chronIdx + 1].first.message
      : null;
  final showDayDivider =
      prevMessage == null ||
      !isSameDay(prevMessage.createdAt, message.createdAt);
  // A run of quiet agent messages folds into one line beside its latest
  // author's avatar, so the message after it names its author, and a bubble
  // just above it from the same author leaves its avatar to the line.
  final showAuthor =
      !message.isSystem &&
      (message.hasAttachments ||
          prevMessage?.hasAttachments == true ||
          prevMessage == null ||
          prevMessage.isSystem ||
          prevMessage.isQuietAgent ||
          showDayDivider ||
          prevMessage.pubkey.toLowerCase() != message.pubkey.toLowerCase() ||
          (message.createdAt - prevMessage.createdAt) > 300);
  final showAvatar =
      message.hasAttachments ||
      nextMessage == null ||
      nextMessage.isSystem ||
      nextMessage.hasAttachments ||
      !isSameDay(message.createdAt, nextMessage.createdAt) ||
      nextMessage.pubkey.toLowerCase() != message.pubkey.toLowerCase() ||
      nextMessage.createdAt - message.createdAt > 300;
  final endsDay =
      nextMessage != null &&
      !isSameDay(message.createdAt, nextMessage.createdAt);
  return (
    showDayDivider: showDayDivider,
    showAuthor: showAuthor,
    showAvatar: showAvatar,
    quietRun: quietRunSlot(chronIdx, displayEntries.length, (index) {
      final group = displayEntries[index];
      final entry = group.first;
      // A thread's reply count stays in view, so its root keeps its bubble.
      return group.length == 1 &&
              entry.summary == null &&
              !entry.message.isSystem &&
              entry.message.isQuietAgent
          ? entry.message
          : null;
    }),
    endsDay: endsDay,
  );
}

/// Everything one timeline row is built from beyond the shared inputs.
///
/// [rowInputs] holds the derived neighbor flags (day divider, author, avatar,
/// edge position) and anything else particular to the row.
List<Object?> _rowInputs(
  List<MainTimelineEntry> entryGroup,
  List<Object?> rowInputs,
) {
  final first = entryGroup.first;
  final summary = first.summary;
  return [
    for (final input in rowInputs)
      if (input is Iterable) ...[input.length, ...input] else input,
    first.huddleEndedAt,
    summary?.replyCount,
    summary?.isLowerBound,
    summary?.isCountPending,
    summary?.lastReplyAt,
    ...?summary?.participantPubkeys,
    entryGroup.length,
    for (final grouped in entryGroup) grouped.message,
  ];
}
