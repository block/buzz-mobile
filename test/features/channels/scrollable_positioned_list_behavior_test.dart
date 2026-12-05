import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:scrollable_positioned_list/scrollable_positioned_list.dart';

void main() {
  group('ScrollablePositionedList vendored behavior', () {
    testWidgets('stable item keys preserve elements and update reported '
        'indices when prepending items to a reversed list', (tester) async {
      tester.view.physicalSize = const Size(390, 600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final ids = ValueNotifier<List<String>>([
        for (var i = 0; i < 40; i++) 'msg-$i',
      ]);
      addTearDown(ids.dispose);
      final positions = ItemPositionsListener.create();

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ValueListenableBuilder<List<String>>(
              valueListenable: ids,
              builder: (context, items, _) {
                final indexById = <String, int>{
                  for (var i = 0; i < items.length; i++) items[i]: i,
                };
                return ScrollablePositionedList.builder(
                  reverse: true,
                  cacheExtentViewports: 0.5,
                  itemPositionsListener: positions,
                  itemCount: items.length,
                  itemKeyBuilder: (index) => ValueKey('slot-${items[index]}'),
                  findItemIndex: (key) {
                    if (key is! ValueKey<String>) return null;
                    if (!key.value.startsWith('slot-')) return null;
                    return indexById[key.value.substring(5)];
                  },
                  itemBuilder: (context, index) => SizedBox(
                    key: ValueKey('row-${items[index]}'),
                    height: 60,
                    child: Text(items[index]),
                  ),
                );
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      Map<String, Element> mountedRows() {
        final result = <String, Element>{};
        for (final id in ids.value) {
          final elements = find
              .byKey(ValueKey('row-$id'), skipOffstage: false)
              .evaluate()
              .toList();
          if (elements.isNotEmpty) {
            result[id] = elements.single;
          }
        }
        return result;
      }

      final before = mountedRows();
      // Viewport 600px + 0.5 viewport cache (300px) with 60px rows = ~15 rows
      // (vs ~30 rows with the 2-viewport default).
      expect(before.length, inInclusiveRange(10, 18));

      // Prepend a new message at index 0 (bottom of reversed list).
      ids.value = ['msg-new', ...ids.value];
      await tester.pumpAndSettle();

      final after = mountedRows();
      var reused = 0;
      var remounted = 0;
      for (final entry in before.entries) {
        final now = after[entry.key];
        if (now == null) continue;
        if (identical(now, entry.value)) {
          reused++;
        } else {
          remounted++;
        }
      }

      expect(
        remounted,
        lessThanOrEqualTo(1),
        reason: 'only the row leaving the center sliver may remount',
      );
      expect(reused, greaterThanOrEqualTo(before.length - 2));

      // Reported ItemPosition indices must reflect the shifted positions.
      final reported = {
        for (final pos in positions.itemPositions.value) pos.index: pos,
      };
      expect(reported.containsKey(0), isTrue);
      expect(reported.containsKey(1), isTrue);
      expect(reported[0]!.itemLeadingEdge, closeTo(0.0, 0.02));
      expect(reported[1]!.itemLeadingEdge, closeTo(0.1, 0.02));
    });

    testWidgets('safe fade scroll with 0.5-viewport cache produces 0 px '
        'overscroll on iOS bouncing physics for far and short jumps', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      Future<void> verifyNoOverscroll({
        required int itemCount,
        required int farIndex,
        required double targetAlignment,
      }) async {
        final controller = ItemScrollController();
        final positions = ItemPositionsListener.create();
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(platform: TargetPlatform.iOS),
            home: Scaffold(
              body: ScrollablePositionedList.builder(
                reverse: true,
                physics: const BouncingScrollPhysics(),
                cacheExtentViewports: 0.5,
                itemScrollController: controller,
                itemPositionsListener: positions,
                itemCount: itemCount,
                itemKeyBuilder: (i) => ValueKey('item-$i'),
                findItemIndex: (key) => key is ValueKey<String>
                    ? int.tryParse(key.value.substring(5))
                    : null,
                itemBuilder: (context, index) =>
                    SizedBox(height: 76, child: Text('Row $index')),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        double maxOverscroll = 0;
        void sampleOverscroll() {
          for (final element in find.byType(Scrollable).evaluate()) {
            final pos = (element as StatefulElement).state as ScrollableState;
            final metrics = pos.position;
            if (!metrics.hasPixels || !metrics.hasContentDimensions) continue;
            if (metrics.minScrollExtent.isFinite &&
                metrics.pixels < metrics.minScrollExtent) {
              final over = metrics.minScrollExtent - metrics.pixels;
              if (over > maxOverscroll) maxOverscroll = over;
            }
            if (metrics.maxScrollExtent.isFinite &&
                metrics.pixels > metrics.maxScrollExtent) {
              final over = metrics.pixels - metrics.maxScrollExtent;
              if (over > maxOverscroll) maxOverscroll = over;
            }
          }
        }

        Future<void> driveScroll(int index, double alignment) async {
          final future = controller.scrollTo(
            index: index,
            alignment: alignment,
            duration: const Duration(milliseconds: 280),
            curve: Curves.easeOutCubic,
          );
          for (var step = 0; step < 30; step++) {
            await tester.pump(const Duration(milliseconds: 16));
            sampleOverscroll();
          }
          await future;
          await tester.pumpAndSettle();
          sampleOverscroll();
        }

        await driveScroll(farIndex, targetAlignment);
        expect(
          positions.itemPositions.value.any((p) => p.index == farIndex),
          isTrue,
          reason: 'target index $farIndex must be visible after fade scroll',
        );
        if (targetAlignment > 0 && farIndex > 5 && farIndex < itemCount - 5) {
          final landed = positions.itemPositions.value.firstWhere(
            (p) => p.index == farIndex,
          );
          expect(
            landed.itemLeadingEdge,
            closeTo(targetAlignment, 0.05),
            reason: 'alignment=$targetAlignment must land accurately',
          );
        }

        await driveScroll(0, 0.0);
        expect(
          positions.itemPositions.value.any((p) => p.index == 0),
          isTrue,
          reason: 'index 0 must be visible after jumping back to bottom',
        );
        expect(
          maxOverscroll,
          0.0,
          reason:
              'safe fade scroll must not overscroll past known extents on iOS',
        );
      }

      // Far list jump with non-zero alignment (deep-link / unread jump).
      await verifyNoOverscroll(
        itemCount: 80,
        farIndex: 55,
        targetAlignment: 0.5,
      );
      // Far list jump all the way to oldest edge.
      await verifyNoOverscroll(
        itemCount: 80,
        farIndex: 79,
        targetAlignment: 0.0,
      );
      // Short list (~1.7 viewports) jumping between ends.
      await verifyNoOverscroll(
        itemCount: 18,
        farIndex: 17,
        targetAlignment: 0.0,
      );
    });

    testWidgets('direct scroll near built boundary does not clamp against '
        'partial maxScrollExtent when oldest item is not yet built', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final controller = ItemScrollController();
      final positions = ItemPositionsListener.create();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ScrollablePositionedList.builder(
              reverse: true,
              cacheExtentViewports: 0.5,
              itemScrollController: controller,
              itemPositionsListener: positions,
              itemCount: 60,
              itemBuilder: (context, index) => SizedBox(
                // Tall variable-height row right in the 0.5-viewport cache.
                height: index == 10 ? 450 : 72,
                child: Text('Row $index'),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Index 10 is built inside the 0.5-viewport cache while index 59 is not.
      final builtIndices = positions.itemPositions.value
          .map((p) => p.index)
          .toSet();
      expect(builtIndices.contains(10), isTrue);
      expect(builtIndices.contains(59), isFalse);

      final scrollFuture = controller.scrollTo(
        index: 10,
        alignment: 0.0,
        duration: const Duration(milliseconds: 200),
      );
      await tester.pumpAndSettle();
      await scrollFuture;

      final landed = positions.itemPositions.value.firstWhere(
        (p) => p.index == 10,
      );
      expect(
        landed.itemLeadingEdge,
        closeTo(0.0, 0.02),
        reason:
            'direct scroll must not prematurely clamp to partial built extent',
      );
    });
  });
}
