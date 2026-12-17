part of 'activity_store_test.dart';

void _recoveryCases() {
  test('a transient failure part way through a fill resumes at the page '
      'that failed, keeping the pages already read', () {
    fakeAsync((async) {
      relay
        ..pageSize = 1
        ..put(channelRow('general', at: 3))
        ..put(channelRow('random', at: 2))
        ..put(channelRow('dm1', at: 1, kind: 'dm'));
      final store = open(random: _TopRandom());
      relay.failAfter(1, http.Response('', 503));
      store.sync();
      async.flushMicrotasks();
      expect(store.state.status, ActivityStatus.failed);
      expect(relay.requests.map((r) => r.url.query), [
        'limit=500',
        'limit=500&before=1',
      ]);

      async.elapse(store.retryAt!.difference(clock.now()));
      expect(relay.requests.map((r) => r.url.query).skip(2), [
        'limit=500&before=1',
        'limit=500&before=2',
        'since=4.0',
      ]);
      expect(store.state.status, ActivityStatus.ready);
      expect(store.state.rows.keys, {
        'channel:general',
        'channel:random',
        'dm:dm1',
      });
    });
  });

  test('a fill stopped more than ten minutes ago starts over from page '
      'one', () {
    fakeAsync((async) {
      // The device clock moves on while the retry's timer waits, as when
      // the app sat suspended.
      var now = DateTime.utc(2026, 12, 14);
      withClock(Clock(() => now), () {
        relay
          ..pageSize = 1
          ..put(channelRow('general', at: 2))
          ..put(channelRow('random', at: 1));
        final store = open(random: _TopRandom());
        relay.failAfter(1, http.Response('', 503));
        store.sync();
        async.flushMicrotasks();
        relay.requests.clear();
        now = now.add(const Duration(minutes: 11));
        async.elapse(const Duration(seconds: 1));
        expect(relay.requests.first.url.query, 'limit=500');
        expect(store.state.rows, hasLength(2));
      });
    });
  });

  test('a resumed page the relay refuses for good starts over from page one '
      'in the same read', () {
    fakeAsync((async) {
      relay
        ..pageSize = 1
        ..put(channelRow('general', at: 2))
        ..put(channelRow('random', at: 1));
      final store = open(random: _TopRandom());
      relay.failAfter(1, http.Response('', 503));
      store.sync();
      async.flushMicrotasks();
      relay
        ..requests.clear()
        ..failAfter(0, http.Response('', 400));
      async.elapse(store.retryAt!.difference(clock.now()));
      expect(relay.requests.map((r) => r.url.query), [
        'limit=500&before=1',
        'limit=500',
        'limit=500&before=1',
      ]);
      expect(store.state.status, ActivityStatus.ready);
      expect(store.state.rows, hasLength(2));
    });
  });

  test('a resumed page refused for another reason fails without starting '
      'over', () {
    fakeAsync((async) {
      relay
        ..pageSize = 1
        ..put(channelRow('general', at: 2))
        ..put(channelRow('random', at: 1));
      final store = open(random: _TopRandom());
      relay.failAfter(1, http.Response('', 503));
      store.sync();
      async.flushMicrotasks();
      relay
        ..requests.clear()
        ..failAfter(0, http.Response('', 401));
      async.elapse(store.retryAt!.difference(clock.now()));
      expect(relay.requests.map((r) => r.url.query), ['limit=500&before=1']);
    });
  });

  test('a cleared store forgets a fill stopped part way', () {
    fakeAsync((async) {
      relay
        ..pageSize = 1
        ..put(channelRow('general', at: 2))
        ..put(channelRow('random', at: 1));
      final store = open();
      relay.failAfter(1, http.Response('', 503));
      store.sync();
      async.flushMicrotasks();
      store.clear();
      relay.requests.clear();
      store.sync();
      async.flushMicrotasks();
      expect(relay.requests.first.url.query, 'limit=500');
    });
  });

  test('an account signed out or denied waits for the next trigger; sign-in '
      'that could not reach its server retries by itself', () {
    fakeAsync((async) {
      Object failure = AccountFailure.signedOut;
      var reads = 0;
      final store = ActivityStore(
        awaitCarryover: false,
        read: ({since, before}) async {
          reads++;
          throw failure;
        },
        write: client().readState,
        storage: storage,
        flags: flags,
      );
      addTearDown(store.dispose);
      for (final terminal in [
        AccountFailure.signedOut,
        AccountFailure.denied,
      ]) {
        failure = terminal;
        reads = 0;
        store.sync();
        async.flushMicrotasks();
        expect(store.retryAt, isNull, reason: '$terminal');
        async.elapse(const Duration(hours: 1));
        expect(reads, 1, reason: '$terminal');
      }

      failure = AccountFailure.unavailable;
      reads = 0;
      store.sync();
      async.flushMicrotasks();
      expect(store.retryAt, isNotNull);
      async.elapse(const Duration(minutes: 1));
      expect(reads, greaterThan(1));
    });
  });

  test('a pause drops a waiting retry and stops sync; after unpause the next '
      'sync reads at once', () {
    fakeAsync((async) {
      relay
        ..put(channelRow('general', at: 1))
        ..queued.add(http.Response('', 503));
      final store = open();
      store.sync();
      async.flushMicrotasks();
      expect(store.retryAt, isNotNull);

      store.pause();
      expect(async.pendingTimers, isEmpty);
      var notified = 0;
      store.addListener(() => notified++);
      async.elapse(const Duration(minutes: 10));
      store.sync();
      async.flushMicrotasks();
      expect(relay.requests, hasLength(1));
      expect(notified, 0);

      store
        ..unpause()
        ..sync();
      async.flushMicrotasks();
      expect(relay.requests, hasLength(2));
      expect(store.state.status, ActivityStatus.ready);
    });
  });

  test('a fill in flight when the store pauses asks for no further page, '
      'and resumes at its cursor after unpause', () {
    fakeAsync((async) {
      relay
        ..pageSize = 1
        ..put(channelRow('general', at: 3))
        ..put(channelRow('random', at: 2))
        ..put(channelRow('dm1', at: 1, kind: 'dm'));
      final activity = client().activity;
      late final ActivityStore store;
      var pauseOnce = true;
      store = open(
        read: ({since, before}) {
          final page = activity(since: since, before: before);
          // The app leaves while page two is on its way.
          if (before != null && pauseOnce) {
            pauseOnce = false;
            store.pause();
          }
          return page;
        },
      );
      store.sync();
      async.flushMicrotasks();
      async.elapse(const Duration(minutes: 5));
      expect(relay.requests.map((r) => r.url.query), [
        'limit=500',
        'limit=500&before=1',
      ]);
      // Pages already read wait for the resume: the list still loads.
      expect(store.state.status, ActivityStatus.loading);
      expect(store.retryAt, isNull);

      store
        ..unpause()
        ..sync();
      async.flushMicrotasks();
      // The resumed fill covers only what its page one did, from before the
      // app left; the resume's sync is owed a since read from its marker.
      expect(relay.requests.map((r) => r.url.query).skip(2), [
        'limit=500&before=2',
        'since=4.0',
      ]);
      expect(store.state.status, ActivityStatus.ready);
      expect(store.state.rows, hasLength(3));
    });
  });

  test('a read that fails after the store pauses arms no retry', () {
    fakeAsync((async) {
      relay.queued.add(http.Response('', 503));
      final activity = client().activity;
      late final ActivityStore store;
      store = open(
        read: ({since, before}) {
          final page = activity(since: since, before: before);
          store.pause();
          return page;
        },
      );
      store.sync();
      async.flushMicrotasks();
      expect(async.pendingTimers, isEmpty);
      async.elapse(const Duration(minutes: 10));
      expect(relay.requests, hasLength(1));

      // Its wait has passed by the resume: the next sync reads.
      store
        ..unpause()
        ..sync();
      async.flushMicrotasks();
      expect(relay.requests, hasLength(2));
    });
  });

  test('a hosted request dropped unsent at pause counts as paused: the list '
      'keeps its status and reads again on unpause, with no backoff', () {
    fakeAsync((async) {
      relay.put(channelRow('general', at: 1));
      final activity = client().activity;
      var expire = true;
      late final ActivityStore store;
      store = open(
        read: ({since, before}) async {
          if (expire) {
            expire = false;
            store.pause();
            throw HostedRequestExpired();
          }
          return activity(since: since, before: before);
        },
      );
      var notified = 0;
      store
        ..addListener(() => notified++)
        ..sync();
      async.flushMicrotasks();
      expect(store.state.status, ActivityStatus.loading);
      expect(store.retryAt, isNull);
      expect(async.pendingTimers, isEmpty);

      store
        ..unpause()
        ..sync();
      async.flushMicrotasks();
      expect(store.state.status, ActivityStatus.ready);
      expect(store.state.rows.keys, ['channel:general']);
      expect(notified, greaterThan(0));
    });
  });

  test('the relay\'s Retry-After still holds after a pause and resume', () {
    fakeAsync((async) {
      relay
        ..put(channelRow('general', at: 1))
        ..queued.add(
          http.Response(
            '{"error":{"code":"rate_limited","request_id":"r1"}}',
            429,
            headers: {'retry-after': '3600'},
          ),
        );
      final store = open();
      store.sync();
      async.flushMicrotasks();
      store
        ..pause()
        ..unpause()
        ..sync();
      async.flushMicrotasks();
      expect(relay.requests, hasLength(1));

      async.elapse(const Duration(minutes: 59));
      expect(relay.requests, hasLength(1));
      async.elapse(const Duration(minutes: 1));
      expect(relay.requests, hasLength(2));
      expect(store.state.status, ActivityStatus.ready);
    });
  });

  test('a since read hands the storage only the rows it changed, and one '
      'that changes nothing hands it none', () {
    fakeAsync((async) {
      relay
        ..repeatVersions = 100
        ..put(channelRow('general', at: 1))
        ..put(channelRow('random', at: 1))
        ..put(threadRow(hex('a'), 'random', at: 1))
        ..put(channelRow('dm1', at: 1, kind: 'dm'));
      final store = open();
      store.sync();
      async.flushMicrotasks();
      // A fill replaces the whole list.
      expect(storage.changes, [null]);

      relay
        ..put(channelRow('general', at: 2))
        ..remove('channel', 'random')
        ..remove('thread', hex('a'));
      store.sync();
      async.flushMicrotasks();
      final changes = storage.changes.last!;
      expect(changes.upserts.map((row) => row.key), ['channel:general']);
      expect(
        changes.removed,
        unorderedEquals(['channel:random', 'thread:${hex('a')}']),
      );
      expect(
        storage.saved!.rows.map((row) => row.key),
        unorderedEquals(['channel:general', 'dm:dm1']),
      );

      // Nothing new, but the marker is due a save a day later.
      async.elapse(const Duration(days: 1));
      final settled = store.state;
      store.sync();
      async.flushMicrotasks();
      expect(store.state, same(settled));
      expect(storage.changes.last, same(ActivityChanges.none));
    });
  });

  test('a since page whose only rows its own removals drop again changes '
      'nothing', () {
    fakeAsync((async) {
      relay.put(channelRow('general', at: 1));
      final store = open();
      store.sync();
      async.flushMicrotasks();
      final settled = store.state;
      final saves = storage.saves;
      // A thread of a conversation the same page removes, never held.
      relay.queued.add(
        http.Response(
          jsonEncode({
            'rows': [threadRow(hex('a'), 'random', at: 1)],
            'removed': [
              {'kind': 'channel', 'id': 'random'},
            ],
            'marker': '9.0',
          }),
          200,
        ),
      );
      store.sync();
      async.flushMicrotasks();
      expect(store.state, same(settled));
      expect(storage.saves, saves);
    });
  });

  test('a saved list that fails to load means page one', () async {
    final store = ActivityStore(
      awaitCarryover: false,
      read: client().activity,
      write: client().readState,
      storage: _FailingStorage(),
      flags: flags,
    );
    addTearDown(store.dispose);
    relay.put(channelRow('general', at: 1));
    await store.sync();
    expect(relay.requests.single.url.query, 'limit=500');
    expect(store.state.status, ActivityStatus.ready);
  });

  test('clear while the saved list loads keeps it from showing', () async {
    storage.saved = SavedActivity(
      rows: [parseActivityRow(channelRow('general', at: 1))!],
      marker: '1.0',
    );
    final store = open();
    store.clear();
    await store.loaded;
    expect(store.state.rows, isEmpty);
    expect(store.state.status, ActivityStatus.empty);
  });

  test('disposing during the initial load prevents the first read', () async {
    final store = open();
    final work = store.sync();
    store.dispose();
    await work;
    expect(relay.requests, isEmpty);
  });

  test('dispose closes the storage', () {
    open().dispose();
    expect(storage.closed, isTrue);
  });
}
