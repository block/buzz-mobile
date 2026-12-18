part of 'activity_store_test.dart';

void _backoffCases() {
  http.Response slowDown([int seconds = 60]) => http.Response(
    '{"error":{"code":"rate_limited","request_id":"r1"}}',
    429,
    headers: {'retry-after': '$seconds'},
  );

  List<String> gets(Iterable<http.Request> requests) => [
    for (final request in requests)
      if (request.method == 'GET') request.url.query,
  ];

  test('a read out when a write is told to wait sends no page inside the '
      'wait: not page one after a reset, nor the pages after it', () {
    fakeAsync((async) {
      relay
        ..pageSize = 1
        ..put(channelRow('general', at: 2, unread: true))
        ..put(channelRow('random', at: 1));
      final activity = client().activity;
      Completer<void>? hold;
      final store = open(
        read: ({since, before}) async {
          final page = activity(since: since, before: before);
          if (hold case final gate?) await gate.future;
          return page;
        },
      );
      store.sync();
      async.flushMicrotasks();
      expect(store.state.rows, hasLength(2));

      // The marker has expired: the read out answers `reset`, and a
      // write is told to wait a minute meanwhile.
      relay.expired.add(relay.marker);
      hold = Completer();
      store.sync();
      async.flushMicrotasks();
      final sent = relay.requests.length;
      relay.queuedWrites.add(slowDown());
      store.send([mark(1)]);
      async.flushMicrotasks();
      hold.complete();
      hold = null;
      async.elapse(const Duration(seconds: 59));
      expect(gets(relay.requests.skip(sent)), isEmpty);

      async.elapse(const Duration(seconds: 2));
      // Page one, not the expired marker again.
      expect(gets(relay.requests.skip(sent)), [
        'limit=500',
        'limit=500&before=1',
      ]);
      expect(store.state.status, ActivityStatus.ready);
    });
  });

  test('a fill out when a write is told to wait keeps its place and pages '
      'on once the wait is over', () {
    fakeAsync((async) {
      relay
        ..pageSize = 1
        ..put(channelRow('general', at: 3, unread: true))
        ..put(channelRow('random', at: 2))
        ..put(channelRow('dm1', at: 1, kind: 'dm'));
      final activity = client().activity;
      Completer<void>? hold;
      var pages = 0;
      final store = open(
        read: ({since, before}) async {
          final page = activity(since: since, before: before);
          // Page two of the second fill is slow.
          if (before != null && ++pages == 3) {
            hold = Completer();
            await hold!.future;
          }
          return page;
        },
      );
      store.sync();
      async.flushMicrotasks();
      relay.expired.add(relay.marker);
      store.sync();
      async.flushMicrotasks();
      final sent = relay.requests.length;
      // The write is told to wait, then never names the mark again: only
      // the held fill itself is owed a read once the wait is over.
      relay.queuedWrites.addAll([
        slowDown(),
        for (var i = 0; i < 4; i++) answer(['unknown']),
      ]);
      store.send([mark(1)]);
      async.flushMicrotasks();
      hold!.complete();
      async.elapse(const Duration(seconds: 59));
      expect(gets(relay.requests.skip(sent)), isEmpty);

      async.elapse(const Duration(seconds: 2));
      // The fill goes on at its cursor rather than at page one.
      expect(
        gets(relay.requests.skip(sent)).first,
        startsWith('limit=500&before='),
      );
      expect(store.state.status, ActivityStatus.ready);
      expect(store.state.rows, hasLength(3));
    });
  });

  test('a read asked again while one is out waits out a wait a write was '
      'told meanwhile', () {
    fakeAsync((async) {
      relay.put(channelRow('general', at: 1, unread: true));
      final activity = client().activity;
      Completer<void>? hold;
      final store = open(
        read: ({since, before}) async {
          final page = activity(since: since, before: before);
          if (hold case final gate?) await gate.future;
          return page;
        },
      );
      store.sync();
      async.flushMicrotasks();

      hold = Completer();
      store.sync();
      async.flushMicrotasks();
      store.sync();
      final sent = relay.requests.length;
      relay.queuedWrites.add(slowDown());
      store.send([mark(1)]);
      async.flushMicrotasks();
      hold.complete();
      hold = null;
      async.elapse(const Duration(seconds: 59));
      expect(gets(relay.requests.skip(sent)), isEmpty);

      async.elapse(const Duration(seconds: 2));
      expect(gets(relay.requests.skip(sent)), isNotEmpty);
    });
  });

  test('a mark applied during a retried read still '
      'gets its read after', () {
    fakeAsync((async) {
      relay.put(channelRow('general', at: 1, unread: true));
      final activity = client().activity;
      Completer<void>? hold;
      final store = open(
        random: _TopRandom(),
        read: ({since, before}) async {
          final page = activity(since: since, before: before);
          if (hold case final gate?) await gate.future;
          return page;
        },
      );
      store.sync();
      async.flushMicrotasks();
      // A read fails; its retry waits a second.
      relay.queued.add(http.Response('', 503));
      store.sync();
      async.flushMicrotasks();
      expect(store.retryAt, isNotNull);

      // The retry starts, and its page still has the row unread
      // when a mark applies.
      relay.put(channelRow('general', at: 1, unread: true));
      hold = Completer();
      store.sync();
      async.elapse(store.retryAt!.difference(clock.now()));
      relay.queuedWrites.add(
        answer(['applied'], rows: [channelRow('general', at: 1)]),
      );
      store.send([mark(1)]);
      async.flushMicrotasks();
      final sent = relay.requests.length;
      relay.put(channelRow('general', at: 1));
      hold.complete();
      hold = null;
      async.flushMicrotasks();
      expect(gets(relay.requests.skip(sent)), hasLength(1));
      expect(store.state.rows['channel:general']!.unread, isFalse);
    });
  });

  test('a read asked for inside a write\'s wait runs once it is over, '
      'though a read out meanwhile succeeds', () {
    fakeAsync((async) {
      relay.put(channelRow('general', at: 1, unread: true));
      final activity = client().activity;
      Completer<void>? hold;
      final store = open(
        read: ({since, before}) async {
          final page = activity(since: since, before: before);
          if (hold case final gate?) await gate.future;
          return page;
        },
      );
      store.sync();
      async.flushMicrotasks();

      hold = Completer();
      store.sync();
      async.flushMicrotasks();
      // The write is told to wait, then never names the mark again: no
      // applied mark asks for a read of its own.
      relay.queuedWrites.addAll([
        slowDown(),
        for (var i = 0; i < 4; i++) answer(['unknown']),
      ]);
      store.send([mark(1)]);
      async.flushMicrotasks();
      store.sync();
      hold.complete();
      hold = null;
      async.flushMicrotasks();
      final sent = relay.requests.length;
      async.elapse(const Duration(seconds: 61));
      expect(gets(relay.requests.skip(sent)), hasLength(1));
    });
  });

  test('a read a mark owes, held by a wait the relay asks for while a '
      'read is out, runs once the wait is over', () {
    fakeAsync((async) {
      relay.put(channelRow('general', at: 1, unread: true));
      final activity = client().activity;
      Completer<void>? hold;
      final store = open(
        read: ({since, before}) async {
          final page = activity(since: since, before: before);
          if (hold case final gate?) await gate.future;
          return page;
        },
      );
      store.sync();
      async.flushMicrotasks();

      hold = Completer();
      store.sync();
      async.flushMicrotasks();
      // The first mark applies; the next is told to wait, so the read the
      // first one owes is asked for, then held by that wait.
      relay.queuedWrites.addAll([
        answer(['applied']),
        slowDown(),
        for (var i = 0; i < 4; i++) answer(['unknown']),
      ]);
      store.send([mark(1)]);
      async.flushMicrotasks();
      store.send([mark(2)]);
      async.flushMicrotasks();
      final sent = relay.requests.length;
      hold.complete();
      hold = null;
      async.flushMicrotasks();
      expect(gets(relay.requests.skip(sent)), isEmpty);
      async.elapse(const Duration(seconds: 59));
      expect(gets(relay.requests.skip(sent)), isEmpty);
      async.elapse(const Duration(seconds: 2));
      expect(gets(relay.requests.skip(sent)), hasLength(1));
    });
  });

  test('a fill a pause stopped, resumed by a mark applied after it, reads '
      'since once it installs: its page one predates the mark', () {
    fakeAsync((async) {
      relay
        ..pageSize = 1
        ..put(channelRow('general', at: 3, unread: true))
        ..put(channelRow('random', at: 2))
        ..put(channelRow('dm1', at: 1, kind: 'dm'));
      final activity = client().activity;
      late final ActivityStore store;
      var pauseOnce = false;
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
      expect(store.state.rows, hasLength(3));

      // The marker has expired: page one runs again, then the app leaves.
      relay.expired.add(relay.marker);
      pauseOnce = true;
      store.sync();
      async.flushMicrotasks();
      final sent = relay.requests.length;

      // Back, the mark applies before any sync: the read it owes resumes
      // the fill, whose page one still has general unread.
      relay
        ..expired.clear()
        ..queuedWrites.add(answer(['applied']))
        ..put(channelRow('general', at: 4));
      store
        ..unpause()
        ..send([mark(1)]);
      async.flushMicrotasks();
      expect(posts(), hasLength(1));
      expect(gets(relay.requests.skip(sent)), [
        'limit=500&before=2',
        'since=4.0',
      ]);
      expect(store.state.status, ActivityStatus.ready);
      expect(store.state.rows['channel:general']!.unread, isFalse);
    });
  });

  test('a read owed by a mark applied while a read is out, then paused, '
      'runs once, on the resume\'s sync', () {
    fakeAsync((async) {
      relay.put(channelRow('general', at: 1, unread: true));
      final activity = client().activity;
      Completer<void>? hold;
      final store = open(
        read: ({since, before}) async {
          final page = activity(since: since, before: before);
          if (hold case final gate?) await gate.future;
          return page;
        },
      );
      store.sync();
      async.flushMicrotasks();

      hold = Completer();
      store.sync();
      async.flushMicrotasks();
      store.send([mark(1)]);
      async.flushMicrotasks();
      expect(posts(), hasLength(1));
      store.pause();
      hold.complete();
      hold = null;
      async.flushMicrotasks();
      final sent = relay.requests.length;
      async.elapse(const Duration(minutes: 10));
      expect(relay.requests, hasLength(sent));

      // Unpausing reads nothing itself; the resume's sync reads once.
      store.unpause();
      async.flushMicrotasks();
      expect(gets(relay.requests.skip(sent)), isEmpty);
      store.sync();
      async.flushMicrotasks();
      async.elapse(const Duration(minutes: 10));
      expect(gets(relay.requests.skip(sent)), hasLength(1));
    });
  });

  test('a read owed by a mark that a pause stops unsent runs once, on the '
      'resume\'s sync', () {
    fakeAsync((async) {
      relay.put(channelRow('general', at: 1, unread: true));
      final activity = client().activity;
      Completer<void>? hold;
      var reads = 0;
      late final ActivityStore store;
      store = open(
        read: ({since, before}) async {
          // The read the mark owes is still waiting for sign-in headers
          // when the app leaves.
          if (++reads == 3) {
            store.pause();
            throw HostedRequestExpired();
          }
          final page = activity(since: since, before: before);
          if (hold case final gate?) await gate.future;
          return page;
        },
      );
      store.sync();
      async.flushMicrotasks();

      hold = Completer();
      store.sync();
      async.flushMicrotasks();
      store.send([mark(1)]);
      async.flushMicrotasks();
      hold.complete();
      hold = null;
      async.flushMicrotasks();
      expect(reads, 3);
      final sent = relay.requests.length;

      store
        ..unpause()
        ..sync();
      async.flushMicrotasks();
      async.elapse(const Duration(minutes: 10));
      expect(gets(relay.requests.skip(sent)), hasLength(1));
    });
  });

  test('a bare 429 on a read holds a trigger until its backoff is over', () {
    fakeAsync((async) {
      relay.put(channelRow('general', at: 1));
      final store = open(random: _TopRandom());
      store.sync();
      async.flushMicrotasks();
      relay.queued.add(
        http.Response(
          '{"error":{"code":"rate_limited","request_id":"r1"}}',
          429,
        ),
      );
      store.sync();
      async.flushMicrotasks();
      final sent = relay.requests.length;

      store.sync();
      async.flushMicrotasks();
      expect(relay.requests, hasLength(sent));
      async.elapse(const Duration(seconds: 1));
      expect(relay.requests, hasLength(sent + 1));
    });
  });

  test('a gate that closes and opens again doesn\'t resend a refused '
      'write; the next trigger does', () {
    fakeAsync((async) {
      relay.put(channelRow('general', at: 1));
      final gate = ValueNotifier(true);
      addTearDown(gate.dispose);
      final store = open(gates: [gate]);
      store.sync();
      async.flushMicrotasks();
      relay.queued.add(http.Response('', 403));
      store.send([mark(1)]);
      async.flushMicrotasks();
      expect(posts(), hasLength(1));

      gate.value = false;
      gate.value = true;
      async.elapse(const Duration(minutes: 10));
      expect(posts(), hasLength(1));

      store.sync();
      async.flushMicrotasks();
      expect(posts(), hasLength(2));
    });
  });

  test('giving up on one intent starts the next one\'s resends and backoff '
      'afresh', () {
    fakeAsync((async) {
      relay.put(channelRow('general', at: 1));
      final store = open(random: _TopRandom());
      store.sync();
      async.flushMicrotasks();
      relay.queuedWrites.addAll([
        for (var i = 0; i < 4; i++) answer(['unknown']),
        answer(['unknown']),
        answer(['applied']),
      ]);
      List<IntentOutcome>? outcomes;
      store
          .send([
            ReadIntent.markUnread('general', messageId: hex('7')),
            mark(3),
          ])
          .then((o) => outcomes = o);
      // The first is given up on after 1 + 2 + 4 s of backoff; the next
      // waits 1 s before its resend, not the 16 s the first had reached.
      async.elapse(const Duration(seconds: 9));
      expect(outcomes, [IntentOutcome.unknown, IntentOutcome.applied]);
    });
  });

  test('an intent that becomes sendable part way through a retry gets '
      'its own resends', () {
    fakeAsync((async) {
      relay.put(channelRow('general', at: 1));
      final store = open(random: _TopRandom());
      store.sync();
      async.flushMicrotasks();
      // The unread settles at once and frees the later mark of general,
      // which joins the resends of the random mark: that one is given up
      // on after three, the general mark after its own three.
      relay.queuedWrites.addAll([
        answer(['unknown', 'applied']),
        for (var i = 0; i < 3; i++) answer(['unknown', 'unknown']),
        answer(['applied']),
      ]);
      List<IntentOutcome>? outcomes;
      store
          .send([
            ReadIntent.markThrough('random', hex('1')),
            ReadIntent.markUnread('general', messageId: hex('7')),
            mark(3),
          ])
          .then((o) => outcomes = o);
      async.elapse(const Duration(minutes: 2));
      expect(posts(), [
        [hex('1'), hex('7')],
        for (var i = 0; i < 3; i++) [hex('1'), hex('3')],
        [hex('3')],
      ]);
      expect(outcomes, [
        IntentOutcome.unknown,
        IntentOutcome.applied,
        IntentOutcome.applied,
      ]);
    });
  });

  test(
    'carries precede held marks across calls and keep outcome positions',
    () {
      fakeAsync((async) {
        final store = open(random: _TopRandom());
        relay.queuedWrites.addAll([
          answer(['unknown']),
          answer(['blocked']),
          answer(['applied']),
          answer(['invalid']),
          answer(['applied']),
        ]);
        List<IntentOutcome>? mixed;
        store.send([mark(1)]);
        store
            .send([
              ReadIntent.markUnread('general', messageId: hex('2')),
              const ReadIntent.carryUnread('random'),
            ])
            .then((o) => mixed = o);
        store.send([const ReadIntent.carryUnread('general')]);
        store.sync();
        async.elapse(const Duration(minutes: 2));
        expect(
          [
            for (final r in relay.requests)
              if (r.method == 'POST')
                [
                  for (final intent
                      in (jsonDecode(r.body) as Map)['intents'] as List)
                    (intent as Map)['type'],
                ],
          ],
          [
            ['carry_unread'],
            ['carry_unread'],
            ['carry_unread'],
            ['mark_through'],
            ['mark_unread'],
          ],
        );
        expect(mixed, [IntentOutcome.applied, IntentOutcome.blocked]);
        expect(store.marksPending, isFalse);
      });
    },
  );

  test('a carry queued during sign-in stops the unsent mark', () {
    fakeAsync((async) {
      final headers = Completer<void>();
      final sent = <ReadIntentType>[];
      late final ActivityStore store;
      store = open(
        write: (intents) async {
          await headers.future;
          if (!store.canPost) throw HostedRequestExpired();
          sent.add(intents.single.type);
          return client().readState(intents);
        },
      );
      store.sync();
      async.flushMicrotasks();
      store.send([mark(1)]);
      async.flushMicrotasks();
      expect(store.canPost, isTrue);
      store.send([const ReadIntent.carryUnread('random')]);
      expect(store.canPost, isFalse);
      headers.complete();
      async.flushMicrotasks();
      expect(sent, [ReadIntentType.carryUnread, ReadIntentType.markThrough]);
      expect(store.marksPending, isFalse);
    });
  });

  test('a carry beyond the first request limit goes before every mark', () {
    fakeAsync((async) {
      final store = open();
      store.send([
        for (var i = 0; i < activityMaxIntents; i++) mark(1),
        const ReadIntent.carryUnread('general'),
      ]);
      store.sync();
      async.flushMicrotasks();
      final batches = [
        for (final r in relay.requests)
          if (r.method == 'POST') jsonDecode(r.body)['intents'] as List,
      ];
      expect(batches.first.single['type'], 'carry_unread');
      expect(batches.last, hasLength(activityMaxIntents));
      expect(store.marksPending, isFalse);
    });
  });

  test('an unsettled carry holds a later mark of another conversation '
      'through every unknown answer: carryover closes for the account at '
      'the first applied mark', () {
    fakeAsync((async) {
      relay.put(channelRow('general', at: 1));
      final store = open(random: _TopRandom());
      store.sync();
      async.flushMicrotasks();
      // More unknown answers than a mark is resent for: a carry is never
      // given up on, since the mark after it would close carryover.
      relay.queuedWrites.addAll([
        for (var i = 0; i < 4; i++) answer(['unknown']),
        answer(['applied']),
      ]);
      List<IntentOutcome>? outcomes;
      store
          .send([
            const ReadIntent.carryUnread('general'),
            ReadIntent.markThrough('random', hex('1')),
          ])
          .then((o) => outcomes = o);
      async.elapse(const Duration(minutes: 2));
      final bodies = [
        for (final request in relay.requests)
          if (request.method == 'POST')
            [
              for (final intent
                  in (jsonDecode(request.body) as Map)['intents'] as List)
                (intent as Map)['type'],
            ],
      ];
      expect(bodies, [
        for (var i = 0; i < 5; i++) ['carry_unread'],
        ['mark_through'],
      ]);
      expect(outcomes, [IntentOutcome.applied, IntentOutcome.applied]);
    });
  });

  test('an echo that lands while a list read is out survives that read', () {
    fakeAsync((async) {
      relay.put(channelRow('general', at: 1, unread: true));
      final activity = client().activity;
      Completer<void>? hold;
      final store = open(
        read: ({since, before}) async {
          final page = activity(since: since, before: before);
          if (hold case final gate?) await gate.future;
          return page;
        },
      );
      store.sync();
      async.flushMicrotasks();

      // The read out brings another change, so its result is published.
      relay.put(channelRow('random', at: 2));
      hold = Completer();
      store.sync();
      async.flushMicrotasks();
      relay.queued.add(
        answer(['applied'], rows: [channelRow('general', at: 1)]),
      );
      store.send([mark(1)]);
      async.flushMicrotasks();
      expect(store.state.rows['channel:general']!.unread, isFalse);

      hold.complete();
      hold = null;
      async.flushMicrotasks();
      expect(store.state.rows.keys, contains('channel:random'));
      expect(store.state.rows['channel:general']!.unread, isFalse);
    });
  });

  test('a pause and resume leave a refused write paused until the next '
      'trigger', () {
    fakeAsync((async) {
      relay.put(channelRow('general', at: 1, unread: true));
      final store = open();
      store.sync();
      async.flushMicrotasks();
      relay.queued.add(http.Response('', 403));
      store.send([mark(1)]);
      async.flushMicrotasks();
      expect(posts(), hasLength(1));

      store
        ..pause()
        ..unpause();
      async.elapse(const Duration(minutes: 10));
      expect(posts(), hasLength(1));

      store.sync();
      async.flushMicrotasks();
      expect(posts(), hasLength(2));
    });
  });

  test('the read owed after a write that lands while paused runs once, on '
      'the resume\'s sync', () {
    fakeAsync((async) {
      relay.put(channelRow('general', at: 1, unread: true));
      late final ActivityStore store;
      final writer = client().readState;
      store = ActivityStore(
        read: client().activity,
        write: (intents) {
          final sent = writer(intents);
          // The app leaves while the write is out.
          store.pause();
          return sent;
        },
        storage: storage,
      );
      addTearDown(store.dispose);
      store.sync();
      async.flushMicrotasks();
      final reads = relay.requests.where((r) => r.method == 'GET').length;

      store.send([mark(1)]);
      async.elapse(const Duration(minutes: 10));
      expect(relay.requests.where((r) => r.method == 'GET'), hasLength(reads));

      store
        ..unpause()
        ..sync();
      async.flushMicrotasks();
      async.elapse(const Duration(minutes: 10));
      expect(
        relay.requests.where((r) => r.method == 'GET'),
        hasLength(reads + 1),
      );
    });
  });

  test('an echoed row goes into the next save, though the read after it '
      'finds it unchanged', () async {
    relay
      ..repeatVersions = 100
      ..put(channelRow('general', at: 1, unread: true));
    final store = open();
    await store.sync();
    final before = store.state;

    // The relay applies the mark. The read owed after it finds the row as
    // the echo left it; only the totals changed.
    relay
      ..put(channelRow('general', at: 1))
      ..queued.add(answer(['applied'], rows: [channelRow('general', at: 1)]));
    expect(await store.send([mark(1)]), [IntentOutcome.applied]);
    await pumpEventQueue();
    expect(store.state.rows['channel:general']!.unread, isFalse);
    // The rows already published never change.
    expect(before.rows['channel:general']!.unread, isTrue);

    final saved = storage.changes.last!;
    expect(saved.upserts.map((row) => row.key), ['channel:general']);
    expect(saved.upserts.single.unread, isFalse);
  });

  test(
    'marks applied over several requests are followed by one list read',
    () async {
      relay.put(channelRow('general', at: 1));
      final store = open();
      await store.sync();
      final reads = relay.requests.where((r) => r.method == 'GET').length;

      await store.send([
        for (var i = 0; i < 250; i++) ReadIntent.markThrough('c$i', hex('a')),
      ]);
      await pumpEventQueue();
      expect(posts(), hasLength(3));
      expect(
        relay.requests.where((r) => r.method == 'GET'),
        hasLength(reads + 1),
      );
    },
  );

  test('a read retry neither wakes nor unpauses a refused write', () {
    fakeAsync((async) {
      relay.put(channelRow('general', at: 1));
      var readFails = false;
      final store = ActivityStore(
        read: ({since, before}) async {
          if (readFails) throw const SocketException('offline');
          return client().activity(since: since, before: before);
        },
        write: client().readState,
        storage: storage,
        random: _TopRandom(),
      );
      addTearDown(store.dispose);
      store.sync();
      async.flushMicrotasks();

      relay.queued.add(http.Response('', 403));
      store.send([mark(1)]);
      async.flushMicrotasks();
      expect(posts(), hasLength(1));

      // A trigger sends again and is refused again; its read fails.
      readFails = true;
      relay.queued.add(http.Response('', 403));
      store.sync();
      async.flushMicrotasks();
      expect(posts(), hasLength(2));
      expect(store.retryAt, isNotNull);

      // The read's own retries, failing or not, leave the marks paused.
      async.elapse(const Duration(seconds: 1));
      readFails = false;
      async.elapse(const Duration(minutes: 10));
      expect(posts(), hasLength(2));
      expect(store.marksPending, isTrue);
    });
  });

  test('a wait the relay asked of a read holds writes, and one asked of a '
      'write holds reads', () {
    fakeAsync((async) {
      relay.put(channelRow('general', at: 1));
      final store = open(random: _TopRandom());
      store.sync();
      async.flushMicrotasks();
      int gets() => relay.requests.where((r) => r.method == 'GET').length;

      relay.queued.add(http.Response('', 429, headers: {'retry-after': '30'}));
      store.sync();
      async.flushMicrotasks();
      store.send([mark(1)]);
      async.elapse(const Duration(seconds: 29));
      expect(posts(), isEmpty);
      async.elapse(const Duration(seconds: 2));
      expect(posts(), hasLength(1));

      async.elapse(const Duration(minutes: 1));
      relay.queued.add(http.Response('', 429, headers: {'retry-after': '30'}));
      store.send([mark(2)]);
      async.flushMicrotasks();
      final before = gets();
      store.sync();
      async.elapse(const Duration(seconds: 29));
      expect(gets(), before);
      async.elapse(const Duration(seconds: 2));
      expect(gets(), greaterThan(before));
    });
  });

  test('only a Retry-After holds the other side: a write backing off on '
      'its own leaves a trigger free to read', () {
    fakeAsync((async) {
      relay.put(channelRow('general', at: 1));
      final store = open(random: _TopRandom());
      store.sync();
      async.flushMicrotasks();
      int gets() => relay.requests.where((r) => r.method == 'GET').length;

      relay.queuedWrites.addAll([
        for (var i = 0; i < 3; i++) http.Response('', 503),
        http.Response('', 429),
      ]);
      store.send([mark(1)]);
      async.elapse(const Duration(seconds: 8));
      expect(posts(), hasLength(4));
      final before = gets();
      store.sync();
      async.flushMicrotasks();
      expect(gets(), before + 1);
    });
  });

  test('triggers during backoff wait for the same retry', () {
    fakeAsync((async) {
      relay.put(channelRow('general', at: 1));
      final store = open(random: _TopRandom());
      relay.queued.add(http.Response('', 503));
      store.sync();
      async.flushMicrotasks();
      expect(store.retryAt, isNotNull);
      int gets() => relay.requests.where((r) => r.method == 'GET').length;
      final before = gets();

      relay.hold = Completer<void>();
      store.sync();
      async.flushMicrotasks();
      expect(gets(), before);
      async.elapse(const Duration(seconds: 5));
      relay.hold!.complete();
      relay.hold = null;
      async.elapse(const Duration(minutes: 1));
      expect(gets(), before + 1);
    });
  });

  test('a job paused by a gate that opens again at once goes on', () async {
    relay.put(channelRow('general', at: 1));
    final gate = _BlinkingGate();
    final store = open(gates: [gate]);
    await store.sync();

    // Closed for just the job's own check, as when the gate flips back
    // before the queue looks again.
    gate.closedOnRead = gate.reads + 2;
    final sent = store.send([mark(1)]);
    await pumpEventQueue();
    expect(await sent, [IntentOutcome.applied]);
  });

  test('a response landing after clear applies no rows', () async {
    relay.put(channelRow('general', at: 1, unread: true));
    final store = open();
    await store.sync();

    relay.hold = Completer<void>();
    relay.queued.add(answer(['applied'], rows: [channelRow('general', at: 1)]));
    final sent = store.send([mark(1)]);
    await pumpEventQueue();
    store.clear();
    relay.hold!.complete();

    expect(await sent, [IntentOutcome.unknown]);
    await pumpEventQueue();
    expect(store.state.rows, isEmpty);
    expect(storage.saved, isNull);
    expect(posts(), hasLength(1));
  });

  test('nothing is sent after clear or dispose, and held marks complete as '
      'unknown', () async {
    relay.put(channelRow('general', at: 1));
    final gate = ValueNotifier(false);
    addTearDown(gate.dispose);
    final store = open(gates: [gate]);
    await store.sync();

    // Access changed: held marks go, and no list read has answered yet.
    final cleared = store.send([mark(1)]);
    store.clear();
    expect(await cleared, [IntentOutcome.unknown]);
    expect(store.marksPending, isFalse);
    gate.value = true;
    final held = store.send([mark(2)]);
    await pumpEventQueue();
    expect(posts(), isEmpty);
    await store.sync();
    expect(await held, [IntentOutcome.applied]);
    await pumpEventQueue();

    // Closed with one in flight and one behind it.
    relay.hold = Completer<void>();
    final inFlight = store.send([mark(3)]);
    final behind = store.send([mark(4)]);
    await pumpEventQueue();
    expect(posts(), hasLength(2));
    store.dispose();
    relay.hold!.complete();
    expect(await inFlight, [IntentOutcome.unknown]);
    expect(await behind, [IntentOutcome.unknown]);
    expect(await store.send([mark(5)]), [IntentOutcome.unknown]);
    await pumpEventQueue();
    expect(posts(), hasLength(2));
  });
}
