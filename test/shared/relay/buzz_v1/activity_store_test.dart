import 'dart:async';
import 'dart:convert';
import 'dart:io' show SocketException;
import 'dart:math' as math;

import 'package:clock/clock.dart';

import 'package:buzz/shared/hosted/builderlab_account.dart';
import 'package:buzz/shared/hosted/hosted_relay_auth.dart'
    show HostedRequestExpired;
import 'package:buzz/shared/relay/buzz_v1/activity_api.dart';
import 'package:buzz/shared/relay/buzz_v1/activity_client.dart';
import 'package:buzz/shared/relay/buzz_v1/activity_flags.dart';
import 'package:buzz/shared/relay/buzz_v1/activity_intent_queue.dart'
    show ActivityWrite;
import 'package:buzz/shared/relay/buzz_v1/activity_store.dart';
import 'package:buzz/shared/relay/relay_http_query_client.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:nostr/nostr.dart' as nostr;

import 'fake_buzz_v1_relay.dart';
import 'memory_activity_storage.dart';

part 'activity_ordering_cases.dart';
part 'activity_backoff_cases.dart';
part 'activity_recovery_cases.dart';

// A BIP-340 test vector key, not anyone's account.
final _keys = nostr.Keys(
  'b7e151628aed2a6abf7158809cf4f3c762e7160f38b4da56a784d9045190cfef',
);
const _relayUrl = 'https://relay.example.org';

late FakeBuzzV1Relay relay;
late MemoryActivityStorage storage;
late MemoryActivityFlagStorage flags;

BuzzV1Client client() => BuzzV1Client(
  relayOrigin: Uri.parse(_relayUrl),
  nsec: _keys.nsec,
  pubkey: _keys.public,
  http: RelayHttpQueryClient(client: relay.client),
);

ActivityStore open({
  math.Random? random,
  List<ValueListenable<bool>> gates = const [],
  VoidCallback? onRefused,
  ActivityRead? read,
  ActivityWrite? write,
}) {
  final store = ActivityStore(
    read: read ?? client().activity,
    write: write ?? client().readState,
    storage: storage,
    flags: flags,
    gates: gates,
    onRefused: onRefused,
    random: random,
    awaitCarryover: false,
  );
  addTearDown(store.dispose);
  return store;
}

ReadIntent mark(int n) => ReadIntent.markThrough('general', hex('$n'));

/// The message ids each POST carried, in the order the relay got them.
List<List<String>> posts() => [
  for (final request in relay.requests)
    if (request.method == 'POST')
      [
        for (final intent in (jsonDecode(request.body) as Map)['intents'])
          (intent as Map)['message_id'] as String,
      ],
];

// Outcomes in the relay's tagged shape; a status the client doesn't know,
// such as 'unknown', reads as unknown.
http.Response answer(List<String> outcomes, {List<Object?> rows = const []}) =>
    http.Response(
      jsonEncode({
        'outcomes': [
          for (final status in outcomes) {'status': status},
        ],
        'rows': rows,
      }),
      200,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    storage = MemoryActivityStorage();
    flags = MemoryActivityFlagStorage();
    relay = FakeBuzzV1Relay(pubkey: _keys.public);
  });
  test(
    'a first start fills the list, a restart reads only what changed',
    () async {
      relay
        ..pageSize = 2
        ..put(channelRow('general', at: 30, unread: true))
        ..put(channelRow('random', at: 20))
        ..put(channelRow('dm1', at: 10, kind: 'dm', unread: true))
        ..put(threadRow(hex('a'), 'general', at: 5, unread: true));

      final first = open();
      // A load still pending never shows as an empty list.
      expect(first.state.status, ActivityStatus.loading);
      await first.loaded;
      expect(first.state.status, ActivityStatus.empty);
      await first.sync();

      expect(first.state.status, ActivityStatus.ready);
      expect(first.state.rows.keys, {
        'channel:general',
        'channel:random',
        'dm:dm1',
        'thread:${hex('a')}',
      });
      expect(first.state.totals!.channel, 1);
      expect(relay.requests.map((r) => r.url.query), [
        'limit=500',
        'limit=500&before=2',
      ]);
      expect(storage.saved!.marker, relay.marker);
      expect(storage.saved!.rows, hasLength(4));
      first.dispose();
      storage.closed = false;

      final markerAtClose = relay.marker;
      relay
        ..put(channelRow('random', at: 40, unread: true))
        ..remove('channel', 'general');
      final second = open();
      // The saved list loads off the UI isolate, then shows before any
      // request.
      expect(second.state.status, ActivityStatus.loading);
      await second.loaded;
      expect(second.state.status, ActivityStatus.ready);
      expect(second.state.rows, hasLength(4));
      relay.requests.clear();
      await second.sync();

      expect(relay.requests.single.url.queryParameters, {
        'since': markerAtClose,
      });
      expect(second.state.rows.keys, {'channel:random', 'dm:dm1'});
      expect(second.state.rows['channel:random']!.unread, isTrue);
      expect(second.state.totals!.channel, 1);
    },
  );

  test(
    'reset re-reads page one and drops rows the relay no longer lists',
    () async {
      relay.put(channelRow('general', at: 1));
      final store = open();
      await store.sync();
      final old = relay.marker;
      relay
        ..expired.add(old)
        ..remove('channel', 'general')
        ..put(channelRow('random', at: 2));
      relay.requests.clear();

      await store.sync();

      expect(relay.requests.map((r) => r.url.query), [
        'since=$old',
        'limit=500',
      ]);
      expect(store.state.rows.keys, {'channel:random'});
      expect(store.state.status, ActivityStatus.ready);
    },
  );

  for (final clear in [false, true]) {
    for (final resume in [false, true]) {
      test(
        'late reset after ${clear ? "clear" : "dispose"} stops before auth (resume: $resume)',
        () async {
          final started = Completer<void>();
          final response = Completer<ActivityPage>();
          var calls = 0;
          if (!resume) storage.saved = SavedActivity(rows: [], marker: '1.0');
          relay
            ..pageSize = 1
            ..put(channelRow('one', at: 1))
            ..put(channelRow('two', at: 2));
          late ActivityStore store;
          store = open(
            read: ({since, before}) {
              calls++;
              if (since == null) {
                if (before == null) store.pause();
                return client().activity(before: before);
              }
              if (!started.isCompleted) started.complete();
              return response.future;
            },
          );
          if (resume) {
            await store.sync();
            store.unpause();
          }
          final work = store.sync();
          await started.future;
          final prior = calls;
          if (clear) {
            store.clear();
          } else {
            store.dispose();
          }
          response.complete(
            const ActivityPage(rows: [], removed: [], reset: true),
          );
          await work;
          expect(calls, prior);
        },
      );
    }
  }

  test('page one needs both marker and totals before publication', () async {
    final store = open();
    for (final body in [
      '{"rows":[],"totals":{"channel":0,"dm":0,"solo":0,"thread":0,"mention":0}}',
      '{"rows":[],"marker":"2.0"}',
    ]) {
      relay.queued.add(http.Response(body, 200));
      await store.sync();
      expect(store.state.status, ActivityStatus.failed);
      expect(storage.saved, isNull);
    }
  });

  test(
    'a rejected saved marker refills once and keeps good rows until a complete page',
    () async {
      storage.saved = SavedActivity(
        rows: [parseActivityRow(channelRow('cached', at: 1))!],
        marker: '3.0',
      );
      final store = open();
      relay.queued.addAll([
        http.Response('{"error":{"code":"invalid_request"}}', 400),
        http.Response('{"rows":[],"marker":"2.0"}', 200),
      ]);
      await store.sync();
      expect(store.state.status, ActivityStatus.stale);
      expect(store.state.rows.keys, {'channel:cached'});
      expect(storage.saved!.marker, isEmpty);
      expect(relay.requests.map((r) => r.url.queryParameters['since']), [
        '3.0',
        null,
      ]);
      relay.put(channelRow('fresh', at: 2));
      await store.sync();
      expect(store.state.status, ActivityStatus.ready);
      expect(store.state.rows.keys, {'channel:fresh'});
      expect(storage.saved!.marker, relay.marker);
    },
  );

  test(
    'unusable marker on disk skips since and bounds recovery to one refill',
    () async {
      storage.saved = SavedActivity(rows: [], marker: '.');
      final store = open();
      await store.sync();
      expect(relay.requests.single.url.query, 'limit=500');
      for (final code in [400, 401, 403]) {
        relay.queued.add(http.Response('', code));
        await store.sync();
      }
      for (var i = 0; i < 2; i++) {
        relay.queued.add(
          http.Response('{"error":{"code":"invalid_request"}}', 400),
        );
        await store.sync();
      }
      expect(
        relay.requests.where((r) => r.url.query == 'limit=500'),
        hasLength(2),
      );
      expect(store.state.status, ActivityStatus.stale);
    },
  );

  test('a refusal or malformed page keeps the last good rows, stale, and '
      'waits for the next trigger', () {
    fakeAsync((async) {
      relay.put(channelRow('general', at: 1));
      var refused = 0;
      final store = open(onRefused: () => refused++);
      store.sync();
      async.flushMicrotasks();
      expect(store.state.status, ActivityStatus.ready);

      relay.queued.add(http.Response('{"rows":[{"kind":"channel"}]}', 200));
      store.sync();
      async.flushMicrotasks();
      expect(refused, 0);
      expect(store.state.status, ActivityStatus.stale);
      expect(store.state.rows.keys, {'channel:general'});

      // No timer reads again by itself, and nothing holds back the next
      // trigger: it reads at once.
      relay.requests.clear();
      async.elapse(const Duration(minutes: 10));
      expect(relay.requests, isEmpty);
      expect(store.retryAt, isNull);
      store.sync();
      async.flushMicrotasks();
      expect(relay.requests, hasLength(1));
      expect(store.state.status, ActivityStatus.ready);

      // A refusal (here a relay that turned /buzz/v1 off) is the same: the
      // very next trigger reads.
      relay.queued.add(http.Response('', 404));
      store.sync();
      async.flushMicrotasks();
      expect(refused, 1);
      expect(store.state.status, ActivityStatus.stale);
      expect(store.retryAt, isNull);
      store.sync();
      async.flushMicrotasks();
      expect(relay.requests, hasLength(3));
      expect(store.state.status, ActivityStatus.ready);

      // So is one that names a wait: access that came back reads at once.
      relay.queued.add(http.Response('', 403, headers: {'retry-after': '600'}));
      store.sync();
      async.flushMicrotasks();
      expect(refused, 1);
      expect(store.retryAt, isNull);
      async.elapse(const Duration(minutes: 20));
      expect(relay.requests, hasLength(4));
      store.sync();
      async.flushMicrotasks();
      expect(relay.requests, hasLength(5));
      expect(store.state.status, ActivityStatus.ready);
    });
  });

  test('a removed conversation takes its threads, held row or not, and a row '
      'the same page lists stays', () async {
    relay
      ..put(channelRow('general', at: 1))
      ..put(threadRow(hex('a'), 'general', at: 2))
      ..put(threadRow(hex('d'), 'gone', at: 3))
      ..put(channelRow('rejoined', at: 4))
      ..put(threadRow(hex('f'), 'rejoined', at: 5));
    final store = open();
    await store.sync();
    relay.queued.add(
      http.Response(
        jsonEncode({
          'rows': [
            channelRow('rejoined', at: 6),
            // A thread of a conversation this page also removes goes too;
            // one of a conversation it lists again stays.
            threadRow(hex('e'), 'gone', at: 7),
            threadRow(hex('9'), 'rejoined', at: 8),
          ],
          'removed': [
            // Its own row was never on this list, only a thread of it.
            {'kind': 'channel', 'id': 'gone'},
            {'kind': 'channel', 'id': 'rejoined'},
          ],
          'totals': null,
          'marker': '99.0',
        }),
        200,
      ),
    );

    await store.sync();

    expect(store.state.rows.keys, {
      'channel:general',
      'thread:${hex('a')}',
      'channel:rejoined',
      'thread:${hex('9')}',
    });
  });

  test('eviction delegates ranking and breaks timestamp ties by key', () async {
    String threadId(int i) => i.toRadixString(16).padLeft(64, '0');
    for (var i = 0; i < maxActivitySavedRows; i++) {
      relay.put(threadRow(threadId(i), 'c', at: i == 3000 ? 2999 : i));
    }
    final store = open();
    await store.sync();
    // Overflow across multiple deltas discards the oldest rows.
    final previous = debugRunBuzzV1Decode;
    addTearDown(() => debugRunBuzzV1Decode = previous);
    var rankings = 0;
    debugRunBuzzV1Decode = <T>(T Function() work) async {
      if (T == List<String>) {
        rankings++;
        return previous(work);
      }
      return previous(work);
    };
    for (var i = 0; i < 6; i++) {
      for (var j = 0; j < 500; j++) {
        relay.put(channelRow('new-$i-$j', at: maxActivitySavedRows + i));
      }
      await store.sync();
    }
    expect(rankings, 1);
    expect(store.state.rows, hasLength(maxActivitySavedRows));
    expect(store.state.rows, contains('channel:new-5-499'));
    // The 3,000 new rows split the tie at the eviction cutoff.
    expect(store.state.rows, contains('thread:${threadId(2999)}'));
    expect(store.state.rows, isNot(contains('thread:${threadId(3000)}')));
  });

  test('a since page that removes many conversations from a long list costs '
      'a pass over the rows, not one per conversation', () async {
    for (var i = 0; i < maxActivitySavedRows; i++) {
      relay.put(
        threadRow(i.toRadixString(16).padLeft(64, '0'), 'c${i % 100}', at: i),
      );
    }
    final store = open();
    await store.sync();
    expect(store.state.rows, hasLength(maxActivitySavedRows));
    relay.queued.add(
      http.Response(
        jsonEncode({
          'rows': [],
          'removed': [
            for (var i = 0; i < 5000; i++) {'kind': 'channel', 'id': 'x$i'},
            {'kind': 'channel', 'id': 'c0'},
          ],
          'marker': '99.0',
        }),
        200,
      ),
    );
    final clock = Stopwatch()..start();
    await store.sync();
    clock.stop();
    expect(store.state.rows, hasLength(maxActivitySavedRows - 100));
    // One per conversation was about 150 million row checks, seconds here.
    expect(clock.elapsed, lessThan(const Duration(milliseconds: 500)));
  });

  test(
    'a refused first read is distinguishable from an unloaded list',
    () async {
      relay.queued.add(http.Response('', 403));
      final store = open();
      await store.loaded;
      expect(store.state.status, ActivityStatus.empty);
      await store.sync();
      expect(store.state.status, ActivityStatus.failed);
      expect(store.retryAt, isNull);
      await store.sync();
      expect(store.state.status, ActivityStatus.ready);
    },
  );

  test('429 waits out Retry-After when it is longer than the backoff', () {
    fakeAsync((async) {
      relay
        ..put(channelRow('general', at: 1))
        ..queued.add(
          http.Response(
            '{"error":{"code":"rate_limited","request_id":"r1"}}',
            429,
            headers: {'retry-after': '30'},
          ),
        );
      final store = open();
      store.sync();
      async.flushMicrotasks();
      expect(store.state.status, ActivityStatus.failed);

      async.elapse(const Duration(seconds: 29));
      expect(relay.requests, hasLength(1));
      async.elapse(const Duration(seconds: 1));
      expect(relay.requests, hasLength(2));
      expect(store.state.status, ActivityStatus.ready);
    });
  });

  test('a 408 timeout retries by itself', () {
    fakeAsync((async) {
      relay
        ..put(channelRow('general', at: 1))
        ..queued.add(http.Response('', 408, headers: {'retry-after': '30'}));
      final store = open();
      store.sync();
      async.flushMicrotasks();
      expect(store.state.status, ActivityStatus.failed);

      async.elapse(const Duration(seconds: 30));
      expect(relay.requests, hasLength(2));
      expect(store.state.status, ActivityStatus.ready);
    });
  });

  test('backoff doubles per failure, with jitter, up to five minutes', () {
    fakeAsync((async) {
      final store = open(random: _TopRandom());
      final waits = <int>[];
      relay.queued.add(http.Response('', 503));
      store.sync();
      for (var i = 0; i < 11; i++) {
        async.flushMicrotasks();
        final wait = store.retryAt!.difference(clock.now());
        waits.add((wait.inMilliseconds / 1000).round());
        // Nothing goes early by itself.
        async.elapse(wait - const Duration(milliseconds: 1));
        expect(relay.requests, hasLength(i + 1));
        relay.queued.add(http.Response('', 503));
        async.elapse(const Duration(milliseconds: 1));
      }
      expect(waits, [1, 2, 4, 8, 16, 32, 64, 128, 256, 300, 300]);

      // A refusal ends the run of failures: the next one starts over.
      relay.queued.add(http.Response('', 403));
      async.elapse(store.retryAt!.difference(clock.now()));
      expect(store.retryAt, isNull);
      relay.queued.add(http.Response('', 503));
      store.sync();
      async.flushMicrotasks();
      expect(
        store.retryAt!.difference(clock.now()),
        const Duration(seconds: 1),
      );
    });
  });

  test('syncs asked before the read goes out share it; one asked while it '
      'runs gets one more', () async {
    relay.put(channelRow('general', at: 1));
    final gate = Completer<void>();
    final queries = <String>[];
    final store = ActivityStore(
      awaitCarryover: false,
      read: ({since, before}) async {
        queries.add(since == null ? 'page' : 'since');
        await gate.future;
        return client().activity(since: since, before: before);
      },
      write: client().readState,
      storage: storage,
      flags: flags,
    );
    addTearDown(store.dispose);
    final a = store.sync();
    final b = store.sync();
    await pumpEventQueue();
    expect(queries, ['page']);
    final c = store.sync();
    final d = store.sync();
    gate.complete();
    await Future.wait([a, b, c, d]);
    expect(queries, ['page', 'since']);

    // A listener that syncs on the first notification joins the read.
    final fresh = FakeBuzzV1Relay(pubkey: _keys.public)
      ..put(channelRow('general', at: 1));
    final freshClient = BuzzV1Client(
      relayOrigin: Uri.parse(_relayUrl),
      nsec: _keys.nsec,
      pubkey: _keys.public,
      http: RelayHttpQueryClient(client: fresh.client),
    );
    final cold = ActivityStore(
      awaitCarryover: false,
      read: freshClient.activity,
      write: freshClient.readState,
      storage: MemoryActivityStorage(),
      flags: flags,
    );
    addTearDown(cold.dispose);
    cold.addListener(() => unawaited(cold.sync()));
    await cold.sync();
    await pumpEventQueue();
    expect(fresh.requests.map((r) => r.url.query).first, 'limit=500');
    expect(
      fresh.requests.where((r) => r.url.query == 'limit=500'),
      hasLength(1),
    );
  });

  test(
    'a since read that finds nothing new leaves the state as it was',
    () async {
      relay.put(channelRow('general', at: 1));
      final store = open();
      await store.sync();
      final settled = store.state;
      var notified = 0;
      store.addListener(() => notified++);

      await store.sync();
      expect(notified, 0);
      expect(store.state, same(settled));

      relay.put(channelRow('random', at: 2));
      await store.sync();
      expect(notified, 1);
      expect(store.state.rows.keys, {'channel:general', 'channel:random'});
    },
  );

  test('a since read that repeats unchanged rows is not a change', () async {
    relay.repeatVersions = 100;
    relay.put(channelRow('general', at: 1));
    final store = open();
    await store.sync();
    final settled = store.state;
    final saves = storage.saves;
    var notified = 0;
    store.addListener(() => notified++);

    await store.sync();
    expect(relay.requests.last.url.query, startsWith('since='));
    expect(notified, 0);
    expect(store.state, same(settled));
    expect(storage.saves, saves);

    relay.put(channelRow('general', at: 2));
    await store.sync();
    expect(notified, 1);
    expect(store.state.rows['channel:general']!.at, 2);
  });
  test('a marker that moved with nothing new is saved once a run, then '
      'daily', () {
    fakeAsync((async) {
      String? savedMarker() => storage.saved?.marker;
      void queueEmpty(String marker) => relay.queued.add(
        http.Response(
          jsonEncode({'rows': [], 'removed': [], 'marker': marker}),
          200,
        ),
      );

      relay.put(channelRow('general', at: 1));
      final initial = open();
      initial.sync();
      async.flushMicrotasks();
      initial.dispose();
      storage.closed = false;

      // A restart: the first read of the run saves its marker.
      final store = open();
      queueEmpty('50.0');
      store.sync();
      async.flushMicrotasks();
      expect(savedMarker(), '50.0');

      queueEmpty('51.0');
      store.sync();
      async.flushMicrotasks();
      expect(savedMarker(), '50.0');

      async.elapse(const Duration(days: 1));
      queueEmpty('52.0');
      store.sync();
      async.flushMicrotasks();
      expect(savedMarker(), '52.0');
    });
  });

  test('a clock set back still saves a moved marker', () async {
    var now = DateTime.utc(2026, 12, 10);
    await withClock(Clock(() => now), () async {
      relay.put(channelRow('general', at: 1));
      final store = open();
      await store.sync();

      now = DateTime.utc(2026, 11, 1);
      relay.queued.add(
        http.Response(
          jsonEncode({'rows': [], 'removed': [], 'marker': '60.0'}),
          200,
        ),
      );
      await store.sync();

      expect(storage.saved!.marker, '60.0');
    });
  });

  test(
    'clear forgets the saved list, and a read in flight is dropped',
    () async {
      relay.put(channelRow('general', at: 1));
      late ActivityStore store;
      var clearOnRead = false;
      store = ActivityStore(
        awaitCarryover: false,
        read: ({since, before}) async {
          final page = await client().activity(since: since, before: before);
          if (clearOnRead) {
            clearOnRead = false;
            store.clear();
          }
          return page;
        },
        write: client().readState,
        storage: storage,
        flags: flags,
      );
      addTearDown(store.dispose);
      await store.sync();
      expect(storage.saved, isNotNull);

      clearOnRead = true;
      await store.sync();
      expect(store.state.rows, isEmpty);
      expect(store.state.status, ActivityStatus.empty);
      expect(storage.saved, isNull);

      // A page-one fill cleared midway stops paging.
      relay
        ..pageSize = 1
        ..put(channelRow('random', at: 2))
        ..put(channelRow('dm1', at: 3, kind: 'dm'))
        ..requests.clear();
      clearOnRead = true;
      await store.sync();
      expect(relay.requests, hasLength(1));
      expect(store.state.rows, isEmpty);
    },
  );

  test('a sync asked while the saved list loads, then cleared, reads '
      'nothing', () async {
    relay.put(channelRow('general', at: 1));
    final store = open();
    final reading = store.sync();
    store.clear();
    await reading;
    expect(relay.requests, isEmpty);
    expect(store.state.rows, isEmpty);
  });

  test('the one-time flags are kept apart from the list: an access change, a '
      'close and a lost list leave them', () async {
    storage = MemoryActivityStorage(SavedActivity(rows: [], marker: '1.0'));
    final older = open();
    await older.loaded;
    expect(
      [older.flagsKnown, older.mutesMoved, older.carried],
      [true, false, false],
    );

    relay.put(channelRow('general', at: 1));
    await older.sync();
    expect(await older.settleMutes(), isTrue);
    expect(flags.flags, const ActivityFlags(mutesMoved: true));
    expect(await older.settleCarryover(), isTrue);
    expect([older.mutesMoved, older.carried], [true, true]);
    expect(flags.flags, _allFlags);

    // As when the relay goes dark: cleared and closed in one turn.
    older
      ..clear()
      ..dispose();
    await pumpEventQueue();
    expect(storage.saved, isNull);
    expect(flags.flags, _allFlags);

    // The caches directory lost the list; the flags stay.
    storage = MemoryActivityStorage();
    final restarted = open();
    await restarted.loaded;
    expect(restarted.state.status, ActivityStatus.empty);
    expect([restarted.mutesMoved, restarted.carried], [true, true]);
  });

  test('the flags are known and saved before the saved list loads, whatever '
      'it holds', () async {
    flags = MemoryActivityFlagStorage(const ActivityFlags(mutesMoved: true));
    storage = _SlowLoadStorage(null);
    final store = open();
    expect([store.mutesMoved, store.carried], [true, false]);
    expect(await store.settleCarryover(), isTrue);
    expect(flags.flags, _allFlags);
    (storage as _SlowLoadStorage).release();
    await store.loaded;
    expect(storage.saves, 0);
    expect(flags.flags, _allFlags);
  });

  test('a flag that fails to save is not set, and the marks stay held until '
      'a save succeeds', () async {
    flags.failSaves = (value) => value.carried;
    relay.put(channelRow('general', at: 1));
    final store = open();
    await store.sync();
    expect(await store.settleMutes(), isTrue);
    expect(await store.settleCarryover(), isFalse);
    expect([store.mutesMoved, store.carried], [true, false]);
    expect(flags.flags, const ActivityFlags(mutesMoved: true));

    flags.failSaves = null;
    expect(await store.settleCarryover(), isTrue);
    expect(store.carried, isTrue);
    expect(flags.flags, _allFlags);
  });

  test('flags that can\'t be read are unknown, not a first start, and never '
      'saved over', () async {
    flags = MemoryActivityFlagStorage(null);
    final store = open();
    await store.loaded;
    expect(
      [store.flagsKnown, store.mutesMoved, store.carried],
      [false, false, false],
    );
    // Never written over: what is saved may say the carryover has run.
    expect(
      [await store.settleMutes(), await store.settleCarryover()],
      [false, false],
    );
    expect(flags.saves, 0);
    expect([store.mutesMoved, store.carried], [false, false]);
  });

  test('a trigger waits for network backoff and any wait the '
      'relay asked for', () {
    fakeAsync((async) {
      relay.put(channelRow('general', at: 1));
      final store = open();

      // A 5xx, then a dropped connection: a trigger shares the retry.
      relay.queued.add(http.Response('', 503));
      store.sync();
      async.flushMicrotasks();
      expect(store.retryAt, isNotNull);
      store.sync();
      async.elapse(store.retryAt!.difference(clock.now()));
      expect(relay.requests, hasLength(2));
      expect(store.state.status, ActivityStatus.ready);

      relay.thrown.add(const SocketException('connection reset'));
      store.sync();
      async.flushMicrotasks();
      expect(store.state.status, ActivityStatus.stale);
      expect(store.retryAt, isNotNull);
      store.sync();
      async.elapse(store.retryAt!.difference(clock.now()));
      expect(relay.requests, hasLength(4));
      expect(store.state.status, ActivityStatus.ready);
      // The read that got through ended the backoff: no timer reads again.
      async.elapse(const Duration(minutes: 10));
      expect(relay.requests, hasLength(4));

      // A 429 names a wait, and 503 with Retry-After does too.
      for (final status in [429, 503]) {
        final before = relay.requests.length;
        relay.queued.add(
          http.Response('', status, headers: {'retry-after': '30'}),
        );
        store.sync();
        async.flushMicrotasks();
        store.sync();
        async.flushMicrotasks();
        expect(relay.requests, hasLength(before + 1));
        async.elapse(const Duration(seconds: 29));
        expect(relay.requests, hasLength(before + 1));
        async.elapse(const Duration(seconds: 1));
        expect(relay.requests, hasLength(before + 2));
      }
    });
  });

  test('a list as long as the fill cap stops there, and an enormous '
      'Retry-After is clamped to an hour', () {
    fakeAsync((async) {
      relay.pageSize = 1;
      for (var i = 0; i < activityFillPages + 5; i++) {
        relay.put(channelRow('c$i', at: i));
      }
      final store = open();
      store.sync();
      async.flushMicrotasks();
      expect(relay.requests, hasLength(activityFillPages));
      expect(store.state.rows, hasLength(activityFillPages));
      expect(store.state.status, ActivityStatus.ready);

      relay.queued.add(
        http.Response('', 429, headers: {'retry-after': '86400'}),
      );
      store.sync();
      async.flushMicrotasks();
      expect(store.retryAt!.difference(clock.now()), const Duration(hours: 1));
    });
  });

  test(
    'a read that lands after dispose writes and schedules nothing',
    () async {
      for (final status in [200, 503]) {
        storage = MemoryActivityStorage();
        relay = FakeBuzzV1Relay(pubkey: _keys.public)
          ..put(channelRow('general', at: 1, unread: true))
          ..hold = Completer<void>();
        if (status != 200) relay.queued.add(http.Response('', status));
        final store = open();
        final reading = store.sync();
        await pumpEventQueue();
        expect(relay.requests, hasLength(1));

        store.dispose();
        relay.hold!.complete();
        await reading;

        expect(storage.saved, isNull, reason: '$status');
        expect(store.retryAt, isNull, reason: '$status');
        expect(store.state.rows, isEmpty, reason: '$status');
      }
    },
  );

  group('read-state marks', () {
    _orderingCases();
    _backoffCases();
  });
  _recoveryCases();
}

class _FailingStorage extends MemoryActivityStorage {
  @override
  Future<SavedActivity?> load() async => throw StateError('disk');
}

/// Open, except for the one read numbered [closedOnRead].
class _BlinkingGate extends ChangeNotifier implements ValueListenable<bool> {
  int reads = 0;
  int? closedOnRead;

  @override
  bool get value => ++reads != closedOnRead;
}

/// Jitter at its top, so each wait is the whole backoff.
class _TopRandom implements math.Random {
  @override
  double nextDouble() => 1 - 1e-9;

  @override
  bool nextBool() => true;

  @override
  int nextInt(int max) => max - 1;
}

/// A saved list whose saves fail on demand.
class _SaveFailingStorage extends MemoryActivityStorage {
  bool failSaves = false;

  @override
  void save(SavedActivity value, {ActivityChanges? changes}) {
    if (failSaves) throw StateError('disk full');
    super.save(value, changes: changes);
  }
}

/// A saved list whose load waits for [release], as a slow disk does.
class _SlowLoadStorage extends MemoryActivityStorage {
  _SlowLoadStorage(super.saved) : _held = saved;

  final SavedActivity? _held;
  final _gate = Completer<void>();

  void release() => _gate.complete();

  @override
  Future<SavedActivity?> load() async {
    await _gate.future;
    return closed ? null : _held;
  }
}

const _allFlags = ActivityFlags(mutesMoved: true, carried: true);
