import 'dart:collection';

import 'package:hooks_riverpod/hooks_riverpod.dart';

import 'date_formatters.dart';
import 'timeline_message.dart';

/// A timeline row holding a run of quiet agent messages (`audience: agents`):
/// uninterrupted messages of that kind on one local day, which a conversation
/// folds into one line, as desktop does. A message folds alone when nothing
/// joins it.
final class QuietRun<T> extends UnmodifiableListView<T> {
  /// Wraps [source], the run's rows in timeline order.
  QuietRun(super.source);
}

/// [rows] with each run of rows that [foldable] returns a message for merged
/// into one [QuietRun]. A row that doesn't fold, or a new local day, ends a
/// run; other rows stay as they are.
List<List<T>> foldQuietRuns<T>(
  List<List<T>> rows,
  TimelineMessage? Function(List<T> row) foldable,
) {
  final folded = <List<T>>[];
  var run = <T>[];
  TimelineMessage? runEnd;
  void endRun() {
    if (run.isEmpty) return;
    folded.add(QuietRun(run));
    run = <T>[];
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
      run.addAll(row);
    }
  }
  endRun();
  return folded;
}

/// How one message of a [QuietRun] shows.
enum QuietRunPart {
  /// The folded run's line, showing this, its latest update.
  line,

  /// The line of a folded run that several agents share, which names this
  /// update's author.
  namedLine,

  /// One update of the open run.
  update,
}

/// Which quiet agent runs a conversation shows open, and which of their
/// updates it shows in full, by message id.
///
/// A run is open while any of its messages is in `runs`, so a run that grows,
/// as when an older page loads, stays open.
typedef QuietRunsOpen = ({Set<String> runs, Set<String> updates});

/// Whether [run] is open in [open].
bool quietRunIsOpen(QuietRunsOpen open, Iterable<TimelineMessage> run) =>
    run.any((message) => open.runs.contains(message.id));

/// The open quiet agent runs of one conversation; see [QuietRunsOpen].
class QuietRunsOpenNotifier extends Notifier<QuietRunsOpen> {
  /// The channel whose runs this tracks.
  final String channelId;

  /// Creates the open runs of [channelId].
  QuietRunsOpenNotifier(this.channelId);

  @override
  QuietRunsOpen build() => (runs: const {}, updates: const {});

  /// Opens the run holding the message [id].
  void open(String id) {
    if (state.runs.contains(id)) return;
    state = (runs: {...state.runs, id}, updates: state.updates);
  }

  /// Folds the run of [ids], and the updates it showed in full.
  void collapse(Iterable<String> ids) {
    final folded = ids.toSet();
    if (!folded.any(
      (id) => state.runs.contains(id) || state.updates.contains(id),
    )) {
      return;
    }
    state = (
      runs: state.runs.difference(folded),
      updates: state.updates.difference(folded),
    );
  }

  /// Shows the update [id] in full, or folds it back to its preview.
  void toggleUpdate(String id) {
    final updates = state.updates.contains(id)
        ? state.updates.difference({id})
        : {...state.updates, id};
    state = (runs: state.runs, updates: updates);
  }

  /// Opens the run holding the message [id] with that update in full, as
  /// when a link or Jump to unread lands on it.
  void reveal(String id) {
    if (state.runs.contains(id) && state.updates.contains(id)) return;
    state = (runs: {...state.runs, id}, updates: {...state.updates, id});
  }
}

/// Which quiet agent runs are open, by channel, so a channel and its threads
/// agree.
final quietRunsOpenProvider =
    NotifierProvider.family<QuietRunsOpenNotifier, QuietRunsOpen, String>(
      QuietRunsOpenNotifier.new,
    );
