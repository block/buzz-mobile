part of '../thread_detail_page.dart';

/// How far the settled layout will move this top-anchored timeline for an IME
/// lift change of [delta], which is how far [AndroidImeFollow] paints it.
///
/// Opening moves rows only through the tail follow, and only past any empty
/// space below the [tail] anchor; closing pulls the position down only where
/// it would pass the shrunken scroll end.
double _threadImeShift(
  double delta, {
  required ScrollPosition? position,
  required bool followsTail,
  required ItemPosition? Function() tail,
  required double bottomInset,
}) {
  if (position == null || !position.hasContentDimensions) return 0;
  if (delta < 0) {
    // The positioned list's viewport is centered, so its extent can start
    // below zero.
    final end = math.max(
      position.minScrollExtent,
      position.maxScrollExtent + delta,
    );
    return math.min(0.0, end - position.pixels);
  }
  if (!followsTail) return 0;
  final anchor = tail();
  if (anchor == null) return 0;
  final slack =
      position.viewportDimension * (1 - anchor.itemLeadingEdge) -
      (Grid.xs + bottomInset);
  return math.max(0.0, delta - math.max(0.0, slack));
}

/// Moves [position] by the [shift] [AndroidImeFollow] paints when the IME
/// settles. Otherwise the padding change lands a frame before the tail
/// correction and flashes the rows back; this way the settled layout paints
/// them exactly where the follower left them.
void _keepThreadImeShift(ScrollPosition? position, double shift) {
  if (shift == 0 || position == null || !position.hasContentDimensions) return;
  position.correctPixels(position.pixels + shift);
}
