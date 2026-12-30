import 'package:buzz/features/channels/channel.dart';
import 'package:buzz/features/channels/channel_detail_page.dart';
import 'package:buzz/features/channels/channel_actions_sheet.dart';
import 'package:buzz/features/channels/minimized_messages/grouping.dart';
import 'package:buzz/features/channels/minimized_messages/preference.dart';
import 'package:buzz/features/channels/thread_detail_page.dart';
import 'package:buzz/shared/identity_names/identity_names.dart';
import 'package:buzz/shared/identity_names/identity_names_provider.dart';
import 'package:buzz/shared/read_state/read_state_provider.dart';
import 'package:buzz/shared/relay/relay.dart';
import 'package:buzz/shared/theme/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:nostr/nostr.dart' as nostr;
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers/fake_relay.dart';
import '../../journeys/quiet_agent_journey_support.dart';

const _id = '11111111-2222-4333-8444-555555555555';
final _author = nostr.Keys('a' * 64);
final _agent = nostr.Keys('b' * 64);
final _channel = Channel(
  id: _id,
  name: 'trails',
  channelType: 'stream',
  visibility: 'open',
  description: '',
  createdBy: _author.public,
  createdAt: DateTime(2025),
  memberCount: 2,
  isMember: true,
);

class _Foreground extends AppLifecycleNotifier {
  @override
  AppLifecycleState build() => AppLifecycleState.resumed;
}

Finder _mark(NostrEvent event) => find.byKey(ValueKey('minimized-${event.id}'));
Finder _item(NostrEvent event) =>
    find.byKey(ValueKey('minimized-item-${event.id}'));
const _sheet = ValueKey('minimized-sheet-list');

class _Chat {
  _Chat(this.tester);
  final WidgetTester tester;
  final relay = FakeRelay();
  late final ProviderContainer scope;
  final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
  NostrEvent post(
    int n, {
    bool title = true,
    String? text,
    List<List<String>> extra = const [],
  }) => relay.sign(
    kind: 9,
    content: text ?? 'Trail $n',
    createdAt: now - 200 + n,
    author: _author,
    tags: [
      ['h', _id],
      if (title) ['thread-title', '1'],
      ...extra,
    ],
  );
  Future<void> open(
    List<NostrEvent> events, {
    String? target,
    double scale = 1,
    String? forced,
    int? through,
    bool solo = false,
    bool dm = false,
  }) async {
    tester.view.physicalSize = const Size(390, 820);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    relay.seed([
      relay.sign(
        kind: 39002,
        createdAt: now - 350,
        tags: [
          ['d', _id],
          ['p', relay.pubkey],
          ['p', _author.public],
        ],
      ),
      relay.sign(
        kind: 39000,
        createdAt: now - 350,
        author: _author,
        tags: [
          ['d', _id],
          ['name', 'trails'],
          ['t', dm ? 'dm' : 'stream'],
          ['public'],
          if (solo) ['t', 'buzz.solo'],
        ],
      ),
      ...events,
    ]);
    scope = ProviderContainer(
      overrides: [
        ...relay.overrides,
        ...quietAgentOverrides(QuietTestExtension()),
        savedPrefsProvider.overrideWithValue(prefs),
        appLifecycleProvider.overrideWith(_Foreground.new),
        identityNameSourcesProvider.overrideWithValue(
          IdentityNameSources(
            verifiedNames: {_author.public: 'Atlas', _agent.public: 'Fern'},
          ),
        ),
      ],
    );
    scope.read(readStateProvider);
    await tester.pump();
    await tester.pumpAndSettle(const Duration(milliseconds: 10));
    final marks = scope.read(readStateProvider.notifier);
    if (through != null) marks.markContextRead(_id, through);
    if (forced != null) {
      expect(marks.markContextUnread('msg:$forced', channelId: _id), isTrue);
    }
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: scope,
        child: MaterialApp(
          theme: AppTheme.light(),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              textScaler: TextScaler.linear(scale),
              disableAnimations: true,
            ),
            child: child!,
          ),
          home: ChannelDetailPage(
            channel: dm
                ? Channel.fromJson({
                    ..._channel.toJson(),
                    'channel_type': 'dm',
                    'participant_pubkeys': [relay.pubkey, _author.public],
                  })
                : _channel,
            initialMessageId: target,
            personalChat: solo,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle(const Duration(milliseconds: 10));
  }

  int? read(String id) => scope.read(readStateProvider).contexts[id];
  Future<void> close() async {
    await tester.pumpWidget(const SizedBox.shrink());
    // Retire the chat's 30-second detached live subscriptions in fake time.
    await tester.pump(const Duration(seconds: 31));
    scope.dispose();
    await tester.pumpAndSettle(const Duration(milliseconds: 10));
  }
}

void main() {
  testWidgets(
    'marks are one tappable line, keep names and counts at 200%, and switch to compact rows',
    (tester) async {
      for (final scale in [1.0, 2.0]) {
        final chat = _Chat(tester);
        final one = chat.post(1),
            two = chat.post(3),
            three = chat.post(
              4,
              text: 'North loop labels on smaller displays and older phones',
            );
        await chat.open(
          [one, chat.post(2, title: false), two, three],
          scale: scale,
          through: three.createdAt,
        );
        final minHeight =
            Theme.of(tester.element(_mark(one))).platform ==
                TargetPlatform.android
            ? 48
            : 44;
        for (final message in [one, two]) {
          expect(
            tester.getSize(_mark(message)).height,
            greaterThanOrEqualTo(minHeight),
          );
        }
        expect(tester.getSemantics(_mark(one)).label, 'Atlas: Trail 1');
        expect(
          tester.getSemantics(_mark(two)).label,
          '2 minimized messages. Latest: ${three.content}, from Atlas',
        );
        expect(_mark(three), findsNothing);
        final top = tester.getTopLeft(_mark(two));
        await tester.tap(_mark(two));
        await tester.pumpAndSettle(const Duration(milliseconds: 10));
        expect(find.text('2 minimized messages'), findsOneWidget);
        expect(_item(two), findsOneWidget);
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle(const Duration(milliseconds: 10));
        expect(find.byKey(_sheet), findsNothing);
        expect(tester.getTopLeft(_mark(two)), top);
        await tester.tap(_mark(two));
        await tester.pumpAndSettle(const Duration(milliseconds: 10));
        await tester.tap(find.byTooltip('Minimized messages'));
        await tester.pumpAndSettle(const Duration(milliseconds: 10));
        await tester.tap(find.text('Compact rows'));
        await tester.pumpAndSettle(const Duration(milliseconds: 10));
        expect(find.byKey(_sheet), findsNothing);
        for (final event in [one, two, three]) {
          expect(_mark(event), findsOneWidget);
        }
        expect(
          chat.scope.read(minimizedModeProvider((channelId: _id, solo: false))),
          MinimizedMode.rows,
        );
        await chat.close();
      }
    },
    variant: TargetPlatformVariant(<TargetPlatform>{
      TargetPlatform.iOS,
      TargetPlatform.android,
    }),
  );

  testWidgets(
    'jump reveals the unread run, only sheet dwell reads members, bottom catches up',
    (tester) async {
      final chat = _Chat(tester);
      final run = List.generate(23, (i) => chat.post(i + 1));
      final tail = List.generate(18, (i) => chat.post(24 + i, title: false));
      final first = run[10];
      await chat.open(
        [...run, ...tail],
        through: run[9].createdAt,
        forced: first.id,
      );
      await tester.tap(find.byTooltip('Jump to oldest unread message'));
      await tester.pumpAndSettle(const Duration(milliseconds: 10));
      final mark = _mark(run.first);
      expect(mark.hitTestable(), findsOneWidget);
      expect(find.byKey(_sheet), findsNothing);
      await tester.pump(const Duration(milliseconds: 350));
      expect(chat.read('msg:${first.id}'), isNull);
      expect(chat.read(_id), run[9].createdAt);
      expect(tester.getSemantics(mark).label, contains('13 new'));
      await tester.tap(mark);
      await tester.pump();
      await tester.pump();
      expect(_item(first).hitTestable(), findsOneWidget);
      expect(find.text('New'), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 299));
      expect(chat.read('msg:${first.id}'), isNull);
      await tester.pump(const Duration(milliseconds: 2));
      await tester.pump();
      expect(chat.read('msg:${first.id}'), first.createdAt);
      expect(chat.read('msg:${run.last.id}'), isNull);
      expect(find.text('New'), findsOneWidget);
      await tester.tap(find.byTooltip('Close'));
      await tester.pumpAndSettle(const Duration(milliseconds: 10));
      await tester.tap(find.byKey(const ValueKey('channel-jump-to-latest')));
      await tester.pumpAndSettle(const Duration(milliseconds: 10));
      await tester.pump(const Duration(milliseconds: 350));
      expect(chat.read(_id), tail.last.createdAt);
      await chat.close();
    },
  );

  testWidgets(
    'a DM link at 200% preserves hidden unreads through live arrivals',
    (tester) async {
      final chat = _Chat(tester);
      final run = List.generate(32, (i) => chat.post(i + 1));
      final target = run[15];
      await chat.open(
        run,
        dm: true,
        scale: 2,
        target: target.id,
        through: run[8].createdAt,
      );
      expect(_item(target).hitTestable(), findsOneWidget);
      expect(chat.read(_id), run[8].createdAt);
      final top = tester.getTopLeft(_item(target));
      chat.relay.deliver(chat.post(201));
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pumpAndSettle(const Duration(milliseconds: 10));
      expect(find.text('33 minimized messages'), findsOneWidget);
      expect(tester.getTopLeft(_item(target)), top);
      expect(chat.read(_id), run[8].createdAt);
      await tester.tap(find.byTooltip('Close'));
      await tester.pumpAndSettle(const Duration(milliseconds: 10));
      final row = _mark(run.first);
      expect(tester.getSemantics(row).label, contains('24 new'));
      final bounds = tester.getRect(row);
      for (final label in [
        find.text('33'),
        find.text('24 new'),
        find.byKey(ValueKey('minimized-unread-${run.first.id}')),
      ]) {
        final rect = tester.getRect(label);
        expect(bounds.contains(rect.center), isTrue);
        expect(rect.right, lessThanOrEqualTo(bounds.right));
      }
      await chat.close();
    },
  );

  testWidgets(
    'message link highlights the exact member and returns from its thread to the sheet',
    (tester) async {
      final chat = _Chat(tester);
      final run = List.generate(25, (i) => chat.post(i + 1));
      final target = run[13];
      final reply = chat.post(
        40,
        extra: [
          ['e', target.id, '', 'reply'],
        ],
      );
      await chat.open([...run, reply], target: target.id);
      expect(_item(target).hitTestable(), findsOneWidget);
      expect(
        tester.widget<Material>(_item(target)).color,
        isNot(Colors.transparent),
      );
      final offset = tester.getTopLeft(_item(target));
      await tester.tap(_item(target));
      await tester.pumpAndSettle(const Duration(milliseconds: 10));
      expect(find.byType(ThreadDetailPage), findsOneWidget);
      expect(_mark(reply), findsNothing);
      expect(
        find.textContaining(reply.content, findRichText: true),
        findsWidgets,
      );
      await tester.pageBack();
      await tester.pumpAndSettle(const Duration(milliseconds: 10));
      expect(tester.getTopLeft(_item(target)), offset);
      await chat.close();
    },
  );

  testWidgets(
    'a signed public relay shows only its verified author and current body, then unfolds inline in a run',
    (tester) async {
      final chat = _Chat(tester);
      final profile = chat.relay.sign(
        kind: 0,
        author: _agent,
        createdAt: chat.now - 20,
        tags: [agentAuthTag(_author, _agent.public)],
        content: '{"name":"Fern"}',
      );
      final relay = chat.post(
        3,
        title: false,
        text: 'Through Atlas\n\nThe new trail is open.',
        extra: [
          ['relayed-from', _agent.public],
          [
            'imeta',
            'url https://example.org/guide.pdf',
            'm application/pdf',
            'filename guide.pdf',
          ],
        ],
      );
      await chat.open([
        profile,
        chat.post(1, title: false),
        relay,
      ], through: relay.createdAt);
      final mark = _mark(relay);
      expect(tester.getSemantics(mark).label, 'Fern: The new trail is open.');
      await tester.tap(mark);
      await tester.pumpAndSettle();
      expect(find.textContaining('Sent through Atlas'), findsOneWidget);
      expect(find.textContaining('Through Atlas'), findsNothing);
      expect(
        find.textContaining('guide.pdf', findRichText: true),
        findsWidgets,
      );
      final next = chat.post(201);
      chat.relay.deliver(next);
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pumpAndSettle();
      expect(find.text('2 minimized messages'), findsOneWidget);
      expect(_item(next), findsOneWidget);
      await tester.tap(
        find
            .descendant(
              of: _item(relay),
              matching: find.text('The new trail is open.'),
            )
            .first,
      );
      await tester.pumpAndSettle();
      expect(
        find.textContaining('guide.pdf', findRichText: true),
        findsNothing,
      );
      await tester.tap(
        find
            .descendant(
              of: _item(relay),
              matching: find.text('The new trail is open.'),
            )
            .first,
      );
      await tester.pumpAndSettle();
      expect(
        find.textContaining('guide.pdf', findRichText: true),
        findsWidgets,
      );
      await chat.close();
    },
  );

  testWidgets(
    'Solo titles open inline without starting a thread and details switches the saved mode',
    (tester) async {
      final chat = _Chat(tester);
      final first = chat.post(1);
      await chat.open([first, chat.post(2)], solo: true);
      expect(_mark(first), findsOneWidget);
      await tester.tap(_mark(first));
      await tester.pumpAndSettle();
      expect(find.byType(ThreadDetailPage), findsNothing);
      expect(find.byKey(_sheet), findsOneWidget);
      await tester.tap(find.byTooltip('Close'));
      await tester.pumpAndSettle();
      final context = tester.element(find.byType(ChannelDetailPage));
      showChannelDetailsPage(
        context: context,
        channel: _channel,
        currentPubkey: chat.relay.pubkey,
        personalChat: true,
        onMemberTap: (_, _) {},
      );
      await tester.pumpAndSettle();
      final setting = find.text('Minimized messages');
      await tester.ensureVisible(setting);
      await tester.pumpAndSettle();
      await tester.tap(setting);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Gutter marks'));
      await tester.pumpAndSettle();
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.text('2'), findsOneWidget);
      await chat.close();
    },
  );

  testWidgets(
    'live work budget: one burst refreshes only the tail mark, duplicate traffic does no work',
    (tester) async {
      final chat = _Chat(tester);
      final first = chat.post(1), tail = chat.post(3);
      await chat.open([
        first,
        chat.post(2, title: false),
        tail,
      ], through: tail.createdAt);
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pumpAndSettle();
      final top = tester.getTopLeft(_mark(first));
      final height = tester.getSize(_mark(tail)).height;
      final previous = debugOnRebuildDirtyWidget;
      var lists = 0, rows = 0;
      addTearDown(() => debugOnRebuildDirtyWidget = previous);
      debugOnRebuildDirtyWidget = (element, builtOnce) {
        if (element.widget.runtimeType.toString() == '_MessageList') lists++;
        if (element.widget.runtimeType.toString() == '_MarkRow') rows++;
        previous?.call(element, builtOnce);
      };
      final burst = List.generate(7, (i) => chat.post(201 + i));
      for (final event in burst) {
        chat.relay.deliver(event);
      }
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pumpAndSettle();
      expect(
        tester.getSemantics(_mark(tail)).label,
        contains('8 minimized messages'),
      );
      expect(tester.getSemantics(_mark(tail)).label, contains('Trail 207'));
      expect(tester.getTopLeft(_mark(first)), top);
      expect(tester.getSize(_mark(tail)).height, height);
      expect(rows, 1);
      expect(lists, 1);
      // Let the independent 300ms reading dwell settle before replay.
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpAndSettle();
      rows = 0;
      lists = 0;
      for (final event in burst) {
        chat.relay.deliver(event);
      }
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pumpAndSettle();
      expect((lists, rows), (0, 0));
      await chat.close();
    },
  );

  testWidgets(
    'scrolled-up reading stays anchored during a fresh mark and an in-place arrival',
    (tester) async {
      final chat = _Chat(tester);
      final posts = List.generate(30, (i) => chat.post(i, title: i == 4));
      await chat.open(posts, through: posts.last.createdAt);
      final list = find.byKey(const ValueKey('channel-message-list'));
      await tester.drag(list, const Offset(0, 620));
      await tester.pumpAndSettle();
      final anchor = posts.reversed
          .map((e) => find.byKey(ValueKey('message-row-${e.id}')))
          .firstWhere((f) => f.hitTestable().evaluate().isNotEmpty);
      final before = tester.getTopLeft(anchor);
      for (final i in [201, 202]) {
        chat.relay.deliver(chat.post(i));
        await tester.pump(const Duration(milliseconds: 100));
        await tester.pumpAndSettle();
        expect(tester.getTopLeft(anchor).dy, closeTo(before.dy, 0.5));
      }
      await chat.close();
    },
  );
}
