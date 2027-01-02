import '../date_formatters.dart' show isSameDay;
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
  bool hasRuns,
});

bool _hasReplies(MainTimelineEntry entry) =>
    (entry.summary?.replyCount ?? 0) > 0;

/// Stable provider identity even when late history reorders the senders.
String foldableAgentKeys(List<MainTimelineEntry> entries) {
  final keys = <String>{
    for (final entry in entries)
      if (!_hasReplies(entry) &&
          entry.message.minimized?.relay != null &&
          entry.message.minimized!.hasTitle)
        entry.message.minimized!.relay!.agent,
  };
  return (keys.toList()..sort()).join(',');
}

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
  TimelineMessage? previous;
  for (final group in groups) {
    final entry = group.first;
    final message = entry.message;
    final candidate = message.minimized;
    final relay = candidate?.relay;
    // Public relays with a thread keep their normal reply summary.
    if (candidate == null ||
        !candidate.hasTitle ||
        unconfirmed.contains(message.id) ||
        (relay != null &&
            (verifiedOwners[relay.agent]?.toLowerCase() !=
                    message.pubkey.toLowerCase() ||
                _hasReplies(entry)))) {
      previous = null;
      for (final member in group) {
        slots[member.message.id] = rows.length;
      }
      rows.add(group);
      continue;
    }
    if (mode == MinimizedMode.rows ||
        previous == null ||
        !isSameDay(previous.createdAt, message.createdAt)) {
      rows.add([]);
      marks.add(message.id);
    }
    rows.last.add(entry);
    slots[message.id] = rows.length - 1;
    previous = message;
  }
  return (
    rows: rows,
    slotById: slots,
    marks: marks,
    hasRuns: rows.length < groups.length,
  );
}
