import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:buzz/features/age_gate/age_signal_provider.dart';
import 'package:buzz/shared/community/community.dart';
import 'package:buzz/shared/community/community_provider.dart';
import 'package:buzz/shared/hosted/builderlab_account.dart';
import 'package:buzz/shared/hosted/hosted_relay_auth.dart';
import 'package:buzz/shared/read_state/read_state_provider.dart';
import 'package:buzz/shared/http/app_http_client.dart';
import 'package:buzz/shared/relay/buzz_v1/activity_api.dart';
import 'package:buzz/shared/relay/buzz_v1/activity_carryover.dart';
import 'package:buzz/shared/relay/buzz_v1/activity_provider.dart';
import 'package:buzz/shared/relay/buzz_v1/activity_store.dart';
import 'package:buzz/shared/relay/nip11_document.dart';
import 'package:buzz/shared/relay/relay.dart';
import 'package:buzz/shared/theme/theme_provider.dart' show savedPrefsProvider;
import 'package:fake_async/fake_async.dart';
import 'package:flutter/foundation.dart' show SynchronousFuture;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:nostr/nostr.dart' as nostr;
import 'package:shared_preferences/shared_preferences.dart';

import 'fake_buzz_v1_relay.dart';

part 'activity_lifecycle_cases.dart';

// A BIP-340 test vector key, not anyone's account.
final _keys = nostr.Keys(
  'b7e151628aed2a6abf7158809cf4f3c762e7160f38b4da56a784d9045190cfef',
);

late FakeBuzzV1Relay relay;
late Map<String, SavedActivity> saved;
late SharedPreferences prefs;
late TestLifecycle lifecycle;
late TestSession session;
late TestConfig config;
late TestSettled settled;
late TestCarrySource carry;
late List<Uri> discovered;
late int transports;
late bool failNextTransport;
Object? advertised;
Completer<void>? discoveryHold;
bool Function()? lastCanSend;
bool Function()? lastCanPost;
bool Function()? discoveryCanSend;

late _Members _members;
final other = nostr.Keys.generate();
ProviderContainer start({bool enabled = true}) {
  BuzzV1ActivitySwitch.debugEnabledOverride = enabled;
  final container = ProviderContainer(
    overrides: [
      ageSignalProvider.overrideWith(
        () => AgeSignalNotifier(
          requestSignal: () async => {'status': 'signal', 'ageUpper': 16},
        ),
      ),
      ageRestrictedNotificationPurgerProvider.overrideWithValue(() async {}),
      buzzV1ActivityStorageProvider.overrideWithValue(
        (key) => _SharedStorage(saved, key),
      ),
      savedPrefsProvider.overrideWithValue(prefs),
      communityListProvider.overrideWith(() => _members = _Members(other.nsec)),
      relayConfigProvider.overrideWith(() => config),
      appLifecycleProvider.overrideWith(() => lifecycle),
      relaySessionProvider.overrideWith(() => session),
      nipRsSettledProvider.overrideWith((ref) => ref.watch(_settledProvider)),
      _settledProvider.overrideWith(() => settled),
      buzzV1CarrySourceProvider.overrideWithValue(carry),
      buzzV1CarryChangesProvider.overrideWith((ref) => null),
      buzzV1RandomProvider.overrideWithValue(_TopRandom()),
      buzzV1DiscoveryProvider.overrideWithValue((origin, {canSend}) async {
        discovered.add(origin);
        discoveryCanSend = canSend;
        // The answer is the relay's as of this call, however long it takes.
        final answer = advertised;
        await discoveryHold?.future;
        if (answer is bool) return answer;
        throw answer!;
      }),
      hostedHttpClientFactoryProvider.overrideWithValue(({
        HttpTraffic traffic = HttpTraffic.api,
        bool Function()? canSend,
        bool Function()? canPost,
      }) {
        transports++;
        lastCanSend = canSend;
        lastCanPost = canPost;
        if (failNextTransport) {
          failNextTransport = false;
          throw StateError('no transport');
        }
        return relay.client;
      }),
    ],
  );
  addTearDown(container.dispose);
  // Held as the app root holds them.
  container
    ..listen(appLifecycleProvider, (_, _) {})
    ..listen(relaySessionProvider, (_, _) {})
    ..listen(buzzV1ActivityProvider, (_, _) {});
  return container;
}

List<String> queries() => [for (final r in relay.requests) r.url.query];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    saved = {};
    // The one-time flags are kept here.
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    relay = FakeBuzzV1Relay(pubkey: _keys.public)
      ..put(channelRow('general', at: 1, unread: true));
    lifecycle = TestLifecycle();
    session = TestSession();
    config = TestConfig(_keys.nsec);
    settled = TestSettled();
    carry = TestCarrySource();
    discovered = [];
    transports = 0;
    failNextTransport = false;
    advertised = true;
    discoveryHold = null;
    addTearDown(() => BuzzV1ActivitySwitch.debugEnabledOverride = null);
  });
  test(
    'committed leave blocks dispatch while the active config is stale',
    () async {
      final container = start();
      await pumpEventQueue();
      final allowed = lastCanSend!;
      expect(allowed(), isTrue);
      _members.leave();
      expect(allowed(), isFalse);
      expect(container.read(buzzV1ActivityProvider), isNull);
    },
  );

  test('built without the switch it sends nothing, ever', () async {
    final container = start(enabled: false);
    await pumpEventQueue();
    lifecycle.set(AppLifecycleState.paused);
    lifecycle.set(AppLifecycleState.resumed);
    session.set(SessionStatus.reconnecting);
    session.set(SessionStatus.connected);
    await container.read(buzzV1ActivityProvider.notifier).syncActivity();
    await pumpEventQueue();

    expect(container.read(buzzV1ActivityProvider), isNull);
    expect(discovered, isEmpty);
    expect(transports, 0);
    expect(relay.requests, isEmpty);
    expect(saved, isEmpty);
  });

  test('a write waiting on sign-in rechecks the snapshot gate', () async {
    start();
    settled.set(true);
    await pumpEventQueue();
    final post = lastCanPost!;
    expect(post(), isTrue);
    settled.set(false);
    expect(post(), isFalse);
    expect(lastCanSend!(), isTrue);
    settled.set(true);
    expect(post(), isTrue);
  });

  test('the relay client sends only while the store is not paused, so a '
      'request waiting on sign-in when the app leaves is dropped', () async {
    start();
    await pumpEventQueue();
    final canSend = lastCanSend!;
    expect(canSend(), isTrue);
    lifecycle.set(AppLifecycleState.paused);
    expect(canSend(), isFalse);
    lifecycle.set(AppLifecycleState.resumed);
    expect(canSend(), isTrue);
  });

  test('the relay client holds a request waiting on sign-in while a wait the '
      'relay asked for runs', () {
    fakeAsync((async) {
      final container = start();
      settled.set(true);
      async.flushMicrotasks();
      final canSend = lastCanSend!;
      relay.queuedWrites.add(
        http.Response(
          '{"error":{"code":"rate_limited","request_id":"r1"}}',
          429,
          headers: {'retry-after': '60'},
        ),
      );
      container.read(buzzV1ActivityProvider.notifier).sendReadState([
        ReadIntent.markThrough('general', hex('1')),
      ]);
      async.flushMicrotasks();
      expect(canSend(), isFalse);
      async.elapse(const Duration(seconds: 61));
      expect(canSend(), isTrue);
    });
  });

  test('a relay without buzz_v1 gets only its NIP-11 read', () async {
    advertised = false;
    final container = start();
    await pumpEventQueue();
    lifecycle.set(AppLifecycleState.paused);
    lifecycle.set(AppLifecycleState.resumed);
    await container.read(buzzV1ActivityProvider.notifier).syncActivity();
    await pumpEventQueue();

    expect(discovered, [Uri.parse('https://relay.example.org')]);
    expect(container.read(buzzV1ActivityProvider), isNull);
    expect(transports, 0);
    expect(relay.requests, isEmpty);
  });

  test('start fills the list; resume and syncActivity read since', () async {
    final container = start();
    await pumpEventQueue();

    final state = container.read(buzzV1ActivityProvider)!;
    expect(state.status, ActivityStatus.ready);
    expect(state.rows.keys, {'channel:general'});
    expect(queries(), ['limit=500']);

    // Control Center or a system alert never left the foreground.
    lifecycle.set(AppLifecycleState.inactive);
    lifecycle.set(AppLifecycleState.resumed);
    await pumpEventQueue();
    expect(queries(), hasLength(1));

    lifecycle.set(AppLifecycleState.paused);
    lifecycle.set(AppLifecycleState.resumed);
    await pumpEventQueue();
    relay.put(channelRow('random', at: 2));
    await container.read(buzzV1ActivityProvider.notifier).syncActivity();

    expect(queries(), hasLength(3));
    expect(queries().skip(1), everyElement(startsWith('since=')));
    expect(
      container.read(buzzV1ActivityProvider)!.rows.keys,
      containsAll(['channel:general', 'channel:random']),
    );
    expect(discovered, hasLength(1));
  });

  test(
    'reconnect wakes a refused write even when a retry covered the read',
    () {
      fakeAsync((async) {
        final container = start();
        settled.set(true);
        async.flushMicrotasks();
        final reader = container.read(buzzV1ActivityProvider.notifier);
        relay.queued.add(http.Response('', 503));
        reader.syncActivity();
        async.flushMicrotasks();
        relay.queuedWrites.add(http.Response('', 403));
        reader.sendReadState([ReadIntent.markThrough('general', hex('1'))]);
        async.flushMicrotasks();
        expect(relay.requests.map((r) => r.method), ['GET', 'GET', 'POST']);
        settled.set(false);
        session.set(SessionStatus.reconnecting);
        session.set(SessionStatus.connected);
        async.elapse(const Duration(seconds: 11));
        expect(relay.requests.map((r) => r.method), [
          'GET',
          'GET',
          'POST',
          'GET',
        ]);
        settled.set(true);
        async.elapse(Duration.zero);
        expect(relay.intents, hasLength(1));
      });
    },
  );

  test('a request retried during reconnect covers the jittered read', () {
    fakeAsync((async) {
      relay.queued.add(http.Response('', 503));
      start();
      async.flushMicrotasks();
      session.set(SessionStatus.reconnecting);
      session.set(SessionStatus.connected);
      async.elapse(const Duration(seconds: 11));
      expect(queries(), ['limit=500', 'limit=500']);
    });
  });

  test('a reconnect reads since after a random wait of up to 10 s', () {
    fakeAsync((async) {
      start();
      async.flushMicrotasks();
      expect(queries(), ['limit=500']);

      session.set(SessionStatus.reconnecting);
      session.set(SessionStatus.connected);
      async.flushMicrotasks();
      expect(queries(), hasLength(1));

      // The wait is drawn up to 10 s; here at its top.
      async.elapse(const Duration(milliseconds: 9999));
      expect(queries(), hasLength(1));
      async.elapse(const Duration(milliseconds: 1));
      expect(queries(), hasLength(2));
      expect(queries().last, startsWith('since='));
    });
  });

  test('discovery that failed offline runs again on the first connect', () {
    fakeAsync((async) {
      session.status = SessionStatus.connecting;
      advertised = Exception('offline');
      start();
      async.flushMicrotasks();
      expect(discovered, hasLength(1));
      expect(relay.requests, isEmpty);

      advertised = true;
      session.set(SessionStatus.connected);
      async.flushMicrotasks();

      expect(discovered, hasLength(2));
      expect(queries(), ['limit=500']);
    });
  });

  test('discovery that failed while connected runs again by itself', () {
    fakeAsync((async) {
      advertised = Exception('timeout');
      start();
      async.flushMicrotasks();
      expect(discovered, hasLength(1));

      // 5 s, plus the top of its quarter of jitter.
      async.elapse(const Duration(milliseconds: 6249));
      expect(discovered, hasLength(1));
      async.elapse(const Duration(milliseconds: 1));
      expect(discovered, hasLength(2));
      // Still failing: the next wait doubles.
      async.elapse(const Duration(milliseconds: 12499));
      expect(discovered, hasLength(2));
      advertised = true;
      async.elapse(const Duration(milliseconds: 1));
      expect(discovered, hasLength(3));
      expect(queries(), ['limit=500']);
    });
  });

  test('discovery reads NIP-11 through the hosted relay client, which checks '
      'canSend as the request goes out', () async {
    final seen = <http.BaseRequest>[];
    bool Function()? given;
    final container = ProviderContainer(
      overrides: [
        hostedHttpClientFactoryProvider.overrideWithValue(({
          HttpTraffic traffic = HttpTraffic.api,
          bool Function()? canSend,
          bool Function()? canPost,
        }) {
          given = canSend;
          return MockClient((request) async {
            seen.add(request);
            return http.Response(
              jsonEncode({
                'buzz_v1': {'version': 2, 'base_path': '/buzz/v1'},
              }),
              200,
            );
          });
        }),
      ],
    );
    addTearDown(container.dispose);

    final discover = container.read(buzzV1DiscoveryProvider);
    bool sending() => true;
    expect(
      await discover(Uri.parse('https://relay.example.org'), canSend: sending),
      isTrue,
    );
    expect(given, same(sending));
    expect(seen.single.url, Uri.parse('https://relay.example.org/'));
    expect(seen.single.headers['Accept'], 'application/nostr+json');
  });

  test('a relay that lacked buzz_v1 is asked again after it reconnects', () {
    fakeAsync((async) {
      advertised = false;
      start();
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

  test(
    'a relay address that is not http(s) leaves relay unreads off',
    () async {
      final container = start();
      await pumpEventQueue();
      relay.requests.clear();
      discovered.clear();

      config.switchTo('ftp://relay.example.org');
      expect(container.read(buzzV1ActivityProvider), isNull);
      await container.read(buzzV1ActivityProvider.notifier).syncActivity();
      await pumpEventQueue();
      expect(discovered, isEmpty);
      expect(relay.requests, isEmpty);
    },
  );

  test('a store that failed to open opens on the next trigger', () async {
    failNextTransport = true;
    final container = start();
    await pumpEventQueue();
    expect(container.read(buzzV1ActivityProvider), isNull);
    expect(relay.requests, isEmpty);

    await container.read(buzzV1ActivityProvider.notifier).syncActivity();
    await pumpEventQueue();
    expect(
      container.read(buzzV1ActivityProvider)!.status,
      ActivityStatus.ready,
    );
    expect(queries(), ['limit=500']);
  });

  test('marks wait for NIP-RS to settle, then go to the relay', () async {
    final container = start();
    await pumpEventQueue();
    final notifier = container.read(buzzV1ActivityProvider.notifier);

    final sent = notifier.sendReadState([
      ReadIntent.markThrough('general', hex('1')),
    ]);
    await pumpEventQueue();
    expect(relay.requests.where((r) => r.method == 'POST'), isEmpty);

    settled.set(true);
    expect(await sent, [IntentOutcome.applied]);
    expect(relay.intents, hasLength(1));
  });

  test('a refusal of the list read asks discovery again, and a relay that '
      'dropped buzz_v1 goes dark', () {
    fakeAsync((async) {
      final container = start();
      async.flushMicrotasks();
      final listKey = activityStorageKey(
        _keys.public,
        'https://relay.example.org',
      );
      expect(saved[listKey], isNotNull);

      void foreground() {
        lifecycle.set(AppLifecycleState.paused);
        lifecycle.set(AppLifecycleState.resumed);
        async.flushMicrotasks();
      }

      // Still advertised: the list stays, stale, for the next read.
      relay.queued.add(http.Response('', 404));
      foreground();
      expect(discovered, hasLength(2));
      expect(
        container.read(buzzV1ActivityProvider)!.status,
        ActivityStatus.stale,
      );

      // A discovery that can't answer is asked again by the next trigger.
      advertised = Exception('offline');
      relay.queued.add(http.Response('', 404));
      foreground();
      expect(discovered, hasLength(3));
      advertised = false;
      foreground();
      expect(discovered, hasLength(4));

      // No longer advertised: nothing stale lingers, and nothing is read.
      expect(container.read(buzzV1ActivityProvider), isNull);
      expect(saved[listKey], isNull);
      final requests = relay.requests.length;
      foreground();
      expect(relay.requests, hasLength(requests));
      List<IntentOutcome>? outcomes;
      container
          .read(buzzV1ActivityProvider.notifier)
          .sendReadState([ReadIntent.markThrough('general', hex('1'))])
          .then((value) => outcomes = value);
      async.flushMicrotasks();
      expect(outcomes, [IntentOutcome.unknown]);

      // It may come back at the next reconnect.
      advertised = true;
      session.set(SessionStatus.reconnecting);
      session.set(SessionStatus.connected);
      async.elapse(const Duration(seconds: 10));
      expect(container.read(buzzV1ActivityProvider)!.rows.keys, {
        'channel:general',
      });
    });
  });

  test('the carryover follows NIP-RS live: while it reloads, nothing is '
      'carried from what it shows', () async {
    carry.mutes = null;
    final container = start();
    await pumpEventQueue();
    final notifier = container.read(buzzV1ActivityProvider.notifier);
    settled.set(true);
    await pumpEventQueue();
    settled.set(false);
    await pumpEventQueue();

    carry
      ..mutes = {}
      ..carryInputs = const CarryInputs(
        contexts: {},
        overridden: {},
        channels: [CarryChannel(id: 'general', dm: false, rowUnread: true)],
      );
    await notifier.syncActivity();
    await pumpEventQueue();
    expect(relay.intents, isEmpty, reason: 'NIP-RS is reloading');

    carry.carryInputs = const CarryInputs(
      contexts: {'general': 5},
      overridden: {},
      channels: [CarryChannel(id: 'general', dm: false, rowUnread: true)],
    );
    settled.set(true);
    await pumpEventQueue();
    expect(relay.intents, [
      {
        'type': 'carry_unread',
        'target': {'channel_id': 'general'},
      },
    ]);
  });

  test(
    'a write that applies while a refused read is out is read once '
    'discovery says the relay still offers buzz_v1, and not before',
    () async {
      final container = start();
      settled.set(true);
      await pumpEventQueue();
      int gets() => relay.requests.where((r) => r.method == 'GET').length;

      // The resume's read is out, and refused; a mark applies meanwhile.
      relay
        ..hold = Completer<void>()
        ..queued.add(http.Response('', 404));
      discoveryHold = Completer<void>();
      lifecycle.set(AppLifecycleState.paused);
      await pumpEventQueue();
      lifecycle.set(AppLifecycleState.resumed);
      await pumpEventQueue();
      final sent = container
          .read(buzzV1ActivityProvider.notifier)
          .sendReadState([ReadIntent.markThrough('general', hex('1'))]);
      await pumpEventQueue();
      final before = gets();
      relay.hold!.complete();
      relay.hold = null;
      expect(await sent, [IntentOutcome.applied]);
      await pumpEventQueue();
      expect(discovered, hasLength(2));
      expect(gets(), before);

      discoveryHold!.complete();
      discoveryHold = null;
      await pumpEventQueue();
      expect(gets(), before + 1);
      expect(queries().last, startsWith('since='));
    },
  );

  test('a recheck that answers while the app resumes, still disconnected, '
      'leaves the read to the resume: one read, not two', () async {
    final container = start();
    settled.set(true);
    await pumpEventQueue();
    int gets() => relay.requests.where((r) => r.method == 'GET').length;

    relay
      ..hold = Completer<void>()
      ..queued.add(http.Response('', 404));
    discoveryHold = Completer<void>();
    lifecycle.set(AppLifecycleState.paused);
    await pumpEventQueue();
    lifecycle.set(AppLifecycleState.resumed);
    await pumpEventQueue();
    final sent = container.read(buzzV1ActivityProvider.notifier).sendReadState([
      ReadIntent.markThrough('general', hex('1')),
    ]);
    await pumpEventQueue();
    relay.hold!.complete();
    relay.hold = null;
    expect(await sent, [IntentOutcome.applied]);
    await pumpEventQueue();
    expect(discovered, hasLength(2));

    // The app leaves and comes back while the session is down; discovery
    // answers before it reconnects.
    session.set(SessionStatus.reconnecting);
    lifecycle.set(AppLifecycleState.paused);
    await pumpEventQueue();
    lifecycle.set(AppLifecycleState.resumed);
    await pumpEventQueue();
    final before = gets();
    discoveryHold!.complete();
    discoveryHold = null;
    await pumpEventQueue();
    expect(gets(), before);

    session.set(SessionStatus.connected);
    await pumpEventQueue();
    expect(gets(), before + 1);
  });

  for (final markFirst in [false, true]) {
    final order = markFirst ? 'just before' : 'after';
    test('a mark applied $order a recheck answers during a resume reads its '
        'own follow-up, before the session reconnects', () async {
      final container = start();
      settled.set(true);
      await pumpEventQueue();
      final notifier = container.read(buzzV1ActivityProvider.notifier);
      int gets() => relay.requests.where((r) => r.method == 'GET').length;
      Future<void> mark() async {
        expect(
          await notifier.sendReadState([
            ReadIntent.markThrough('general', hex('1')),
          ]),
          [IntentOutcome.applied],
        );
        await pumpEventQueue();
      }

      // The list read is refused; the recheck spans a background and
      // answers after the resume, before the session reconnects.
      relay.queued.add(http.Response('', 404));
      discoveryHold = Completer<void>();
      await notifier.syncActivity();
      await pumpEventQueue();
      expect(discovered, hasLength(2));
      session.set(SessionStatus.reconnecting);
      lifecycle.set(AppLifecycleState.paused);
      await pumpEventQueue();
      lifecycle.set(AppLifecycleState.resumed);
      await pumpEventQueue();
      final before = gets();
      if (markFirst) {
        // Its follow-up waits on the recheck.
        await mark();
        expect(gets(), before);
      }
      discoveryHold!.complete();
      discoveryHold = null;
      await pumpEventQueue();
      if (!markFirst) {
        // A resume with no new mark reads nothing until it reconnects.
        expect(gets(), before);
        await mark();
      }
      expect(gets(), before + 1);

      session.set(SessionStatus.connected);
      await pumpEventQueue();
      expect(gets(), before + 2);
    });
  }

  test('a mark made after a resume that waits on a discovery started before '
      'the app left discovers again when it fails in transit', () async {
    advertised = Exception('offline');
    discoveryHold = Completer<void>();
    final container = start();
    settled.set(true);
    await pumpEventQueue();
    lifecycle
      ..set(AppLifecycleState.paused)
      ..set(AppLifecycleState.resumed);
    await pumpEventQueue();
    final sent = container.read(buzzV1ActivityProvider.notifier).sendReadState([
      ReadIntent.markThrough('general', hex('1')),
    ]);
    await pumpEventQueue();
    advertised = true;
    discoveryHold!.complete();
    discoveryHold = null;
    expect(await sent, [IntentOutcome.applied]);
    expect(discovered, hasLength(2));
  });

  for (final (status, inBackground) in [
    (403, false),
    (503, false),
    (403, true),
  ]) {
    final when = inBackground ? 'in the background' : 'after the resume';
    test('a relay answer $status to a discovery that spans a leave, landing '
        '$when, is ${inBackground ? 'asked again at the resume, with the marks '
                  'waiting on it' : 'shared by the marks waiting on it: one '
                  'NIP-11 read'}', () async {
      advertised = Nip11StatusException(
        status,
        Uri.parse('https://relay.example.org'),
      );
      discoveryHold = Completer<void>();
      final container = start();
      settled.set(true);
      await pumpEventQueue();
      final sent = container
          .read(buzzV1ActivityProvider.notifier)
          .sendReadState([ReadIntent.markThrough('general', hex('1'))]);
      await pumpEventQueue();
      lifecycle.set(AppLifecycleState.paused);
      await pumpEventQueue();
      if (inBackground) {
        discoveryHold!.complete();
        discoveryHold = null;
        await pumpEventQueue();
        // The resume discovers again, and this time the relay offers it.
        advertised = true;
      }
      lifecycle.set(AppLifecycleState.resumed);
      await pumpEventQueue();
      if (!inBackground) {
        discoveryHold!.complete();
        discoveryHold = null;
      }
      expect(await sent, [
        inBackground ? IntentOutcome.applied : IntentOutcome.unknown,
      ]);
      await pumpEventQueue();
      expect(discovered, hasLength(inBackground ? 2 : 1));
    });
  }

  test('a refusal that lands in the background, with a write applied while '
      'it was out, is read once at the resume', () async {
    final container = start();
    settled.set(true);
    await pumpEventQueue();
    int gets() => relay.requests.where((r) => r.method == 'GET').length;

    // A read and a mark are out when the app leaves; the read is refused,
    // the mark applies.
    relay
      ..hold = Completer<void>()
      ..queued.add(http.Response('', 404));
    lifecycle.set(AppLifecycleState.paused);
    await pumpEventQueue();
    lifecycle.set(AppLifecycleState.resumed);
    await pumpEventQueue();
    final sent = container.read(buzzV1ActivityProvider.notifier).sendReadState([
      ReadIntent.markThrough('general', hex('1')),
    ]);
    await pumpEventQueue();
    lifecycle.set(AppLifecycleState.paused);
    await pumpEventQueue();
    relay.hold!.complete();
    relay.hold = null;
    expect(await sent, [IntentOutcome.applied]);
    await pumpEventQueue();
    expect(discovered, hasLength(1));

    final before = gets();
    lifecycle.set(AppLifecycleState.resumed);
    await pumpEventQueue();
    expect(discovered, hasLength(2));
    expect(gets(), before + 1);
  });

  test('marks held when the relay goes dark complete as unknown', () async {
    final container = start();
    await pumpEventQueue();
    final sent = container.read(buzzV1ActivityProvider.notifier).sendReadState([
      ReadIntent.markThrough('general', hex('1')),
    ]);
    await pumpEventQueue();

    advertised = false;
    relay.queued.add(http.Response('', 404));
    lifecycle.set(AppLifecycleState.paused);
    lifecycle.set(AppLifecycleState.resumed);
    await pumpEventQueue();

    expect(container.read(buzzV1ActivityProvider), isNull);
    expect(await sent, [IntentOutcome.unknown]);
    settled.set(true);
    await pumpEventQueue();
    expect(relay.requests.where((r) => r.method == 'POST'), isEmpty);
  });

  test('a refusal that lands while discovery runs is asked about again, '
      'not answered by a result that predates it', () async {
    final container = start();
    await pumpEventQueue();

    // The first discovery answers "gone", but slowly.
    advertised = false;
    discoveryHold = Completer<void>();
    relay.queued.add(http.Response('', 404));
    lifecycle.set(AppLifecycleState.paused);
    lifecycle.set(AppLifecycleState.resumed);
    await pumpEventQueue();
    expect(discovered, hasLength(2));

    // Meanwhile another read is refused, and the relay is back.
    advertised = true;
    relay.queued.add(http.Response('', 404));
    lifecycle.set(AppLifecycleState.paused);
    lifecycle.set(AppLifecycleState.resumed);
    await pumpEventQueue();
    discoveryHold!.complete();
    await pumpEventQueue();

    expect(discovered, hasLength(3));
    expect(
      container.read(buzzV1ActivityProvider)!.status,
      ActivityStatus.stale,
    );
  });

  test('a refusal that lands while discovery runs is asked about at the '
      'resume when the app leaves before the answer', () async {
    final container = start();
    await pumpEventQueue();

    discoveryHold = Completer<void>();
    relay.queued.add(http.Response('', 404));
    lifecycle
      ..set(AppLifecycleState.paused)
      ..set(AppLifecycleState.resumed);
    await pumpEventQueue();
    expect(discovered, hasLength(2));

    // Another read is refused meanwhile, then the app leaves.
    relay.queued.add(http.Response('', 404));
    lifecycle
      ..set(AppLifecycleState.paused)
      ..set(AppLifecycleState.resumed);
    await pumpEventQueue();
    lifecycle.set(AppLifecycleState.paused);
    await pumpEventQueue();
    discoveryHold!.complete();
    discoveryHold = null;
    await pumpEventQueue();
    expect(discovered, hasLength(2));

    lifecycle.set(AppLifecycleState.resumed);
    await pumpEventQueue();
    expect(discovered, hasLength(3));
    expect(
      container.read(buzzV1ActivityProvider)!.status,
      ActivityStatus.ready,
    );
  });

  _lifecycleCases();
}

/// The channel list, mutes and NIP-RS as the carryover reads them: by
/// default nothing muted and nothing stored, so the carryover settles as
/// soon as it may run.
class TestCarrySource implements CarryoverSource {
  Set<String>? mutes = {};
  @override
  bool confirmed = true;
  @override
  bool evidenceReady = true;
  CarryInputs carryInputs = const CarryInputs(
    contexts: {},
    overridden: {},
    channels: [],
  );

  @override
  Set<String>? muted() => mutes;

  @override
  bool get storesNothing =>
      carryInputs.contexts.isEmpty && carryInputs.overridden.isEmpty;

  @override
  CarryInputs inputs() => carryInputs;
}

/// One saved list per key that outlives each store, as the file does.
class _SharedStorage implements ActivityStorage {
  _SharedStorage(this._saved, this._key);

  final Map<String, SavedActivity> _saved;
  final String _key;
  bool _closed = false;

  @override
  Future<SavedActivity?> load() async => _closed ? null : _saved[_key];

  @override
  void save(SavedActivity saved, {ActivityChanges? changes}) {
    if (!_closed) _saved[_key] = saved;
  }

  @override
  void clear() {
    if (!_closed) _saved.remove(_key);
  }

  @override
  void close() => _closed = true;
}

final _settledProvider = NotifierProvider<TestSettled, bool>(TestSettled.new);

/// NIP-RS as settled or not, set by the test.
class TestSettled extends Notifier<bool> {
  @override
  bool build() => false;

  void set(bool next) => state = next;
}

class TestLifecycle extends AppLifecycleNotifier {
  AppLifecycleState initial = AppLifecycleState.resumed;

  @override
  AppLifecycleState build() => initial;

  void set(AppLifecycleState next) => state = next;
}

class TestSession extends RelaySessionNotifier {
  SessionStatus status = SessionStatus.connected;

  @override
  SessionState build() => SessionState(status: status);

  void set(SessionStatus next) => state = SessionState(status: next);
}

class TestConfig extends RelayConfigNotifier {
  TestConfig(this.nsec);

  final String nsec;

  @override
  RelayConfig build() =>
      RelayConfig(baseUrl: 'https://relay.example.org', nsec: nsec);

  void switchTo(String baseUrl, {String? nsec}) =>
      state = RelayConfig(baseUrl: baseUrl, nsec: nsec ?? this.nsec);
}

/// Jitter at its top: the longest reconnect wait.
class _TopRandom implements math.Random {
  @override
  double nextDouble() => 1 - 1e-9;

  @override
  bool nextBool() => true;

  @override
  int nextInt(int max) => max - 1;
}

class _Members extends CommunityListNotifier {
  _Members(this.other);
  final String other;
  @override
  Future<List<Community>> build() => SynchronousFuture([
    for (final host in ['relay', 'other'])
      for (final key in [_keys.nsec, other])
        Community.create(
          name: host,
          relayUrl: 'https://$host.example.org',
          nsec: key,
        ),
  ]);
  void leave() => state = const AsyncData([]);
}
