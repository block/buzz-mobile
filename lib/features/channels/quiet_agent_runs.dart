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

/// How the folded line of a [QuietRun] shows its latest update.
enum QuietRunPart {
  /// The line of a run from one agent.
  line,

  /// The line of a run that several agents share, which names the latest
  /// update's author.
  namedLine,
}

/// How a [QuietRun] shows one message: as the folded run's [line], or, when
/// [line] is null, as its ordinary row with [showAuthor] and [showAvatar] set
/// as for any run of messages by one author.
typedef QuietRunRow = ({QuietRunPart? line, bool showAuthor, bool showAvatar});

/// Whether [run] is open in [open], the ids a conversation's open runs hold.
///
/// A run is open while any of its messages is in [open], so a run that grows,
/// as when an older page loads, stays open.
bool quietRunIsOpen(Set<String> open, Iterable<TimelineMessage> run) =>
    run.any((message) => open.contains(message.id));

/// The open quiet agent runs of one conversation, by the ids of messages in
/// them; see [quietRunIsOpen].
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
