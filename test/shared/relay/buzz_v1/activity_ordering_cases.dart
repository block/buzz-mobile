part of 'activity_store_test.dart';

void _orderingCases() {
  test('wait for a list read and every gate, then go one request at a time, '
      'in order', () async {
    relay.put(channelRow('general', at: 1, unread: true));
    final nipRs = ValueNotifier(false);
    addTearDown(nipRs.dispose);

    // NIP-RS settled but no list read has answered this start: held.
    final restarted = open(gates: [ValueNotifier(true)]);
    final held = restarted.send([mark(9)]);
    await pumpEventQueue();
    expect(posts(), isEmpty);
    expect(restarted.marksPending, isTrue);
    restarted.dispose();
    expect(await held, [IntentOutcome.unknown]);

    // A list read has answered, NIP-RS has not: held, in order.
    final store = open(gates: [nipRs]);
    final first = store.send([mark(1)]);
    final second = store.send([
      mark(2),
      ReadIntent.markRead('general', hex('3')),
    ]);
    await store.sync();
    await pumpEventQueue();
    expect(posts(), isEmpty);
    expect(store.marksPending, isTrue);

    // Open: the first job's request is in flight, and nothing else is.
    relay.hold = Completer<void>();
    nipRs.value = true;
    await pumpEventQueue();
    expect(posts(), [
      [hex('1')],
    ]);
    relay.hold!.complete();

    expect(await first, [IntentOutcome.applied]);
    expect(await second, [IntentOutcome.applied, IntentOutcome.applied]);
    expect(posts(), [
      [hex('1')],
      [hex('2'), hex('3')],
    ]);
    expect(store.marksPending, isFalse);
  });

  test('go out at most 100 to a request', () async {
    relay.put(channelRow('general', at: 1));
    final store = open();
    await store.sync();

    final outcomes = await store.send([
      for (var i = 0; i < 250; i++)
        ReadIntent.markRead('general', hex('a'), rootId: hex('${i % 10}')),
    ]);

    expect(outcomes, hasLength(250));
    expect(outcomes, everyElement(IntentOutcome.applied));
    expect([for (final post in posts()) post.length], [100, 100, 50]);
  });

  test('an unknown outcome is sent again, alone and unchanged, before any '
      'later mark; the rest are final', () {
    fakeAsync((async) {
      relay.put(channelRow('general', at: 1, unread: true));
      final store = open(random: _TopRandom());
      store.sync();
      async.flushMicrotasks();
      var notified = 0;
      store.addListener(() => notified++);
      final read = channelRow('general', at: 1);

      List<IntentOutcome>? first, later, finals;
      relay.queued.add(answer(['applied', 'unknown'], rows: [read]));
      store.send([mark(1), mark(2)]).then((o) => first = o);
      store.send([mark(3)]).then((o) => later = o);
      async.flushMicrotasks();
      expect(posts(), [
        [hex('1'), hex('2')],
      ]);
      // The relay's row for the applied target replaced the held one.
      expect(store.state.rows['channel:general']!.unread, isFalse);
      expect(notified, 1);
      expect(store.marksPending, isTrue);

      // The resend waits out the backoff, then a Retry-After.
      relay.queued.add(http.Response('', 429, headers: {'retry-after': '30'}));
      async.elapse(const Duration(seconds: 1));
      expect(posts(), hasLength(2));
      async.elapse(const Duration(seconds: 29, milliseconds: 999));
      expect(posts(), hasLength(2));
      async.elapse(const Duration(milliseconds: 1));
      expect(posts(), [
        [hex('1'), hex('2')],
        [hex('2')],
        [hex('2')],
        [hex('3')],
      ]);
      expect(first, [IntentOutcome.applied, IntentOutcome.applied]);
      expect(later, [IntentOutcome.applied]);
      expect(store.marksPending, isFalse);

      // Applied, blocked and invalid are final, and an echo of a row
      // already held changes nothing.
      relay.queued.add(answer(['blocked', 'invalid', 'applied'], rows: [read]));
      store.send([mark(4), mark(5), mark(6)]).then((o) => finals = o);
      async.elapse(const Duration(minutes: 1));
      expect(finals, [
        IntentOutcome.blocked,
        IntentOutcome.invalid,
        IntentOutcome.applied,
      ]);
      expect(posts().skip(4), [
        [hex('4'), hex('5'), hex('6')],
      ]);
      expect(notified, 1);

      // A later mark that doesn't commute with an unknown one in its
      // scope waits until that one is known; one in another scope goes
      // with it. The resent unread lands before the read, never after.
      List<IntentOutcome>? crossed;
      relay.queued.add(answer(['unknown', 'applied']));
      store
          .send([
            ReadIntent.markUnread('general', messageId: hex('7')),
            ReadIntent.markThrough('random', hex('8')),
            mark(9),
          ])
          .then((o) => crossed = o);
      async.elapse(const Duration(minutes: 1));
      expect(crossed, everyElement(IntentOutcome.applied));
      expect(posts().skip(5), [
        [hex('7'), hex('8')],
        [hex('7')],
        [hex('9')],
      ]);

      // A conversation-wide intent shares a scope with its threads; two
      // threads share none, and reads in one scope go together.
      List<String> sentSince(int from) => [
        for (final request in relay.requests.skip(from))
          if (request.method == 'POST')
            [
              for (final intent
                  in (jsonDecode(request.body) as Map)['intents'] as List)
                '${(intent as Map)['type']} '
                    '${intent['message_id'] ?? intent['state']}',
            ].join(', '),
      ];
      final before = relay.requests.length;
      List<IntentOutcome>? scoped;
      relay.queued.add(answer(['unknown', 'applied', 'applied', 'applied']));
      store
          .send([
            ReadIntent.setState('general', muted: true),
            ReadIntent.markRead('general', hex('10'), rootId: hex('a')),
            ReadIntent.markUnread(
              'random',
              rootId: hex('b'),
              messageId: hex('11'),
            ),
            ReadIntent.markThrough('random', hex('12'), rootId: hex('c')),
            ReadIntent.markThrough('random', hex('13'), rootId: hex('c')),
          ])
          .then((o) => scoped = o);
      async.elapse(const Duration(minutes: 1));
      expect(scoped, everyElement(IntentOutcome.applied));
      expect(sentSince(before), [
        'set_state muted, mark_unread ${hex('11')}, '
            'mark_through ${hex('12')}, mark_through ${hex('13')}',
        'set_state muted',
        'mark_read ${hex('10')}',
      ]);
    });
  });

  test('a dropped connection is retried for as long as it takes; an '
      'answer that never names a mark is given up on, and the next goes', () {
    fakeAsync((async) {
      relay.put(channelRow('general', at: 1));
      final store = open(random: _TopRandom());
      store.sync();
      async.flushMicrotasks();

      List<IntentOutcome>? dropped, stuck, after;
      relay.thrown.addAll(
        List.filled(5, const SocketException('connection reset')),
      );
      store.send([mark(1)]).then((o) => dropped = o);
      async.elapse(const Duration(minutes: 1));
      expect(dropped, [IntentOutcome.applied]);
      expect(posts(), hasLength(6));

      for (var i = 0; i < 4; i++) {
        relay.queued.add(answer(['unknown']));
      }
      store.send([mark(2)]).then((o) => stuck = o);
      store.send([mark(3)]).then((o) => after = o);
      async.elapse(const Duration(minutes: 1));
      expect(stuck, [IntentOutcome.unknown]);
      expect(after, [IntentOutcome.applied]);
      expect(posts().skip(6), [
        [hex('2')],
        [hex('2')],
        [hex('2')],
        [hex('2')],
        [hex('3')],
      ]);
      expect(store.marksPending, isFalse);
    });
  });

  test('a gate that closes mid-job holds the rest, and the job resumes '
      'where it stopped', () async {
    relay.put(channelRow('general', at: 1));
    final gate = ValueNotifier(true);
    addTearDown(gate.dispose);
    final store = open(gates: [gate]);
    await store.sync();

    relay.hold = Completer<void>();
    final sent = store.send([
      for (var i = 0; i < 150; i++) ReadIntent.markRead('general', hex('a')),
    ]);
    await pumpEventQueue();
    expect(posts(), hasLength(1));
    gate.value = false;
    relay.hold!.complete();
    await pumpEventQueue();
    expect([for (final post in posts()) post.length], [100]);
    expect(store.marksPending, isTrue);

    gate.value = true;
    expect(await sent, everyElement(IntentOutcome.applied));
    expect([for (final post in posts()) post.length], [100, 50]);
  });

  test('a resend waits for a gate that closed meanwhile', () {
    fakeAsync((async) {
      relay.put(channelRow('general', at: 1));
      final gate = ValueNotifier(true);
      final store = open(gates: [gate], random: _TopRandom());
      store.sync();
      async.flushMicrotasks();

      List<IntentOutcome>? outcomes;
      relay.queued.add(answer(['unknown']));
      store.send([mark(1)]).then((o) => outcomes = o);
      async.flushMicrotasks();
      gate.value = false;
      async.elapse(const Duration(minutes: 1));
      expect(posts(), hasLength(1));
      expect(outcomes, isNull);

      gate.value = true;
      async.flushMicrotasks();
      expect(outcomes, [IntentOutcome.applied]);
      expect(posts(), [
        [hex('1')],
        [hex('1')],
      ]);
      gate.dispose();
    });
  });

  test('a trigger cuts short a write backoff of ours, never one the relay '
      'asked for', () {
    fakeAsync((async) {
      relay.put(channelRow('general', at: 1));
      final store = open(random: _TopRandom());
      store.sync();
      async.flushMicrotasks();

      for (final (status, headers, woken) in [
        (503, <String, String>{}, true),
        (429, {'retry-after': '30'}, false),
      ]) {
        final before = posts().length;
        relay.queued.add(http.Response('', status, headers: headers));
        store.send([mark(1)]);
        async.flushMicrotasks();
        expect(posts(), hasLength(before + 1), reason: '$status');
        store.sync();
        async.flushMicrotasks();
        expect(posts(), hasLength(before + (woken ? 2 : 1)));
        async.elapse(const Duration(seconds: 30));
        expect(posts(), hasLength(before + 2), reason: '$status');
      }
    });
  });

  test('a refused write asks the store and pauses until the next trigger, '
      'without giving up', () {
    fakeAsync((async) {
      relay.put(channelRow('general', at: 1));
      var refused = 0;
      final store = open(onRefused: () => refused++);
      store.sync();
      async.flushMicrotasks();

      List<IntentOutcome>? outcomes;
      relay.queued.add(http.Response('', 404));
      store.send([mark(1)]).then((o) => outcomes = o);
      async.elapse(const Duration(minutes: 10));
      expect(refused, 1);
      expect(posts(), hasLength(1));
      expect(outcomes, isNull);
      expect(store.marksPending, isTrue);

      // A mark asked for meanwhile waits too.
      List<IntentOutcome>? later;
      store.send([mark(2)]).then((o) => later = o);
      async.flushMicrotasks();
      expect(posts(), hasLength(1));

      store.sync();
      async.flushMicrotasks();
      expect(outcomes, [IntentOutcome.applied]);
      expect(later, [IntentOutcome.applied]);
      expect(posts(), [
        [hex('1')],
        [hex('1')],
        [hex('2')],
      ]);
      expect(refused, 1);
    });
  });

  test('a refusal settles only what the refused read covered: a write '
      'applied while it was out reads once discovery confirms access, and '
      'not before', () {
    fakeAsync((async) {
      relay.put(channelRow('general', at: 1));
      final activity = client().activity;
      Completer<void>? refuse;
      var refused = 0;
      final store = open(
        onRefused: () => refused++,
        read: ({since, before}) async {
          if (refuse case final gate?) {
            refuse = null;
            await gate.future;
            throw const BuzzV1Exception(404, code: 'not_found');
          }
          return activity(since: since, before: before);
        },
      );
      store.sync();
      async.flushMicrotasks();
      List<String> reads() => [
        for (final r in relay.requests)
          if (r.method == 'GET') r.url.query,
      ];
      final before = reads().length;
      final marker = relay.marker;

      // A read goes out; a write applies meanwhile; then the read is
      // refused.
      final gate = refuse = Completer<void>();
      store.sync();
      async.flushMicrotasks();
      List<IntentOutcome>? outcomes;
      store.send([mark(1)]).then((o) => outcomes = o);
      async.flushMicrotasks();
      expect(outcomes, [IntentOutcome.applied]);
      gate.complete();
      async.flushMicrotasks();
      expect(refused, 1);

      // Nothing asks the relay again before discovery answers.
      async.elapse(const Duration(minutes: 10));
      expect(reads().skip(before), isEmpty);

      store.accessConfirmed();
      async.flushMicrotasks();
      expect(reads().skip(before), ['since=$marker']);
      store.accessConfirmed();
      async.flushMicrotasks();
      expect(reads().skip(before), hasLength(1));

      // An access change forgets the wait for discovery with the list.
      refuse = Completer<void>()..complete();
      store.sync();
      async.flushMicrotasks();
      expect(store.awaitingAccess, isTrue);
      store.clear();
      expect(store.awaitingAccess, isFalse);
    });
  });

  test('access confirmed without a pump reads nothing, even past a retry '
      'that was armed, until a write applies', () {
    fakeAsync((async) {
      relay.put(channelRow('general', at: 1));
      final activity = client().activity;
      Object? failure;
      Completer<void>? refuse;
      final store = open(
        random: _TopRandom(),
        read: ({since, before}) async {
          if (failure case final error?) {
            failure = null;
            throw error;
          }
          if (refuse case final gate?) {
            refuse = null;
            await gate.future;
            throw const BuzzV1Exception(404, code: 'not_found');
          }
          return activity(since: since, before: before);
        },
      );
      store.sync();
      async.flushMicrotasks();
      int gets() => relay.requests.where((r) => r.method == 'GET').length;

      // A read fails and arms its retry.
      failure = const SocketException('offline');
      store.sync();
      async.flushMicrotasks();
      expect(store.retryAt, isNotNull);

      // A trigger reads at once; a write applies while it is out; then the
      // read is refused, so the write's follow-up is still owed.
      final gate = refuse = Completer<void>();
      store.sync();
      async.elapse(store.retryAt!.difference(clock.now()));
      List<IntentOutcome>? first;
      store.send([mark(1)]).then((o) => first = o);
      async.flushMicrotasks();
      expect(first, [IntentOutcome.applied]);
      gate.complete();
      async.flushMicrotasks();
      expect(store.awaitingAccess, isTrue);
      final before = gets();

      // Confirmed during a resume, as the provider does.
      store
        ..pause()
        ..unpause()
        ..accessConfirmed(pump: false);
      expect(store.awaitingAccess, isFalse);
      async.elapse(const Duration(minutes: 10));
      expect(gets(), before);

      // A write that applies now reads the follow-up.
      List<IntentOutcome>? second;
      store.send([mark(2)]).then((o) => second = o);
      async.flushMicrotasks();
      expect(second, [IntentOutcome.applied]);
      expect(gets(), before + 1);
    });
  });

  test('a malformed page with a write applied while it was out reads once '
      'more; a second with nothing newer owed stops', () {
    fakeAsync((async) {
      relay.put(channelRow('general', at: 1));
      final activity = client().activity;
      Completer<void>? slow;
      var malformed = 0;
      var calls = 0;
      final store = open(
        read: ({since, before}) async {
          calls++;
          if (slow case final gate?) {
            slow = null;
            await gate.future;
          }
          if (malformed > 0) {
            malformed--;
            throw const FormatException('rows');
          }
          return activity(since: since, before: before);
        },
      );
      store.sync();
      async.flushMicrotasks();
      expect(calls, 1);

      malformed = 2;
      final gate = slow = Completer<void>();
      store.sync();
      async.flushMicrotasks();
      store.send([mark(1)]);
      async.flushMicrotasks();
      gate.complete();
      async.flushMicrotasks();
      expect(calls, 3);
      expect(store.state.status, ActivityStatus.stale);
      async.elapse(const Duration(minutes: 10));
      expect(calls, 3);
    });
  });

  test('a store callback that throws neither strands the head job nor '
      'sends settled marks again', () async {
    relay.put(channelRow('general', at: 1, unread: true));
    final storage = _SaveFailingStorage();
    final store = ActivityStore(
      read: client().activity,
      write: client().readState,
      storage: storage,
      awaitCarryover: false,
      flags: flags,
    );
    addTearDown(store.dispose);
    await store.sync();

    // Saving the echoed row throws.
    storage.failSaves = true;
    relay.queued.add(answer(['applied'], rows: [channelRow('general', at: 1)]));
    expect(await store.send([mark(1)]), [IntentOutcome.applied]);
    expect(await store.send([mark(2)]), [IntentOutcome.applied]);
    expect(posts(), [
      [hex('1')],
      [hex('2')],
    ]);
    expect(store.marksPending, isFalse);
  });

  test('a mark held behind an unknown one in its scope stays held across '
      'a gate pause', () {
    fakeAsync((async) {
      relay.put(channelRow('general', at: 1));
      final gate = ValueNotifier(true);
      final store = open(gates: [gate], random: _TopRandom());
      store.sync();
      async.flushMicrotasks();

      List<IntentOutcome>? outcomes;
      relay.queued.add(answer(['unknown', 'applied']));
      store
          .send([
            ReadIntent.markUnread('general', messageId: hex('1')),
            ReadIntent.markRead('general', hex('2')),
            ReadIntent.markThrough('random', hex('3')),
          ])
          .then((o) => outcomes = o);
      async.flushMicrotasks();
      gate.value = false;
      async.elapse(const Duration(minutes: 1));
      gate.value = true;
      async.elapse(const Duration(minutes: 1));
      expect(outcomes, everyElement(IntentOutcome.applied));
      expect(posts(), [
        [hex('1'), hex('3')],
        [hex('1')],
        [hex('2')],
      ]);
      gate.dispose();
    });
  });

  test('a response that settles any mark starts the resends again, so a '
      'batch the relay commits a prefix of keeps going', () {
    fakeAsync((async) {
      relay.put(channelRow('general', at: 1));
      final store = open(random: _TopRandom());
      store.sync();
      async.flushMicrotasks();

      for (var left = 5; left > 0; left--) {
        relay.queuedWrites.add(
          answer(['applied', for (var i = 1; i < left; i++) 'unknown']),
        );
      }
      List<IntentOutcome>? outcomes;
      store
          .send([
            for (var i = 0; i < 5; i++)
              ReadIntent.markThrough('c$i', hex('$i')),
          ])
          .then((o) => outcomes = o);
      async.elapse(const Duration(minutes: 5));
      expect(outcomes, everyElement(IntentOutcome.applied));
      expect([for (final post in posts()) post.length], [5, 4, 3, 2, 1]);
    });
  });

  test('a later mark backing off never holds back the read owed for one '
      'applied', () {
    fakeAsync((async) {
      relay.put(channelRow('general', at: 1));
      final store = open(random: _TopRandom());
      store.sync();
      async.flushMicrotasks();
      int gets() => relay.requests.where((r) => r.method == 'GET').length;
      final before = gets();

      relay.queuedWrites.addAll([
        answer(['applied']),
        for (var i = 0; i < 5; i++) http.Response('', 503),
      ]);
      store.send([mark(1)]);
      store.send([ReadIntent.markThrough('random', hex('2'))]);
      async.elapse(const Duration(seconds: 1));
      expect(store.marksPending, isTrue);
      expect(gets(), before + 1);
    });
  });

  test('an echo older than a list read applied while its write was out is '
      'not applied', () async {
    relay.put(channelRow('general', at: 1, unread: true));
    final posting = Completer<void>();
    final store = ActivityStore(
      awaitCarryover: false,
      read: client().activity,
      write: (intents) async {
        await posting.future;
        return client().readState(intents);
      },
      storage: storage,
      flags: flags,
    );
    addTearDown(store.dispose);
    await store.sync();

    final sent = store.send([mark(1)]);
    await pumpEventQueue();
    // Another device marks it unread again while the write is out.
    relay.put(channelRow('general', at: 2, unread: true));
    await store.sync();
    expect(store.state.rows['channel:general']!.at, 2);

    relay.queued.add(answer(['applied'], rows: [channelRow('general', at: 1)]));
    posting.complete();
    expect(await sent, [IntentOutcome.applied]);
    await pumpEventQueue();
    expect(store.state.rows['channel:general']!.at, 2);
    expect(store.state.rows['channel:general']!.unread, isTrue);
  });

  test(
    'an echo is held, not saved; the saved marker predates the write',
    () async {
      relay.put(channelRow('general', at: 1, unread: true));
      final store = open();
      await store.sync();
      final saves = storage.saves;

      relay.queued.add(
        answer(['applied'], rows: [channelRow('general', at: 1)]),
      );
      expect(await store.send([mark(1)]), [IntentOutcome.applied]);
      await pumpEventQueue();
      expect(store.state.rows['channel:general']!.unread, isFalse);
      expect(storage.saves, saves);
    },
  );

  test('marks sent while paused are held, with no request, until '
      'unpause', () {
    fakeAsync((async) {
      relay.put(channelRow('general', at: 1, unread: true));
      final store = open();
      store.sync();
      async.flushMicrotasks();
      store.pause();

      List<IntentOutcome>? outcomes;
      store.send([mark(1)]).then((o) => outcomes = o);
      async.elapse(const Duration(minutes: 10));
      expect(posts(), isEmpty);
      expect(outcomes, isNull);

      store.unpause();
      async.flushMicrotasks();
      expect(posts(), hasLength(1));
      expect(outcomes, [IntentOutcome.applied]);
    });
  });

  test('a mark dropped unsent at a pause goes out at once on unpause, '
      'with no backoff', () {
    fakeAsync((async) {
      relay.put(channelRow('general', at: 1, unread: true));
      final send = client().readState;
      late final ActivityStore store;
      Completer<void>? headers;
      store = open(
        // A hosted client waits for sign-in headers, then sends only if
        // the store is not paused.
        write: (intents) async {
          if (headers case final gate?) await gate.future;
          if (store.paused) throw HostedRequestExpired();
          return send(intents);
        },
      );
      store.sync();
      async.flushMicrotasks();

      headers = Completer();
      List<IntentOutcome>? outcomes;
      store.send([mark(1)]).then((o) => outcomes = o);
      async.flushMicrotasks();
      store.pause();
      headers.complete();
      headers = null;
      async.flushMicrotasks();
      expect(posts(), isEmpty);
      expect(outcomes, isNull);

      store.unpause();
      async.flushMicrotasks();
      expect(posts(), hasLength(1));
      expect(outcomes, [IntentOutcome.applied]);
    });
  });
}
