import 'dart:collection';

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

import 'date_formatters.dart';
import 'timeline_message.dart';

/// A timeline row holding a folded run of quiet agent messages
/// (`audience: agents`): uninterrupted messages of that kind on one local day,
/// which a conversation shows as one line, as desktop does. A message folds
/// alone when nothing joins it.
final class QuietRun<T> extends UnmodifiableListView<T> {
  /// Wraps [source], the run's rows in timeline order.
  QuietRun(super.source);
}

/// The first shown row of an open run, which shows a Collapse row above its
/// ordinary message row. The run's other updates follow as ordinary rows, so
/// each has its own scroll position, read position and cached row.
final class QuietRunHead<T> extends UnmodifiableListView<T> {
  /// The ids of every message in the run, which Collapse folds.
  final List<String> runIds;

  /// Wraps [source], the run's first row.
  QuietRunHead(super.source, this.runIds);
}

/// [rows] with each run of rows that [foldable] returns a message for merged
/// into one [QuietRun]. A row that doesn't fold, or a new local day, ends a
/// run; other rows stay as they are.
///
/// The messages of each run in [open], by its first message, show as
/// ordinary rows, the first shown led by a [QuietRunHead]. So an open run
/// keeps its rows, and a folded one its line, as live activity arrives: only
/// opening or collapsing a run regroups it.
List<List<T>> foldQuietRuns<T>(
  List<List<T>> rows,
  TimelineMessage? Function(List<T> row) foldable,
  Map<String, List<String>> open,
) {
  final runOf = {
    for (final MapEntry(key: first, value: ids) in open.entries)
      for (final id in ids) id: first,
  };
  final headed = <String>{};
  final folded = <List<T>>[];
  var run = <List<T>>[];
  TimelineMessage? runEnd;
  void endRun() {
    if (run.isNotEmpty) folded.add(QuietRun([for (final row in run) ...row]));
    run = [];
    runEnd = null;
  }

  for (final row in rows) {
    final message = foldable(row);
    final openRun = runOf[message?.id];
    if (message == null ||
        openRun != null ||
        (runEnd != null && !isSameDay(runEnd!.createdAt, message.createdAt))) {
      endRun();
    }
    if (openRun != null) {
      folded.add(headed.add(openRun) ? QuietRunHead(row, open[openRun]!) : row);
    } else if (message == null) {
      folded.add(row);
    } else {
      run.add(row);
      runEnd = message;
    }
  }
  endRun();
  return folded;
}

/// How the folded line of a [QuietRun] shows: its latest update, with the
/// replies and agent work under any of its updates, so these never split it.
@immutable
final class QuietLine {
  /// The ids of the run's messages, oldest first, which tapping it opens.
  final List<String> ids;

  /// Whether several agents share the run, so the line names its latest
  /// update's author, as desktop does.
  final bool named;

  /// The replies to the run's updates.
  final int replies;

  /// Whether [replies] is only a lower bound, or still being counted.
  final bool moreReplies;

  /// Whether an agent is working under one of the run's updates.
  final bool working;

  const QuietLine({
    required this.ids,
    required this.named,
    this.replies = 0,
    this.moreReplies = false,
    this.working = false,
  });

  @override
  bool operator ==(Object other) =>
      other is QuietLine &&
      listEquals(other.ids, ids) &&
      other.named == named &&
      other.replies == replies &&
      other.moreReplies == moreReplies &&
      other.working == working;

  @override
  int get hashCode =>
      Object.hash(Object.hashAll(ids), named, replies, moreReplies, working);
}

/// Whether several agents share [run].
bool quietRunNamed(List<TimelineMessage> run) {
  final author = run.last.pubkey.toLowerCase();
  return run.any((message) => message.pubkey.toLowerCase() != author);
}

/// The open quiet agent runs of one conversation: each run's message ids,
/// oldest first, by its first message. A run's messages are those of its
/// line when it opened; messages that arrive later fold into lines of their
/// own.
class QuietRunsOpenNotifier extends Notifier<Map<String, List<String>>> {
  /// The channel whose runs this tracks.
  final String channelId;

  /// Creates the open runs of [channelId].
  QuietRunsOpenNotifier(this.channelId);

  @override
  Map<String, List<String>> build() => const {};

  /// The run whose first row on screen keeps its place as the next change
  /// regroups the runs, for that frame only, and whether the list then
  /// scrolls to show the run's end.
  ({List<String> ids, bool reveal})? get placeHint => _placeHint;
  ({List<String> ids, bool reveal})? _placeHint;

  void _holdPlace(List<String> ids, {bool reveal = false}) {
    _placeHint = (ids: ids, reveal: reveal);
    SchedulerBinding.instance.addPostFrameCallback((_) => _placeHint = null);
  }

  /// Opens the run of [ids], a folded line's messages, as when the line is
  /// tapped or a link or Jump to unread lands on it. A tapped line passes
  /// [keepPlace], so the open run starts where the line was and the list
  /// then scrolls to its last update.
  void open(List<String> ids, {bool keepPlace = false}) {
    if (ids.isEmpty || state.containsKey(ids.first)) return;
    if (keepPlace) _holdPlace(ids, reveal: true);
    state = {...state, ids.first: List.unmodifiable(ids)};
  }

  /// Folds the open run of [ids]. The folded line takes the place of the
  /// run's first row on screen, where its Collapse row was.
  void collapse(List<String> ids) {
    if (ids.isEmpty || !state.containsKey(ids.first)) return;
    _holdPlace(ids);
    state = {...state}..remove(ids.first);
  }
}

/// Which quiet agent runs are open, by channel, so a channel and its threads
/// agree.
final quietRunsOpenProvider =
    NotifierProvider.family<
      QuietRunsOpenNotifier,
      Map<String, List<String>>,
      String
    >(QuietRunsOpenNotifier.new);
