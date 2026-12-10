import 'package:hooks_riverpod/hooks_riverpod.dart';

import 'date_formatters.dart';
import 'timeline_message.dart';

/// Where a quiet agent message (`audience: agents`) sits in its run: the
/// uninterrupted messages of that kind on one local day, which a conversation
/// folds into one line, as desktop does.
///
/// [id] is the run's first message id, which keys whether the run is open.
/// [start] and [end] mark its first and last message; folded, the run shows
/// only its last. [mixed] is whether more than one agent wrote the run.
typedef QuietRunSlot = ({String id, bool start, bool end, bool mixed});

/// The run slot of the message at [index], or null when it doesn't fold.
///
/// [foldableAt] returns the message at an index when it folds into a run: a
/// quiet agent message whose replies don't need their own row. Any other
/// message, or a new local day, ends a run.
QuietRunSlot? quietRunSlot(
  int index,
  int length,
  TimelineMessage? Function(int index) foldableAt,
) {
  final message = foldableAt(index);
  if (message == null) return null;
  bool joins(int earlier) {
    final previous = foldableAt(earlier);
    final next = foldableAt(earlier + 1);
    return previous != null &&
        next != null &&
        isSameDay(previous.createdAt, next.createdAt);
  }

  var first = index;
  while (first > 0 && joins(first - 1)) {
    first -= 1;
  }
  var last = index;
  while (last + 1 < length && joins(last)) {
    last += 1;
  }
  final author = message.pubkey.toLowerCase();
  var mixed = false;
  for (var i = first; i <= last && !mixed; i++) {
    mixed = foldableAt(i)!.pubkey.toLowerCase() != author;
  }
  return (
    id: foldableAt(first)!.id,
    start: first == index,
    end: last == index,
    mixed: mixed,
  );
}

/// The quiet agent runs open in a conversation, by their first message id.
class QuietRunsOpenNotifier extends Notifier<Set<String>> {
  /// The channel whose runs this tracks.
  final String channelId;

  /// Creates the open runs of [channelId].
  QuietRunsOpenNotifier(this.channelId);

  @override
  Set<String> build() => const {};

  /// Opens or folds the run [id].
  void setOpen(String id, bool open) {
    if (state.contains(id) == open) return;
    state = open ? {...state, id} : state.difference({id});
  }
}

/// Which quiet agent runs are open, by channel, so a run's rows agree.
final quietRunsOpenProvider =
    NotifierProvider.family<QuietRunsOpenNotifier, Set<String>, String>(
      QuietRunsOpenNotifier.new,
    );
