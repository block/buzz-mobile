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
2. **Configurable pre-build range (`cacheExtentViewports`)**:
   - `ScrollablePositionedList.builder` accepts `cacheExtentViewports` (default
     `null` keeps upstream's 2-viewport cache extent).
3. **Safe fade scroll clamping**:
   - `_startScroll` caps fade-scroll travel to
     `min(2, cacheExtentViewports ?? 2)` viewports and clamps targets only
     against known built scroll extents (`_clampToKnownExtents`) so smaller
     caches do not overscroll past list edges on bouncing physics.
   - `secondaryStart` uses `-direction * fadeScreens * viewport` and omits
     upstream 0.3.8's `- alignment * viewport` subtraction: when `fadeScreens`
     is smaller than `alignment` (for example `0.5` with `alignment > 0.5`),
     subtracting `alignment * viewport` would collapse or reverse the fade
     travel direction, while `secondaryEnd = 0.0` still lands on `alignment`.
