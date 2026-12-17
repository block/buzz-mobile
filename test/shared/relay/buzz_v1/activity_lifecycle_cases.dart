part of 'activity_provider_test.dart';

void _lifecycleCases() {
  test('another relay gets its own discovery and saved list', () async {
    final container = start();
    await pumpEventQueue();
    final first = activityStorageKey(_keys.public, 'https://relay.example.org');
    expect(saved[first], isNotNull);

    config.switchTo('https://other.example.org');
    container.read(buzzV1ActivityProvider);
    await pumpEventQueue();

    expect(discovered.last, Uri.parse('https://other.example.org'));
    expect(
      saved[activityStorageKey(_keys.public, 'https://other.example.org')],
      isNotNull,
    );
    // The first relay's list stays for when the person switches back.
    expect(saved[first], isNotNull);

    // Another account on the first relay never sees the first one's list.
    final other = nostr.Keys.generate();
    config.switchTo('https://relay.example.org', nsec: other.nsec);
    container.read(buzzV1ActivityProvider);
    await pumpEventQueue();
    expect(container.read(buzzV1ActivityProvider)!.rows, isEmpty);
    expect(
      saved[activityStorageKey(other.public, 'https://relay.example.org')],
      isNull,
    );
  });

  test('a resume after the session dropped reads once, when it reconnects, '
      'without the reconnect wait', () {
    fakeAsync((async) {
      start();
      async.flushMicrotasks();
      expect(queries(), ['limit=500']);

      // Past the background grace the session closes.
      lifecycle.set(AppLifecycleState.paused);
      session.set(SessionStatus.disconnected);
      async.elapse(const Duration(minutes: 1));
      lifecycle.set(AppLifecycleState.resumed);
      session.set(SessionStatus.reconnecting);
      async.flushMicrotasks();
      expect(queries(), hasLength(1));

      session.set(SessionStatus.connected);
      async.flushMicrotasks();
      expect(queries(), hasLength(2));
      async.elapse(const Duration(seconds: 10));
      expect(queries(), hasLength(2));
      expect(queries().last, startsWith('since='));
    });
  });

  test('a resume with the session still connected reads once', () {
    fakeAsync((async) {
      start();
      async.flushMicrotasks();
      lifecycle.set(AppLifecycleState.paused);
      lifecycle.set(AppLifecycleState.resumed);
      async.flushMicrotasks();
      expect(queries(), hasLength(2));
      async.elapse(const Duration(seconds: 10));
      expect(queries(), hasLength(2));
    });
  });

  test('a reconnect wait still running when the app backgrounds reads '
      'nothing', () {
    fakeAsync((async) {
      start();
      async.flushMicrotasks();
      session.set(SessionStatus.reconnecting);
      session.set(SessionStatus.connected);
      async.flushMicrotasks();
      lifecycle.set(AppLifecycleState.paused);
      async.elapse(const Duration(seconds: 10));
      expect(queries(), hasLength(1));
    });
  });

  test('a relay that refuses its NIP-11 document for good is not asked again '
      'until it reconnects', () {
    fakeAsync((async) {
      advertised = Nip11StatusException(
        404,
        Uri.parse('https://relay.example.org/'),
      );
      final container = start();
      async.flushMicrotasks();
      async.elapse(const Duration(minutes: 30));
      container.read(buzzV1ActivityProvider.notifier).syncActivity();
      async.flushMicrotasks();
      expect(discovered, hasLength(1));

      advertised = true;
      session.set(SessionStatus.reconnecting);
      session.set(SessionStatus.connected);
      async.elapse(const Duration(seconds: 10));
      expect(discovered, hasLength(2));
      expect(queries(), ['limit=500']);
    });
  });

  test('a relay that refuses its NIP-11 document to this account waits for '
      'the next trigger, not a reconnect', () {
    fakeAsync((async) {
      advertised = Nip11StatusException(
        401,
        Uri.parse('https://relay.example.org/'),
      );
      final container = start();
      async.flushMicrotasks();
      async.elapse(const Duration(minutes: 30));
      expect(discovered, hasLength(1));

      advertised = true;
      container.read(buzzV1ActivityProvider.notifier).syncActivity();
      async.flushMicrotasks();
      expect(discovered, hasLength(2));
      expect(queries(), ['limit=500']);
    });
  });

  test('a connection made in the background reads nothing until the '
      'resume', () {
    fakeAsync((async) {
      start();
      async.flushMicrotasks();
      lifecycle.set(AppLifecycleState.paused);
      session.set(SessionStatus.disconnected);
      session.set(SessionStatus.connected);
      async.elapse(const Duration(seconds: 10));
      expect(queries(), hasLength(1));

      lifecycle.set(AppLifecycleState.resumed);
      async.flushMicrotasks();
      expect(queries(), hasLength(2));
    });
  });

  test('a first connection made in the background waits for the '
      'resume', () {
    fakeAsync((async) {
      session.status = SessionStatus.disconnected;
      advertised = AccountFailure.signedOut;
      start();
      async.flushMicrotasks();
      expect(discovered, hasLength(1));

      advertised = true;
      lifecycle.set(AppLifecycleState.paused);
      session.set(SessionStatus.connected);
      async.elapse(const Duration(seconds: 10));
      expect(discovered, hasLength(1));

      lifecycle.set(AppLifecycleState.resumed);
      async.flushMicrotasks();
      expect(discovered, hasLength(2));
      expect(queries(), ['limit=500']);
    });
  });

  test('a relay whose NIP-11 document is gone when a refusal asks again '
      'goes dark', () {
    fakeAsync((async) {
      final container = start();
      async.flushMicrotasks();
      expect(container.read(buzzV1ActivityProvider), isNotNull);

      advertised = Nip11StatusException(
        404,
        Uri.parse('https://relay.example.org/'),
      );
      relay.queued.add(http.Response('', 403));
      container.read(buzzV1ActivityProvider.notifier).syncActivity();
      async.flushMicrotasks();
      expect(discovered, hasLength(2));
      expect(container.read(buzzV1ActivityProvider), isNull);
    });
  });

  test('marks that open the store start its first list read', () {
    fakeAsync((async) {
      // The store failed to open at start, so nothing has read.
      failNextTransport = true;
      final container = start();
      settled.set(true);
      async.flushMicrotasks();
      expect(relay.requests, isEmpty);

      List<IntentOutcome>? outcomes;
      container
          .read(buzzV1ActivityProvider.notifier)
          .sendReadState([ReadIntent.markThrough('general', hex('1'))])
          .then((o) => outcomes = o);
      async.flushMicrotasks();
      expect(queries().first, 'limit=500');
      expect(outcomes, [IntentOutcome.applied]);
    });
  });

  test('marks sent while the store is still opening share its first read', () {
    fakeAsync((async) {
      discoveryHold = Completer();
      final container = start();
      settled.set(true);
      async.flushMicrotasks();

      List<IntentOutcome>? outcomes;
      container
          .read(buzzV1ActivityProvider.notifier)
          .sendReadState([ReadIntent.markThrough('general', hex('1'))])
          .then((o) => outcomes = o);
      async.flushMicrotasks();
      discoveryHold!.complete();
      async.flushMicrotasks();
      // The read the start asked for, the mark, and the read it owes.
      expect(queries(), ['limit=500', '', startsWith('since=')]);
      expect(outcomes, [IntentOutcome.applied]);
    });
  });

  test('marks sent in the background are held, with no request, until the '
      'resume', () {
    fakeAsync((async) {
      lifecycle.initial = AppLifecycleState.paused;
      final container = start();
      settled.set(true);
      async.flushMicrotasks();

      List<IntentOutcome>? outcomes;
      container
          .read(buzzV1ActivityProvider.notifier)
          .sendReadState([ReadIntent.markThrough('general', hex('1'))])
          .then((o) => outcomes = o);
      async.elapse(const Duration(minutes: 10));
      expect(relay.requests, isEmpty);
      // Not even NIP-11: discovery waits for the foreground too.
      expect(discovered, isEmpty);
      expect(outcomes, isNull);

      lifecycle.set(AppLifecycleState.resumed);
      async.flushMicrotasks();
      expect(discovered, hasLength(1));
      expect(queries().first, 'limit=500');
      expect(outcomes, [IntentOutcome.applied]);
    });
  });

  test('a mark whose discovery the app leaves before it answers is held '
      'until the resume', () async {
    final container = start();
    settled.set(true);
    // The first discovery is still out when the app leaves, and is dropped
    // unsent, as the hosted client drops one waiting on sign-in.
    discoveryHold = Completer<void>();
    advertised = HostedRequestExpired();
    await pumpEventQueue();
    List<IntentOutcome>? outcomes;
    unawaited(
      container
          .read(buzzV1ActivityProvider.notifier)
          .sendReadState([ReadIntent.markThrough('general', hex('1'))])
          .then((o) => outcomes = o),
    );
    await pumpEventQueue();
    lifecycle.set(AppLifecycleState.paused);
    await pumpEventQueue();
    discoveryHold!.complete();
    discoveryHold = null;
    await pumpEventQueue();
    expect(outcomes, isNull);
    expect(discovered, hasLength(1));

    advertised = true;
    lifecycle.set(AppLifecycleState.resumed);
    await pumpEventQueue();
    expect(outcomes, [IntentOutcome.applied]);
  });

  test('a store opened by a discovery that answers after the app left sends '
      'and reads nothing until the resume', () async {
    // The start's discovery fails, so the mark's own call discovers again.
    advertised = Nip11StatusException(
      503,
      Uri.parse('https://relay.example.org'),
    );
    final container = start();
    settled.set(true);
    await pumpEventQueue();
    advertised = true;
    discoveryHold = Completer<void>();
    List<IntentOutcome>? outcomes;
    unawaited(
      container
          .read(buzzV1ActivityProvider.notifier)
          .sendReadState([ReadIntent.markThrough('general', hex('1'))])
          .then((o) => outcomes = o),
    );
    await pumpEventQueue();
    expect(discovered, hasLength(2));
    lifecycle.set(AppLifecycleState.paused);
    await pumpEventQueue();
    // Discovery says the relay offers `buzz_v1`: the store opens, paused.
    discoveryHold!.complete();
    discoveryHold = null;
    await pumpEventQueue();
    expect(relay.requests, isEmpty);
    expect(outcomes, isNull);

    lifecycle.set(AppLifecycleState.resumed);
    await pumpEventQueue();
    expect(outcomes, [IntentOutcome.applied]);
  });

  test('marks go to the relay in the order they were made, even when the '
      'first one\'s discovery is dropped by a background move', () async {
    final container = start();
    settled.set(true);
    discoveryHold = Completer<void>();
    advertised = HostedRequestExpired();
    await pumpEventQueue();
    final notifier = container.read(buzzV1ActivityProvider.notifier);
    // A is made while discovery is out; B once the app has left.
    final first = notifier.sendReadState([
      ReadIntent.markThrough('general', hex('1')),
    ]);
    await pumpEventQueue();
    lifecycle.set(AppLifecycleState.paused);
    await pumpEventQueue();
    final second = notifier.sendReadState([
      ReadIntent.markThrough('general', hex('2')),
    ]);
    await pumpEventQueue();
    discoveryHold!.complete();
    discoveryHold = null;
    await pumpEventQueue();
    expect(relay.intents, isEmpty);

    advertised = true;
    lifecycle.set(AppLifecycleState.resumed);
    expect(await first, [IntentOutcome.applied]);
    expect(await second, [IntentOutcome.applied]);
    expect(
      [for (final i in relay.intents) (i as Map)['message_id']],
      [hex('1'), hex('2')],
    );
  });

  test('marks already waiting when a foreground discovery fails share its '
      'outcome; a mark made after it discovers again', () async {
    final container = start();
    discoveryHold = Completer<void>();
    advertised = Nip11StatusException(
      503,
      Uri.parse('https://relay.example.org'),
    );
    await pumpEventQueue();
    expect(discovered, hasLength(1));
    final notifier = container.read(buzzV1ActivityProvider.notifier);
    final waiting = [
      for (var i = 1; i <= 3; i++)
        notifier.sendReadState([ReadIntent.markThrough('general', hex('$i'))]),
    ];
    await pumpEventQueue();
    discoveryHold!.complete();
    discoveryHold = null;
    for (final sent in waiting) {
      expect(await sent, [IntentOutcome.unknown]);
    }
    expect(discovered, hasLength(1));

    advertised = true;
    final later = notifier.sendReadState([
      ReadIntent.markThrough('general', hex('4')),
    ]);
    settled.set(true);
    expect(await later, [IntentOutcome.applied]);
    expect(discovered, hasLength(2));
  });

  test(
    'marks waiting on a discovery the app left and came back from '
    'discover again when it fails in transit, rather than share its outcome',
    () async {
      final container = start();
      discoveryHold = Completer<void>();
      advertised = Exception('offline');
      await pumpEventQueue();
      final notifier = container.read(buzzV1ActivityProvider.notifier);
      final waiting = [
        for (var i = 1; i <= 2; i++)
          notifier.sendReadState([
            ReadIntent.markThrough('general', hex('$i')),
          ]),
      ];
      await pumpEventQueue();
      lifecycle
        ..set(AppLifecycleState.paused)
        ..set(AppLifecycleState.resumed);
      await pumpEventQueue();
      advertised = true;
      discoveryHold!.complete();
      discoveryHold = null;
      settled.set(true);
      for (final sent in waiting) {
        expect(await sent, [IntentOutcome.applied]);
      }
      expect(discovered, hasLength(2));
    },
  );

  test('a mark sends what it was given, even if the caller then reuses its '
      'list', () async {
    final container = start();
    settled.set(true);
    discoveryHold = Completer<void>();
    await pumpEventQueue();
    final intents = [ReadIntent.markThrough('general', hex('1'))];
    final sent = container
        .read(buzzV1ActivityProvider.notifier)
        .sendReadState(intents);
    intents.clear();
    discoveryHold!.complete();
    discoveryHold = null;
    expect(await sent, [IntentOutcome.applied]);
    expect(relay.intents, hasLength(1));
  });

  test('a mark waiting in the background for discovery completes as unknown '
      'as soon as discovery finds the relay offers nothing', () async {
    final container = start();
    discoveryHold = Completer<void>();
    advertised = false;
    await pumpEventQueue();
    lifecycle.set(AppLifecycleState.paused);
    await pumpEventQueue();
    List<IntentOutcome>? outcomes;
    unawaited(
      container
          .read(buzzV1ActivityProvider.notifier)
          .sendReadState([ReadIntent.markThrough('general', hex('1'))])
          .then((o) => outcomes = o),
    );
    await pumpEventQueue();
    discoveryHold!.complete();
    discoveryHold = null;
    await pumpEventQueue();
    expect(outcomes, [IntentOutcome.unknown]);
  });

  test('a mark waiting in the background for discovery completes as unknown '
      'as soon as discovery finds no NIP-11 document', () async {
    final container = start();
    discoveryHold = Completer<void>();
    advertised = Nip11StatusException(
      404,
      Uri.parse('https://relay.example.org'),
    );
    await pumpEventQueue();
    lifecycle.set(AppLifecycleState.paused);
    await pumpEventQueue();
    List<IntentOutcome>? outcomes;
    unawaited(
      container
          .read(buzzV1ActivityProvider.notifier)
          .sendReadState([ReadIntent.markThrough('general', hex('1'))])
          .then((o) => outcomes = o),
    );
    await pumpEventQueue();
    discoveryHold!.complete();
    discoveryHold = null;
    await pumpEventQueue();
    expect(outcomes, [IntentOutcome.unknown]);
  });

  test('a mark held in the background for discovery completes as unknown '
      'when the provider goes', () async {
    lifecycle.initial = AppLifecycleState.paused;
    final container = start();
    await pumpEventQueue();
    final sent = container.read(buzzV1ActivityProvider.notifier).sendReadState([
      ReadIntent.markThrough('general', hex('1')),
    ]);
    await pumpEventQueue();
    container.dispose();
    expect(await sent, [IntentOutcome.unknown]);
    expect(discovered, isEmpty);
  });

  test('a refusal that lands after the app backgrounds asks discovery again '
      'only at the resume', () async {
    final container = start();
    await pumpEventQueue();
    expect(discovered, hasLength(1));

    // The resume's read is out when the app leaves again, then refused.
    relay
      ..hold = Completer<void>()
      ..queued.add(http.Response('', 403));
    lifecycle
      ..set(AppLifecycleState.paused)
      ..set(AppLifecycleState.resumed);
    await pumpEventQueue();
    lifecycle.set(AppLifecycleState.paused);
    relay.hold!.complete();
    relay.hold = null;
    await pumpEventQueue();
    expect(
      container.read(buzzV1ActivityProvider)!.status,
      ActivityStatus.stale,
    );
    expect(discovered, hasLength(1));

    lifecycle.set(AppLifecycleState.resumed);
    await pumpEventQueue();
    expect(discovered, hasLength(2));
    expect(
      container.read(buzzV1ActivityProvider)!.status,
      ActivityStatus.ready,
    );
  });

  test('an app started in the background reads nothing until it comes to '
      'the foreground', () {
    fakeAsync((async) {
      lifecycle.initial = AppLifecycleState.paused;
      start();
      async.elapse(const Duration(minutes: 1));
      expect(discovered, isEmpty);

      lifecycle.set(AppLifecycleState.resumed);
      async.flushMicrotasks();
      expect(discovered, hasLength(1));
      expect(queries(), ['limit=500']);
    });
  });

  test('a discovery retry waiting when the app backgrounds runs on the '
      'resume instead', () {
    fakeAsync((async) {
      advertised = Nip11StatusException(
        503,
        Uri.parse('https://relay.example.org/'),
      );
      start();
      async.flushMicrotasks();
      lifecycle.set(AppLifecycleState.paused);
      async.elapse(const Duration(minutes: 10));
      expect(discovered, hasLength(1));

      advertised = true;
      lifecycle.set(AppLifecycleState.resumed);
      async.flushMicrotasks();
      expect(discovered, hasLength(2));
    });
  });

  test('a restriction retires discovery before a read can start', () async {
    discoveryHold = Completer();
    final container = start();
    await container.pump();
    final canSend = discoveryCanSend!;
    await container.read(ageSignalProvider.notifier).request();
    await container.pump();
    expect(canSend(), isFalse);
    discoveryHold!.complete();
    await container.pump();
    expect(transports, 0);
  });

  test('a discovery still waiting to go out when the app backgrounds is held '
      'back, and may go again on the resume', () {
    fakeAsync((async) {
      discoveryHold = Completer();
      start();
      async.flushMicrotasks();
      final canSend = discoveryCanSend!;
      expect(canSend(), isTrue);
      lifecycle.set(AppLifecycleState.paused);
      expect(canSend(), isFalse);
      lifecycle.set(AppLifecycleState.resumed);
      expect(canSend(), isTrue);
    });
  });

  test('a discovery that answers after the app backgrounds starts no read '
      'until the resume', () {
    fakeAsync((async) {
      discoveryHold = Completer();
      start();
      async.flushMicrotasks();
      expect(discovered, hasLength(1));
      lifecycle.set(AppLifecycleState.paused);
      discoveryHold!.complete();
      async.elapse(const Duration(minutes: 10));
      expect(relay.requests, isEmpty);

      lifecycle.set(AppLifecycleState.resumed);
      async.flushMicrotasks();
      expect(queries(), ['limit=500']);
    });
  });

  test('a discovery that fails after the app backgrounds is not retried '
      'until the resume', () {
    fakeAsync((async) {
      discoveryHold = Completer();
      advertised = Nip11StatusException(
        503,
        Uri.parse('https://relay.example.org/'),
      );
      start();
      async.flushMicrotasks();
      lifecycle.set(AppLifecycleState.paused);
      discoveryHold!.complete();
      async.flushMicrotasks();
      // No retry waits to run.
      expect(async.pendingTimers, isEmpty);
      async.elapse(const Duration(minutes: 10));
      expect(discovered, hasLength(1));

      discoveryHold = null;
      advertised = true;
      lifecycle.set(AppLifecycleState.resumed);
      async.flushMicrotasks();
      expect(discovered, hasLength(2));
    });
  });

  test('the store\'s retry is dropped in the background; the resume reads '
      'once', () {
    fakeAsync((async) {
      relay.queued.add(http.Response('', 503));
      start();
      async.flushMicrotasks();
      expect(relay.requests, hasLength(1));
      lifecycle.set(AppLifecycleState.paused);
      async.elapse(const Duration(minutes: 10));
      expect(relay.requests, hasLength(1));

      lifecycle.set(AppLifecycleState.resumed);
      async.flushMicrotasks();
      expect(relay.requests, hasLength(2));
    });
  });

  test('a NIP-11 document that isn\'t JSON waits for the next trigger', () {
    fakeAsync((async) {
      advertised = const FormatException('not JSON');
      start();
      async.flushMicrotasks();
      async.elapse(const Duration(minutes: 30));
      expect(discovered, hasLength(1));
    });
  });

  test('a NIP-11 status that may clear by itself is asked again by '
      'itself', () {
    fakeAsync((async) {
      advertised = Nip11StatusException(
        503,
        Uri.parse('https://relay.example.org/'),
      );
      start();
      async.flushMicrotasks();
      async.elapse(const Duration(milliseconds: 6250));
      expect(discovered, hasLength(2));
    });
  });

  test('discovery for an account signed out waits for the next trigger', () {
    fakeAsync((async) {
      advertised = AccountFailure.signedOut;
      final container = start();
      async.flushMicrotasks();
      async.elapse(const Duration(minutes: 30));
      expect(discovered, hasLength(1));

      advertised = true;
      container.read(buzzV1ActivityProvider.notifier).syncActivity();
      async.flushMicrotasks();
      expect(discovered, hasLength(2));
      expect(queries(), ['limit=500']);
    });
  });
}
