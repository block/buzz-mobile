import 'dart:async';
import 'dart:convert';
import 'dart:math' show max;

import 'package:buzz/features/channels/edit_authority.dart';
import 'package:buzz/features/channels/message_content.dart';
import 'package:buzz/shared/widgets/adaptive_conversation_pane.dart';
import 'package:buzz/shared/relay/relay_author_provider.dart';
import 'package:buzz/features/channels/message_mention_pill.dart';
import 'package:buzz/features/channels/reaction_row.dart';
import 'package:buzz/features/profile/user_profile_sheet.dart';
import 'package:buzz/shared/utils/string_utils.dart';
import 'package:buzz/shared/mentions/agent_identity_provider.dart';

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
const _mapFile = [
  'imeta',
  'url https://example.org/map.pdf',
  'm application/pdf',
  'filename map.pdf',
];

void _expectHighlight(WidgetTester tester, NostrEvent first) {
  final material = find
      .descendant(of: _mark(first), matching: find.byType(Material))
      .first;
  expect(tester.widget<Material>(material).color, isNot(Colors.transparent));
}

void _expectMapInHead(WidgetTester tester) {
  final thread = find.byType(ThreadDetailPage);
  expect(thread, findsOneWidget);
  expect(
    find
        .descendant(
          of: thread,
          matching: find.textContaining('map.pdf', findRichText: true),
        )
        .hitTestable(),
    findsWidgets,
  );
  final bodies = tester.widgetList<MessageContent>(
    find.descendant(of: thread, matching: find.byType(MessageContent)),
  );
  expect(
    bodies.any((body) => body.content.contains('https://example.org/map.pdf')),
    isTrue,
  );
}

NavigatorState _coverPane(WidgetTester tester) {
  final context = tester.element(
    find.byType(ChannelDetailPage, skipOffstage: false),
  );
  final root = Navigator.of(context, rootNavigator: true);
  expect(root, isNot(Navigator.of(context)));
  unawaited(
    root.push(
      PageRouteBuilder<void>(
        opaque: false,
        transitionDuration: Duration.zero,
        reverseTransitionDuration: Duration.zero,
        pageBuilder: (_, _, _) => const Scaffold(body: Text('Viewer')),
      ),
    ),
  );
  return root;
}

// Keep history and live posts together, within the read retention window
// and before the real clock that caps automatic reads.
final _today = DateTime.now();
final _noon = DateTime(_today.year, _today.month, _today.day - 1, 12);

enum _JumpJourney { unread, covered, caughtUp, backByButton, backByDrag }

class _Chat {
  _Chat(this.tester);
  final WidgetTester tester;
  final relay = FakeRelay(now: () => _noon);
  final extension = QuietTestExtension();
  final animations = ValueNotifier(false);
  late final ProviderContainer scope;
  final now = _noon.millisecondsSinceEpoch ~/ 1000;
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
    String? additionalMember,
    int? lastActivity,
    List<NostrEvent>? saved,
    bool warmDirectory = false,
    bool nested = false,
    Duration? Function(int, Object)? retry,
    String Function()? relayKey,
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
          if (additionalMember != null) ['p', additionalMember],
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
      retry: retry,
      overrides: [
        ...relay.overrides,
        if (relayKey != null)
          relayAuthorProvider.overrideWith((ref, url) async => relayKey()),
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
    if (relayKey != null) {
      final learned = scope.listen(editRelayKeyProvider, (_, _) {});
      await tester.pumpAndSettle();
      expect(learned.read(), _author.public);
      learned.close();
      await tester.pump();
      await tester.pump();
    }
    if (warmDirectory) {
      final owners = scope.read(agentOwnersProvider.future);
      await tester.pumpAndSettle();
      expect(await owners, containsPair(_agent.public, _author.public));
      relay.stored.removeWhere((e) => e.kind == 0);
      relay.queries.clear();
      relay.reqs.clear();
    }
    final marks = scope.read(readStateProvider.notifier);
    if (through != null) marks.markContextRead(_id, through);
    if (forced != null) {
      expect(marks.markContextUnread('msg:$forced', channelId: _id), isTrue);
    }
    Widget home = ChannelDetailPage(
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
    );
    if (nested) {
      final page = home;
      final pane = ConversationPaneController()
        ..open(_id, (_) => page, animate: false);
      addTearDown(pane.dispose);
      home = AdaptiveConversationPane(
        controller: pane,
        list: const SizedBox.shrink(),
      );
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
          home: home,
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

  Future<void> deleteMember(NostrEvent member, int at) async {
    relay.deliver(
      relay.sign(
        kind: EventKind.deletion,
        author: _author,
        createdAt: now + at,
        tags: [
          ['h', _id],
          ['e', member.id],
        ],
      ),
    );
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pumpAndSettle();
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
      for (final journey in _JumpJourney.values) {
        final covered = journey == _JumpJourney.covered;
        final animated = !covered && journey != _JumpJourney.unread;
        final returnToBottom =
            journey == _JumpJourney.backByButton ||
            journey == _JumpJourney.backByDrag;
        final chat = _Chat(tester);
        final run = List.generate(23, (i) => chat.post(i + 1));
        final tail = List.generate(
          18,
          (i) => chat.post(24 + i, title: animated && (i == 1 || i == 2)),
        );
        final first = run[10];
        await chat.open(
          [...run, ...tail],
          through: run[9].createdAt,
          forced: first.id,
          nested: covered,
        );
        if (animated) {
          await tester.pump(const Duration(milliseconds: 350));
          await tester.pump();
          expect(chat.read(_id), tail.last.createdAt);
          expect(
            chat.scope
                .read(readStateProvider)
                .isForcedUnread('msg:${first.id}'),
            isFalse,
          );
        }
        chat.animations.value = animated;
        await tester.pump();
        await tester.tap(find.byTooltip('Jump to oldest unread message'));
        await tester.pumpAndSettle(const Duration(milliseconds: 10));
        final mark = _mark(run.first);
        expect(mark.hitTestable(), findsOneWidget);
        if (animated) {
          await tester.drag(
            find.byKey(const ValueKey('channel-message-list')),
            const Offset(0, 40),
          );
          await tester.pumpAndSettle();
          await tester.tap(_mark(tail[1]));
          await tester.pumpAndSettle();
          expect(_item(tail[2]), findsOneWidget);
          await tester.tap(find.byTooltip('Close'));
          await tester.pumpAndSettle();
          if (returnToBottom) {
            final list = find.byKey(const ValueKey('channel-message-list'));
            if (journey == _JumpJourney.backByDrag) {
              await tester.drag(list, const Offset(0, -1400));
            } else {
              await tester.tap(
                find.byKey(const ValueKey('channel-jump-to-latest')),
              );
            }
            await tester.pumpAndSettle();
            await tester.drag(list, const Offset(0, 1100));
            await tester.pumpAndSettle();
          }
          await tester.tap(mark);
          await tester.pumpAndSettle();
          expect(
            _item(returnToBottom ? run.last : first).hitTestable(),
            findsOneWidget,
            reason: journey.name,
          );
          if (returnToBottom) {
            expect(
              _item(first).hitTestable(),
              findsNothing,
              reason: journey.name,
            );
          }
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
        if (covered) {
          await tester.pump(const Duration(milliseconds: 100));
          final root = _coverPane(tester);
          await tester.pumpAndSettle(const Duration(milliseconds: 10));
          await tester.pump(const Duration(milliseconds: 400));
          expect(chat.read('msg:${first.id}'), isNull);
          root.pop();
          await tester.pump();
        }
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

      // A jump to the final group can land at the bottom itself.
      for (final animated in [true, false]) {
        final chat = _Chat(tester);
        final earlier = List.generate(
          25,
          (i) => chat.post(i + 1, title: false),
        );
        final run = List.generate(23, (i) => chat.post(26 + i));
        final first = run[10];
        await chat.open(
          [...earlier, ...run],
          through: run[9].createdAt,
          forced: first.id,
        );
        await tester.pump(const Duration(milliseconds: 350));
        await tester.pump();
        expect(chat.read(_id), run.last.createdAt);
        chat.animations.value = animated;
        await tester.pump();
        await tester.drag(
          find.byKey(const ValueKey('channel-message-list')),
          const Offset(0, 700),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('Jump to oldest unread message'));
        await tester.pumpAndSettle(const Duration(milliseconds: 10));
        await tester.tap(_mark(run.first));
        await tester.pumpAndSettle();
        expect(_item(first).hitTestable(), findsOneWidget);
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
      expect(
        chat.relay.reqs
            .expand((req) => req.skip(2))
            .where(
              (f) =>
                  (f['#h'] as List?)?.contains(_id) == true &&
                  (f['kinds'] as List?)?.contains(9) == true,
            )
            .map((f) => f['since']),
        contains(chat.now),
      );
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
      final target = run[13] = chat.post(14, text: '', extra: [_mapFile]);
      final reply = chat.post(
        40,
        extra: [
          ['e', target.id, '', 'reply'],
        ],
      );
      await chat.open([...run, reply], target: target.id, nested: true);
      expect(_item(target).hitTestable(), findsOneWidget);
      expect(
        tester.widget<Material>(_item(target)).color,
        isNot(Colors.transparent),
      );
      final offset = tester.getTopLeft(_item(target));
      await tester.tap(_item(target));
      await tester.pumpAndSettle(const Duration(milliseconds: 10));
      _expectMapInHead(tester);
      expect(_mark(reply), findsNothing);
      expect(
        find.textContaining(reply.content, findRichText: true),
        findsWidgets,
      );
      if (Theme.of(tester.element(find.byType(ThreadDetailPage))).platform ==
          TargetPlatform.iOS) {
        await tester.binding.handlePopRoute();
      } else {
        await tester.pageBack();
      }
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
    variant: TargetPlatformVariant(<TargetPlatform>{
      TargetPlatform.iOS,
      TargetPlatform.android,
    }),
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
      for (final author in [_author, _agent]) {
        chat.relay.deliver(
          chat.relay.sign(
            kind: EventKind.reaction,
            author: author,
            createdAt: chat.now + 1,
            content: '👀',
            tags: [
              ['h', _id],
              ['e', relay.id],
            ],
          ),
        );
      }
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pumpAndSettle();
      final reactions = find.descendant(
        of: _item(relay),
        matching: find.byType(ReactionRow),
      );
      expect(reactions.hitTestable(), findsOneWidget);
      expect(
        find.descendant(of: reactions, matching: find.text('2')),
        findsOneWidget,
      );
      expect(find.textContaining('Through Atlas'), findsNothing);
      expect(
        find.textContaining('guide.pdf', findRichText: true),
        findsWidgets,
      );
      final next = chat.post(
        201,
        title: false,
        text: 'Trail guide\n\n${List.filled(36, 'Turn left').join('\n')}',
        extra: [
          ['relayed-from', _agent.public],
        ],
      );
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
      Future<void> edit(int n, String text, {bool attach = false}) async {
        chat.relay.deliver(
          chat.relay.sign(
            kind: EventKind.streamMessageEdit,
            author: _author,
            content: text,
            createdAt: chat.now + n,
            tags: [
              ['h', _id],
              ['e', relay.id],
              if (attach) _mapFile,
            ],
          ),
        );
        await tester.pump(const Duration(milliseconds: 100));
        await tester.pumpAndSettle();
      }

      await edit(2, 'New map', attach: true);
      expect(find.textContaining('map.pdf', findRichText: true), findsWidgets);
      await edit(3, 'Walking directions');
      final expanded = tester.widget<MessageContent>(
        find.descendant(
          of: _item(relay),
          matching: find.byType(MessageContent),
        ),
      );
      expect(expanded.content, 'Walking directions');
      expect(expanded.tags.any((tag) => tag.firstOrNull == 'imeta'), isFalse);
      expect(find.textContaining('.pdf', findRichText: true), findsNothing);
      // Expanding the second post makes a fitting group overflow. It
      // must remain collapsible after another arrival.
      final guide = find
          .descendant(of: _item(next), matching: find.byType(InkWell))
          .first;
      final guideBody = find.descendant(
        of: _item(next),
        matching: find.byType(MessageContent),
      );
      await tester.tap(guide);
      await tester.pumpAndSettle();
      chat.relay.deliver(chat.post(205));
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pumpAndSettle();
      expect(find.text('3 minimized messages'), findsOneWidget);
      expect(guide.hitTestable(), findsOneWidget);
      expect(
        tester.getSize(guideBody).height,
        greaterThan(tester.getSize(find.byKey(_sheet)).height),
      );
      await tester.tap(guide);
      await tester.pumpAndSettle();
      expect(guideBody, findsNothing);
      expect(_item(relay).hitTestable(), findsOneWidget);
      await edit(4, '');
      expect(_item(relay), findsNothing);
      expect(tester.takeException(), isNull);
      await chat.close();
    },
  );

  testWidgets(
    'Solo titles open inline without starting a thread and details switches the saved mode',
    (tester) async {
      final chat = _Chat(tester);
      final first = chat.post(1);
      final second = chat.post(
        2,
        text: '@Fern plain tagged',
        extra: [
          ['p', _agent.public],
        ],
      );
      final third = chat.post(3);
      final reply = chat.post(
        4,
        title: false,
        extra: [
          ['e', third.id, '', 'reply'],
        ],
      );
      await chat.open([
        chat.relay.sign(
          kind: 0,
          author: _agent,
          tags: [agentAuthTag(_author, _agent.public)],
          content: '{"name":"Fern"}',
        ),
        first,
        second,
        third,
        reply,
      ], solo: true);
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
      await tester.tap(_mark(second));
      await tester.pumpAndSettle();
      final plain = tester.widget<MessageMentionPill>(
        find.descendant(
          of: _item(second),
          matching: find.byType(MessageMentionPill),
        ),
      );
      expect(plain.isAgent, isTrue);
      expect(plain.label, contains('Fern'));
      await tester.tap(find.byTooltip('Close'));
      await tester.pumpAndSettle();
      chat.relay.deliver(
        chat.relay.sign(
          kind: EventKind.streamMessageEdit,
          author: _author,
          createdAt: chat.now + 1,
          tags: [
            ['h', _id],
            ['e', first.id],
          ],
          content: '[@Wrong](nostr:${fullNpub(_agent.public)}) joined',
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pumpAndSettle();
      expect(tester.getSemantics(_mark(first)).label, contains('Fern joined'));
      expect(
        find.descendant(
          of: _mark(first),
          matching: find.textContaining('Fern joined', findRichText: true),
        ),
        findsOneWidget,
      );
      await tester.tap(_mark(first));
      await tester.pumpAndSettle();
      expect(find.byType(ThreadDetailPage), findsNothing);
      final mention = find.descendant(
        of: _item(first),
        matching: find.byType(MessageMentionPill),
      );
      final pill = tester.widget<MessageMentionPill>(mention);
      expect(pill.label, contains('Fern'));
      expect(pill.quiet, isTrue);
      expect(find.textContaining('(edited)', findRichText: true), findsWidgets);
      await tester.tap(mention);
      await tester.pumpAndSettle();
      expect(
        tester.widget<UserProfileSheet>(find.byType(UserProfileSheet)).pubkey,
        _agent.public,
      );
      Navigator.of(tester.element(find.byType(UserProfileSheet))).pop();
      await tester.pumpAndSettle();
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
      await tester.tap(_mark(first));
      await tester.pumpAndSettle();
      expect(
        find.descendant(of: _item(first), matching: find.text('Fern joined')),
        findsOneWidget,
      );
      await chat.close();
    },
  );

  testWidgets(
    'animated latest stays above the composer on send, edit and reaction',
    (tester) async {
      final chat = _Chat(tester)..animations.value = true;
      final history = List.generate(30, (i) => chat.post(i, title: i == 4));
      await chat.open(history, through: history.last.createdAt);
      await tester.tap(find.byKey(const ValueKey('collapsed-composer-input')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(EditableText).first, 'Meet at noon');
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Send'));
      await tester.pumpAndSettle(const Duration(milliseconds: 16));
      final sent = chat.relay.published.singleWhere(
        (e) => e.content == 'Meet at noon',
      );
      final row = find.byKey(ValueKey('message-row-${sent.id}'));
      void aboveComposer() {
        final composer = find.byKey(const ValueKey('composer-surface'));
        expect(
          tester.getBottomLeft(row).dy,
          lessThanOrEqualTo(tester.getTopLeft(composer).dy),
        );
        expect(row.hitTestable(), findsOneWidget);
      }

      aboveComposer();
      chat.relay.deliver(
        chat.relay.sign(
          kind: EventKind.streamMessageEdit,
          author: chat.relay.keys,
          content: 'Meet at noon\nBring water\nTake the east fork',
          createdAt: sent.createdAt + 1,
          tags: [
            ['h', _id],
            ['e', sent.id],
          ],
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pumpAndSettle(const Duration(milliseconds: 16));
      expect(
        find.textContaining('Take the east fork', findRichText: true),
        findsWidgets,
      );
      aboveComposer();
      chat.relay.deliver(
        chat.relay.sign(
          kind: EventKind.reaction,
          author: _author,
          content: '👀',
          createdAt: sent.createdAt + 2,
          tags: [
            ['h', _id],
            ['e', sent.id],
          ],
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pumpAndSettle(const Duration(milliseconds: 16));
      expect(find.byType(ReactionRow).hitTestable(), findsOneWidget);
      aboveComposer();
      await chat.close();
    },
  );

  for (final count in [1, 2]) {
    testWidgets('a tap resumes following animated arrivals (count=$count)', (
      tester,
    ) async {
      final chat = _Chat(tester)..animations.value = true;
      final history = List.generate(40, (i) => chat.post(i, title: i == 4));
      await chat.open(history, through: history.last.createdAt);
      final bottom = tester.getBottomLeft(find.text('Trail 39')).dy;
      final first = chat.post(201, title: false);
      chat.relay.deliver(first);
      await tester.pump(const Duration(milliseconds: 40));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      final latest = count == 1 ? first : chat.post(202, title: false);
      if (count == 2) {
        chat.relay.deliver(latest);
        await tester.pump(const Duration(milliseconds: 40));
      }
      final newest = find.text('Trail ${200 + count}');
      final touch = await tester.startGesture(
        tester.getCenter(find.text('Trail 36')),
      );
      await tester.pump(const Duration(milliseconds: 60));
      expect(tester.getBottomLeft(newest).dy, greaterThan(bottom));
      await touch.up();
      await tester.pumpAndSettle();
      expect(tester.getBottomLeft(newest).dy, closeTo(bottom, 1));
      expect(newest.hitTestable(), findsOneWidget);
      // A new arrival or a resize can also land under a resting finger.
      final anchor = find.text('Trail 36');
      final before = tester.getTopLeft(anchor);
      final hold = await tester.startGesture(tester.getCenter(anchor));
      final tail = count == 1 ? first : chat.post(203, title: false);
      final row = find.byKey(ValueKey('message-row-${tail.id}'));
      final edge = tester
          .getBottomLeft(find.byKey(ValueKey('message-row-${latest.id}')))
          .dy;
      chat.relay.deliver(
        count == 1
            ? chat.relay.sign(
                kind: EventKind.reaction,
                author: _agent,
                content: '👀',
                createdAt: chat.now + 4,
                tags: [
                  ['h', _id],
                  ['e', first.id],
                ],
              )
            : tail,
      );
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pumpAndSettle(const Duration(milliseconds: 16));
      expect(tester.getTopLeft(anchor), before);
      expect(tester.getBottomLeft(row).dy, greaterThan(edge));
      await hold.up();
      await tester.pumpAndSettle();
      expect(tester.getBottomLeft(row).dy, closeTo(edge, 1));
      await chat.close();
    });
  }

  testWidgets(
    'following latest keeps the gallery page after a detached arrival',
    (tester) async {
      final chat = _Chat(tester);
      const first = 'https://example.org/first.png';
      const second = 'https://example.org/second.png';
      final gallery = chat.post(
        30,
        title: false,
        text: 'Gallery\n![First]($first)\n![Second]($second)',
        extra: const [
          ['imeta', 'url $first', 'm image/png'],
          ['imeta', 'url $second', 'm image/png'],
        ],
      );
      final update = chat.post(
        23,
        title: false,
        extra: [
          ['relayed-from', _agent.public],
        ],
      );
      await chat.open([
        chat.relay.sign(
          kind: 0,
          author: _agent,
          tags: [agentAuthTag(_author, _agent.public)],
          content: '{"name":"Fern"}',
        ),
        for (var i = 0; i < 30; i++)
          i == 23 ? update : chat.post(i, title: false),
        gallery,
      ], through: gallery.createdAt);
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pumpAndSettle();
      final list = find.byKey(const ValueKey('channel-message-list'));
      await tester.drag(list, const Offset(0, 620));
      await tester.pumpAndSettle();
      expect(_mark(update), findsOneWidget);
      final anchor = find.text('Trail 22');
      expect(anchor.hitTestable(), findsOneWidget);
      final top = tester.getTopLeft(anchor);
      final arrival = chat.post(201, title: false);
      chat.relay.deliver(arrival);
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(anchor), top);

      await tester.drag(list, const Offset(0, -1000));
      await tester.pumpAndSettle();
      final row = find.byKey(ValueKey('message-row-${gallery.id}'));
      final mounted = tester.element(row);
      final newest = find.byKey(ValueKey('message-row-${arrival.id}'));
      final newestElement = tester.element(newest);
      final bottom = tester.getBottomLeft(find.text('Trail 201')).dy;
      String? page() => tester
          .widget<Semantics>(
            find.byKey(const ValueKey('message-media-stack-semantics')),
          )
          .properties
          .value;
      await tester.drag(
        find.byKey(const ValueKey('message-media-stack')),
        const Offset(-140, 0),
      );
      await tester.pumpAndSettle();
      expect(page(), 'Photo 2 of 2');
      chat.relay.deliver(
        chat.post(
          202,
          text: 'First reply',
          title: false,
          extra: [
            ['e', update.id, '', 'reply'],
          ],
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pumpAndSettle();
      expect(page(), 'Photo 2 of 2');
      expect(_mark(update), findsNothing);
      expect(find.byKey(ValueKey('message-row-${update.id}')), findsOneWidget);
      final latest = chat.post(202, title: false);
      chat.relay.deliver(latest);
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pumpAndSettle();
      expect(
        tester.getBottomLeft(find.text('Trail 202')).dy,
        closeTo(bottom, 1),
      );
      expect(tester.element(newest), same(newestElement));
      expect(tester.element(row), same(mounted));
      expect(page(), 'Photo 2 of 2');

      // A reaction grows the newest row without changing its message ID.
      final tail = find.byKey(ValueKey('message-row-${latest.id}'));
      final edge = tester.getBottomLeft(tail);
      chat.relay.deliver(
        chat.relay.sign(
          kind: EventKind.reaction,
          author: _agent,
          createdAt: chat.now + 3,
          content: '👀',
          tags: [
            ['h', _id],
            ['e', latest.id],
          ],
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pumpAndSettle();
      expect(find.byType(ReactionRow).hitTestable(), findsOneWidget);
      expect(tester.getBottomLeft(tail).dy, closeTo(edge.dy, 1));
      expect(tester.element(row), same(mounted));
      expect(page(), 'Photo 2 of 2');
      // A second live flush during the scroll must also reach the composer.
      chat.animations.value = true;
      await tester.pumpAndSettle();
      Future<void> burst(int start) async {
        chat.relay.deliver(chat.post(start, title: false));
        await tester.pump(const Duration(milliseconds: 40));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        chat.relay.deliver(chat.post(start + 1, title: false));
        await tester.pump(const Duration(milliseconds: 40));
      }

      await burst(203);
      await tester.pumpAndSettle();
      expect(
        tester.getBottomLeft(find.text('Trail 204')).dy,
        closeTo(bottom, 1),
      );
      expect(tester.element(row), same(mounted));
      expect(page(), 'Photo 2 of 2');
      await tester.tap(find.byKey(const ValueKey('collapsed-composer-input')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(EditableText).first, 'a\nb\nc\nd');
      await tester.pumpAndSettle();
      expect(tester.getBottomLeft(find.text('Trail 204')).dy, lessThan(bottom));
      expect(tester.element(row), same(mounted));
      expect(page(), 'Photo 2 of 2');

      await burst(205);
      final beforeTouch = tester.getTopLeft(find.text('Trail 204'));
      final drag = await tester.startGesture(tester.getCenter(list));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
      expect(tester.getTopLeft(find.text('Trail 204')), beforeTouch);
      await drag.moveBy(const Offset(0, 20));
      await drag.moveBy(const Offset(0, 600));
      await drag.up();
      await tester.pumpAndSettle();
      expect(find.text('Trail 206').hitTestable(), findsNothing);
      await chat.close();
    },
  );

  testWidgets(
    'scrolled-up reading stays anchored through arrivals and deletion',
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
      final mounted = {
        for (final event in posts)
          if (find
              .byKey(ValueKey('message-row-${event.id}'))
              .hitTestable()
              .evaluate()
              .isNotEmpty)
            event.id: tester.element(
              find.byKey(ValueKey('message-row-${event.id}')),
            ),
      };
      final arrival = chat.post(201, title: false);
      for (final event in [
        arrival,
        chat.post(202),
        chat.post(203),
        for (final (index, target) in [posts[27], arrival, posts.last].indexed)
          chat.relay.sign(
            kind: EventKind.deletion,
            author: _author,
            createdAt: chat.now + 4 + index,
            tags: [
              ['h', _id],
              ['e', target.id],
            ],
          ),
      ]) {
        chat.relay.deliver(event);
        await tester.pump(const Duration(milliseconds: 100));
        await tester.pumpAndSettle();
        for (final row in mounted.entries) {
          expect(
            tester.element(find.byKey(ValueKey('message-row-${row.key}'))),
            same(row.value),
          );
        }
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
      final edit = chat.relay.sign(
        kind: EventKind.streamMessageEdit,
        author: _author,
        content: '',
        createdAt: title.createdAt + 1,
        tags: [
          ['h', _id],
          ['e', title.id],
          _mapFile,
        ],
      );
      await chat.open([
        title,
        edit,
        ...List.generate(24, (i) => chat.post(i + 4, title: false)),
      ], target: title.id);
      expect(find.byKey(_sheet), findsNothing);
      expect(_mark(title).hitTestable(), findsOneWidget);
      _expectHighlight(tester, title);
      await tester.tap(_mark(title));
      await tester.pumpAndSettle();
      _expectMapInHead(tester);
      chat.relay.deliver(
        chat.relay.sign(
          kind: EventKind.streamMessageEdit,
          author: _author,
          content: 'Map withdrawn',
          createdAt: chat.now + 1,
          tags: [
            ['h', _id],
            ['e', title.id],
          ],
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pumpAndSettle();
      final head = tester.widget<MessageContent>(
        find.descendant(
          of: find.byType(ThreadDetailPage),
          matching: find.byType(MessageContent),
        ),
      );
      expect(head.content, 'Map withdrawn');
      expect(find.textContaining('map.pdf', findRichText: true), findsNothing);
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

  for (final action in [
    'scroll',
    'compose',
    'wait',
    'cover',
    'neighbor',
    'existing head',
    'opened',
  ]) {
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
      final title = chat.post(13);
      final opened = action == 'opened';
      final existing = action == 'existing head';
      final head = existing ? chat.post(11) : target;
      final neighbor = action == 'neighbor' || existing || opened;
      await chat.open(
        [
          for (var i = 0; i < 30; i++)
            if (existing && i == 11)
              head
            else if (i == 12)
              target
            else if (neighbor && i == 13)
              title
            else
              chat.post(i, title: false),
        ],
        target: neighbor ? title.id : target.id,
        nested: action == 'cover',
      );
      if (existing) expect(_mark(head).hitTestable(), findsOneWidget);
      if (neighbor) expect(_mark(title).hitTestable(), findsOneWidget);
      final cover = action == 'cover' ? _coverPane(tester) : null;
      expect(find.byKey(_sheet), findsNothing);
      expect(_mark(target), findsNothing);
      if (opened) {
        await tester.tap(_mark(title));
        await tester.pumpAndSettle();
        await tester.pageBack();
      } else if (action == 'scroll') {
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
      if (cover != null) {
        expect(find.byKey(_sheet, skipOffstage: false), findsNothing);
        cover.pop();
        await tester.pumpAndSettle(const Duration(milliseconds: 10));
      }
      expect(_mark(head, skipOffstage: false), findsOneWidget);
      if (neighbor) {
        if (!opened) _expectHighlight(tester, head);
        await tester.tap(_mark(head));
        await tester.pumpAndSettle();
        expect(_item(title).hitTestable(), findsOneWidget);
        expect(
          tester.widget<Material>(_item(title)).color,
          opened ? Colors.transparent : isNot(Colors.transparent),
        );
        await tester.tap(find.byTooltip('Close'));
        await tester.pumpAndSettle();
        await tester.tap(_mark(head));
        await tester.pumpAndSettle();
        expect(tester.widget<Material>(_item(title)).color, Colors.transparent);
      }
      expect(
        find.byKey(_sheet),
        action == 'wait' || neighbor || cover != null
            ? findsOneWidget
            : findsNothing,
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

  testWidgets('a folded page loads one older window per request', (
    tester,
  ) async {
    final chat = _Chat(tester);
    final run = List.generate(101, (i) => chat.post(i));
    await chat.open(run, through: run.last.createdAt);
    final windows = chat.relay.queries
        .expand((batch) => batch)
        .where((q) => q['top_level'] == true);
    final earlier = find.text('Load earlier messages');
    for (final count in [50, 100, 101]) {
      expect(windows.length, (count / 50).ceil());
      expect(
        tester.getSemantics(_mark(run[101 - count])).label,
        contains('$count minimized messages'),
      );
      if (count < 101) {
        await tester.tap(earlier);
        await tester.pumpAndSettle();
      }
    }
    expect(earlier, findsNothing);
    await chat.close();
  });

  testWidgets('member suggestions load before the agent directory', (
    tester,
  ) async {
    final chat = _Chat(tester);
    final member = nostr.Keys('d' * 64);
    final pending = chat.relay.holdReq(
      matching: (q) => (q['kinds'] as List?)?.contains(10100) == true,
    );
    await chat.open([
      chat.post(1, title: false),
      chat.relay.sign(
        kind: 0,
        author: member,
        tags: const [],
        content: '{"name":"Marlow"}',
      ),
    ], additionalMember: member.public);
    await tester.tap(find.byKey(const ValueKey('collapsed-composer-input')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(EditableText).first, '@');
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();
    expect(chat.scope.read(agentDirectoryProvider).isLoading, isTrue);
    expect(chat.scope.read(userCacheProvider)[member.public]?.name, 'Marlow');
    expect(
      find.textContaining('Marlow', findRichText: true).hitTestable(),
      findsWidgets,
    );
    pending.complete();
    await tester.pumpAndSettle();
    await chat.close();
  });

  for (final failure in [
    'none',
    'directory',
    'directory retry',
    'owners',
    'retry',
    'exhausted',
  ]) {
    testWidgets(
      'cold history reuses a pending directory read (failure=$failure)',
      (tester) async {
        final chat = _Chat(tester);
        final missing = nostr.Keys('c' * 64);
        final member = nostr.Keys('d' * 64);
        final holdingDirectory = failure.startsWith('directory');
        final directory = [_agent, if (!holdingDirectory) member];
        bool held(Map<String, dynamic> q) => holdingDirectory
            ? (q['kinds'] as List?)?.contains(10100) == true
            : (q['kinds'] as List?)?.contains(0) == true &&
                  (q['authors'] as List?)?.contains(_agent.public) == true;
        final pending = chat.relay.holdReq(matching: held);
        final retries = failure.endsWith('retry') || failure == 'exhausted';
        if (failure == 'exhausted') {
          chat.relay.refuseReq(held, 'restricted: unavailable');
        }
        if (failure != 'none') {
          chat.relay.refuseReq(held, 'restricted: unavailable');
        }
        NostrEvent update(int n, nostr.Keys agent) => chat.post(
          n,
          title: false,
          extra: [
            ['relayed-from', agent.public],
          ],
        );
        final covered = update(1, _agent);
        final other = update(3, missing);
        await chat.open(
          [
            for (final agent in directory)
              chat.relay.sign(
                kind: 10100,
                author: agent,
                tags: const [],
                content: '{}',
              ),
            for (final agent in [...directory, missing])
              chat.relay.sign(
                kind: 0,
                author: agent,
                tags: [agentAuthTag(_author, agent.public)],
                content: '{"name":"Guide"}',
              ),
            covered,
            chat.post(2, title: false),
            other,
          ],
          groupChannel: failure == 'none',
          additionalMember: failure == 'none' ? member.public : null,
          retry: (count, _) =>
              retries && count == 0 ? const Duration(seconds: 1) : null,
        );
        if (!holdingDirectory) {
          chat.scope.read(userCacheProvider.notifier).preloadForDisplay([
            member.public.toUpperCase(),
          ]);
        }
        int requests(nostr.Keys agent) => chat.relay.reqs
            .expand((req) => req.skip(2).cast<Map<String, dynamic>>())
            .where(
              (q) =>
                  (q['kinds'] as List?)?.contains(0) == true &&
                  (q['authors'] as List?)?.contains(agent.public) == true,
            )
            .length;
        await tester.pump(const Duration(milliseconds: 200));
        await tester.pumpAndSettle();
        expect(chat.scope.read(agentOwnersProvider).isLoading, isTrue);
        expect(find.text('Trail 1'), findsOneWidget);
        expect(find.text('Trail 3'), findsOneWidget);
        expect(requests(_agent), holdingDirectory ? 0 : 1);
        if (!holdingDirectory) expect(requests(member), 1);
        expect(requests(missing), 0);

        pending.complete();
        await tester.pump();
        if (retries) {
          await tester.pump(const Duration(milliseconds: 300));
          await tester.pumpAndSettle();
          if (holdingDirectory) {
            expect(chat.scope.read(agentDirectoryProvider).retrying, isTrue);
            expect(requests(_agent), 0);
          } else {
            expect(chat.scope.read(agentOwnersProvider).retrying, isTrue);
            expect(requests(_agent), 1);
            expect(requests(member), 1);
          }
          await tester.pump(const Duration(seconds: 1));
        }
        // Drain foreground and background profile batches.
        for (var i = 0; i < 5 && requests(missing) == 0; i++) {
          await tester.pump(const Duration(milliseconds: 50));
        }
        await tester.pumpAndSettle(const Duration(milliseconds: 10));
        // Only a final failure needs a direct replacement request.
        final expectedRequests = switch (failure) {
          'owners' || 'retry' => 2,
          'exhausted' => 3,
          _ => 1,
        };
        expect(requests(_agent), expectedRequests);
        expect(requests(missing), 1);
        if (!holdingDirectory) {
          expect(requests(member), expectedRequests);
          expect(
            chat.scope.read(userCacheProvider)[member.public]?.name,
            'Guide',
          );
        }
        expect(_mark(covered), findsOneWidget);
        expect(_mark(other), findsOneWidget);
        await chat.close();
      },
    );
  }

  testWidgets(
    'directory evidence folds a relay without fetching it or agents with replies',
    (tester) async {
      final chat = _Chat(tester);
      final other = nostr.Keys('c' * 64);
      NostrEvent update(int n, nostr.Keys agent) => chat.post(
        n,
        title: false,
        extra: [
          ['relayed-from', agent.public],
        ],
      );
      final eligible = update(1, _agent);
      final replied = update(2, other);
      await chat.open([
        chat.relay.sign(
          kind: 10100,
          author: _agent,
          tags: const [],
          content: '{"name":"Fern"}',
        ),
        chat.relay.sign(
          kind: 0,
          author: _agent,
          tags: [agentAuthTag(_author, _agent.public)],
          content: '{"name":"Fern"}',
        ),
        eligible,
        replied,
        chat.relay.sign(
          kind: EventKind.channelThreadSummary,
          createdAt: chat.now - 1,
          tags: [
            ['h', _id],
            ['e', replied.id],
          ],
          content: jsonEncode({
            'reply_count': 1,
            'descendant_count': 1,
            'last_reply_at': chat.now - 1,
            'participants': [_author.public],
          }),
        ),
      ], warmDirectory: true);
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pumpAndSettle();
      expect(find.text('1 reply'), findsOneWidget);
      final requested =
          [
                ...chat.relay.queries.expand((batch) => batch),
                ...chat.relay.reqs.expand(
                  (req) => req.skip(2).cast<Map<String, dynamic>>(),
                ),
              ]
              .where((q) => (q['kinds'] as List?)?.contains(0) == true)
              .expand((q) => q['authors'] as List? ?? const []);
      expect(requested, isNot(contains(other.public)));
      expect(requested, isNot(contains(_agent.public)));
      expect(_mark(eligible), findsOneWidget);
      expect(_mark(replied), findsNothing);
      await chat.close();
    },
  );

  testWidgets('a saved relayed mention can reuse the learned relay signer', (
    tester,
  ) async {
    final chat = _Chat(tester);
    final history = chat.relay.holdQuery(
      matching: (q) => q['top_level'] == true,
    );
    final post = chat.post(
      1,
      title: false,
      extra: [
        ['relayed-from', _agent.public],
        ['p', chat.relay.pubkey],
      ],
    );
    var lookups = 0;
    await chat.open(
      [post],
      saved: [post],
      relayKey: () => ++lookups == 1 ? _author.public : chat.relay.pubkey,
    );
    chat.scope
        .read(userCacheProvider.notifier)
        .cacheProfileEvent(
          chat.relay.sign(
            kind: 0,
            author: _agent,
            tags: [agentAuthTag(_author, _agent.public)],
            content: '{"name":"Fern"}',
          ),
        );
    await tester.pumpAndSettle();
    // The learned signer attributes this message to the p tag, so even
    // a verified agent profile cannot turn the saved post into a mark.
    expect(find.byKey(ValueKey('message-row-${post.id}')), findsOneWidget);
    expect(_mark(post), findsNothing);
    expect(lookups, 1);
    history.complete();
    await tester.pumpAndSettle();
    // Loaded history checks the rotated key and can now fold the post.
    expect(lookups, 2);
    expect(_mark(post), findsOneWidget);
    await chat.close();
  });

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

  testWidgets(
    'a group survives deletion and keeps manual unread until read or catch-up',
    (tester) async {
      final chat = _Chat(tester);
      final run = List.generate(5, (i) => chat.post(i + 1));
      await chat.open([
        for (var i = -30; i < 0; i++) chat.post(i, title: false),
        ...run,
      ], through: run.last.createdAt);
      final chosen = run[2];
      bool marked() =>
          chat.scope.read(readStateProvider).isForcedUnread('msg:${chosen.id}');
      Future<void> markAndClose(
        NostrEvent first, {
        NostrEvent? behindSheet,
      }) async {
        await tester.longPress(_item(chosen));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Mark unread'));
        await tester.pumpAndSettle();
        if (behindSheet != null) {
          chat.relay.deliver(behindSheet);
          await tester.pump(const Duration(milliseconds: 100));
          await tester.pumpAndSettle();
          expect(_item(behindSheet), findsOneWidget);
          await tester.pump(const Duration(milliseconds: 350));
          final ordinary = chat.post(203, title: false);
          chat.relay.deliver(ordinary);
          await tester.pump(const Duration(milliseconds: 100));
          await tester.pumpAndSettle();
          expect(
            find.byKey(
              ValueKey('message-row-${ordinary.id}'),
              skipOffstage: false,
            ),
            findsOneWidget,
          );
        }
        await tester.tap(find.byTooltip('Close'));
        await tester.pumpAndSettle();
        await tester.pump(const Duration(milliseconds: 350));
        await tester.pump();
        expect(marked(), isTrue);
        expect(tester.getSemantics(_mark(first)).label, contains('1 new'));
      }

      await tester.tap(_mark(run.first));
      await tester.pumpAndSettle();
      expect(find.text('5 minimized messages'), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 350));
      await markAndClose(run.first);
      await tester.tap(_mark(run.first));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 350));
      expect(marked(), isFalse);
      await chat.deleteMember(run.first, 1);
      expect(find.text('4 minimized messages'), findsOneWidget);
      expect(_item(run.first), findsNothing);
      for (final event in run.skip(1)) {
        expect(_item(event).hitTestable(), findsOneWidget);
      }
      await markAndClose(run[1]);
      await chat.deleteMember(run.last, 2);
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pump();
      expect(
        tester.getSemantics(_mark(run[1])).label,
        contains('3 minimized messages'),
      );
      expect(marked(), isTrue);
      final list = find.byKey(const ValueKey('channel-message-list'));
      await tester.drag(list, const Offset(0, 700));
      await tester.pumpAndSettle();
      expect(_mark(run[1]).hitTestable(), findsNothing);
      await tester.drag(list, const Offset(0, -1200));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 350));
      expect(marked(), isFalse);

      await tester.tap(_mark(run[1]));
      await tester.pumpAndSettle();
      await markAndClose(run[1], behindSheet: chat.post(202));
      final arrival = chat.post(204);
      chat.relay.deliver(arrival);
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 350));
      expect(chat.read(_id), arrival.createdAt);
      expect(marked(), isFalse);
      await chat.close();
    },
  );

  testWidgets(
    'a short sheet keeps its gallery and shrinks again after overflow',
    (tester) async {
      final chat = _Chat(tester);
      const first = 'https://example.org/first.png';
      const second = 'https://example.org/second.png';
      final relay = ['relayed-from', _agent.public];
      final start = chat.post(1, title: false, extra: [relay]);
      final gallery = chat.post(
        2,
        title: false,
        text: 'Gallery\n![First]($first)\n![Second]($second)',
        extra: [
          relay,
          ['imeta', 'url $first', 'm image/png'],
          ['imeta', 'url $second', 'm image/png'],
        ],
      );
      final guide = chat.post(
        3,
        title: false,
        text: 'Long\n\n${List.filled(30, 'line').join('\n\n')}',
        extra: [relay],
      );
      await chat.open([
        chat.relay.sign(
          kind: 10100,
          author: _agent,
          tags: const [],
          content: '{}',
        ),
        chat.relay.sign(
          kind: 0,
          author: _agent,
          tags: [agentAuthTag(_author, _agent.public)],
          content: '{"name":"Fern"}',
        ),
        start,
        gallery,
        guide,
      ], warmDirectory: true);
      await tester.tap(_mark(start));
      await tester.pumpAndSettle();
      final sheet = find.byKey(_sheet);
      final compact = tester.getSize(sheet).height;
      Future<void> toggle(NostrEvent e) async {
        await tester.tap(
          find.descendant(of: _item(e), matching: find.byType(InkWell)).first,
        );
        await tester.pumpAndSettle();
      }

      await toggle(gallery);
      final carousel = find.byKey(const ValueKey('message-media-carousel'));
      final mounted = tester.element(carousel);
      final secondPhoto = find.byKey(
        const ValueKey('message-media-carousel-page:$second'),
      );
      final initial = tester.getTopLeft(secondPhoto).dx;
      await tester.fling(carousel, const Offset(-200, 0), 1500);
      await tester.pumpAndSettle();
      final selected = tester.getTopLeft(secondPhoto).dx;
      expect(selected, lessThan(initial));
      void stillSelected() {
        expect(tester.getTopLeft(secondPhoto).dx, closeTo(selected, 1));
        expect(tester.element(carousel), same(mounted));
      }

      await toggle(guide);
      expect(tester.getSize(sheet).height, greaterThan(compact));
      await tester.drag(sheet, const Offset(0, -60));
      await tester.pumpAndSettle();
      stillSelected();
      final arrival = chat.post(205);
      chat.relay.deliver(arrival);
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pumpAndSettle();
      expect(find.text('4 minimized messages'), findsOneWidget);
      stillSelected();
      await chat.deleteMember(arrival, 206);
      await toggle(guide);
      await toggle(gallery);
      expect(tester.getSize(sheet).height, closeTo(compact, 1));
      expect(
        tester.getBottomLeft(sheet).dy - tester.getBottomLeft(_item(guide)).dy,
        closeTo(Grid.sm, 1),
      );
      await chat.close();
    },
  );

  testWidgets(
    'an expanded post stays in place when an earlier sheet item is deleted',
    (tester) async {
      final chat = _Chat(tester);
      final run = List.generate(
        40,
        (i) => chat.post(
          i + 1,
          title: false,
          extra: [
            ['relayed-from', _agent.public],
          ],
        ),
      );
      final target = run[20];
      await chat.open(
        [
          chat.relay.sign(
            kind: 10100,
            author: _agent,
            tags: const [],
            content: '{}',
          ),
          chat.relay.sign(
            kind: 0,
            author: _agent,
            tags: [agentAuthTag(_author, _agent.public)],
            content: '{"name":"Fern"}',
          ),
          ...run,
        ],
        warmDirectory: true,
        target: target.id,
      );
      await tester.pumpAndSettle();
      final item = _item(target);
      await tester.tap(item);
      await tester.pumpAndSettle();
      final body = find.descendant(
        of: item,
        matching: find.byType(MessageContent),
      );
      expect(body.hitTestable(), findsOneWidget);
      final top = tester.getTopLeft(item);
      await chat.deleteMember(run[2], 1);
      expect(find.text('39 minimized messages'), findsOneWidget);
      expect(tester.getTopLeft(item).dy, closeTo(top.dy, 1));
      expect(body.hitTestable(), findsOneWidget);
      // Scroll away from the original center and remove a row between
      // that center and the post now being read.
      await tester.drag(find.byKey(_sheet), const Offset(0, -520));
      await tester.pumpAndSettle();
      final next = _item(run[31]);
      await tester.tap(next);
      await tester.pumpAndSettle();
      final nextBody = find.descendant(
        of: next,
        matching: find.byType(MessageContent),
      );
      expect(nextBody.hitTestable(), findsOneWidget);
      final nextTop = tester.getTopLeft(next);
      await chat.deleteMember(run[25], 2);
      expect(find.text('38 minimized messages'), findsOneWidget);
      expect(tester.getTopLeft(next).dy, closeTo(nextTop.dy, 1));
      expect(nextBody.hitTestable(), findsOneWidget);
      await chat.close();
    },
  );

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

      final source = _Chat(tester);
      final time = source.now;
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
