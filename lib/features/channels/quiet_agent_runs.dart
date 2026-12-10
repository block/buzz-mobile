import 'dart:collection';

import 'package:flutter_hooks/flutter_hooks.dart';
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

/// The first row of an open run, which shows a Collapse row above its
/// ordinary message row. The run's other updates follow as ordinary rows, so
/// each has its own scroll position, read position and cached row.
final class QuietRunHead<T> extends UnmodifiableListView<T> {
  /// The ids of every message in the run, which Collapse folds.
  final List<String> runIds;

  /// Wraps [source], the run's first row.
  QuietRunHead(super.source, this.runIds);
}

/// [rows] with each run of rows that [foldable] returns a message for merged
/// into one [QuietRun], or, when [open] holds one of its messages, led by a
/// [QuietRunHead]. A row that doesn't fold, or a new local day, ends a run;
/// other rows stay as they are.
List<List<T>> foldQuietRuns<T>(
  List<List<T>> rows,
  TimelineMessage? Function(List<T> row) foldable,
  Set<String> open,
) {
  final folded = <List<T>>[];
  var run = <List<T>>[];
  var ids = <String>[];
  TimelineMessage? runEnd;
  void endRun() {
    if (run.isEmpty) return;
    if (ids.any(open.contains)) {
      folded
        ..add(QuietRunHead(run.first, ids))
        ..addAll(run.skip(1));
    } else {
      folded.add(QuietRun([for (final row in run) ...row]));
    }
    run = [];
    ids = [];
  }

  for (final row in rows) {
    final message = foldable(row);
    if (message == null ||
        (runEnd != null && !isSameDay(runEnd.createdAt, message.createdAt))) {
      endRun();
    }
    runEnd = message;
    if (message == null) {
      folded.add(row);
    } else {
      run.add(row);
      ids.add(message.id);
    }
  }
  endRun();
  return folded;
}

/// The part a folded [run] shows as: a run that several agents share names
/// its latest author.
QuietRunPart quietRunPart(List<TimelineMessage> run) {
  final author = run.last.pubkey.toLowerCase();
  return run.any((message) => message.pubkey.toLowerCase() != author)
      ? QuietRunPart.namedLine
      : QuietRunPart.line;
}

/// How the folded line of a [QuietRun] shows its latest update.
enum QuietRunPart {
  /// The line of a run from one agent.
  line,

  /// The line of a run that several agents share, which names the latest
  /// update's author.
  namedLine,
}

/// The open quiet agent runs of one conversation, by the ids of messages in
/// them. A run is open while any of its messages is held, so a run that grows,
/// as when an older page loads, stays open.
class QuietRunsOpenNotifier extends Notifier<Set<String>> {
  /// The channel whose runs this tracks.
  final String channelId;

  /// Creates the open runs of [channelId].
  QuietRunsOpenNotifier(this.channelId);

  @override
  Set<String> build() => const {};

  /// Opens the run holding the message [id], as when its line is tapped or a
  /// link or Jump to unread lands on it.
  void open(String id) {
    if (state.contains(id)) return;
    state = {...state, id};
  }

  /// Holds [ids] too, so every part of a run they share stays open.
  void include(Iterable<String> ids) {
    if (ids.every(state.contains)) return;
    state = {...state, ...ids};
  }

  /// Folds the run of [ids].
  void collapse(Iterable<String> ids) {
    final folded = ids.toSet();
    if (!folded.any(state.contains)) return;
    state = state.difference(folded);
  }
}

/// Which quiet agent runs are open, by channel, so a channel and its threads
/// agree.
final quietRunsOpenProvider =
    NotifierProvider.family<QuietRunsOpenNotifier, Set<String>, String>(
      QuietRunsOpenNotifier.new,
    );

/// Holds every message of each open run among [rows] in [channelId]'s open
/// runs. A run that grows and then splits, as when a reply or an agent's work
/// lands under one of its updates, so stays open in every part rather than
/// folding under the reader.
void useOpenRunMembers(
  WidgetRef ref,
  String channelId,
  List<List<Object?>> rows,
) {
  final notifier = ref.read(quietRunsOpenProvider(channelId).notifier);
  useEffect(() {
    final ids = [
      for (final row in rows)
        if (row case QuietRunHead(:final runIds)) ...runIds,
    ];
    // Not while building: the notifier's listeners rebuild.
    if (ids.isNotEmpty) Future.microtask(() => notifier.include(ids));
    return null;
  }, [rows]);
}
