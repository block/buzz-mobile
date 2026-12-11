import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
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
/// stays where they tapped. The list then scrolls an opened run until its last
/// update shows above [visibleEnd], the fraction of the viewport from its top
/// where the composer starts covering rows. Only the reader regroups runs, so
/// nothing else needs holding.
///
/// [rows] are a conversation's list rows and [idOf] gives an item's message
/// id. The list shows the rows newest first from its leading edge when
/// [reverse], and otherwise after [leadingItems] other items, with an item
/// after the last row. [enabled] says whether to hold the place now, as when
/// no link is being placed.
void useQuietRunPlace<T>(
  WidgetRef ref,
  String channelId,
  List<List<T>> rows, {
  required String Function(T item) idOf,
  required ItemScrollController controller,
  required ItemPositionsListener positions,
  required bool Function() enabled,
  required double Function() visibleEnd,
  bool reverse = false,
  int leadingItems = 0,
}) {
  final runs = ref.read(quietRunsOpenProvider(channelId).notifier);
  final latest = useRef(rows)..value = rows;
  final enabledNow = useRef(enabled)..value = enabled;
  final visibleEndNow = useRef(visibleEnd)..value = visibleEnd;
  final context = useContext();
  final animate = useRef(true)
    ..value =
        !MediaQuery.disableAnimationsOf(context) &&
        !(defaultTargetPlatform == TargetPlatform.iOS &&
            View.of(
              context,
            ).platformDispatcher.accessibilityFeatures.reduceMotion);
  final tops = useRef(const <String, double>{});
  final rowOf = useRef(const <String, String>{});
  // The row to hold after a tap, by its first message, and where its top was.
  // Placing a row that wasn't laid out takes a second pass. [end] is the row
  // to show once the hold is done.
  final pending = useRef<_Hold?>(null);
  final reveal = useRef<String?>(null);

  useEffect(() {
    // Jumping or scrolling would stop the reader's drag or fling, or a jump
    // that now owns the place; they lead instead.
    bool free() =>
        controller.isAttached && !controller.isScrolling && enabledNow.value();
    ({int index, ItemPosition? now})? find(String id) {
      final current = latest.value;
      final row = current.indexWhere((r) => r.any((item) => idOf(item) == id));
      if (row < 0) return null;
      final index = reverse ? current.length - 1 - row : row + leadingItems;
      return (
        index: index,
        now: positions.itemPositions.value
            .where((position) => position.index == index)
            .firstOrNull,
      );
    }

    // Scrolls until the bottom of [id]'s row shows above the composer.
    void show(String id) {
      reveal.value = null;
      if (!free()) return;
      final (:index, :now) = find(id) ?? (index: -1, now: null);
      if (index < 0) return;
      final end = visibleEndNow.value();
      final bottom = switch (now) {
        null => double.infinity,
        _ when reverse => 1 - now.itemLeadingEdge,
        _ => now.itemTrailingEdge,
      };
      if (bottom <= end + 0.001) return;
      debugQuietRunPlaceMoves++;
      // A reversed list aligns a row's bottom; otherwise the next item's top
      // is the row's bottom.
      final (target, alignment) = reverse ? (index, 1 - end) : (index + 1, end);
      if (!animate.value) {
        controller.jumpTo(index: target, alignment: alignment);
        return;
      }
      unawaited(
        controller.scrollTo(
          index: target,
          alignment: alignment,
          duration: const Duration(milliseconds: 300),
          curve: Curves.easeOutCubic,
        ),
      );
    }

    // The list publishes positions after each layout, so a hold placed here
    // sees the regrouped rows.
    void hold(_Hold target) {
      pending.value = null;
      if (!free()) return;
      final (:index, :now) = find(target.id) ?? (index: -1, now: null);
      if (index < 0) return;
      if (now == null) {
        // Bring the row into layout first; the next pass places its top.
        debugQuietRunPlaceMoves++;
        controller.jumpTo(index: index, alignment: reverse ? 0.5 : target.top);
        if (target.passes > 1) {
          pending.value = target.next();
        } else {
          reveal.value = target.end;
        }
        return;
      }
      final top = reverse ? 1 - now.itemTrailingEdge : now.itemLeadingEdge;
      if ((top - target.top).abs() < 0.0005) {
        // Already in place: no jump will republish positions, so show now.
        if (target.end case final end?) show(end);
        return;
      }
      reveal.value = target.end;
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
      if (pending.value case final target?) {
        hold(target);
      } else if (reveal.value case final id?) {
        show(id);
      }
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
    final hint = runs.placeHint;
    final hinted = hint?.ids.map((id) => before[id]).nonNulls.firstOrNull;
    final top = tops.value[hinted];
    if (hint == null || hinted == null || top == null || !enabled()) {
      return null;
    }
    final end = hint.reveal ? rowOf.value[hint.ids.last] : null;
    pending.value = (id: hinted, top: top, passes: 2, end: end);
    return null;
  }, [rows]);
}

typedef _Hold = ({String id, double top, int passes, String? end});

extension on _Hold {
  _Hold next() => (id: id, top: top, passes: passes - 1, end: end);
}

int? _rowAt(int index, int count, bool reverse, int leadingItems) {
  final row = reverse ? count - 1 - index : index - leadingItems;
  return row >= 0 && row < count ? row : null;
}
