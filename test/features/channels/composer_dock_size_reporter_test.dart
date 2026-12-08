import 'package:buzz/features/channels/composer_dock_size_reporter.dart';
import 'package:buzz/features/channels/ime_metrics_settle_observer.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final heights = <double>[];
  Widget dock(double height) => Align(
    alignment: Alignment.bottomCenter,
    child: ComposerDockSizeReporter(
      onHeightChanged: heights.add,
      child: AnimatedSize(
        duration: const Duration(milliseconds: 160),
        child: SizedBox(width: 100, height: height),
      ),
    ),
  );
  setUp(heights.clear);

  testWidgets('reports the settled height of an animated dock', (tester) async {
    await tester.pumpWidget(dock(44));
    await tester.pumpWidget(dock(144));
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(heights, [44, 144]);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('Android publishes a dock resize once the keyboard settles', (
    tester,
  ) async {
    addTearDown(tester.view.resetViewInsets);
    await tester.pumpWidget(dock(44));
    await tester.pumpWidget(dock(144));
    // Keyboard ticks arrive with frame gaps while the dock animates.
    for (var i = 1; i <= 8; i++) {
      tester.view.viewInsets = FakeViewPadding(bottom: i * 100.0);
      await tester.pump(const Duration(milliseconds: 16));
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(heights, [44]);
    await tester.pump(androidImeMetricsSettleDelay);
    await tester.pump();
    expect(heights, [44, 144]);

    // With the keyboard still, the dock follows its content as on main.
    await tester.pumpWidget(dock(80));
    await tester.pump(const Duration(milliseconds: 16));
    expect(heights.length, greaterThan(2));
    await tester.pumpAndSettle();
    expect(heights.last, 80);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('a dock mounted mid-settle still publishes its settled height', (
    tester,
  ) async {
    final page = ImeMetricsSettleObserver(onMetricsSettled: () {});
    addTearDown(page.dispose);
    page.didChangeMetrics();
    Widget still(double height) => Align(
      alignment: Alignment.bottomCenter,
      child: ComposerDockSizeReporter(
        onHeightChanged: heights.add,
        child: SizedBox(width: 100, height: height),
      ),
    );
    await tester.pumpWidget(still(44));
    await tester.pumpWidget(still(88));
    expect(heights, [44]);
    await tester.pump(androidImeMetricsSettleDelay);
    await tester.pump();
    expect(heights, [44, 88]);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));
}
