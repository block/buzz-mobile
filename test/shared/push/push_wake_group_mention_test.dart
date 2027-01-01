import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:buzz/shared/push/android_push_wake.dart';
import 'package:buzz/shared/push/push_wake_eligibility.dart';
import 'package:buzz/shared/push/push_wake_resolver.dart';
import 'package:buzz/shared/push/push_wake_runner.dart';
import 'package:buzz/shared/push/shown_message_store.dart';
import 'package:buzz/shared/relay/nostr_models.dart';
import 'package:buzz/shared/utils/string_utils.dart';
import 'package:clock/clock.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:nostr/nostr.dart' as nostr;

import '../../helpers/mentions_filter_rules.dart';
import '../../helpers/push_wake_fixture.dart';

// Room for a busy runner; no scenario here depends on how fast it is.
const _timeouts = PushWakeTimeouts(
  request: Duration(seconds: 15),
  metadata: Duration(seconds: 10),
  total: Duration(seconds: 30),
);

/// A lease that opted into group push is woken for mentions of a group I'm
/// in. The wake finds them by reading mentions of me, and shows each as the
/// relay matched it: as if it tagged me with `p`.
void main() {
  late Directory directory;
  late PushWakeFixture fixture;

  setUp(() {
    directory = Directory.systemTemp.createTempSync('push-wake-group-');
    fixture = PushWakeFixture(directory);
  });
  tearDown(() => directory.deleteSync(recursive: true));

  List<List<Map<String, dynamic>>> mentionReads(FakePushRelay relay) => [
    for (final query in relay.queries)
      if (query.any((filter) => filter.containsKey('#t'))) query,
  ];

  test('the test relay refuses and records what no wake may send', () async {
    final relay = fixture.addCommunity();
    final pair = pushWakeMentionsFilter(relay.me.pubkey, 1);
    Future<int> post(Map<String, dynamic> changes) async =>
        (await fixture.client.post(
          Uri.parse('https://${relay.host}/query'),
          headers: {'Authorization': 'Nostr test'},
          body: jsonEncode([
            {...pair, ...changes},
          ]),
        )).statusCode;

    expect(await post({}), 200);
    expect(relay.refusals, isEmpty);
    for (final changes in <Map<String, dynamic>>[
      {'#t': 'buzz:mentions'},
      {
        '#t': ['buzz:mentions'],
      },
      {'kinds': <int>[]},
      {'since': -1},
      {'consistency': 'weak'},
    ]) {
      expect(await post(changes), 400, reason: '$changes');
      expect(relay.refusals, hasLength(1), reason: '$changes');
      relay.refusals.clear();
    }
  });

  test('a group mention alerts once, beside a mention by name', () async {
    final relay = fixture.addCommunity()..groupsOptIn = true;
    final room = relay.channel();
    final friend = relay.person('Friend');
    final mention = relay.message(room, friend, 'you', mention: relay.me);
    final group = relay.groupMention(room, friend, 'the team');
    // Not shown: my own group mention from another device, and a mention of
    // a group I'm not in.
    relay.groupMention(room, relay.me, 'from my laptop');
    relay.groupMention(room, friend, 'others', group: 'elsewhere');

    final result = await fixture.wake(timeouts: _timeouts);

    // The mention by name never waits for the group's, which the handler then
    // asks for apart.
    expect(result.incomplete, isFalse);
    expect(result.notifications.map((n) => n.eventId), [mention.id]);
    expect(result.groupsPending, isTrue);
    final groups = await fixture.wake(timeouts: _timeouts, groupsOnly: true);
    expect(groups.incomplete, isFalse);
    expect(groups.groupsPending, isFalse);
    final shown = groups.notifications.single;
    expect(shown.eventId, group.id);
    expect(shown.category, PushWakeCategory.mention);
    expect(shown.title, 'Friend');
    expect(shown.body, 'the team');
    expect(shown.conversationTitle, '#${room.name}');
    // One read, alone, and further back than the message fetch: over the hour
    // a wake can still be caused in, and 1,000 seconds more.
    expect(
      shownGroupMentionReorderWindow,
      pushWakeDeliveryWindow + const Duration(seconds: 1000),
    );
    final since =
        pushWakeClock.millisecondsSinceEpoch ~/ 1000 -
        shownGroupMentionReorderWindow.inSeconds;
    expect(mentionReads(relay), hasLength(2));
    expect(mentionReads(relay).first, [
      {
        'kinds': [9, 40002, 45001, 45003],
        '#t': ['buzz:mentions', 'buzz:mentions-groups'],
        '#p': [relay.me.pubkey],
        'since': since,
        'limit': pushWakeMessagePageSize,
        'consistency': 'strong',
      },
    ]);

    // The next wake reads again, shows nothing twice, and doesn't ask the
    // relay again about what it has shown.
    final asked = relay.eligibilityRequests.length;
    final again = await fixture.wake(timeouts: _timeouts);
    expect(again.notifications, isEmpty);
    expect(mentionReads(relay), hasLength(3));
    expect(relay.eligibilityRequests, hasLength(asked));
    // Nor does it leave an alert's wake with anything pending.
    final direct = relay.message(room, friend, 'you two', mention: relay.me);
    final next = await fixture.wake(timeouts: _timeouts);
    expect(next.notifications.map((n) => n.eventId), [direct.id]);
  });

  test('the mentions read reaches further back than ordinary messages do, and '
      'shows only group mentions from there, once', () async {
    final relay = fixture.addCommunity()..groupsOptIn = true;
    final room = relay.channel();
    final dm = relay.dmChannel();
    final friend = relay.person('Friend');
    // Shown first, so every window counts from it.
    final newest = relay.message(
      room,
      friend,
      'newest',
      mention: relay.me,
      age: Duration.zero,
    );
    final first = await fixture.wake(timeouts: _timeouts);
    expect(first.notifications.map((n) => n.eventId), [newest.id]);

    const past = Duration(seconds: 4590);
    final late = relay.groupMention(room, friend, 'late team', age: past);
    // As on main, history: mentions by name, also beside a group, and DMs,
    // also ones that mention a group. The mentions read returns three.
    relay.message(room, friend, 'late you', mention: relay.me, age: past);
    relay.message(
      room,
      friend,
      'late you and team',
      mention: relay.me,
      age: past,
      extraTags: [
        ['g', 'team'],
      ],
    );
    relay.message(dm, friend, 'late dm', age: past);
    relay.groupMention(dm, friend, 'late dm team', age: past);
    // Past both windows.
    relay.groupMention(
      room,
      friend,
      'old team',
      age: const Duration(seconds: 4610),
    );

    final result = await fixture.wake(timeouts: _timeouts);
    expect(result.notifications.map((n) => n.eventId), [late.id]);
    expect(relay.eligibilityRequests.last['event_ids'], [late.id]);
    // The record still knows it on every wake that can read it again.
    for (var i = 0; i < 2; i++) {
      final again = await fixture.wake(timeouts: _timeouts);
      expect(again.notifications, isEmpty);
    }
  });

  // Shown while nothing newer has been: neither a community with no record
  // nor one with only an old baseline may fetch ordinary messages from
  // further back afterwards.
  for (final (name, baseline, reach, age, oldAge) in [
    // From before the message fetch starts, and from inside it.
    ('no record, late', null, Duration.zero, 950, 1820),
    ('no record', null, Duration.zero, 890, 1200),
    (
      'an old baseline, late',
      const Duration(hours: 3),
      pushWakeDeliveryWindow,
      950,
      1820,
    ),
    (
      'an old baseline',
      const Duration(hours: 3),
      pushWakeDeliveryWindow,
      890,
      1200,
    ),
  ]) {
    test('a group mention does not bring back older ordinary messages: '
        '$name', () async {
      final relay = fixture.addCommunity()..groupsOptIn = true;
      final store = DirectoryShownMessageStore(
        Directory('${directory.path}/late'),
        now: () => pushWakeClock,
      );
      if (baseline != null) {
        await store.recordBaseline(
          relay.community.id,
          pushWakeClock.subtract(baseline),
        );
      }
      final before = await store.newestShown(relay.community.id);
      final room = relay.channel();
      final dm = relay.dmChannel();
      final friend = relay.person('Friend');
      final late = relay.groupMention(
        room,
        friend,
        'late team',
        age: reach + Duration(seconds: age),
      );
      final old = reach + Duration(seconds: oldAge);
      relay.message(room, friend, 'old you', mention: relay.me, age: old);
      relay.message(dm, friend, 'old dm', age: old);

      final result = await fixture.wake(store: store, timeouts: _timeouts);
      expect(result.notifications.map((n) => n.eventId), [late.id]);
      expect(await store.newestShown(relay.community.id), before);
      for (var i = 0; i < 2; i++) {
        final again = await fixture.wake(store: store, timeouts: _timeouts);
        expect(again.notifications, isEmpty);
      }
      expect(await store.newestShown(relay.community.id), before);
    });
  }

  test('a group mention never moves the message fetch past what a failed page '
      'left unread', () async {
    final relay = fixture.addCommunity()..groupsOptIn = true;
    final store = DirectoryShownMessageStore(
      Directory('${directory.path}/pages'),
      now: () => pushWakeClock,
    );
    await store.recordBaseline(
      relay.community.id,
      pushWakeClock.subtract(const Duration(hours: 3)),
    );
    final room = relay.channel();
    final dm = relay.dmChannel();
    final friend = relay.person('Friend');
    final direct = relay.message(
      dm,
      friend,
      'older dm',
      age: const Duration(minutes: 57),
    );
    // The message fetch asks for this one, so it is that fetch's to show,
    // though the mentions read returns it too.
    final beside = relay.groupMention(
      dm,
      friend,
      'dm for the team',
      age: const Duration(minutes: 12),
    );
    for (var i = 0; i < pushWakeMessagePageSize + 5; i++) {
      relay.message(dm, relay.me, 'mine $i', age: const Duration(minutes: 5));
    }
    final group = relay.groupMention(
      room,
      friend,
      'the team',
      age: Duration.zero,
    );

    relay.laterPagesFail = true;
    final before = await store.newestShown(relay.community.id);
    final cut = await fixture.wake(store: store, timeouts: _timeouts);
    expect(cut.failedCommunityIds, [relay.communityId]);
    expect(cut.notifications, isEmpty);
    expect(cut.groupsPending, isTrue);
    final groups = await fixture.wake(
      store: store,
      timeouts: _timeouts,
      groupsOnly: true,
    );
    expect(groups.incomplete, isFalse);
    expect(groups.notifications.map((n) => n.eventId), [group.id]);
    expect(await store.newestShown(relay.community.id), before);

    relay.laterPagesFail = false;
    final next = await fixture.wake(store: store, timeouts: _timeouts);
    expect(next.notifications.map((n) => n.eventId), [beside.id, direct.id]);
  });

  // Each leaves the group mention unfound or unproven, while the messages
  // beside it show and move the message fetch on.
  for (final (name, fail) in <(String, void Function(FakePushRelay, bool))>[
    (
      'mentions read',
      (relay, on) =>
          relay.mentionsResponse = on ? () => http.Response('', 503) : null,
    ),
    (
      'eligibility check',
      (relay, on) =>
          relay.eligibleResponse = on ? () => http.Response('', 503) : null,
    ),
  ]) {
    test('newer alerts never move the mentions read past a group mention a '
        'failed $name missed', () async {
      final relay = fixture.addCommunity()..groupsOptIn = true;
      final room = relay.channel();
      final friend = relay.person('Friend');
      await fixture.openStore().recordBaseline(
        relay.communityId,
        pushWakeClock.subtract(const Duration(hours: 3)),
      );
      final missed = relay.groupMention(
        room,
        friend,
        'the team',
        age: const Duration(minutes: 55),
      );
      fail(relay, true);
      for (final minutes in [30, 0]) {
        final you = relay.message(
          room,
          friend,
          'you, $minutes minutes ago',
          mention: relay.me,
          age: Duration(minutes: minutes),
        );
        final shown = await fixture.wake(timeouts: _timeouts);
        expect(shown.notifications.map((n) => n.eventId), contains(you.id));
        expect(
          shown.notifications.map((n) => n.eventId),
          isNot(contains(missed.id)),
        );
      }
      // Nor does a newer group mention.
      fail(relay, false);
      final newer = relay.groupMention(
        room,
        friend,
        'the team again',
        age: Duration.zero,
      );
      relay.queued = {newer.id};
      final next = await fixture.wake(timeouts: _timeouts);
      expect(next.notifications.map((n) => n.eventId), [newer.id]);
      relay.queued = null;
      final last = await fixture.wake(timeouts: _timeouts);
      expect(last.notifications.map((n) => n.eventId), [missed.id]);
      expect((await fixture.wake(timeouts: _timeouts)).notifications, isEmpty);
    });
  }

  test('a group mention in a muted conversation is not shown', () async {
    final relay = fixture.addCommunity()..groupsOptIn = true;
    final muted = relay.dmChannel();
    relay.mute(muted);
    final room = relay.channel();
    final friend = relay.person('Friend');
    relay.groupMention(muted, friend, 'muted team');
    final shown = relay.groupMention(room, friend, 'the team');

    final result = await fixture.wake(timeouts: _timeouts);

    expect(result.notifications.map((n) => n.eventId), [shown.id]);
  });

  test('a lease that did not opt in makes no mentions read', () async {
    final relay = fixture.addCommunity();
    final room = relay.channel();
    final friend = relay.person('Friend');
    final mention = relay.message(room, friend, 'you', mention: relay.me);
    relay.groupMention(room, friend, 'the team');

    final result = await fixture.wake(timeouts: _timeouts);

    expect(result.notifications.map((n) => n.eventId), [mention.id]);
    expect(mentionReads(relay), isEmpty);

    // Nor does one that opted into groups without preview eligibility.
    relay
      ..groupsOptIn = true
      ..groupsEligibility = false;
    await fixture.wake(timeouts: _timeouts);
    expect(mentionReads(relay), isEmpty);
  });

  test('a mentions read that fails leaves the wake as it was', () async {
    final relay = fixture.addCommunity()..groupsOptIn = true;
    final room = relay.channel();
    final friend = relay.person('Friend');
    final failures = <String, http.Response Function()>{
      'refused': () => http.Response('bad filter', 400),
      'group mentions off': () =>
          http.Response(jsonEncode({'error': groupMentionsOff}), 400),
      'busy': () => http.Response('busy', 503),
      'unreachable': () => throw const SocketException('connection refused'),
      'malformed': () => http.Response(
        '[{',
        200,
        headers: {'content-type': 'application/json'},
      ),
    };
    for (final MapEntry(:key, :value) in failures.entries) {
      final mention = relay.message(room, friend, key, mention: relay.me);
      final group = relay.groupMention(room, friend, 'team $key');
      relay.mentionsResponse = value;

      final result = await fixture.wake(timeouts: _timeouts);

      expect(result.notifications.map((n) => n.eventId), [
        mention.id,
      ], reason: key);
      expect(result.incomplete, isFalse, reason: key);
      expect(result.relayBusy, isFalse, reason: key);
      expect(result.unreported, isFalse, reason: key);

      // Nothing was claimed for it, so the next wake shows it.
      relay.mentionsResponse = null;
      final next = await fixture.wake(timeouts: _timeouts);
      expect(next.notifications.map((n) => n.eventId), [group.id], reason: key);
    }
  });

  // Neither step of finding a group mention may cost the other messages
  // anything, however long it takes.
  for (final (name, hang)
      in <(String, Completer<void> Function(FakePushRelay))>[
        ('mentions read', (relay) => relay.mentionsHold = Completer<void>()),
        (
          'eligibility check',
          (relay) => relay.eligibleHold = Completer<void>(),
        ),
      ]) {
    test('a $name that hangs never holds up the other messages', () {
      fakeAsync((async) {
        final store = _MemoryShownStore();
        final relay = fixture.addCommunity()..groupsOptIn = true;
        final room = relay.channel();
        final friend = relay.person('Friend');
        final mention = relay.message(room, friend, 'you', mention: relay.me);
        final group = relay.groupMention(room, friend, 'the team');
        final held = hang(relay);
        PushWakeResult? result;
        void wake({Duration? untilGeneric}) {
          result = null;
          fixture
              .wake(
                store: store,
                timeouts: PushWakeTimeouts(untilGeneric: untilGeneric),
                // The wake's budget follows fake time.
                stopwatch: clock.stopwatch,
              )
              .then((r) => result = r);
          // Everything but the hung step answers at once.
          async.elapse(Duration.zero);
        }

        wake();
        expect(result, isNotNull, reason: 'answered with no wait at all');
        expect(result!.notifications.map((n) => n.eventId), [mention.id]);
        expect(result!.notifications.single.title, 'Friend');
        expect(result!.incomplete, isFalse);
        expect(result!.groupsPending, isTrue);

        // With nothing else to show it waits, but not for long.
        wake();
        expect(result, isNull);
        async.elapse(pushWakeGroupWait);
        expect(result!.notifications, isEmpty);
        expect(result!.incomplete, isFalse);
        expect(result!.groupsPending, isTrue);

        // Nor until the generic notification, which would sound for nothing.
        wake(untilGeneric: const Duration(seconds: 1));
        async.elapse(const Duration(seconds: 1) - pushWakeAnswerMargin);
        expect(result!.incomplete, isFalse);
        expect(result!.groupsPending, isTrue);

        // Nothing was claimed for it, so a later wake shows it.
        held.complete();
        async.elapse(Duration.zero);
        wake();
        expect(result!.notifications.map((n) => n.eventId), [group.id]);
      });
    });
  }

  test(
    'a group mention shows though another community cannot be read',
    () async {
      final down = fixture.addCommunity()..groupsOptIn = true;
      final up = fixture.addCommunity()..groupsOptIn = true;
      final group = up.groupMention(up.channel(), up.person('Friend'), 'team');
      down.unreachable = true;

      final result = await fixture.wake(timeouts: _timeouts);
      expect(result.notifications, isEmpty);
      expect(result.failedCommunityIds, [down.communityId]);
      expect(result.groupsPending, isTrue);

      // An ordinary message is left for its own wake.
      final direct = up.message(up.dmChannel(), up.person('Other'), 'hi');
      final groups = await fixture.wake(timeouts: _timeouts, groupsOnly: true);
      expect(groups.notifications.map((n) => n.eventId), [group.id]);
      expect(groups.relayBusy, isFalse);
      final next = await fixture.wake(timeouts: _timeouts);
      expect(next.notifications.map((n) => n.eventId), [direct.id]);
    },
  );

  test('the lookup for group mentions asks only communities that opted in, so '
      'a slow relay without them never holds one up', () {
    fakeAsync((async) {
      final store = _MemoryShownStore();
      final slow = fixture.addCommunity();
      final relay = fixture.addCommunity()..groupsOptIn = true;
      final group = relay.groupMention(
        relay.channel(),
        relay.person('Friend'),
        'the team',
      );
      slow.channel();
      slow.hold = Completer<void>();
      PushWakeResult? result;
      fixture
          .wake(store: store, stopwatch: clock.stopwatch, groupsOnly: true)
          .then((r) => result = r);
      async.elapse(Duration.zero);

      expect(result!.notifications.map((n) => n.eventId), [group.id]);
      expect(result!.incomplete, isFalse);
      expect(slow.queries, isEmpty);
    });
  });

  for (final (name, fail) in <(String, void Function(FakePushRelay))>[
    (
      'mentions read',
      (relay) => relay.mentionsResponse = () => http.Response('busy', 503),
    ),
    (
      'eligibility check',
      (relay) => relay.eligibleResponse = () => http.Response('busy', 503),
    ),
  ]) {
    test('a wake that names nothing says when its $name failed', () async {
      final relay = fixture.addCommunity()..groupsOptIn = true;
      final room = relay.channel();
      final friend = relay.person('Friend');
      final group = relay.groupMention(room, friend, 'the team');
      fail(relay);

      // Nobody knows what woke the phone, in either lookup.
      for (final groupsOnly in [false, true]) {
        final result = await fixture.wake(
          timeouts: _timeouts,
          groupsOnly: groupsOnly,
        );
        expect(result.notifications, isEmpty);
        expect(result.incomplete, isTrue, reason: 'groupsOnly $groupsOnly');
        expect(result.groupsPending, isFalse);
      }

      // Unlike an answer with no mention in it.
      relay
        ..mentionsResponse = null
        ..eligibleResponse = null
        ..queued = {};
      for (final groupsOnly in [false, true]) {
        final result = await fixture.wake(
          timeouts: _timeouts,
          groupsOnly: groupsOnly,
        );
        expect(result.notifications, isEmpty);
        expect(result.incomplete, isFalse, reason: 'groupsOnly $groupsOnly');
      }

      relay.queued = null;
      final next = await fixture.wake(timeouts: _timeouts);
      expect(next.notifications.map((n) => n.eventId), [group.id]);
    });
  }

  test('a group mention shows though the message fetch fails', () async {
    final relay = fixture.addCommunity()..groupsOptIn = true;
    final room = relay.channel();
    final friend = relay.person('Friend');
    final direct = relay.message(room, friend, 'you', mention: relay.me);
    final group = relay.groupMention(room, friend, 'the team');
    relay.hostileResponse = () => http.Response('busy', 503);

    // The failed fetch is reported, as on main, and doesn't cost the group's.
    final result = await fixture.wake(timeouts: _timeouts);
    expect(result.notifications, isEmpty);
    expect(result.failedCommunityIds, [relay.communityId]);
    expect(result.groupsPending, isTrue);
    final groups = await fixture.wake(timeouts: _timeouts, groupsOnly: true);
    // The read returned the mention by name too, which is the fetch's to find.
    expect(groups.notifications.map((n) => n.eventId), [group.id]);
    expect(groups.incomplete, isFalse);

    relay.hostileResponse = null;
    final next = await fixture.wake(timeouts: _timeouts);
    expect(next.notifications.map((n) => n.eventId), [direct.id]);
  });

  test('the lookup for group mentions fetches no other messages', () async {
    final relay = fixture.addCommunity()..groupsOptIn = true;
    relay.groupMention(relay.channel(), relay.person('Friend'), 'the team');
    await fixture.wake(timeouts: _timeouts, groupsOnly: true);
    expect(
      relay.queries.where((q) => q.any((f) => f.containsKey('since'))),
      mentionReads(relay),
    );
  });

  // The relay counts the group's members, so this causes no wake of its own.
  test('a direct mention that also tags a large group shows on a later '
      'wake', () async {
    final relay = fixture.addCommunity()..groupsOptIn = true;
    final room = relay.channel();
    final friend = relay.person('Friend');
    final mixed = relay.message(
      room,
      friend,
      'you and everyone',
      mention: relay.me,
      extraTags: [
        ['g', 'everyone'],
      ],
    );
    final group = relay.groupMention(room, friend, 'the team');
    relay.queued = {group.id};

    final result = await fixture.wake(timeouts: _timeouts);
    expect(result.notifications.map((n) => n.eventId), [mixed.id]);
    final groups = await fixture.wake(timeouts: _timeouts, groupsOnly: true);
    expect(groups.notifications.map((n) => n.eventId), [group.id]);
  });

  test('a wake whose group mention could not be claimed says so', () async {
    final relay = fixture.addCommunity()..groupsOptIn = true;
    relay.groupMention(relay.channel(), relay.person('Friend'), 'the team');
    for (final groupsOnly in [false, true]) {
      final result = await fixture.wake(
        store: _FullShownStore(),
        timeouts: _timeouts,
        groupsOnly: groupsOnly,
      );
      expect(result.notifications, isEmpty);
      expect(result.incomplete, isTrue, reason: 'groupsOnly $groupsOnly');
      expect(pushWakeChannelPayload(result)['unshowable'], isTrue);
    }
  });

  test('a lookup that times out says so', () {
    fakeAsync((async) {
      final relay = fixture.addCommunity()..groupsOptIn = true;
      relay.groupMention(relay.channel(), relay.person('Friend'), 'the team');
      relay.mentionsHold = Completer<void>();
      PushWakeResult? result;
      fixture
          .wake(
            store: _MemoryShownStore(),
            timeouts: const PushWakeTimeouts(total: wakeGroupsBudget),
            stopwatch: clock.stopwatch,
            groupsOnly: true,
          )
          .then((r) => result = r);
      async.elapse(wakeGroupsBudget + const Duration(milliseconds: 250));

      expect(result!.notifications, isEmpty);
      expect(result!.incomplete, isTrue);
      expect(pushWakeChannelPayload(result!)['failure'], 'timeout');
    });
  });

  test('the handler is told a group mention is pending, and asks for it '
      'apart', () async {
    final relay = fixture.addCommunity()..groupsOptIn = true;
    final room = relay.channel();
    final friend = relay.person('Friend');
    relay.message(room, friend, 'you', mention: relay.me);
    relay.groupMention(room, friend, 'the team');
    final budgets = <Duration>[];
    final handler = PushWakeChannelHandler(
      PushWakeRunner((_) => fixture.wake(timeouts: _timeouts)),
      resolveGroups: (timeouts) {
        budgets.add(timeouts.total);
        return fixture.wake(timeouts: _timeouts, groupsOnly: true);
      },
    );
    List<Object?> bodies(Map<String, Object?> payload) => [
      for (final n in payload['notifications']! as List) (n as Map)['body'],
    ];

    final first = await handler.wake();
    expect(bodies(first), ['you']);
    expect(first['groupsPending'], isTrue);
    final groups = await handler.wakeGroups();
    expect(bodies(groups), ['the team']);
    expect(groups['groupsPending'], isNull);
    relay.mentionsResponse = () => http.Response('busy', 503);
    final failed = await handler.wakeGroups(
      remaining: const Duration(seconds: 1),
    );
    expect(failed['failure'], 'other');
    expect(budgets, [wakeGroupsBudget, const Duration(seconds: 1)]);
  });

  test("a wake's two answers share its limits", () async {
    final relay = fixture.addCommunity()..groupsOptIn = true;
    final friend = relay.person('Friend');
    final handler = PushWakeChannelHandler(
      PushWakeRunner((_) => fixture.wake(timeouts: _timeouts)),
      resolveGroups: (_) => fixture.wake(timeouts: _timeouts, groupsOnly: true),
    );
    List<String> rooms(Map<String, Object?> payload) => [
      for (final n in payload['notifications']! as List)
        (n as Map)['conversationId'] as String,
    ];
    final busy = relay.channel();
    relay.message(busy, friend, 'you', mention: relay.me);
    relay.message(busy, friend, 'you again', mention: relay.me);
    for (var i = 0; i < pushWakeMaxPerConversation; i++) {
      relay.groupMention(busy, friend, 'the team $i');
    }

    expect(rooms(await handler.wake()), hasLength(2));
    // One conversation gets 8 in all.
    final rest = rooms(await handler.wakeGroups());
    expect(rest, hasLength(pushWakeMaxPerConversation - 2));

    // And the wake gets 20.
    for (var i = 0; i < 15; i++) {
      relay.message(relay.channel(), friend, 'you $i', mention: relay.me);
      relay.groupMention(relay.channel(), friend, 'the team $i');
    }
    expect(rooms(await handler.wake()), hasLength(15));
    expect(
      rooms(await handler.wakeGroups()),
      hasLength(pushWakeMaxNotifications - 15),
    );

    // The next wake has limits of its own.
    for (var i = 0; i < pushWakeMaxNotifications; i++) {
      relay.groupMention(relay.channel(), friend, 'again $i');
    }
    expect(rooms(await handler.wake()), hasLength(pushWakeMaxNotifications));
  });

  test('only the mentions the relay woke this phone for are shown', () async {
    final relay = fixture.addCommunity()..groupsOptIn = true;
    final room = relay.channel();
    final friend = relay.person('Friend');
    final queued = relay.groupMention(room, friend, 'queued');
    // Named by `p` beside a group, the union passes the hellthread limit:
    // the relay queued no wake, whatever the phone counts.
    relay.message(
      room,
      friend,
      'everyone',
      extraMentions: List.generate(19, (_) => nostr.Keys.generate().public),
      extraTags: [
        ['g', 'team'],
      ],
    );
    final unqueued = relay.groupMention(room, friend, 'not queued');
    relay.queued = {queued.id};

    final result = await fixture.wake(timeouts: _timeouts);

    expect(result.notifications.map((n) => n.eventId), [queued.id]);
    // Every group candidate went to eligibility under the lease's address.
    final asked = relay.eligibilityRequests.single;
    expect(asked['installation_id'], FakePushRelay.eligibilityInstallation);
    expect(asked['event_ids'], hasLength(3));
    // The others stay unclaimed, so a later wake can still show them once
    // the relay has queued them.
    relay.queued = {queued.id, unqueued.id};
    final next = await fixture.wake(timeouts: _timeouts);
    expect(next.notifications.map((n) => n.eventId), [unqueued.id]);
  });

  test('ordinary alerts on an opted-in lease are exactly as on main', () async {
    final relay = fixture.addCommunity()..groupsOptIn = true;
    final room = relay.channel();
    final dm = relay.dmChannel();
    final friend = relay.person('Friend');
    final mention = relay.message(room, friend, 'you', mention: relay.me);
    final direct = relay.message(dm, friend, 'hi');
    // 20 named besides me: over the hellthread limit, which still counts
    // for a message the subscriptions fetched.
    relay.message(
      room,
      friend,
      'crowded',
      mention: relay.me,
      extraMentions: List.generate(20, (_) => nostr.Keys.generate().public),
    );
    // The relay would refuse them all, but ordinary alerts never ask it.
    relay.queued = {};

    final result = await fixture.wake(timeouts: _timeouts);

    expect(result.notifications.map((n) => n.eventId).toSet(), {
      mention.id,
      direct.id,
    });
    expect(relay.eligibilityRequests, isEmpty);
  });

  test('a failed eligibility check drops only the group mentions', () async {
    final relay = fixture.addCommunity()..groupsOptIn = true;
    final room = relay.channel();
    final friend = relay.person('Friend');
    final mention = relay.message(room, friend, 'you', mention: relay.me);
    final group = relay.groupMention(room, friend, 'the team');
    final failures = <String, http.Response Function()>{
      'busy': () => http.Response('busy', 503),
      'malformed': () => http.Response(
        '{"eligible_event_ids":"no"}',
        200,
        headers: {'content-type': 'application/json'},
      ),
    };
    for (final MapEntry(:key, :value) in failures.entries) {
      relay.eligibleResponse = value;
      final result = await fixture.wake(timeouts: _timeouts);
      expect(
        result.notifications.map((n) => n.eventId),
        key == 'busy' ? [mention.id] : isEmpty,
        reason: key,
      );
      // Only an answer that names nothing says so.
      expect(
        result.failedCommunityIds,
        key == 'busy' ? isEmpty : [relay.communityId],
        reason: key,
      );
    }
    // Nothing was claimed for it, so the next wake shows it.
    relay.eligibleResponse = null;
    final next = await fixture.wake(timeouts: _timeouts);
    expect(next.notifications.map((n) => n.eventId), [group.id]);
  });

  test('a wake that joins a run in progress still gets the read', () async {
    final relay = fixture.addCommunity()..groupsOptIn = true;
    final room = relay.channel();
    final friend = relay.person('Friend');
    final first = relay.message(room, friend, 'first', mention: relay.me);
    final runner = PushWakeRunner(
      (timeouts) => fixture.wake(timeouts: timeouts),
      budget: _timeouts.total,
    );
    final fetch = relay.hold = Completer<void>();

    final run = runner.wake();
    // The first pass has had its mentions answer, and its message fetch is
    // still out when the next wake arrives with a group mention.
    while (mentionReads(relay).isEmpty) {
      await Future<void>.delayed(Duration.zero);
    }
    final group = relay.groupMention(room, friend, 'the team');
    final joined = runner.wake();
    relay.hold = null;
    fetch.complete();

    final result = await run;
    expect(await joined, same(result));
    // The run has the first message to report, so it leaves the group's.
    expect(result.notifications.map((n) => n.eventId), [first.id]);
    expect(result.groupsPending, isTrue);
    expect(mentionReads(relay), hasLength(2));
    final rest = await fixture.wake(timeouts: _timeouts, groupsOnly: true);
    expect(rest.notifications.map((n) => n.eventId), [group.id]);
  });

  for (final groupsFirst in [false, true]) {
    test('group mentions never take the place of another message in a joined '
        'run, ${groupsFirst ? 'found before' : 'found after'} it', () async {
      final relay = fixture.addCommunity()..groupsOptIn = true;
      final room = relay.channel();
      final friend = relay.person('Friend');
      late final NostrEvent mention;
      void name() => mention = relay.message(
        room,
        friend,
        'you',
        mention: relay.me,
        age: const Duration(minutes: 1),
      );
      void crowd() {
        for (var i = 0; i < pushWakeMaxPerConversation; i++) {
          relay.groupMention(room, friend, 'the team $i');
        }
      }

      groupsFirst ? crowd() : name();
      late final PushWakeRunner runner;
      var passes = 0;
      runner = PushWakeRunner((timeouts) async {
        final result = await fixture.wake(timeouts: timeouts);
        if (++passes == 1) {
          groupsFirst ? name() : crowd();
          unawaited(runner.wake());
        }
        return result;
      }, budget: _timeouts.total);

      final result = await runner.wake();

      expect(passes, 2);
      expect(result.notifications.map((n) => n.eventId), contains(mention.id));
      expect(
        result.notifications,
        hasLength(groupsFirst ? pushWakeMaxPerConversation : 1),
      );
      // The second pass may answer before its group read does, so it may ask
      // for another look, which must not show anything twice.
      if (!groupsFirst) expect(result.groupsPending, isTrue);
      final rest = await fixture.wake(timeouts: _timeouts, groupsOnly: true);
      expect(
        rest.notifications,
        hasLength(groupsFirst ? 0 : pushWakeMaxPerConversation),
      );
    });
  }

  // Found while there is still time to name it, and once there is none.
  for (final (:readAt, :shown) in [
    (readAt: 600, shown: true),
    (readAt: 700, shown: false),
  ]) {
    test('slow names never hold a group mention into the generic '
        'notification: read at $readAt ms', () {
      fakeAsync((async) {
        final relay = fixture.addCommunity()
          ..groupsOptIn = true
          ..slowProfiles = true;
        final friend = relay.person('Friend');
        final group = relay.groupMention(relay.channel(), friend, 'the team');
        final read = relay.hold = Completer<void>();
        PushWakeResult? result;
        unawaited(
          fixture
              .wake(
                store: _MemoryShownStore(),
                timeouts: const PushWakeTimeouts(
                  untilGeneric: Duration(seconds: 1),
                ),
                stopwatch: clock.stopwatch,
              )
              .then((r) => result = r),
        );
        async.elapse(Duration(milliseconds: readAt));
        read.complete();
        async.elapse(Duration(milliseconds: 900 - readAt));

        expect(result!.incomplete, isFalse);
        expect([
          for (final n in result!.notifications) (n.eventId, n.title),
        ], shown ? [(group.id, shortPubkey(friend.pubkey))] : isEmpty);
        expect(result!.groupsPending, !shown);
      });
    });
  }

  test('a wake that joins ends the wait for a group mention', () {
    fakeAsync((async) {
      final store = _MemoryShownStore();
      final relay = fixture.addCommunity()..groupsOptIn = true;
      final room = relay.channel();
      final friend = relay.person('Friend');
      relay.groupMention(room, friend, 'the team');
      relay.mentionsHold = Completer<void>();
      final runner = PushWakeRunner(
        (timeouts) => fixture.wake(store: store, timeouts: timeouts),
      );
      PushWakeResult? result;
      unawaited(runner.wake().then((r) => result = r));
      async.elapse(Duration.zero);
      expect(result, isNull);

      final mention = relay.message(room, friend, 'you', mention: relay.me);
      unawaited(runner.wake());
      async.elapse(Duration.zero);

      expect(result!.notifications.map((n) => n.eventId), [mention.id]);
      expect(result!.groupsPending, isTrue);
    });
  });
}

/// Shown messages in memory, so a fake-time wake never waits on real files.
class _MemoryShownStore implements ShownMessageStore {
  final _shown = <String>{};

  @override
  Future<ShownRecordNewest?> newestShown(String community) async => null;

  @override
  Future<void> recordBaseline(
    String community,
    DateTime at, {
    bool restart = false,
  }) async {}

  @override
  Future<bool> wasShown(
    String community,
    String eventId,
    DateTime createdAt,
  ) async => _shown.contains('$community:$eventId');

  @override
  Future<bool> claim(
    String community,
    String eventId,
    DateTime createdAt, {
    Duration window = shownMessageReorderWindow,
    bool movesNewest = true,
  }) async => _shown.add('$community:$eventId');

  @override
  Future<void> recordShown(
    String community,
    String eventId,
    DateTime createdAt,
  ) async => _shown.add('$community:$eventId');
}

/// Storage that can't record anything, so no claim succeeds.
class _FullShownStore extends _MemoryShownStore {
  @override
  Future<bool> claim(
    String community,
    String eventId,
    DateTime createdAt, {
    Duration window = shownMessageReorderWindow,
    bool movesNewest = true,
  }) => throw const FileSystemException('No space left on device');
}
