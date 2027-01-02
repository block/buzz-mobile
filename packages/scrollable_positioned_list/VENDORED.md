Vendored from https://pub.dev/packages/scrollable_positioned_list version 0.3.8
(upstream source https://github.com/google/flutter.widgets/tree/master/packages/scrollable_positioned_list,
pub.dev archive sha256 `1b54d5f1329a1e263269abc9e2543d90806131aa14fe7c6062a8054d57249287`,
BSD-3-Clause license in `LICENSE`).

## Local modifications

1. **Stable item identity (`itemKeyBuilder`, `findItemIndex`)**:
   - `RegisteredElementWidget` carries `index` explicitly instead of casting
     `widget.key as ValueKey<int>`.
   - `PositionedList` and `ScrollablePositionedList.builder` accept
     `itemKeyBuilder` and `findItemIndex` and pass `findChildIndexCallback` to
     the leading and trailing `SliverList` delegates so prepended items keep
     existing row elements mounted when their indices shift.
2. **Opt-in scroll anchoring**: `trackCenter` keeps the same center key
   across insertions and removals so the sliver delegates retain their
   children while following latest. `preserveVisibleItem` also holds the
   reading position. The viewport measures a surviving visible row before and
   after layout and corrects its scroll offset before paint. If the center
   is removed, a measured survivor replaces it, preferring one just outside
   the visible rows. `jumpToStart` keeps the center when the first row is
   laid out, so catching up after a burst can keep the same elements.
   `isAtStart` compares the current pixels with the leading scroll extent
   for tracked lists, even before the next item position report.
   Both viewport types apply the same row correction. A shrink-wrapped
   list aligns its first row to the start when its contents fit again.

Upstream's default 2-viewport cache extent and `_startScroll` fade behavior are
kept unchanged. Smaller cache extents and clamped fade legs were intentionally
not retained here: clamping both fade legs can produce zero-travel no-op jumps
at list edges, and a smaller cache sends nearby jumps (0.5–2 viewports) through
the cross-fade path instead of direct scrolling.
