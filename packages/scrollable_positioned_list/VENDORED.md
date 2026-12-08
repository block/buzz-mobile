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
2. **Kept item lists**: `PositionedList` keeps its three `SliverList` widgets
   while only padding, cache extent or alignment change, so a padding change,
   such as the Android keyboard's, lays out the built rows again without
   rebuilding each one. The lists are rebuilt when a builder, the item count,
   the positioned index or a list flag changes. Builders compare by identity,
   so callers must pass new closures when their rows change.
3. **`ItemScrollController.anchorIndex`**: exposes the index the attached list
   lays out from, so a caller can tell whether a padding change moves the items
   (only while it is 0).

Upstream's default 2-viewport cache extent and `_startScroll` fade behavior are
kept unchanged. Smaller cache extents and clamped fade legs were intentionally
not retained here: clamping both fade legs can produce zero-travel no-op jumps
at list edges, and a smaller cache sends nearby jumps (0.5–2 viewports) through
the cross-fade path instead of direct scrolling.
