// The relay client against a real Buzz relay, started by
// .github/live-relay/compose.yml. Run with LIVE_RELAY_URL and
// LIVE_RELAY_CA_CERT set; the live-relay workflow does both.
import 'dart:io';

import 'package:buzz/features/age_gate/age_signal_provider.dart';
import 'package:buzz/shared/auth/auth_provider.dart';
import 'package:buzz/shared/crypto/event_signing.dart';
import 'package:buzz/shared/relay/relay.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:nostr/nostr.dart' as nostr;
import 'package:uuid/uuid.dart';

final _relayUrl =
    Platform.environment['LIVE_RELAY_URL'] ?? 'https://localhost:3443';

void main() {
  setUpAll(() {
    final ca = Platform.environment['LIVE_RELAY_CA_CERT'];
    if (ca == null) fail('LIVE_RELAY_CA_CERT must name the relay CA file');
    // Trust Caddy's local root, keeping certificate and hostname checks on.
    SecurityContext.defaultContext.setTrustedCertificates(ca);
  });

  test('a fresh key signs in over wss:// with NIP-42', () async {
    final alice = await _Client.connect();
    expect(alice.status, SessionStatus.connected);
  });

  test('a published message reaches a live subscription once', () async {
    final alice = await _Client.connect();
    final bob = await _Client.connect();
    final channel = await alice.createChannel(visibility: 'open');
    await bob.publish(
      9021,
      tags: [
        ['h', channel],
      ],
    );

    final statuses = <String>[];
    final received = <NostrEvent>[];
    await alice.session.subscribeWithStatus(
      NostrFilter(
        kinds: const [9],
        tags: {
          '#h': [channel],
        },
        limit: 0,
      ),
      (event) {
        statuses.add('event');
        received.add(event);
      },
      onStatusChanged: (status) => statuses.add(status.name),
    );
    final sent = await bob.publish(
      9,
      content: 'hello',
      tags: [
        ['h', channel],
      ],
    );

    await _until(() => received.isNotEmpty);
    await Future<void>.delayed(const Duration(milliseconds: 500));
    expect(received.map((e) => e.id), [sent.id]);
    expect(statuses, ['ready', 'event']);
  });

  test('a signed-in non-member is refused a private channel', () async {
    final alice = await _Client.connect();
    final mallory = await _Client.connect();
    final channel = await alice.createChannel(visibility: 'private');
    await alice.publish(
      9,
      content: 'secret',
      tags: [
        ['h', channel],
      ],
    );
    final filter = NostrFilter(
      kinds: const [9],
      tags: {
        '#h': [channel],
      },
    );

    final refused = throwsA(
      predicate((e) => '$e'.contains('restricted: not a channel member')),
    );

    await expectLater(mallory.session.fetchHistory(filter), refused);
    final closed = <String>[];
    final events = <NostrEvent>[];
    await expectLater(
      mallory.session.subscribe(filter, events.add, onClosed: closed.add),
      refused,
    );
    expect(closed.single, contains('restricted: not a channel member'));
    expect(events, isEmpty);
  });

  test(
    'after a relay restart the client catches up on missed messages',
    () async {
      final alice = await _Client.connect();
      final channel = await alice.createChannel(visibility: 'open');
      final received = <String>{};
      // A stored-history filter: a `limit: 0` stream is live-only and replays
      // nothing after a reconnect.
      await alice.session.subscribe(
        NostrFilter(
          kinds: const [9],
          tags: {
            '#h': [channel],
          },
          limit: 50,
        ),
        (event) => received.add(event.id),
      );

      final statuses = <SessionStatus>[];
      final watch = alice.container.listen(
        relaySessionProvider,
        (_, next) => statuses.add(next.status),
      );
      addTearDown(watch.close);
      await _compose(['stop', 'relay', 'caddy']);
      try {
        await _until(() => statuses.any((s) => s != SessionStatus.connected));
      } finally {
        await _compose([
          'up',
          '-d',
          '--wait',
          '--no-recreate',
          'relay',
          'caddy',
        ]);
      }
      // Alice reconnects on her own, and her resumed subscription delivers
      // what Bob posts after the restart.
      final bob = await _Client.connect();
      await bob.publish(
        9021,
        tags: [
          ['h', channel],
        ],
      );
      final missed = await bob.publish(
        9,
        content: 'missed',
        tags: [
          ['h', channel],
        ],
      );

      // Reconnect backoff caps at 30 seconds.
      await _until(
        () => received.contains(missed.id),
        timeout: const Duration(seconds: 45),
      );
    },
    timeout: const Timeout(Duration(seconds: 90)),
  );
}

class _Client {
  _Client._(this.keys, this.container);

  final nostr.Keys keys;
  final ProviderContainer container;

  RelaySessionNotifier get session =>
      container.read(relaySessionProvider.notifier);
  SessionStatus get status => container.read(relaySessionProvider).status;

  static Future<_Client> connect() async {
    final keys = nostr.Keys.generate();
    final container = ProviderContainer(
      overrides: [
        ageSignalProvider.overrideWith(_AllowedAgeNotifier.new),
        relayConfigProvider.overrideWith(() => _RelayConfigNotifier(keys.nsec)),
        authProvider.overrideWith(_AuthenticatedAuthNotifier.new),
      ],
    );
    addTearDown(container.dispose);
    final listener = container.listen(relaySessionProvider, (_, _) {});
    addTearDown(listener.close);
    final client = _Client._(keys, container);
    await _until(() => client.status == SessionStatus.connected);
    return client;
  }

  Future<NostrEvent> publish(
    int kind, {
    String content = '',
    List<List<String>> tags = const [],
  }) {
    final signed = signNostrEvent(
      kind: kind,
      content: content,
      tags: tags,
      secretKey: keys.secret,
    );
    return session.publish(NostrEvent.fromJson(signed.toMap()));
  }

  Future<String> createChannel({required String visibility}) async {
    final id = const Uuid().v4();
    await publish(
      9007,
      tags: [
        ['h', id],
        ['name', 'live-$id'],
        ['visibility', visibility],
        ['channel_type', 'stream'],
      ],
    );
    return id;
  }
}

Future<void> _until(
  bool Function() done, {
  Duration timeout = const Duration(seconds: 10),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!done()) {
    if (DateTime.now().isAfter(deadline)) fail('Timed out after $timeout');
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
}

Future<void> _compose(List<String> args) async {
  final file = Platform.environment.containsKey('COMPOSE_FILE')
      ? <String>[]
      : ['-f', '.github/live-relay/compose.yml'];
  final result = await Process.run('docker', ['compose', ...file, ...args]);
  if (result.exitCode != 0) {
    fail('docker compose ${args.join(' ')}: ${result.stderr}');
  }
}

class _AllowedAgeNotifier extends AgeSignalNotifier {
  @override
  AgeSignalState build() => AgeSignalState.allowed;
}

class _AuthenticatedAuthNotifier extends AuthNotifier {
  @override
  Future<AuthState> build() async =>
      const AuthState(status: AuthStatus.authenticated);
}

class _RelayConfigNotifier extends RelayConfigNotifier {
  _RelayConfigNotifier(this._nsec);

  final String _nsec;

  @override
  RelayConfig build() => RelayConfig(baseUrl: _relayUrl, nsec: _nsec);
}
