import 'package:buzz/shared/relay/relay.dart' show EventKind;
import 'package:flutter_test/flutter_test.dart';

import '../helpers/message_link_finders.dart';
import 'app_journey.dart';

void main() {
  testWidgets(
    'a shared reply opens once with edits and cancels when Messages hides',
    (tester) async {
      const channel = '11111111-1111-4111-8111-111111111111';
      final app = await AppJourney.start(
        tester,
        channels: {channel: 'general'},
      );
      final recent = app.teammatePosts(channel, 'Current discussion');
      final older = app.relay.sign(
        kind: EventKind.streamMessage,
        content: 'Earlier discussion',
        author: app.relay.keys,
        createdAt: recent.createdAt - 100,
        tags: [
          ['h', channel],
        ],
      );
      app.relay.deliver(
        app.relay.sign(
          kind: EventKind.streamMessage,
          content: 'Orphaned update',
          createdAt: recent.createdAt + 1,
          tags: [
            ['h', channel],
            ['e', older.id, '', 'reply'],
            ['broadcast', '1'],
          ],
        ),
      );
      await app.openTab('Messages');
      await app.tapText('general');
      // Keep the original out of the loaded channel page.
      app.relay.seed([
        older,
        app.relay.sign(
          kind: EventKind.streamMessageEdit,
          author: app.relay.keys,
          content: 'Revised discussion',
          createdAt: older.createdAt + 1,
          tags: [
            ['h', channel],
            ['e', older.id],
          ],
        ),
      ]);
      final held = app.relay.holdQuery(
        matching: (filter) => filter['ids']?.contains(older.id) == true,
      );
      await tester.tap(find.bySemanticsLabel('Sent from Thread'));
      await tester.pump();
      await tester.tap(find.bySemanticsLabel('Sent from Thread'));
      await tester.pump();
      expect(
        app.relay.queries
            .expand((batch) => batch)
            .where((f) => f['ids']?.contains(older.id) == true),
        hasLength(1),
      );
      await app.openTab('Activity');
      final hidden = app.relay.queries.length;
      held.complete();
      await app.settle();
      expect(
        app.relay.queries
            .skip(hidden)
            .expand((batch) => batch)
            .where((f) => f['thread_cursor'] != null),
        isEmpty,
      );
      await app.openTab('Messages');
      expect(app.sees('Revised discussion'), isFalse);
      await tester.tap(find.bySemanticsLabel('Sent from Thread'));
      await app.settle();
      app.expectSees(['Revised discussion', 'Orphaned update']);
      await app.back();
      await app.quit();
    },
  );

  testWidgets('a shared reply links back to its original thread', (
    tester,
  ) async {
    const channel = '11111111-1111-4111-8111-111111111111';
    final app = await AppJourney.start(tester, channels: {channel: 'general'});
    final root = app.teammatePosts(channel, 'Review the icons');
    app.teammatePosts(channel, 'Thread only', replyTo: root);
    app.relay.deliver(
      app.relay.sign(
        kind: root.kind,
        content: 'Shared update',
        createdAt: root.createdAt + 2,
        tags: [
          ['h', channel],
          ['e', root.id, '', 'reply'],
          ['broadcast', '1'],
        ],
      ),
    );
    final older = app.relay.sign(
      kind: root.kind,
      content: 'Earlier discussion',
      createdAt: root.createdAt - 100,
      tags: [
        ['h', channel],
      ],
    );
    final missing = older.id;
    app.relay.deliver(
      app.relay.sign(
        kind: root.kind,
        content: 'Orphaned update',
        createdAt: root.createdAt + 3,
        tags: [
          ['h', channel],
          ['e', missing, '', 'reply'],
          ['broadcast', '1'],
        ],
      ),
    );
    app.teammatePosts(
      channel,
      '[Original](buzz://message?channel=$channel&id=${root.id})',
    );
    await app.openTab('Messages');
    await app.tapText('general');
    const label = 'Sent from Thread — Review the icons';
    app.expectSees(['Shared update', label]);
    expect(app.sees('Thread only'), isFalse);
    await tester.tap(find.bySemanticsLabel('Sent from Thread'));
    await app.settle();
    expect(find.text('Original thread unavailable'), findsOneWidget);
    await app.settle(const Duration(seconds: 5));
    await tester.tapAt(linkCenter(tester, 'Original'));
    await app.settle();
    // Leave while a retry is in flight. Its result cannot take over the next page.
    app.relay.seed([older]);
    final held = app.relay.holdQuery(
      matching: (filter) => filter['ids']?.contains(missing) == true,
    );
    await tester.tap(find.bySemanticsLabel('Sent from Thread'));
    await tester.pump();
    expect(
      app.relay.queries
          .expand((batch) => batch)
          .where((f) => f['ids']?.contains(missing) == true),
      hasLength(2),
    );
    await app.back();
    held.complete();
    await app.settle();
    app.expectSees(['general']);
    expect(find.text('Original thread unavailable'), findsNothing);
    expect(app.sees('Shared update'), isFalse);
    await app.tapText('general');
    final auth = app.relay.holdAuth();
    app.relay.drop();
    await app.settle(const Duration(seconds: 2));
    final before = app.relay.reqs.length;
    await tester.tap(find.bySemanticsLabel(label));
    await app.settle();
    app.expectSees(['Thread only', 'Shared update']);
    await app.back();
    app.expectSees([label, 'Shared update']);
    await app.back();
    auth.complete();
    await app.settle();
    app.expectSees(['general']);
    for (final request in app.relay.reqs.skip(before)) {
      for (final filter in request.skip(2).whereType<Map>()) {
        expect(filter['ids'] ?? const [], isNot(contains(missing)));
        expect(filter['ids'] ?? const [], isNot(contains(root.id)));
      }
    }
    await app.quit();
  });

  testWidgets(
    'conversation links open once or give control back after five seconds',
    (tester) async {
      const source = '11111111-1111-4111-8111-111111111111';
      const listed = '22222222-2222-4222-8222-222222222222';
      const garden = '33333333-3333-4333-8333-333333333333';
      const planning = '44444444-4444-4444-8444-444444444444';
      const missing = '55555555-5555-4555-8555-555555555555';
      const joined = '66666666-6666-4666-8666-666666666666';
      const hidden = '77777777-7777-4777-8777-777777777777';
      const base = 'https://relay.test/open';
      final app = await AppJourney.start(
        tester,
        channels: {source: 'general', listed: 'design'},
      );
      final message = app.teammatePosts(listed, 'Review these icons');
      final target = app.teammatePosts(joined, 'From another device');
      final reply = app.teammatePosts(joined, 'Thread update', replyTo: target);
      app.teammatePosts(
        source,
        '[Icons]($base/message?channel=$listed&id=${message.id}) '
        '[Garden]($base/channel/$garden) [Planning]($base/channel/$planning) '
        '[Missing]($base/channel/$missing) [Hidden]($base/channel/$hidden) '
        '[Thread](buzz://message?channel=$joined&id=${reply.id}&thread=${target.id}) '
        '[Joined](buzz://message?channel=$joined&id=${target.id})',
      );
      await app.openTab('Messages');
      await app.tapText('general');
      final relay = app.relay;
      relay.seed([
        for (final id in [planning, joined])
          relay.sign(
            kind: 39002,
            tags: [
              ['d', id],
              ['p', relay.pubkey],
            ],
          ),
        for (final id in [garden, planning, joined])
          relay.sign(
            kind: 39000,
            tags: [
              ['d', id],
              [
                'name',
                id == garden
                    ? 'garden'
                    : id == joined
                    ? 'welcome'
                    : 'planning',
              ],
              ['t', 'stream'],
              [id == planning ? 'private' : 'public'],
            ],
          ),
      ]);
      final loading = find.bySemanticsLabel('Opening conversation');
      Future<void> tap(String label) async {
        await tester.tapAt(linkCenter(tester, label));
        await tester.pump();
      }

      await tap('Icons');
      expect(loading, findsNothing);
      await app.settle();
      app.expectSees(['Review these icons']);
      await app.back();
      final lookup = relay.holdQuery();
      await tap('Thread');
      expect(loading, findsOneWidget);
      app.teammatePosts(source, 'New while opening');
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump();
      lookup.complete();
      await app.settle();
      app.expectSees(['Thread update', 'Reply']);
      await app.back();
      await tap('Joined');
      await app.settle();
      app.expectSees(['From another device']);
      expect(app.screen, contains('Message'));
      await app.back();
      await tap('Planning');
      await app.settle();
      app.expectSees(['planning']);
      await app.back();
      await app.back();
      app.teammatePosts(planning, 'Please check', mentionsMe: true);
      await app.settle();
      expect(app.badges['planning'], 'Needs your attention');
      await app.tapText('general');
      relay.seed([
        relay.sign(
          kind: 39000,
          tags: [
            ['d', hidden],
            ['name', 'Hidden DM'],
            ['t', 'dm'],
            ['private'],
          ],
        ),
        relay.sign(
          kind: 39002,
          tags: [
            ['d', hidden],
            ['p', relay.pubkey],
          ],
        ),
      ]);
      final list = relay.holdReq();
      await tap('Hidden');
      await app.settle();
      expect(app.screen, contains('Message'));
      await app.back();
      // Hide on a second device before this DM appears in the list.
      relay.seed([
        relay.sign(
          kind: 30622,
          tags: [
            ['p', relay.pubkey],
            ['h', hidden],
          ],
        ),
      ]);
      await tap('Hidden');
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Conversation not found here'), findsOneWidget);
      list.complete();
      await app.settle(const Duration(seconds: 5));
      final hold = relay.holdQuery();
      await tap('Garden');
      expect(loading, findsOneWidget);
      relay.drop();
      await tester.pump(const Duration(milliseconds: 100));
      expect(loading, findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pump();
      expect(loading, findsOneWidget);
      hold.complete();
      await app.settle();
      app.expectSees(['garden']);
      await app.back();
      await tap('Missing');
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Conversation not found here'), findsOneWidget);
      await app.settle(const Duration(seconds: 5));
      final auth = relay.holdAuth();
      relay.drop();
      await app.settle();
      await tap('Missing');
      await tester.pump(const Duration(milliseconds: 4999));
      expect(loading, findsOneWidget);
      await tester.pump(const Duration(milliseconds: 1));
      await tester.pump();
      expect(loading, findsNothing);
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Could not open the conversation'), findsOneWidget);
      await tap('Icons');
      expect(loading, findsNothing);
      await app.settle();
      app.expectSees(['design']);
      auth.complete();
      await app.settle();
      app.expectSees(['Review these icons']);
      await app.quit();
    },
  );
}
