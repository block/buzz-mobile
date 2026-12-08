part of '../thread_detail_page.dart';

/// How far the settled layout will move this top-anchored timeline when its
/// [bottomInset] changes by [delta], the IME lift and composer dock growth it
/// doesn't reserve yet, which is how far [AndroidImeFollow] paints it.
///
/// Opening moves rows only through the tail follow, and only past any empty
/// space below the [tail] anchor it follows; closing pulls the position down only where
/// it would pass the shrunken scroll end. After a [drop] lays the timeline out
/// closed, the live inset maps back through the layout from before it.
double _threadImeShift(
  double delta, {
  required ScrollPosition? position,
  required ItemPosition? Function() tail,
  required double bottomInset,
  required _ThreadImeDrop? drop,
}) {
  if (drop != null && delta > 0) {
    final laidOut = bottomInset - drop.inset;
    return _threadDropShift(drop, laidOut + delta) -
        _threadDropShift(drop, laidOut);
  }
  if (position == null || !position.hasContentDimensions) return 0;
  if (delta < 0) return _threadCloseShift(position, delta);
  return math.max(0.0, delta - _threadTailSlack(position, tail(), bottomInset));
}

ItemPosition? _threadItemAt(ItemPositionsListener listener, int index) =>
    listener.itemPositions.value
        .where((item) => item.index == index)
        .firstOrNull;

/// The empty space below the [tail] anchor that opening fills before the rows
/// move, or infinity without one.
double _threadTailSlack(
  ScrollMetrics position,
  ItemPosition? tail,
  double bottomInset,
) {
  if (tail == null) return double.infinity;
  return math.max(
    0.0,
    position.viewportDimension * (1 - tail.itemLeadingEdge) -
        (Grid.xs + bottomInset),
  );
}

/// The scroll metrics, timeline bottom inset and tail slack of the layout
/// from when the IME started to drop.
typedef _ThreadImeDrop = ({ScrollMetrics metrics, double inset, double slack});

_ThreadImeDrop? _threadImeDropOf(
  ScrollPosition? position,
  ItemPosition? tail,
  double inset,
) => position == null || !position.hasContentDimensions
    ? null
    : (
        metrics: position.copyWith(),
        inset: inset,
        slack: _threadTailSlack(position, tail, inset),
      );

/// How far the layout from before the drop moved its rows for a [lift] past
/// its own: closing below it, or opening above it after a cancelled close.
double _threadDropShift(_ThreadImeDrop drop, double lift) => lift < 0
    ? _threadCloseShift(drop.metrics, lift)
    : math.max(0.0, lift - drop.slack);

/// How far closing the lift by [delta] pulls the rows down: only where the
/// position would pass the shrunken scroll end.
double _threadCloseShift(ScrollMetrics metrics, double delta) {
  // The positioned list's viewport is centered, so its extent can start
  // below zero.
  final end = math.max(
    metrics.minScrollExtent,
    metrics.maxScrollExtent + delta,
  );
  return math.min(0.0, end - metrics.pixels);
}

/// Moves [position] by the [shift] [AndroidImeFollow] paints when the IME
/// settles. Otherwise the padding change lands a frame before the tail
/// correction and flashes the rows back; this way the settled layout paints
/// them exactly where the follower left them.
void _keepThreadImeShift(ScrollPosition? position, double shift) {
  if (shift == 0 || position == null || !position.hasContentDimensions) return;
  position.correctPixels(position.pixels + shift);
}

/// Settles the thread's keyboard inset at [nextInset], shifting its scroll
/// position by what the follower painted. A [drops] call, on the keyboard's
/// first falling frame, lays the list out closed through [dropped] alone, so
/// the page doesn't rebuild until the keyboard settles. Reads wait from the
/// drop until the settled layout has published its rows' positions.
void _settleThreadIme(
  double nextInset, {
  required bool drops,
  required ObjectRef<_ThreadImeDrop?> drop,
  required ValueNotifier<bool> dropped,
  required ValueNotifier<double> settled,
  required ObjectRef<void Function(double nextInset, bool drops)?> shift,
  required ({VoidCallback pause, VoidCallback resume}) reading,
}) {
  final reserved = dropped.value ? 0.0 : settled.value;
  final moves = (reserved - nextInset).abs() >= 0.5;
  // The shift maps a cancelled close back through the drop's layout.
  if (moves) shift.value?.call(nextInset, drops);
  if (!drops) drop.value = null;
  if (drops) {
    reading.pause();
    if (moves) dropped.value = true;
    return;
  }
  dropped.value = false;
  reading.resume();
  if ((settled.value - nextInset).abs() >= 0.5) settled.value = nextInset;
}
