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
      list.notifier.reachedOldest,
      TypingMotionPreview.enabled,
    ]);

typedef _RowDisplayFlags = ({
  bool showDayDivider,
  bool showAuthor,
  bool showAvatar,
  bool endsDay,
});

/// Derives the neighbor-dependent flags for a main-timeline row so [_rowInputs]
/// depends only on visual boundaries rather than neighbor object identity.
_RowDisplayFlags _rowDisplayFlags(
  List<List<MainTimelineEntry>> displayEntries,
  int chronIdx,
) {
  final group = displayEntries[chronIdx];
  final message = group.first.message;
  final prevGroup = chronIdx > 0 ? displayEntries[chronIdx - 1] : null;
  final prevMessage = prevGroup?.first.message;
  final nextGroup = chronIdx + 1 < displayEntries.length
      ? displayEntries[chronIdx + 1]
      : null;
  final nextMessage = nextGroup?.first.message;
  final showDayDivider =
      prevMessage == null ||
      !isSameDay(prevMessage.createdAt, message.createdAt);
  // A folded run of quiet agent messages is one line beside its latest
  // author's avatar, and an open one starts below a Collapse row, so the
  // bubbles either side keep their own author and avatar.
  final showAuthor =
      !message.isSystem &&
      (message.hasAttachments ||
          prevMessage?.hasAttachments == true ||
          prevMessage == null ||
          prevMessage.isSystem ||
          prevGroup is QuietRun ||
          group is QuietRunHead ||
          showDayDivider ||
          prevMessage.pubkey.toLowerCase() != message.pubkey.toLowerCase() ||
          (message.createdAt - prevMessage.createdAt) > 300);
  final showAvatar =
      message.hasAttachments ||
      nextMessage == null ||
      nextMessage.isSystem ||
      nextGroup is QuietRun ||
      nextGroup is QuietRunHead ||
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
    endsDay: endsDay,
  );
}

/// The timeline's rows: [entries] with membership changes grouped, and each
/// run of quiet agent messages folded into a [QuietRun], unless [open] holds
/// it; see [foldQuietRuns].
List<List<MainTimelineEntry>> _timelineRows(
  List<MainTimelineEntry> entries,
  Map<String, List<String>> open,
) => foldQuietRuns(groupMembershipTimelineEntries(entries), (group) {
  final message = group.first.message;
  return group.length == 1 && !message.isSystem && message.isQuietAgent
      ? message
      : null;
}, open);

/// Each row's chronological index, by the id of its first message.
Map<String, int> _slotIndexById(List<List<MainTimelineEntry>> rows) => {
  for (var i = 0; i < rows.length; i++) rows[i].first.message.id: i,
};

/// The reversed list index of the row in [rows] that holds [messageId].
int? _reversedIndexOf(List<List<MainTimelineEntry>> rows, String? messageId) {
  if (messageId == null) return null;
  final chronologicalIndex = rows.indexWhere(
    (group) => group.any((entry) => entry.message.id == messageId),
  );
  return chronologicalIndex < 0 ? null : rows.length - 1 - chronologicalIndex;
}

/// Makes [change] and waits for the next frame's layout. Says whether no
/// touch or newer jump or scroll overtook the list meanwhile.
Future<bool> _nextLayout(
  ItemScrollController controller,
  VoidCallback change,
) async {
  final request = controller.generation;
  change();
  await WidgetsBinding.instance.endOfFrame;
  return controller.generation == request;
}

/// Animates to the row at [index] that holds the message [id]. If live work
/// moved or resized rows meanwhile, so its row didn't land (see [_landed]),
/// lands on it again, unless a touch or a newer jump or scroll overtook the
/// request or [stillWanted] says no.
Future<void> _scrollToMessage(
  ItemScrollController controller,
  int index,
  String id, {
  required List<List<MainTimelineEntry>> Function() rows,
  required Iterable<ItemPosition> Function() positions,
  required bool Function() stillWanted,
}) async {
  final scroll = controller.scrollTo(
    index: index,
    alignment: 0.35,
    duration: const Duration(milliseconds: 220),
    curve: Curves.easeOutCubic,
  );
  final request = controller.generation;
  await scroll;
  // The scroll ends on its last tick, before that frame's layout publishes
  // positions.
  await WidgetsBinding.instance.endOfFrame;
  if (controller.generation != request || !stillWanted()) return;
  final current = rows();
  final settled = _reversedIndexOf(current, id);
  if (settled == null) return;
  if (_landed(positions(), settled, 0.35, oldest: current.length - 1)) return;
  controller.jumpTo(index: settled, alignment: 0.35);
}

/// Whether the item at [index] rests near [alignment], or as near as the
/// list scrolls: past it toward older rows only when the row at [oldest], or
/// an item beyond it, ends in view, and toward newer rows only when item 0
/// starts in view.
bool _landed(
  Iterable<ItemPosition> positions,
  int index,
  double alignment, {
  required int oldest,
}) {
  final at = positions.where((p) => p.index == index).firstOrNull;
  if (at == null) return false;
  final off = at.itemLeadingEdge - alignment;
  if (off.abs() < 0.05) return true;
  return off > 0
      ? positions.any((p) => p.index >= oldest && p.itemTrailingEdge <= 1)
      : positions.any((p) => p.index == 0 && p.itemLeadingEdge >= 0);
}

/// Whether the latest row, item 0, rests with its leading edge on the
/// composer at [boundary]; a row pulled off it doesn't.
bool _restsAtLatest(Iterable<ItemPosition> positions, double boundary) =>
    positions.any(
      (position) =>
          position.index == 0 &&
          (position.itemLeadingEdge - boundary).abs() < 0.01,
    );

/// The message ids of the row at [reversedIndex] when it's a folded run,
/// which a link or Jump to unread opens before aiming at the message's own
/// row.
List<String>? _foldedRun(
  List<List<MainTimelineEntry>> rows,
  int reversedIndex,
) => switch (rows[rows.length - 1 - reversedIndex]) {
  final QuietRun<MainTimelineEntry> run => [
    for (final entry in run) entry.message.id,
  ],
  _ => null,
};

/// How [group] shows when it's a folded run, with the replies and agent
/// work, by root in [threadWorking], under its updates in place of a reply
/// footer; null for any other row.
QuietLine? _quietLine(
  List<MainTimelineEntry> group,
  Map<String, List<String>> threadWorking,
) {
  if (group is! QuietRun) return null;
  final summaries = [for (final entry in group) ?entry.summary];
  return QuietLine(
    ids: [for (final entry in group) entry.message.id],
    named: quietRunNamed([for (final entry in group) entry.message]),
    replies: summaries.fold(0, (sum, summary) => sum + summary.replyCount),
    moreReplies: summaries.any(
      (summary) => summary.isLowerBound || summary.isCountPending,
    ),
    working: group.any(
      (entry) => threadWorking.containsKey(entry.message.id.toLowerCase()),
    ),
  );
}

/// Whether the frame is laying out, when a widget can't change its state.
bool _inLayout() =>
    SchedulerBinding.instance.schedulerPhase ==
    SchedulerPhase.persistentCallbacks;

typedef _DayIndex = ({
  Map<int, int> timestamp,
  Map<int, int> start,
  Map<int, int> header,
});

/// Each row's local day, by reversed index: the day's timestamp, the
/// reversed index of its first row, and the rows that start a day.
_DayIndex _dayIndex(List<List<MainTimelineEntry>> displayEntries) {
  final dayTimestampByReversedIndex = <int, int>{};
  final dayStartByReversedIndex = <int, int>{};
  final dayHeaderTimestampByReversedIndex = <int, int>{};
  var currentDayTimestamp = displayEntries.firstOrNull?.first.message.createdAt;
  var currentDayStartIndex = displayEntries.isEmpty
      ? -1
      : displayEntries.length - 1;
  for (
    var chronologicalIndex = 0;
    chronologicalIndex < displayEntries.length;
    chronologicalIndex += 1
  ) {
    final message = displayEntries[chronologicalIndex].first.message;
    // A membership group can span days; it sits under its first change's
    // day, so the next row compares against that same change.
    final previousMessage = chronologicalIndex > 0
        ? displayEntries[chronologicalIndex - 1].first.message
        : null;
    final startsDay =
        previousMessage == null ||
        !isSameDay(previousMessage.createdAt, message.createdAt);
    final reversedIndex = displayEntries.length - 1 - chronologicalIndex;
    if (startsDay) {
      currentDayTimestamp = message.createdAt;
      currentDayStartIndex = reversedIndex;
      dayHeaderTimestampByReversedIndex[reversedIndex] = message.createdAt;
    }
    final dayTimestamp = currentDayTimestamp;
    if (dayTimestamp != null) {
      dayTimestampByReversedIndex[reversedIndex] = dayTimestamp;
      dayStartByReversedIndex[reversedIndex] = currentDayStartIndex;
    }
  }
  return (
    timestamp: dayTimestampByReversedIndex,
    start: dayStartByReversedIndex,
    header: dayHeaderTimestampByReversedIndex,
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
    entryGroup.runtimeType,
    if (entryGroup case QuietRunHead(:final runIds)) ...runIds,
  ];
}
