import 'package:flutter/foundation.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:scrollable_positioned_list/scrollable_positioned_list.dart';

import 'quiet_agent_runs.dart';

/// How many times holding a reader's place has moved a list, for the live
/// work budget: live traffic moves none.
@visibleForTesting
int debugQuietRunPlaceMoves = 0;

/// Keeps a tapped run's line or Collapse row in place on screen as its run
/// opens or folds (see [QuietRunsOpenNotifier.placeHint]), so the reader
/// stays where they tapped. Only the reader regroups runs, so nothing else
/// needs holding.
///
/// [rows] are a conversation's list rows and [idOf] gives an item's message
/// id. The list shows the rows newest first from its leading edge when
/// [reverse], and otherwise after [leadingItems] other items. [enabled] says
/// whether to hold the place now, as when no link is being placed.
void useQuietRunPlace<T>(
  WidgetRef ref,
  String channelId,
  List<List<T>> rows, {
  required String Function(T item) idOf,
  required ItemScrollController controller,
  required ItemPositionsListener positions,
  required bool Function() enabled,
  bool reverse = false,
  int leadingItems = 0,
}) {
  final runs = ref.read(quietRunsOpenProvider(channelId).notifier);
  final latest = useRef(rows)..value = rows;
  final enabledNow = useRef(enabled)..value = enabled;
  final tops = useRef(const <String, double>{});
  final rowOf = useRef(const <String, String>{});
  // The row to hold after a tap, by its first message, and where its top was.
  // Placing a row that wasn't laid out takes a second pass.
  final pending = useRef<({String id, double top, int passes})?>(null);

  useEffect(() {
    // The list publishes positions after each layout, so a hold placed here
    // sees the regrouped rows.
    void hold(({String id, double top, int passes}) target) {
      pending.value = null;
      // Jumping would stop the reader's drag or fling, or a jump that now
      // owns the place; they lead instead.
      if (!controller.isAttached ||
          controller.isScrolling ||
          !enabledNow.value()) {
        return;
      }
      final current = latest.value;
      final row = current.indexWhere(
        (r) => r.any((item) => idOf(item) == target.id),
      );
      if (row < 0) return;
      final index = reverse ? current.length - 1 - row : row + leadingItems;
      final now = positions.itemPositions.value
          .where((position) => position.index == index)
          .firstOrNull;
      if (now == null) {
        // Bring the row into layout first; the next pass places its top.
        debugQuietRunPlaceMoves++;
        controller.jumpTo(index: index, alignment: reverse ? 0.5 : target.top);
        if (target.passes > 1) {
          pending.value = (
            id: target.id,
            top: target.top,
            passes: target.passes - 1,
          );
        }
        return;
      }
      final top = reverse ? 1 - now.itemTrailingEdge : now.itemLeadingEdge;
      if ((top - target.top).abs() < 0.0005) return;
      // A reversed list aligns a row's bottom, so its top needs its height.
      final height = now.itemTrailingEdge - now.itemLeadingEdge;
      debugQuietRunPlaceMoves++;
      controller.jumpTo(
        index: index,
        alignment: reverse ? 1 - target.top - height : target.top,
      );
    }

    // Where each laid-out row's top sits, as a fraction of the viewport from
    // its top, by the id of the row's first message.
    void record() {
      if (pending.value case final target?) hold(target);
      final current = latest.value;
      tops.value = {
        for (final position in positions.itemPositions.value)
          if (_rowAt(position.index, current.length, reverse, leadingItems)
              case final row?)
            idOf(current[row].first): reverse
                ? 1 - position.itemTrailingEdge
                : position.itemLeadingEdge,
      };
    }

    positions.itemPositions.addListener(record);
    return () => positions.itemPositions.removeListener(record);
  }, [positions, controller]);

  useEffect(() {
    final before = rowOf.value;
    rowOf.value = {
      for (final row in rows)
        for (final item in row) idOf(item): idOf(row.first),
    };
    final hinted = runs.placeHint?.map((id) => before[id]).nonNulls.firstOrNull;
    final top = tops.value[hinted];
    if (hinted == null || top == null || !enabled()) return null;
    pending.value = (id: hinted, top: top, passes: 2);
    return null;
  }, [rows]);
}

int? _rowAt(int index, int count, bool reverse, int leadingItems) {
  final row = reverse ? count - 1 - index : index - leadingItems;
  return row >= 0 && row < count ? row : null;
}
