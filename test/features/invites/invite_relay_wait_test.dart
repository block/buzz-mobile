import 'dart:async';

import 'package:buzz/app.dart';
import 'package:buzz/features/channels/channel.dart';
import 'package:buzz/features/channels/channel_management_provider.dart';
import 'package:buzz/features/channels/channels_provider.dart';
import 'package:buzz/features/invites/invite_join_provider.dart';
import 'package:buzz/shared/community/community.dart';
import 'package:buzz/shared/community/community_provider.dart';
import 'package:buzz/shared/relay/relay.dart';
import 'package:buzz/shared/relay/relay_author_provider.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:nostr/nostr.dart' as nostr;

const _relay = 'https://relay.example';

void main() {
  late nostr.Keys keys;
  late InviteJoinRecoveryScope scope;
  late _Channels channels;
  late ProviderContainer container;
  late Provider<InviteJoinRecovery> recovery;
  late Future<void> Function(String channelId) join;
  late Future<bool> Function(String channelId) hasPendingJoin;
  late Future<Map<String, Object?>?> Function() relayInformation;

  setUp(() {
    keys = nostr.Keys.generate();
    scope = InviteJoinRecoveryScope(relayHttpOrigin: _relay, nsec: keys.nsec);
    channels = _Channels();
    join = (channelId) async => channels.joined.add(channelId);
    hasPendingJoin = (_) async => false;
    relayInformation = () async => {
      'supported_extensions': ['buzz-membership-authority'],
    };
    // Production builds a fresh recovery for every attempt.
    recovery = Provider((ref) => buildMobileInviteJoinRecovery(ref, scope));
    container = ProviderContainer(
      overrides: [
        relayConfigProvider.overrideWith(() => _Config(keys.nsec)),
        relaySessionProvider.overrideWith(_Session.new),
        activeCommunityProvider.overrideWith(
          (ref) async =>
              Community.create(name: 'Test', relayUrl: _relay, nsec: keys.nsec),
        ),
        channelsProvider.overrideWith(() => channels),
        relayInformationProvider.overrideWith((ref, _) => relayInformation()),
        channelActionsProvider.overrideWith(
          (ref) => _JoinActions(
            ref,
            (channelId) => join(channelId),
            (channelId) => hasPendingJoin(channelId),
          ),
        ),
      ],
    );
    addTearDown(container.dispose);
  });

  Future<String?> attempt() {
    container.invalidate(recovery);
    return container.read(recovery).ensureStarterChannels();
  }

  void setStatus(SessionStatus status) =>
      (container.read(relaySessionProvider.notifier) as _Session).set(status);

  _Config config() => container.read(relayConfigProvider.notifier) as _Config;

  test('retry succeeds after an interrupted connection wait', () async {
    await container.read(activeCommunityProvider.future);
    setStatus(SessionStatus.connecting);
    final first = attempt();
    await pumpEventQueue();
    config().update(baseUrl: 'https://other.example', nsec: keys.nsec);
    setStatus(SessionStatus.reconnecting);
    await expectLater(first, throwsA(isA<StateError>()));

    config().update(baseUrl: _relay, nsec: keys.nsec);
    setStatus(SessionStatus.connected);
    expect(await attempt(), 'welcome-everyone');
  });

  test('retry waits for a connection lost after an earlier wait', () async {
    await container.read(activeCommunityProvider.future);
    setStatus(SessionStatus.connected);
    expect(await attempt(), 'welcome-everyone');
    expect(channels.freshReads, 1);

    setStatus(SessionStatus.disconnected);
    final retry = attempt();
    await pumpEventQueue();
    expect(channels.freshReads, 1);

    setStatus(SessionStatus.connected);
    expect(await retry, 'welcome-everyone');
    expect(channels.freshReads, 2);
  });

  test(
    'retry sends a starter join again after its request was dropped',
    () async {
      // NIP-MA: general's authority stores the join as a request, and
      // welcome-everyone's join then fails. Before Retry the authority hands
      // general back to the relay (`none`), which drops pending requests, so
      // general's join now applies. Retry must send it again.
      channels.joined.clear();
      await container.read(activeCommunityProvider.future);
      setStatus(SessionStatus.connected);
      final sent = <String>[];
      join = (channelId) async {
        sent.add(channelId);
        if (channelId == 'general') {
          throw const MembershipRequestPending(
            'Join requested. The membership authority will decide.',
          );
        }
        throw Exception('relay refused');
      };
      await expectLater(attempt(), throwsA(isA<Exception>()));
      expect(sent, ['general', 'welcome-everyone']);
      expect(channels.joined, isEmpty);

      join = (channelId) async {
        sent.add(channelId);
        channels.joined.add(channelId);
      };
      expect(await attempt(), 'welcome-everyone');
      expect(sent, [
        'general',
        'welcome-everyone',
        'general',
        'welcome-everyone',
      ]);
      expect(channels.joined, {'general', 'welcome-everyone'});
    },
  );

  // A join the authority hasn't decided is still outstanding. The relay is the
  // only judge of that, so Retry asks it before sending the join again: a
  // second request would be stored beside the first, or, at a relay's cap,
  // refused until the first is decided. A request that is gone (decided,
  // dropped, taken down) gets the join again. (A starter that fails stops the
  // attempt at once, so only a pending starter ahead of a failure can be
  // waiting on Retry.)
  for (final (name, first, second, onRetry) in [
    (
      'general is pending and welcome-everyone fails',
      ('welcome-everyone', 'error: relay busy'),
      'general',
      // welcome-everyone now goes through; general still shows as a
      // nonmember because its request waits, so it isn't sent again.
      (waiting: {'general'}, fails: false, sent: ['welcome-everyone']),
    ),
    (
      'the request was decided or dropped',
      ('welcome-everyone', 'error: relay busy'),
      'general',
      // The relay no longer returns it: send the join again.
      (
        waiting: <String>{},
        fails: false,
        sent: ['general', 'welcome-everyone'],
      ),
    ),
    (
      'the check itself fails',
      ('welcome-everyone', 'error: relay busy'),
      'general',
      // Not knowing is not a reason to leave the user out.
      (
        waiting: {'general'},
        fails: true,
        sent: ['general', 'welcome-everyone'],
      ),
    ),
  ]) {
    test('retry skips only a confirmed pending join: $name', () async {
      channels.joined.clear();
      await container.read(activeCommunityProvider.future);
      setStatus(SessionStatus.connected);
      final waiting = <String>{};
      final sent = <String>[];
      join = (channelId) async {
        sent.add(channelId);
        if (channelId == first.$1) {
          throw RelayEventRejectedException(first.$2);
        }
        waiting.add(channelId);
        throw const MembershipRequestPending('Join requested.');
      };
      hasPendingJoin = (channelId) async => waiting.contains(channelId);
      await expectLater(attempt(), throwsA(isA<RelayEventRejectedException>()));
      expect(sent, ['general', 'welcome-everyone']);
      expect(waiting, {second});

      // Retry: the relay now holds exactly what onRetry says it does.
      sent.clear();
      waiting
        ..clear()
        ..addAll(onRetry.waiting);
      hasPendingJoin = (channelId) async {
        if (onRetry.fails) throw Exception('relay unreachable');
        return waiting.contains(channelId);
      };
      join = (channelId) async {
        sent.add(channelId);
        channels.joined.add(channelId);
      };
      final focus = await attempt();

      expect(sent, onRetry.sent);
      expect(
        focus,
        sent.contains('welcome-everyone') ? 'welcome-everyone' : isNull,
        reason: 'a channel the user is not in yet is not opened',
      );
    });
  }

  // Only a relay that lists the NIP-MA extension keeps a join waiting, so
  // elsewhere the join is sent without asking, as before.
  for (final (name, information)
      in <(String, Future<Map<String, Object?>?> Function())>[
        (
          'NIP-11 lists other extensions',
          () async => {
            'supported_extensions': ['buzz-gif'],
          },
        ),
        ('NIP-11 has no extension list', () async => {'name': 'relay'}),
        ('NIP-11 is not served', () async => null),
        (
          'NIP-11 cannot be read',
          () async => throw Exception('relay unreachable'),
        ),
      ]) {
    test('the pending check is not run when $name', () async {
      channels.joined.clear();
      await container.read(activeCommunityProvider.future);
      setStatus(SessionStatus.connected);
      final asked = <String>[];
      final sent = <String>[];
      hasPendingJoin = (channelId) async {
        asked.add(channelId);
        return true;
      };
      relayInformation = information;
      join = (channelId) async {
        sent.add(channelId);
        channels.joined.add(channelId);
      };

      expect(await attempt(), 'welcome-everyone');

      expect(asked, isEmpty);
      expect(sent, ['general', 'welcome-everyone']);
    });
  }
  test('the NIP-11 read starts with the channel load, not after it', () async {
    channels.joined.clear();
    await container.read(activeCommunityProvider.future);
    setStatus(SessionStatus.connected);
    channels.freshGate = Completer<void>();
    var infoReads = 0;
    relayInformation = () async {
      infoReads++;
      return {
        'supported_extensions': ['buzz-membership-authority'],
      };
    };

    final result = attempt();
    await pumpEventQueue();
    expect(channels.freshReads, 1);
    expect(infoReads, 1);

    channels.freshGate!.complete();
    expect(await result, 'welcome-everyone');
    expect(infoReads, 1);
  });

  test('a NIP-11 that answers too late does not hold up the join', () {
    fakeAsync((async) {
      channels.joined.clear();
      container.read(activeCommunityProvider.future);
      async.flushMicrotasks();
      setStatus(SessionStatus.connected);
      final asked = <String>[];
      final sent = <String>[];
      hasPendingJoin = (channelId) async {
        asked.add(channelId);
        return true;
      };
      // The info endpoint never answers.
      relayInformation = () => Completer<Map<String, Object?>?>().future;
      join = (channelId) async {
        sent.add(channelId);
        channels.joined.add(channelId);
      };

      String? result;
      attempt().then((value) => result = value);
      async.flushMicrotasks();
      async.elapse(const Duration(milliseconds: 900));
      expect(sent, isEmpty);
      expect(result, isNull);

      async.elapse(const Duration(milliseconds: 200));
      async.flushMicrotasks();
      expect(result, 'welcome-everyone');
      expect(asked, isEmpty);
      expect(sent, ['general', 'welcome-everyone']);
    });
  });
  test(
    'a NIP-11 answer after the deadline still counts for later starters',
    () {
      fakeAsync((async) {
        channels.joined.clear();
        container.read(activeCommunityProvider.future);
        async.flushMicrotasks();
        setStatus(SessionStatus.connected);
        final asked = <String>[];
        final sent = <String>[];
        hasPendingJoin = (channelId) async {
          asked.add(channelId);
          return false;
        };
        // The info endpoint answers after the deadline, while general's join is
        // still in flight.
        relayInformation = () => Future.delayed(
          const Duration(milliseconds: 1500),
          () => {
            'supported_extensions': ['buzz-membership-authority'],
          },
        );
        join = (channelId) async {
          sent.add(channelId);
          await Future<void>.delayed(const Duration(seconds: 1));
          channels.joined.add(channelId);
        };

        String? result;
        attempt().then((value) => result = value);
        async.elapse(const Duration(seconds: 3));
        async.flushMicrotasks();

        expect(result, 'welcome-everyone');
        expect(sent, ['general', 'welcome-everyone']);
        // general asked before the answer and went ahead; welcome-everyone
        // asked after it, so the relay was checked.
        expect(asked, ['welcome-everyone']);
      });
    },
  );
}

class _JoinActions extends ChannelActions {
  _JoinActions(Ref ref, this.onJoin, this.onHasPendingJoin)
    : super(
        ref: ref,
        session: ref.read(relaySessionProvider.notifier),
        signedEventRelay: SignedEventRelay(
          session: ref.read(relaySessionProvider.notifier),
          nsec: ref.read(relayConfigProvider).nsec,
        ),
        currentPubkey: null,
      );

  final Future<void> Function(String channelId) onJoin;
  final Future<bool> Function(String channelId) onHasPendingJoin;

  @override
  Future<void> joinChannel(String channelId) => onJoin(channelId);

  @override
  Future<bool> hasPendingJoin(String channelId) => onHasPendingJoin(channelId);
}

class _Channels extends ChannelsNotifier {
  int freshReads = 0;
  Completer<void>? freshGate;
  final joined = {'general', 'welcome-everyone'};
  List<Channel> get _starters => [
    for (final name in ['general', 'welcome-everyone'])
      Channel(
        id: name,
        name: name,
        channelType: 'stream',
        visibility: 'open',
        description: '',
        createdBy: 'me',
        createdAt: DateTime.utc(2026),
        memberCount: 1,
        isMember: joined.contains(name),
      ),
  ];
  @override
  Future<List<Channel>> build() async => _starters;
  @override
  Future<List<Channel>> fetchFresh({
    bool fetchDirectory = false,
    bool fetchLastMessage = true,
  }) async {
    freshReads++;
    await freshGate?.future;
    return _starters;
  }
}

class _Config extends RelayConfigNotifier {
  _Config(this.nsec);
  final String nsec;
  @override
  RelayConfig build() => RelayConfig(baseUrl: _relay, nsec: nsec);
}

class _Session extends RelaySessionNotifier {
  @override
  SessionState build() =>
      const SessionState(status: SessionStatus.disconnected);
  void set(SessionStatus status) => state = SessionState(status: status);
}
