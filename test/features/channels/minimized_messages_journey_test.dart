import 'dart:math' show max;

import 'package:buzz/shared/relay/channel_window.dart';
import 'package:buzz/features/channels/saved_channel_page.dart';
import 'package:buzz_extension_api/buzz_extension_api.dart';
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
import 'package:buzz/shared/profile/verified_profile_owner.dart';
import 'package:buzz/shared/profile/user_cache_provider.dart';
import 'package:buzz/shared/theme/theme.dart';
import 'package:buzz/shared/theme/buzz_icons.dart';
import 'package:buzz/shared/widgets/composer_geometry.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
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

class _FullDisk extends InMemorySharedPreferencesStore {
  _FullDisk() : super.empty();
  @override
  Future<bool> setValue(String valueType, String key, Object value) async =>
      false;
}

class _Foreground extends AppLifecycleNotifier {
  @override
  AppLifecycleState build() => AppLifecycleState.resumed;
}

Finder _mark(NostrEvent event, {bool skipOffstage = true}) =>
    find.byKey(ValueKey('minimized-${event.id}'), skipOffstage: skipOffstage);
Finder _item(NostrEvent event) =>
    find.byKey(ValueKey('minimized-item-${event.id}'));
const _sheet = ValueKey('minimized-sheet-list');

class _Chat {
  _Chat(this.tester);
  final WidgetTester tester;
  final relay = FakeRelay();
  final extension = QuietTestExtension();
  final animations = ValueNotifier(false);
  late final ProviderContainer scope;
  final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
  NostrEvent post(
    int n, {
    bool title = true,
    int? createdAt,
    String? text,
    List<List<String>> extra = const [],
  }) => relay.sign(
    kind: 9,
    content: text ?? 'Trail $n',
    createdAt: createdAt ?? now - 200 + n,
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
    bool groupChannel = false,
    int? lastActivity,
    List<NostrEvent>? saved,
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
          if (groupChannel) ['p', _agent.public],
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
          if (dm) ['private'] else ['public'],
          if (dm) ...[
            ['p', relay.pubkey],
            ['p', _author.public],
          ],
          if (solo) ['t', 'buzz.solo'],
        ],
      ),
      ...events,
    ]);
    scope = ProviderContainer(
      overrides: [
        ...relay.overrides,
        ...quietAgentOverrides(extension),
        if (saved != null)
          savedChannelPreviewProvider(_id).overrideWith(
            (ref) async => (
              events: saved,
              summaries: const <String, ChannelWindowThreadSummary>{},
              gapless: true,
              revision: null,
            ),
          ),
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
          builder: (context, child) => ValueListenableBuilder(
            valueListenable: animations,
            child: child,
            builder: (context, animate, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(
                textScaler: TextScaler.linear(scale),
                disableAnimations: !animate,
              ),
              child: child!,
            ),
          ),
          home: ChannelDetailPage(
            channel: dm
                ? Channel.fromJson({
                    ..._channel.toJson(),
                    'channel_type': 'dm',
                    if (lastActivity != null)
                      'last_message_at': DateTime.fromMillisecondsSinceEpoch(
                        lastActivity * 1000,
                      ).toIso8601String(),
                    'participant_pubkeys': [relay.pubkey, _author.public],
                  })
                : _channel,
            initialMessageId: target,
            personalChat: solo,
          ),
        ),
      ),
    );
    if (lastActivity != null) {
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
    } else {
      await tester.pumpAndSettle(const Duration(milliseconds: 10));
    }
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

Future<void> _loadInter(WidgetTester tester) async {
  await tester.runAsync(() async {
    await (FontLoader(
      'Inter',
    )..addFont(rootBundle.load('assets/fonts/InterVariable.ttf'))).load();
  });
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
        final divider = find.byKey(
          ValueKey('channel-day-divider-opacity-${one.createdAt}'),
        );
        expect(tester.getTopLeft(divider).dx, messageListHorizontalGutter);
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
      for (final animated in [false, true]) {
        final chat = _Chat(tester);
        final run = List.generate(23, (i) => chat.post(i + 1));
        final tail = List.generate(18, (i) => chat.post(24 + i, title: false));
        final first = run[10];
        await chat.open(
          [...run, ...tail],
          through: run[9].createdAt,
          forced: first.id,
        );
        chat.animations.value = animated;
        await tester.pump();
        await tester.tap(find.byTooltip('Jump to oldest unread message'));
        await tester.pumpAndSettle(const Duration(milliseconds: 10));
        final mark = _mark(run.first);
        expect(mark.hitTestable(), findsOneWidget);
        if (animated) {
          await tester.tap(mark);
          await tester.pumpAndSettle();
          expect(_item(first).hitTestable(), findsOneWidget);
          await chat.close();
          continue;
        }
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
        await tester.drag(
          find.byKey(const ValueKey('channel-message-list')),
          const Offset(0, 1100),
        );
        await tester.pumpAndSettle();
        expect(mark.hitTestable(), findsOneWidget);
        expect(
          find.byKey(ValueKey('minimized-unread-${run.first.id}')),
          findsNothing,
        );
        await chat.close();
      }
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
    'DM directory activity cannot read a group before history loads',
    (tester) async {
      final chat = _Chat(tester);
      final auth = chat.relay.holdAuth();
      final run = List.generate(5, (i) => chat.post(i + 1));
      await chat.open(run, dm: true, lastActivity: run.last.createdAt);
      expect(chat.read(_id), isNull);
      auth.complete();
      await tester.pumpAndSettle(const Duration(milliseconds: 10));
      expect(tester.getSemantics(_mark(run.first)).label, contains('5 new'));
      await tester.pump(const Duration(milliseconds: 350));
      expect(chat.read(_id), run.last.createdAt);
      await chat.close();
    },
  );

  testWidgets('a read group does not leave newer DM messages unread on open', (
    tester,
  ) async {
    final chat = _Chat(tester);
    final first = chat.post(1), second = chat.post(2);
    final latest = chat.post(3, title: false);
    await chat.open(
      [first, second, latest],
      dm: true,
      through: second.createdAt,
    );
    expect(
      tester.getSemantics(_mark(first)).label,
      contains('2 minimized messages'),
    );
    expect(chat.read(_id), latest.createdAt);
    await chat.close();
  });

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
      await tester.pump(const Duration(milliseconds: 350));
      await tester.longPress(_item(target));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Mark unread'));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 350));
      expect(
        chat.scope.read(readStateProvider).isForcedUnread('msg:${target.id}'),
        isTrue,
      );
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
      expect(find.text('New'), findsOneWidget);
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
      final second = chat.post(2);
      final third = chat.post(3);
      final reply = chat.post(
        4,
        title: false,
        extra: [
          ['e', third.id, '', 'reply'],
        ],
      );
      await chat.open([first, second, third, reply], solo: true);
      for (final event in [first, second, third]) {
        expect(_mark(event), findsOneWidget);
        expect(
          find.descendant(
            of: _mark(event),
            matching: find.byIcon(BuzzIcons.chevronRight),
          ),
          event == third ? findsOneWidget : findsNothing,
        );
      }
      await tester.tap(_mark(third));
      await tester.pumpAndSettle();
      expect(find.byType(ThreadDetailPage), findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();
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
      final store = SharedPreferencesStorePlatform.instance;
      addTearDown(() => SharedPreferencesStorePlatform.instance = store);
      SharedPreferencesStorePlatform.instance = _FullDisk();
      await tester.tap(find.text('Gutter marks'));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('Couldn’t save minimized messages'),
        findsOneWidget,
      );
      expect(
        chat.scope.read(minimizedModeProvider((channelId: _id, solo: true))),
        MinimizedMode.rows,
      );
      SharedPreferencesStorePlatform.instance = store;
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      await tester.tap(setting);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Gutter marks'));
      await tester.pumpAndSettle();
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(_mark(second), findsNothing);
      expect(
        tester.getSemantics(_mark(first)).label,
        contains('3 minimized messages'),
      );
      await chat.close();
    },
  );

  testWidgets(
    'live work budget: one burst refreshes only the tail mark, duplicate traffic does no work',
    (tester) async {
      final chat = _Chat(tester);
      final first = chat.post(
            1,
            title: false,
            extra: [
              ['relayed-from', _agent.public],
            ],
          ),
          tail = chat.post(3);
      final profile = chat.relay.sign(
        kind: 0,
        author: _agent,
        createdAt: chat.now - 30,
        tags: [agentAuthTag(_author, _agent.public)],
        content: '{"name":"Fern"}',
      );
      await chat.open([
        profile,
        first,
        chat.post(2, title: false),
        tail,
      ], through: tail.createdAt);
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pumpAndSettle();
      final top = tester.getTopLeft(_mark(first));
      final height = tester.getSize(_mark(tail)).height;
      final previous = debugOnRebuildDirtyWidget;
      var lists = 0, rows = 0, pages = 0;
      addTearDown(() => debugOnRebuildDirtyWidget = previous);
      debugOnRebuildDirtyWidget = (element, builtOnce) {
        if (element.widget.runtimeType.toString() ==
            '_ResolvedChannelDetailPage') {
          pages++;
        }
        if (element.widget.runtimeType.toString() == '_MessageList') lists++;
        if (element.widget.runtimeType.toString() == '_MarkRow') rows++;
        previous?.call(element, builtOnce);
      };
      final unrelated = nostr.Keys('c' * 64);
      final checked = chat.scope.read(verifiedOwnersProvider);
      chat.scope.read(verifiedOwnersProvider.notifier).verify([
        chat.relay.sign(
          kind: 0,
          author: unrelated,
          createdAt: chat.now - 10,
          tags: [agentAuthTag(_author, unrelated.public)],
          content: '{"name":"Pine"}',
        ),
      ]);
      await tester.pumpAndSettle();
      expect(chat.scope.read(verifiedOwnersProvider), checked + 1);
      expect((pages, lists, rows), (0, 0, 0));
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
      expect(pages, 1);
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
  testWidgets(
    'linked single title stays highlighted on the timeline and opens its thread',
    (tester) async {
      final chat = _Chat(tester);
      final title = chat.post(3);
      await chat.open([
        title,
        ...List.generate(24, (i) => chat.post(i + 4, title: false)),
      ], target: title.id);
      expect(find.byKey(_sheet), findsNothing);
      expect(_mark(title).hitTestable(), findsOneWidget);
      final material = find
          .descendant(of: _mark(title), matching: find.byType(Material))
          .first;
      expect(
        tester.widget<Material>(material).color,
        isNot(Colors.transparent),
      );
      await tester.tap(_mark(title));
      await tester.pumpAndSettle();
      expect(find.byType(ThreadDetailPage), findsOneWidget);
      await chat.close();
    },
  );

  testWidgets('composer focus preserves an ordinary link while history loads', (
    tester,
  ) async {
    final chat = _Chat(tester);
    final history = List.generate(40, (i) => chat.post(i, title: false));
    final target = history[3];
    final auth = chat.relay.holdAuth();
    await chat.open(history, saved: history.sublist(30), target: target.id);
    Finder row(NostrEvent event) =>
        find.byKey(ValueKey('message-row-${event.id}'));
    expect(row(history.last).hitTestable(), findsOneWidget);
    expect(row(target), findsNothing);
    await tester.tap(find.byKey(const ValueKey('collapsed-composer-input')));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<EditableText>(find.byType(EditableText).first)
          .focusNode
          .hasFocus,
      isTrue,
    );
    auth.complete();
    await tester.pumpAndSettle();
    expect(row(target).hitTestable(), findsOneWidget);
    await chat.close();
  });

  for (final action in ['scroll', 'compose', 'wait']) {
    testWidgets('delayed relay link respects the reader after $action', (
      tester,
    ) async {
      final chat = _Chat(tester);
      final profile = chat.relay.sign(
        kind: 0,
        author: _agent,
        createdAt: chat.now - 20,
        tags: [agentAuthTag(_author, _agent.public)],
        content: '{"name":"Fern"}',
      );
      final target = chat.post(
        12,
        title: false,
        text: 'Through Atlas\n\nReady for hikers',
        extra: [
          ['relayed-from', _agent.public],
        ],
      );
      await chat.open([
        ...List.generate(
          30,
          (i) => i == 12 ? target : chat.post(i, title: false),
        ),
      ], target: target.id);
      expect(find.byKey(_sheet), findsNothing);
      expect(_mark(target), findsNothing);
      if (action == 'scroll') {
        await tester.drag(
          find.byKey(const ValueKey('channel-message-list')),
          const Offset(0, 450),
        );
      } else if (action == 'compose') {
        await tester.tap(
          find.byKey(const ValueKey('collapsed-composer-input')),
        );
        await tester.pumpAndSettle();
        expect(
          tester
              .widget<EditableText>(find.byType(EditableText).first)
              .focusNode
              .hasFocus,
          isTrue,
        );
      }
      await tester.pumpAndSettle(const Duration(milliseconds: 10));
      chat.scope.read(userCacheProvider.notifier).cacheProfileEvent(profile);
      await tester.pumpAndSettle(const Duration(milliseconds: 10));
      expect(_mark(target, skipOffstage: false), findsOneWidget);
      expect(
        find.byKey(_sheet),
        action == 'wait' ? findsOneWidget : findsNothing,
      );
      await chat.close();
    });
  }

  testWidgets(
    'a quiet conversation suppresses agent counts on the mark and in the sheet',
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
        2,
        title: false,
        text: 'Through Atlas\n\nOpen',
        extra: [
          ['relayed-from', _agent.public],
        ],
      );
      final agentTitle = chat.relay.sign(
        kind: 9,
        author: _agent,
        createdAt: relay.createdAt + 1,
        content: 'Maps',
        tags: [
          ['h', _id],
          ['thread-title', '1'],
        ],
      );
      await chat.open([profile, relay, agentTitle]);
      expect(tester.getSemantics(_mark(relay)).label, contains('2 new'));
      chat.extension.name([const QuietAgentConversation.channel(_id)]);
      await tester.pumpAndSettle(const Duration(milliseconds: 10));
      expect(tester.getSemantics(_mark(relay)).label, isNot(contains('new')));
      expect(
        find.byKey(ValueKey('minimized-unread-${relay.id}')),
        findsNothing,
      );
      await tester.tap(_mark(relay));
      await tester.pumpAndSettle(const Duration(milliseconds: 10));
      expect(find.textContaining(' new'), findsNothing);
      expect(find.text('New'), findsNothing);
      await chat.close();
    },
  );

  testWidgets('ordinary saved DM opens read while the relay is offline', (
    tester,
  ) async {
    for (final withReply in [false, true]) {
      final chat = _Chat(tester);
      final saved = chat.post(2, title: false);
      final events = [
        saved,
        if (withReply)
          chat.post(
            3,
            title: false,
            extra: [
              ['e', saved.id, '', 'reply'],
            ],
          ),
      ];
      final auth = chat.relay.holdAuth();
      await chat.open(
        events,
        dm: true,
        lastActivity: events.last.createdAt,
        saved: events,
      );
      expect(find.byKey(ValueKey('message-row-${saved.id}')), findsOneWidget);
      expect(chat.read(_id), events.last.createdAt);
      auth.complete();
      await tester.pumpAndSettle();
      await chat.close();
    }
  });

  testWidgets('deleting the tapped first member keeps the surviving run open', (
    tester,
  ) async {
    final chat = _Chat(tester);
    final run = List.generate(5, (i) => chat.post(i + 1));
    await chat.open(run, through: run.last.createdAt);
    await tester.tap(_mark(run.first));
    await tester.pumpAndSettle();
    expect(find.text('5 minimized messages'), findsOneWidget);
    chat.relay.deliver(
      chat.relay.sign(
        kind: EventKind.deletion,
        author: _author,
        createdAt: chat.now + 1,
        tags: [
          ['h', _id],
          ['e', run.first.id],
        ],
      ),
    );
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pumpAndSettle();
    expect(find.text('4 minimized messages'), findsOneWidget);
    expect(_item(run.first), findsNothing);
    for (final event in run.skip(1)) {
      expect(_item(event).hitTestable(), findsOneWidget);
    }
    await chat.close();
  });

  testWidgets(
    'sheet fits short runs and scrolls long runs to unread or newest with Inter',
    (tester) async {
      await _loadInter(tester);
      for (final count in [2, 3, 4, 23]) {
        for (final read in [
          count,
          count ~/ 2,
          0,
          if (count == 23) ...[1, 22],
        ]) {
          final chat = _Chat(tester);
          final run = List.generate(count, (i) => chat.post(i + 1));
          await chat.open(run, through: run.first.createdAt + read - 1);
          await tester.tap(_mark(run.first));
          await tester.pumpAndSettle(const Duration(milliseconds: 10));
          final viewport = tester.getRect(find.byKey(_sheet));
          final reason = '$count messages, $read read';
          final target = read == count ? run.last : run[read];
          for (final event in count == 23 ? [target] : run) {
            final item = _item(event);
            expect(item.hitTestable(), findsOneWidget, reason: reason);
            final rect = tester.getRect(item);
            expect(
              rect.top,
              greaterThanOrEqualTo(viewport.top - 1),
              reason: reason,
            );
            expect(
              rect.bottom,
              lessThanOrEqualTo(viewport.bottom + 1),
              reason: reason,
            );
          }
          if (count < 23 || read == 0) {
            expect(
              tester.getTopLeft(_item(run.first)).dy,
              closeTo(viewport.top, 1),
              reason: reason,
            );
          }
          if (count < 23 || read == count) {
            expect(
              viewport.bottom - tester.getBottomLeft(_item(run.last)).dy,
              closeTo(Grid.sm, 1),
              reason: reason,
            );
          }
          if (read > 0 && read < count) {
            final divider = tester.getRect(find.text('New'));
            expect(
              divider.top,
              greaterThanOrEqualTo(viewport.top - 1),
              reason: reason,
            );
            expect(
              divider.bottom,
              lessThanOrEqualTo(tester.getTopLeft(_item(target)).dy),
              reason: reason,
            );
          }
          await chat.close();
        }
      }
    },
    variant: TargetPlatformVariant(<TargetPlatform>{
      TargetPlatform.iOS,
      TargetPlatform.android,
    }),
  );

  testWidgets(
    'marks align with incoming bubbles as the count grows with Inter',
    (tester) async {
      await _loadInter(tester);

      // Keep the whole burst within one day, even when run near midnight.
      final now = DateTime.now();
      final start = DateTime(now.year, now.month, now.day, now.hour + 1, 1);
      final source = _Chat(tester);
      final time = start.millisecondsSinceEpoch ~/ 1000;
      final normal = source.post(0, title: false, createdAt: time);
      final run = List.generate(
        106,
        (i) => source.post(i + 1, text: 'Map', createdAt: time + i + 1),
      );
      for (final dm in [false, true]) {
        for (final scale in [1.0, 2.0, 3.1]) {
          final chat = _Chat(tester);
          await chat.open(
            [normal, run.first],
            dm: dm,
            groupChannel: !dm,
            scale: scale,
            through: run[99].createdAt,
          );
          final bubble = find.byKey(const ValueKey('message-text-bubble-0'));
          final row = _mark(run.first);
          Finder inside(Finder finder) =>
              find.descendant(of: row, matching: finder);
          Rect label(String value) {
            final text = inside(find.text(value, findRichText: true));
            expect(
              tester.renderObject<RenderParagraph>(text).didExceedMaxLines,
              isFalse,
              reason: value,
            );
            return tester.getRect(text);
          }

          final gutter = messageListHorizontalGutter;
          final avatarCenter = gutter + messageAvatarSize / 2;
          final bubbleLeft =
              gutter + messageAvatarSize + messageAvatarContentGap;
          expect(tester.getTopLeft(bubble).dx, dm ? gutter : bubbleLeft);
          var sent = 1;
          for (final count in [1, 9, 33, 100, 106]) {
            for (final event in run.getRange(sent, count)) {
              chat.relay.deliver(event);
            }
            sent = count;
            await tester.pump(const Duration(milliseconds: 100));
            await tester.pumpAndSettle();
            final reason = 'dm=$dm scale=$scale count=$count';
            void check(Object? actual, Object? matcher) =>
                expect(actual, matcher, reason: reason);

            final bounds = tester.getRect(row);
            final markIcon = inside(find.byIcon(BuzzIcons.messageSquareText));
            final material = inside(find.byType(Material));
            final held = !dm && count == 106;
            if (held) {
              final edge =
                  tester.getRect(markIcon).centerLeft + const Offset(1, 0);
              check(edge.dx, lessThan(gutter));
              check(tester.getSemantics(row).label, contains('6 new'));
              await tester.tapAt(edge);
              await tester.pump();
              await tester.pump();
              check(find.byKey(_sheet), findsOneWidget);
              check(
                tester.widget<Material>(material).color,
                tester.element(row).colors.surfaceContainer,
              );
            }
            final icon = tester.getRect(markIcon);
            final text = label('Atlas · Map');
            final number = count == 1
                ? null
                : label(count >= 100 ? '99+' : '$count');
            final background = tester.getRect(material);
            check(background, bounds);
            check(background.left, dm ? gutter : gutter - Grid.xxs);
            check(background.left, greaterThan(0));
            check(background.right, 390 - gutter);
            final right = number?.right ?? icon.right;
            final center = (icon.left + right) / 2;
            if (scale == 1) {
              check(
                bounds.height,
                Theme.of(tester.element(row)).platform == TargetPlatform.iOS
                    ? 44
                    : 48,
              );
              if (dm) {
                check(text.left, gutter + (count == 1 ? 32 : 48));
              } else {
                check(center, closeTo(avatarCenter, .5));
                check(text.left, bubbleLeft);
              }
            }
            if (dm) {
              check(icon.left, gutter);
            } else {
              final width = right - icon.left;
              final left = max(
                avatarCenter - width / 2,
                background.left + Grid.half,
              );
              check(icon.left, closeTo(left, .01));
              check(text.left, max(bubbleLeft, right + Grid.half));
            }
            check(text.left - right, greaterThanOrEqualTo(Grid.half));
            final parts = [
              icon,
              ?number,
              text,
              if (count == 1)
                tester.getRect(inside(find.byIcon(BuzzIcons.chevronRight))),
              if (count == 106) ...[
                label('6 new'),
                tester.getRect(
                  inside(
                    find.byKey(ValueKey('minimized-unread-${run.first.id}')),
                  ),
                ),
              ],
            ];
            if (number != null) {
              check(number.left - icon.right, Grid.quarter);
            }
            for (final (i, part) in parts.indexed) {
              check(part.isEmpty, isFalse);
              check(part.intersect(background), part);
              if (!dm) check(part.left, greaterThan(background.left));
              check(part.right, lessThan(background.right));
              if (i > 0) {
                check(parts[i - 1].right, lessThanOrEqualTo(part.left));
              }
            }
            if (held) {
              await tester.tap(find.byTooltip('Close'));
              await tester.pumpAndSettle();
              check(tester.getRect(row), bounds);
            }
          }
          await chat.close();
        }
      }
    },
    variant: TargetPlatformVariant(<TargetPlatform>{
      TargetPlatform.iOS,
      TargetPlatform.android,
    }),
  );
}
