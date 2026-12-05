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
}
