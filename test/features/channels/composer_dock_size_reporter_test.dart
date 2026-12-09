import 'package:buzz/features/channels/composer_dock_size_reporter.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
    'reports the dock above its safe area, following each resize',
    (tester) async {
      final heights = <double>[];
      // Like the real dock, the content pads its bottom by the safe area,
      // which a rising keyboard consumes.
      Widget dock({required double content, required double safeBottom}) =>
          MediaQuery(
            data: MediaQueryData(
              viewPadding: EdgeInsets.only(bottom: safeBottom),
            ),
            child: Align(
              alignment: Alignment.bottomCenter,
              child: ComposerDockSizeReporter(
                onHeightChanged: heights.add,
                child: Builder(
                  builder: (context) => Padding(
                    padding: EdgeInsets.only(
                      bottom: MediaQuery.viewPaddingOf(context).bottom,
                    ),
                    child: AnimatedSize(
                      duration: const Duration(milliseconds: 160),
                      child: SizedBox(width: 100, height: content),
                    ),
                  ),
                ),
              ),
            ),
          );

      await tester.pumpWidget(dock(content: 44, safeBottom: 48));
      await tester.pump();
      expect(heights, [44]);

      // The keyboard covering the safe area is not a dock resize.
      for (final safeBottom in [30.0, 10.0, 0.0]) {
        await tester.pumpWidget(dock(content: 44, safeBottom: safeBottom));
        await tester.pump();
      }
      expect(heights, [44]);

      await tester.pumpWidget(dock(content: 144, safeBottom: 0));
      for (var i = 0; i < 4; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      if (defaultTargetPlatform == TargetPlatform.iOS) {
        // An animating iOS dock publishes once it settles, so its page
        // doesn't rebuild on every frame.
        expect(heights, [44]);
      } else {
        // Growth is published as it happens, so the timeline follows it.
        expect(heights.length, greaterThan(2));
        expect(heights.last, inExclusiveRange(44, 144));
      }
      await tester.pumpAndSettle();
      expect(heights.last, 144);
      if (defaultTargetPlatform == TargetPlatform.iOS) {
        expect(heights, [44, 144]);
      }
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.iOS,
      TargetPlatform.android,
    }),
  );
}
