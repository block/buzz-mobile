import 'package:flutter/foundation.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:scrollable_positioned_list/scrollable_positioned_list.dart';

import 'quiet_agent_runs.dart';

/// How many times holding a reader's place has moved a list, for the live
/// work budget: live traffic that regroups no run moves none.
@visibleForTesting
int debugQuietRunPlaceMoves = 0;

/// A row's top and bottom edges as fractions of the viewport, from its top.
typedef _Edges = ({double top, double bottom});

/// Keeps [rows], a conversation's list rows, steady as its quiet agent runs
/// regroup: when a run opens, folds, or splits under a reply or an agent's
/// work, the reader's row keeps its place on screen. A tapped run's line or
/// Collapse row holds its place instead (see [QuietRunsOpenNotifier.open]).
///
/// It also holds every message of each open run in [channelId]'s open runs,
/// so a run that grows and then splits stays open in every part.
///
/// [idOf] gives an item's message id. The list shows the rows newest first
/// from its leading edge when [reverse], and otherwise after
/// [leadingItems] other items. [enabled] says whether to hold the reader's
/// place now, as when no link is being placed.
///
/// Returns whether a hold has moved the list since its last layout, when its
/// positions are stale.
bool Function() useQuietRunPlace<T>(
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
  final moved = useRef(false);
  final placed = useRef(const <String, _Edges>{});
  final groups = useRef(const <String, (String, int)>{});
  // The row to hold after a regroup, by its first message, and where its top
  // was. Placing a row that wasn't laid out takes a second pass.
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
        moved.value = true;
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
      moved.value = true;
      controller.jumpTo(
        index: index,
        alignment: reverse ? 1 - target.top - height : target.top,
      );
    }

    // Where each laid-out row sits, by the id of its first message.
    void record() {
      moved.value = false;
      if (pending.value case final target?) hold(target);
      final current = latest.value;
      placed.value = {
        for (final position in positions.itemPositions.value)
          if (_rowAt(position.index, current.length, reverse, leadingItems)
              case final row?)
            idOf(current[row].first): reverse
                ? (
                    top: 1 - position.itemTrailingEdge,
                    bottom: 1 - position.itemLeadingEdge,
                  )
                : (
                    top: position.itemLeadingEdge,
                    bottom: position.itemTrailingEdge,
                  ),
      };
    }

    positions.itemPositions.addListener(record);
    return () => positions.itemPositions.removeListener(record);
  }, [positions, controller]);

  useEffect(() {
    final members = [
      for (final row in rows)
        if (row case QuietRunHead(:final runIds)) ...runIds,
    ];
    // Not while building: the notifier's listeners rebuild.
    if (members.isNotEmpty) Future.microtask(() => runs.include(members));

    final before = groups.value;
    final after = _groupsOf(rows, idOf);
    groups.value = after;
    final regrouped = after.entries.any((entry) {
      final was = before[entry.key];
      return was != null && was != entry.value;
    });
    if (!regrouped || !enabled()) return null;
    // The rows laid out before this change, by their first message.
    final seen = placed.value;
    final hinted = switch (runs.placeHint) {
      final id? => before[id]?.$1,
      null => null,
    };
    final anchor = hinted != null && seen.containsKey(hinted)
        ? hinted
        : _nearestCentre(seen, (id) => before[id] == after[id]) ??
              _nearestCentre(seen, after.containsKey);
    if (anchor == null) return null;
    pending.value = (id: anchor, top: seen[anchor]!.top, passes: 2);
    return null;
  }, [rows]);
  return () => moved.value;
}

int? _rowAt(int index, int count, bool reverse, int leadingItems) {
  final row = reverse ? count - 1 - index : index - leadingItems;
  return row >= 0 && row < count ? row : null;
}

/// Each message's row, by the id of the row's first message, and its kind:
/// 0 for an ordinary row, 1 for an open run's first row, 2 for a folded run.
Map<String, (String, int)> _groupsOf<T>(
  List<List<T>> rows,
  String Function(T item) idOf,
) => {
  for (final row in rows)
    if (row.isNotEmpty)
      for (final item in row)
        idOf(item): (
          idOf(row.first),
          switch (row) {
            QuietRunHead() => 1,
            QuietRun() => 2,
            _ => 0,
          },
        ),
};

/// The laid-out row nearest the middle of the viewport that [keeps].
String? _nearestCentre(Map<String, _Edges> seen, bool Function(String) keeps) {
  String? nearest;
  var distance = double.infinity;
  for (final MapEntry(key: id, value: edges) in seen.entries) {
    if (!keeps(id)) continue;
    final d = ((edges.top + edges.bottom) / 2 - 0.5).abs();
    if (d < distance) {
      nearest = id;
      distance = d;
    }
  }
  return nearest;
}
