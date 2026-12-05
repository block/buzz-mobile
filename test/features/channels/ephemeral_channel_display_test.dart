import 'package:buzz/features/channels/channel.dart';
import 'package:buzz/features/channels/ephemeral_channel_display.dart';
import 'package:clock/clock.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('a countdown to a whole-second deadline reaches cleanup due', (
    tester,
  ) async {
    // Relay deadlines are whole seconds, and the clock has microseconds.
    final testClock = clock;
    final start = testClock.now();
    final whole = DateTime.utc(2026, 1, 1, 12);
    final channel = Channel(
      id: 'temporary',
      name: 'temporary',
      channelType: 'stream',
      visibility: 'open',
      description: '',
      createdBy: 'abc',
      createdAt: DateTime(2025),
      memberCount: 2,
      isMember: true,
      ttlDeadline: whole.add(const Duration(seconds: 61)),
    );
    await withClock(
      Clock(
        () => whole
            .add(testClock.now().difference(start))
            .add(const Duration(microseconds: 500)),
      ),
      () async {
        await tester.pumpWidget(
          HookBuilder(
            builder: (context) => Text(
              useEphemeralChannelDisplay(channel)!.tooltipLabel,
              textDirection: TextDirection.ltr,
            ),
          ),
        );
        String label() => tester.widget<Text>(find.byType(Text)).data!;
        expect(label(), contains('in 2 minutes'));

        // Each pump frame lands just as the countdown's timer fires.
        await tester.pump(const Duration(milliseconds: 999));
        expect(label(), contains('in 2 minutes'));
        await tester.pump(const Duration(milliseconds: 1));
        expect(label(), contains('in 1 minute.'));

        await tester.pump(const Duration(seconds: 60));
        expect(label(), 'Ephemeral conversation. Cleanup is due now.');
      },
    );
  });

  test('the countdown steps to exactly the next label change', () {
    final deadline = DateTime.utc(2026, 1, 1, 12);
    final channel = Channel(
      id: 'temporary',
      name: 'temporary',
      channelType: 'stream',
      visibility: 'open',
      description: '',
      createdBy: 'abc',
      createdAt: DateTime(2025),
      memberCount: 2,
      isMember: true,
      ttlDeadline: deadline,
    );
    List<String?> labels(int remainingMillis) {
      final display = ephemeralChannelDisplay(
        channel,
        now: deadline.subtract(Duration(milliseconds: remainingMillis)),
      )!;
      return [display.detailLabel, display.tooltipLabel];
    }

    final seconds = [
      for (var s = 1; s <= 7300; s++) s,
      for (var s = 86000; s <= 90100; s++) s,
      for (var s = 172700; s <= 172900; s++) s,
    ];
    for (final s in seconds) {
      for (final ms in [s * 1000, s * 1000 - 500]) {
        final step = ephemeralLabelStepMillis(ms);
        expect(labels(ms - step), isNot(labels(ms)), reason: 'at $ms ms');
        expect(labels(ms - step + 1), labels(ms), reason: 'at $ms ms');
      }
    }
  });

  group('a mounted countdown', () {
    late int builds;
    late Clock testClock;

    Future<void> pumpCountdown(
      WidgetTester tester,
      Duration untilDeadline,
    ) async {
      final start = tester.binding.clock.now();
      final base = DateTime.utc(2026, 1, 1, 12);
      testClock = Clock(
        () => base.add(tester.binding.clock.now().difference(start)),
      );
      final channel = Channel(
        id: 'temporary',
        name: 'temporary',
        channelType: 'stream',
        visibility: 'open',
        description: '',
        createdBy: 'abc',
        createdAt: DateTime(2025),
        memberCount: 2,
        isMember: true,
        ttlDeadline: base.add(untilDeadline),
      );
      builds = 0;
      await tester.pumpWidget(
        HookBuilder(
          builder: (context) {
            builds++;
            return Text(
              useEphemeralChannelDisplay(channel)!.tooltipLabel,
              textDirection: TextDirection.ltr,
            );
          },
        ),
      );
    }

    String label(WidgetTester tester) =>
        tester.widget<Text>(find.byType(Text)).data!;

    testWidgets('stays idle while its label is unchanged', (tester) async {
      await withClock(Clock(() => testClock.now()), () async {
        await pumpCountdown(
          tester,
          const Duration(days: 10, hours: 1, seconds: 30),
        );
        final before = label(tester);
        for (var i = 0; i < 10; i++) {
          await tester.pump(const Duration(minutes: 1));
        }
        expect(builds, 1);
        expect(label(tester), before);
      });
    });

    testWidgets('switches from days to hours one second after 24 hours', (
      tester,
    ) async {
      await withClock(Clock(() => testClock.now()), () async {
        await pumpCountdown(tester, const Duration(hours: 24));
        expect(label(tester), contains('in 1 day.'));
        await tester.pump(const Duration(seconds: 1));
        expect(label(tester), contains('in 24 hours.'));
      });
    });

    testWidgets('rebuilds on resume', (tester) async {
      await withClock(Clock(() => testClock.now()), () async {
        await pumpCountdown(tester, const Duration(days: 3));
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        await tester.pump();
        final paused = builds;
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pump();
        expect(builds, paused + 1);
      });
    });
  });
}
