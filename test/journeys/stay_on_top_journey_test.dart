import 'package:buzz/features/home/catch_up_page.dart';
import 'package:buzz/shared/read_state/read_state_provider.dart';
import 'package:buzz/shared/relay/relay.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

import 'app_journey.dart';

const _general = '11111111-1111-4111-8111-111111111111';
const _launch = '22222222-2222-4222-8222-222222222222';

void main() {
  testWidgets('a teammate posts: the channel shows unread, reading and '
      'replying clears it, and it stays read after a restart', (tester) async {
    final app = await AppJourney.start(
      tester,
      channels: {_general: 'general', _launch: 'launch'},
    );
    await app.openTab('Messages');
    expect(app.badges, isEmpty);

    app.teammatePosts(_general, 'can someone review the launch plan?');
    await app.settle();
    expect(app.badges, {'general': 'Unread'});

    await app.tapText('Unreads');
    expect(app.badges, {'general': 'Unread'});
    await app.tapText('All');

    await app.tapText('general');
    expect(app.sees('can someone review the launch plan?'), isTrue);
    await app.send('on it');
    await app.settle();
    expect(app.sees('on it'), isTrue);
    final reply = app.sent(EventKind.streamMessage).single;
    expect(reply.content, 'on it');
    expect(reply.getTagValue('h'), _general);

    await app.back();
    expect(app.badges, isEmpty);
    expect(app.sent(EventKind.readState), isNotEmpty);

    // A teammate posts while the app is closed. The launch catch-up finds it
    // behind Home, and Messages has it in the frame that brings it up.
    await app.quit();
    app.teammatePosts(_launch, 'shipped while you were away', offline: true);
    await app.launch();
    await app.openTab('Messages', firstFrameOnly: true);
    expect(app.badges, {'launch': 'Unread'});
    await app.settle();
    expect(app.badges, {'launch': 'Unread'});
    app.expectSees(['general']);
    await app.tapText('general');
    app.expectSees(['can someone review the launch plan?', 'on it']);
    await app.quit();
  });

  testWidgets('a mention reaches Home and Activity and opens in place', (
    tester,
  ) async {
    final app = await AppJourney.start(tester, channels: {_general: 'general'});
    expect(app.sees('You’re all caught up.'), isTrue);
    expect(app.sees('Activity'), isTrue);

    // Read a mention through the phone's compact chat. The count clears
    // straight away, but the preview must still be there to slide out on Back.
    const mention = 'Check the agenda';
    app.teammatePosts(_general, mention, mentionsMe: true);
    await app.settle();
    final preview = find.descendant(
      of: find.byType(CatchUpPage),
      matching: find.text(mention, findRichText: true),
    );
    await tester.tap(preview);
    await app.settle();
    await tester.pageBack();
    await tester.pump();
    await app.settle(const Duration(milliseconds: 400));
    expect(preview, findsOneWidget);
    expect(app.sees('1 unread'), isFalse);
    await app.settle(const Duration(milliseconds: 200));
    expect(
      tester
          .widgetList<Opacity>(
            find.ancestor(of: preview, matching: find.byType(Opacity)),
          )
          .map((v) => v.opacity),
      contains(inExclusiveRange(0, 1)),
    );
    final caughtUp = find.text('You’re all caught up.');
    final halfway = tester.getTopLeft(caughtUp).dy;
    expect(
      tester
          .widgetList<SliverFadeTransition>(
            find.ancestor(
              of: caughtUp,
              matching: find.byType(SliverFadeTransition),
            ),
          )
          .map((v) => v.opacity.value),
      contains(inExclusiveRange(0, 1)),
    );
    await app.settle();
    expect(tester.getTopLeft(caughtUp).dy, lessThan(halfway));
    expect(preview, findsNothing);
    expect(app.sees('You’re all caught up.'), isTrue);

    // A conversation marked unread by hand also appears in Activity without
    // an unread mention or reply. Both ways of clearing it use the same exit.
    final scope = ProviderScope.containerOf(
      tester.element(find.byType(CatchUpPage)),
      listen: false,
    );
    await app.tapText('All Activity');
    for (final swipe in [true, false]) {
      expect(
        scope
            .read(readStateProvider.notifier)
            .markContextUnread(_general, channelId: _general),
        isTrue,
      );
      await app.settle();
      final manual = find.text('Marked unread');
      expect(manual, findsOneWidget);
      if (swipe) {
        await tester.drag(manual, const Offset(-330, 0));
      } else {
        await tester.tap(find.byTooltip('Mark read'));
      }
      for (
        var i = 0;
        i < 30 && scope.read(readStateProvider).isForcedUnread(_general);
        i++
      ) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(scope.read(readStateProvider).isForcedUnread(_general), isFalse);
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      final feedback = swipe ? find.text('Mark read') : manual;
      expect(feedback, findsOneWidget);
      expect(
        tester
            .widgetList<Opacity>(
              find.ancestor(of: feedback, matching: find.byType(Opacity)),
            )
            .map((o) => o.opacity),
        contains(inExclusiveRange(0, 1)),
      );
      await app.settle();
      expect(manual, findsNothing);
    }
    await app.tapText('Updates');

    final question = app.teammatePosts(_general, 'who owns the launch plan?');
    app.teammatePosts(
      _general,
      'can you take this one?',
      replyTo: question,
      mentionsMe: true,
    );
    await app.settle();
    app.expectSees([
      'Updates\n1 unread',
      'Thread in #general',
      'who owns the launch plan?',
      'can you take this one?',
      'Activity, unread items',
    ]);
    expect(app.sees('You’re all caught up.'), isFalse);

    // Messages kept up behind Home: nothing is left to catch up on the tap.
    await app.openTab('Messages', firstFrameOnly: true);
    expect(app.badges, {'general': 'Needs your attention'});
    await app.settle();
    expect(app.badges, {'general': 'Needs your attention'});
    await app.tapText('general');
    app.expectSees(['who owns the launch plan?']);
    await app.back();
    expect(app.badges, isEmpty);
    await app.quit();
  });

  testWidgets('on a bad connection: what was missed shows after reconnect '
      'and a send survives a slow relay', (tester) async {
    final app = await AppJourney.start(tester, channels: {_general: 'general'});
    await app.openTab('Messages');

    app.relay.drop();
    app.teammatePosts(
      _general,
      'posted while you were in a tunnel',
      offline: true,
    );
    await app.settle(const Duration(seconds: 10));
    expect(app.relay.sockets.length, greaterThan(1), reason: 'reconnected');
    expect(app.badges, {'general': 'Unread'});

    await app.tapText('general');
    expect(app.sees('posted while you were in a tunnel'), isTrue);

    final slow = app.relay.holdOk();
    await app.send('reading now');
    app.expectSees(['reading now', 'Sending message']);
    await app.settle();
    expect(app.sees('reading now'), isTrue, reason: 'still waiting');
    slow.complete();
    await app.settle();
    expect(app.sees('reading now'), isTrue);
    expect(app.sees('Sending message'), isFalse);
    expect(app.sent(EventKind.streamMessage).single.content, 'reading now');
    await app.quit();
  });
}
