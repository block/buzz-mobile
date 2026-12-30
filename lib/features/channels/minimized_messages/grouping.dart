import '../timeline_message.dart';

enum MinimizedMode { gutter, rows }

enum MarkKind { title, relay, mixed }

String markCount(int count) => count > 99 ? '99+' : '$count';

MarkKind markKind(List<MainTimelineEntry> run) {
  final relay = run.first.message.minimized!.relay != null;
  if (run.any((entry) => (entry.message.minimized!.relay != null) != relay)) {
    return MarkKind.mixed;
  }
  return relay ? MarkKind.relay : MarkKind.title;
}

typedef FoldedTimeline = ({
  List<List<MainTimelineEntry>> rows,
  Map<String, int> slotById,
  Set<String> marks,
});

/// Fold the channel's chronologically merged, visible membership groups.
/// A stable oldest id names each mark. Every member remains addressable.
/// Neither unread state nor sender participates in the partition.
FoldedTimeline foldMinimizedRuns(
  List<List<MainTimelineEntry>> groups, {
  MinimizedMode mode = MinimizedMode.gutter,
  Map<String, String> verifiedOwners = const {},
  Set<String> unconfirmed = const {},
}) {
  final rows = <List<MainTimelineEntry>>[];
  final slots = <String, int>{};
  final marks = <String>{};
  DateTime? lastDay;
  for (final group in groups) {
    final entry = group.first;
    final message = entry.message;
    final candidate = message.minimized;
    final relay = candidate?.relay;
    // Public relays with a thread keep their normal reply summary.
    if (candidate == null ||
        unconfirmed.contains(message.id) ||
        (relay != null &&
            (verifiedOwners[relay.agent] != message.pubkey ||
                (entry.summary?.replyCount ?? 0) > 0))) {
      lastDay = null;
      for (final member in group) {
        slots[member.message.id] = rows.length;
      }
      rows.add(group);
      continue;
    }
    final date = DateTime.fromMillisecondsSinceEpoch(message.createdAtMs);
    if (mode == MinimizedMode.rows ||
        lastDay == null ||
        lastDay.year != date.year ||
        lastDay.month != date.month ||
        lastDay.day != date.day) {
      rows.add([]);
      marks.add(message.id);
    }
    rows.last.add(entry);
    slots[message.id] = rows.length - 1;
    lastDay = date;
  }
  return (rows: rows, slotById: slots, marks: marks);
}
