import 'dart:async';

import 'package:buzz/features/forum/forum_models.dart';
import 'package:buzz/features/forum/forum_provider.dart';
import 'package:buzz/shared/auth/auth_provider.dart';
import 'package:buzz/shared/relay/relay.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart' as http_testing;
import 'package:nostr/nostr.dart' as nostr;

const _forum = 'forum-1';
const _otherForum = 'forum-2';

const _desktopMessage = 9;
const _agentMessage = 40002;
const _forumPost = 45001;
const _forumComment = 45003;
const _windowBounds = 39006;

/// A valid event id, so a reply's `e` tag naming it is read as its parent.
String _id(int n) => n.toRadixString(16).padLeft(64, '0');

NostrEvent _event(
  int n, {
  required int kind,
  required int createdAt,
  String forum = _forum,
  int? replyTo,
}) => NostrEvent(
  id: _id(n),
  pubkey: 'author',
  createdAt: createdAt,
  kind: kind,
  tags: [
    ['h', forum],
    if (replyTo != null) ['e', _id(replyTo), '', 'reply'],
  ],
  content: 'event $n',
  sig: '',
);

/// Fifty replies to event 1, every one newer than the posts in these tests.
/// They alternate between the desktop and agent kinds.
List<NostrEvent> _fiftyNewerReplies() => [
  for (var i = 0; i < 50; i++)
    _event(
      1000 + i,
      kind: i.isEven ? _desktopMessage : _agentMessage,
      createdAt: 5000 + i,
      replyTo: 1,
    ),
];

/// A relay holding [stored], answering as the Buzz relay does on its two
/// transports: a WebSocket REQ ignores `top_level`, and the HTTP bridge
/// applies it and appends an event describing the page.
class _FakeRelaySession extends RelaySessionNotifier {
  _FakeRelaySession(this.stored, {this.bridge, this.messageHistoryError});

  final List<NostrEvent> stored;

  /// Answers a bridge query in place of the default answer.
  final List<NostrEvent> Function(NostrFilter filter)? bridge;

  /// What a WebSocket read of the desktop and agent kinds fails with.
  final Object? messageHistoryError;

  /// What each read waits for before it answers, when set.
  Completer<void>? held;

  final bridgeFilters = <NostrFilter>[];
  final historyFilters = <NostrFilter>[];

  @override
  SessionState build() => const SessionState(status: SessionStatus.connected);

  @override
  Future<List<NostrEvent>> queryRelay(
    List<NostrFilter> filters, {
    Duration timeout = const Duration(seconds: 8),
  }) async {
    final filter = filters.single;
    bridgeFilters.add(filter);
    await held?.future;
    final answer = bridge;
    if (answer != null) return answer(filter);
    if (filter.extensions['top_level'] != true) return _matching(filter);
    return [
      ..._matching(filter, topLevelOnly: true),
      _event(9999, kind: _windowBounds, createdAt: 9999),
    ];
  }

  @override
  Future<List<NostrEvent>> fetchHistory(
    NostrFilter filter, {
    Duration timeout = const Duration(seconds: 8),
  }) async {
    historyFilters.add(filter);
    await held?.future;
    final error = messageHistoryError;
    if (error != null && filter.kinds.contains(_desktopMessage)) throw error;
    return _matching(filter);
  }

  /// The newest [NostrFilter.limit] stored events [filter] matches.
  List<NostrEvent> _matching(NostrFilter filter, {bool topLevelOnly = false}) {
    final matches = stored.where((event) {
      final hasEveryTag = filter.tags.entries.every(
        (wanted) => event.tags.any(
          (tag) => '#${tag[0]}' == wanted.key && wanted.value.contains(tag[1]),
        ),
      );
      return filter.kinds.contains(event.kind) &&
          (filter.ids?.contains(event.id) ?? true) &&
          hasEveryTag &&
          !(topLevelOnly && event.threadReference.parentId != null);
    }).toList()..sort(_newestFirst);
    return matches.take(filter.limit).toList();
  }
}

/// The relay's order: newest first, then ascending id.
int _newestFirst(NostrEvent a, NostrEvent b) => a.createdAt != b.createdAt
    ? b.createdAt.compareTo(a.createdAt)
    : a.id.compareTo(b.id);

ProviderContainer _container(_FakeRelaySession session) {
  final container = ProviderContainer(
    // A failed read stays failed, so a test can read the error.
    retry: (_, _) => null,
    overrides: [relaySessionProvider.overrideWith(() => session)],
  );
  addTearDown(container.dispose);
  return container;
}

/// What the forum list has once both of its reads have settled.
typedef _ForumList = ({
  List<String> postIds,
  Object? messagesError,
  bool accessDenied,
});

/// Runs the forum-post read and the desktop and agent read of [session]'s
/// relay, and returns the ids of the posts the two found, newest first, with
/// what the desktop and agent read failed with, if it did, and whether it
/// was refused access.
Future<_ForumList> _forumList(_FakeRelaySession session) async {
  final container = _container(session);
  final messages = container
      .read(forumMessagesProvider(_forum).future)
      .then<Object?>((_) => null, onError: (Object error) => error);
  await container.read(forumPostsProvider(_forum).future);
  final messagesError = await messages;
  return (
    postIds: [
      for (final post in container.read(forumPostListProvider(_forum)))
        post.eventId,
    ],
    messagesError: messagesError,
    accessDenied:
        container.read(forumMessagesProvider(_forum)).value?.accessDenied ??
        false,
  );
}

/// The ids of the posts the forum list shows when both reads succeed.
Future<List<String>> _postIds(_FakeRelaySession session) async {
  final list = await _forumList(session);
  expect(list.messagesError, isNull);
  expect(list.accessDenied, isFalse);
  return list.postIds;
}

Never _bridgeFails(NostrFilter _) =>
    throw RelayQueryException(500, '{"error":"internal server error"}');

const _firstRelay = 'https://first.example';
const _secondRelay = 'https://second.example';

/// The app's own relay session over two communities' relays, faked at the
/// HTTP client and the WebSocket. The session starts on [_firstRelay], whose
/// HTTP query stays out until the test ends it through [firstRelayQuery].
class _TwoCommunities {
  _TwoCommunities() {
    final session = RelaySessionNotifier(
      httpClient: http_testing.MockClient(
        (request) => request.url.origin == _firstRelay
            ? (secondAccountQuery ?? firstRelayQuery).future
            : Future.value(http.Response('[]', 200)),
      ),
      socketFactory:
          ({
            required wsUrl,
            required nsec,
            required onMessage,
            required onConnected,
            required onDisconnected,
          }) {
            final socket = _RecordingSocket(
              wsUrl: wsUrl,
              nsec: nsec,
              onMessage: onMessage,
              onConnected: onConnected,
              onDisconnected: onDisconnected,
            );
            sockets.add(socket);
            return socket;
          },
    );
    container = ProviderContainer(
      retry: (_, _) => null,
      overrides: [
        relaySessionProvider.overrideWith(() => session),
        relayConfigProvider.overrideWith(() => _config),
        authProvider.overrideWith(_SignedIn.new),
      ],
    );
    addTearDown(container.dispose);
  }

  final _nsec = nostr.Keys.generate().nsec;
  late final _config = _RelayConfig(_firstRelay, _nsec);
  late final ProviderContainer container;

  /// The answer of the first relay's HTTP query.
  final firstRelayQuery = Completer<http.Response>();

  /// The answer of the first relay's HTTP query to the account that
  /// [switchAccount] signed in.
  Completer<http.Response>? secondAccountQuery;

  /// One socket for each relay the session connected to, in order.
  final sockets = <_RecordingSocket>[];

  /// Connects the session to the first relay.
  Future<void> open() async {
    await container.read(authProvider.future);
    container.listen(relaySessionProvider, (_, _) {});
    await _connectNewestSocket();
  }

  /// Switches community: the session is rebuilt for the second relay and
  /// connects to it.
  Future<void> switchCommunity() async {
    _config.update(baseUrl: _secondRelay, nsec: _nsec);
    await _connectNewestSocket();
  }

  /// Signs another account in on the first relay: the session is rebuilt
  /// for it and connects again.
  Future<void> switchAccount() async {
    secondAccountQuery = Completer<http.Response>();
    _config.update(baseUrl: _firstRelay, nsec: nostr.Keys.generate().nsec);
    await _connectNewestSocket();
  }

  Future<void> _connectNewestSocket() async {
    await _pendingWork();
    sockets.last.connectSuccessfully();
    await _pendingWork();
  }

  /// Starts the desktop and agent read of [_forum]. The result is what the
  /// read fails with, or null if it succeeds.
  Future<Object?> readMessages() => container
      .read(forumMessagesProvider(_forum).future)
      .then<Object?>((_) => null, onError: (Object error) => error);
}

/// Lets the work already scheduled run, such as sending a request or
/// handling its answer.
Future<void> _pendingWork() => Future<void>.delayed(Duration.zero);

class _RelayConfig extends RelayConfigNotifier {
  _RelayConfig(this._baseUrl, this._nsec);

  final String _baseUrl;
  final String _nsec;

  @override
  RelayConfig build() => RelayConfig(baseUrl: _baseUrl, nsec: _nsec);
}

class _SignedIn extends AuthNotifier {
  @override
  Future<AuthState> build() async =>
      const AuthState(status: AuthStatus.authenticated);
}

/// A relay WebSocket that connects when told and records what the app sends.
class _RecordingSocket extends RelaySocket {
  _RecordingSocket({
    required super.wsUrl,
    required super.nsec,
    required super.onMessage,
    required super.onConnected,
    required super.onDisconnected,
  }) : _receive = onMessage,
       _connected = onConnected;

  final void Function(List<dynamic> message) _receive;
  final void Function() _connected;
  final _sent = <List<dynamic>>[];

  /// The history requests (REQ) the app sent on this socket.
  List<List<dynamic>> get historyRequests => [
    for (final frame in _sent)
      if (frame.first == 'REQ') frame,
  ];

  @override
  Future<void> connect() async {}

  @override
  void send(List<dynamic> payload) => _sent.add(payload);

  @override
  void dispose() {}

  void connectSuccessfully() => _connected();

  /// Ends history request [request] with no events.
  void answerEmpty(List<dynamic> request) => _receive(['EOSE', request[1]]);
}

void main() {
  group('forum post list', () {
    test(
      'shows desktop, agent and mobile posts together, newest first',
      () async {
        final session = _FakeRelaySession([
          _event(1, kind: _desktopMessage, createdAt: 100),
          _event(2, kind: _forumPost, createdAt: 200),
          _event(3, kind: _agentMessage, createdAt: 300),
        ]);

        expect(await _postIds(session), [_id(3), _id(2), _id(1)]);

        // One read of each group, and the desktop and agent read asks the
        // bridge for top-level messages with no other extension.
        expect(
          [for (final filter in session.historyFilters) filter.toJson()],
          [
            {
              'kinds': [_forumPost],
              'limit': 50,
              '#h': [_forum],
            },
          ],
        );
        expect(
          [for (final filter in session.bridgeFilters) filter.toJson()],
          [
            {
              'kinds': [_desktopMessage, _agentMessage],
              'limit': 50,
              '#h': [_forum],
              'top_level': true,
            },
          ],
        );
        expect(session.bridgeFilters.single.extensions, {'top_level': true});
      },
    );

    test('shows a desktop post that is older than fifty replies', () async {
      final session = _FakeRelaySession([
        _event(1, kind: _forumPost, createdAt: 100),
        _event(2, kind: _desktopMessage, createdAt: 200),
        ..._fiftyNewerReplies(),
      ]);

      expect(await _postIds(session), [_id(2), _id(1)]);
    });

    test(
      'shows only top-level messages of this forum from the bridge',
      () async {
        final session = _FakeRelaySession(
          [_event(1, kind: _forumPost, createdAt: 100)],
          bridge: (_) => [
            _event(2, kind: _agentMessage, createdAt: 200),
            _event(3, kind: _windowBounds, createdAt: 300),
            _event(
              4,
              kind: _desktopMessage,
              createdAt: 400,
              forum: _otherForum,
            ),
            _event(5, kind: _desktopMessage, createdAt: 500, replyTo: 1),
            _event(6, kind: _forumComment, createdAt: 600),
          ],
        );

        expect(await _postIds(session), [_id(2), _id(1)]);
      },
    );

    test('falls back to a WebSocket read, where newer replies can hide an '
        'older post but never show as posts', () async {
      final bridgeFailures = {
        // A relay with no bridge endpoint.
        'no route': RelayQueryException(404, 'route not found'),
        'server error': RelayQueryException(
          500,
          '{"error":"internal server error"}',
        ),
      };

      for (final MapEntry(key: failure, value: error)
          in bridgeFailures.entries) {
        final session = _FakeRelaySession([
          _event(1, kind: _forumPost, createdAt: 100),
          _event(2, kind: _desktopMessage, createdAt: 200),
          ..._fiftyNewerReplies(),
          _event(3, kind: _agentMessage, createdAt: 6000),
        ], bridge: (_) => throw error);

        // The newest fifty messages are post 3 and forty-nine replies, so
        // the read never reaches post 2.
        expect(await _postIds(session), [_id(3), _id(1)], reason: failure);
        // One WebSocket read of the desktop and agent kinds follows the
        // forum-post read, and it does not ask for top-level messages.
        expect(
          [for (final filter in session.historyFilters) filter.toJson()],
          [
            {
              'kinds': [_forumPost],
              'limit': 50,
              '#h': [_forum],
            },
            {
              'kinds': [_desktopMessage, _agentMessage],
              'limit': 50,
              '#h': [_forum],
            },
          ],
          reason: failure,
        );
      }
    });

    test(
      'shows the mobile posts when fifty replies fill the fallback',
      () async {
        final session = _FakeRelaySession([
          _event(1, kind: _forumPost, createdAt: 100),
          _event(2, kind: _desktopMessage, createdAt: 200),
          ..._fiftyNewerReplies(),
        ], bridge: _bridgeFails);

        expect(await _postIds(session), [_id(1)]);
      },
    );

    test('does not repeat a bridge deadline over the WebSocket', () async {
      final session = _FakeRelaySession(
        [
          _event(1, kind: _forumPost, createdAt: 100),
          _event(2, kind: _desktopMessage, createdAt: 200),
        ],
        bridge: (_) =>
            throw RelayQueryException(503, '{"error":"query timed out"}'),
      );

      final list = await _forumList(session);

      expect(list.messagesError, predicate(isRelayDeadlineError));
      expect(list.postIds, [_id(1)]);
      expect(session.historyFilters.single.kinds, [_forumPost]);
    });

    test('keeps the mobile posts and reports the failure when the bridge and '
        'the fallback fail', () async {
      final session = _FakeRelaySession(
        [
          _event(1, kind: _forumPost, createdAt: 100),
          _event(2, kind: _desktopMessage, createdAt: 200),
        ],
        bridge: _bridgeFails,
        messageHistoryError: RelayClosedException(
          RelayCall.history,
          'error: could not connect to the database',
        ),
      );

      final list = await _forumList(session);

      expect(list.messagesError, isA<RelayClosedException>());
      expect(list.postIds, [_id(1)]);
      expect(session.historyFilters, hasLength(2));
    });

    test('reports a refusal of access to the desktop and agent read', () async {
      final refusals = <String, _FakeRelaySession>{
        // A defensive case: the bridge is not known to refuse this query,
        // but a refusal from it must not turn into an ordinary failure.
        'by the bridge': _FakeRelaySession(
          [_event(1, kind: _forumPost, createdAt: 100)],
          bridge: (_) => throw RelayQueryException(
            403,
            '{"error":"restricted: not a channel member"}',
          ),
        ),
        'by the fallback': _FakeRelaySession(
          [_event(1, kind: _forumPost, createdAt: 100)],
          bridge: _bridgeFails,
          messageHistoryError: RelayClosedException(
            RelayCall.history,
            'restricted: not a channel member',
          ),
        ),
      };

      for (final MapEntry(key: refusedBy, value: session) in refusals.entries) {
        final list = await _forumList(session);

        expect(list.accessDenied, isTrue, reason: refusedBy);
        // The refusal is the read's answer, so a later failure of the read
        // cannot bring an earlier answer back.
        expect(list.messagesError, isNull, reason: refusedBy);
      }
      // A refusal is not retried on the other transport.
      expect(refusals['by the bridge']!.historyFilters, hasLength(1));
    });

    test('keeps the newest fifty posts of both reads, with posts of one '
        'second in id order', () async {
      final session = _FakeRelaySession([
        // Forty mobile and forty desktop posts, alternating in time.
        for (var i = 0; i < 40; i++) ...[
          _event(100 + i, kind: _forumPost, createdAt: 1000 + 2 * i),
          _event(200 + i, kind: _desktopMessage, createdAt: 1001 + 2 * i),
        ],
        // Three newer posts created in the same second.
        _event(303, kind: _agentMessage, createdAt: 9000),
        _event(301, kind: _forumPost, createdAt: 9000),
        _event(302, kind: _desktopMessage, createdAt: 9000),
      ]);

      final expected = [
        _id(301),
        _id(302),
        _id(303),
        // The newest forty-seven of the alternating posts.
        for (var i = 39; i >= 17; i--) ...[_id(200 + i), _id(100 + i)],
        _id(200 + 16),
      ];
      expect(expected, hasLength(50));
      expect(await _postIds(session), expected);
    });

    test('shows a post once when a read returns it twice', () async {
      final session = _FakeRelaySession(
        [_event(1, kind: _forumPost, createdAt: 100)],
        bridge: (_) => [
          _event(2, kind: _desktopMessage, createdAt: 200),
          _event(2, kind: _desktopMessage, createdAt: 200),
        ],
      );

      expect(await _postIds(session), [_id(2), _id(1)]);
    });

    test('keeps the same merged list while both reads run again, and '
        'merges again when they have new results', () async {
      final session = _FakeRelaySession([
        _event(1, kind: _forumPost, createdAt: 100),
        _event(2, kind: _desktopMessage, createdAt: 200),
      ]);
      final container = _container(session);
      final list = container.listen(forumPostListProvider(_forum), (_, _) {});
      await container.read(forumPostsProvider(_forum).future);
      await container.read(forumMessagesProvider(_forum).future);
      final loaded = list.read();
      expect([for (final post in loaded) post.eventId], [_id(2), _id(1)]);

      // Both reads start again and get no answer yet.
      final held = session.held = Completer<void>();
      container
        ..invalidate(forumPostsProvider(_forum))
        ..invalidate(forumMessagesProvider(_forum));
      expect(container.read(forumPostsProvider(_forum)).isLoading, isTrue);
      expect(container.read(forumMessagesProvider(_forum)).isLoading, isTrue);
      expect(session.historyFilters, hasLength(2));
      expect(session.bridgeFilters, hasLength(2));
      expect(list.read(), same(loaded));

      held.complete();
      await container.read(forumPostsProvider(_forum).future);
      await container.read(forumMessagesProvider(_forum).future);
      expect(list.read(), isNot(same(loaded)));
      expect([for (final post in list.read()) post.eventId], [_id(2), _id(1)]);
    });
  });

  group('desktop and agent read on the app\'s relay session', () {
    test('falls back to a WebSocket read on the same relay when the HTTP '
        'query loses its connection', () async {
      final relays = _TwoCommunities();
      await relays.open();
      final read = relays.readMessages();
      await _pendingWork();

      relays.firstRelayQuery.completeError(
        http.ClientException('Connection closed'),
      );
      await _pendingWork();

      final request = relays.sockets.single.historyRequests.single;
      expect(request[2], {
        'kinds': [_desktopMessage, _agentMessage],
        'limit': 50,
        '#h': [_forum],
      });
      relays.sockets.single.answerEmpty(request);
      expect(await read, isNull);
    });

    test('sends no WebSocket read to either relay when the HTTP query is '
        'answered after a community switch', () async {
      final relays = _TwoCommunities();
      await relays.open();
      final read = relays.readMessages();
      await _pendingWork();

      await relays.switchCommunity();
      // A relay with no query endpoint: the answer that falls back when
      // there was no switch.
      relays.firstRelayQuery.complete(http.Response('not found', 404));
      await _pendingWork();

      expect(relays.sockets, hasLength(2));
      for (final socket in relays.sockets) {
        expect(socket.historyRequests, isEmpty);
      }
      expect(await read, isStateError);
    });

    test('sends no WebSocket read to either relay when the HTTP query '
        'loses its connection after a community switch', () async {
      final relays = _TwoCommunities();
      await relays.open();
      final read = relays.readMessages();
      await _pendingWork();

      await relays.switchCommunity();
      relays.firstRelayQuery.completeError(
        http.ClientException('Connection closed'),
      );
      await _pendingWork();

      expect(relays.sockets, hasLength(2));
      for (final socket in relays.sockets) {
        expect(socket.historyRequests, isEmpty);
      }
      expect(await read, isA<http.ClientException>());
    });

    test('holds nothing from the earlier account after another account '
        'signs in on the same relay', () async {
      final relays = _TwoCommunities();
      await relays.open();
      // The read stays listened to across the account switch.
      final messages = relays.container.listen(
        forumMessagesStateProvider(_forum),
        (_, _) {},
      );
      await _pendingWork();
      relays.firstRelayQuery.complete(
        http.Response('{"error":"restricted: not a channel member"}', 403),
      );
      await _pendingWork();
      expect(messages.read().value?.accessDenied, isTrue);

      // The new account's read is pending, without the earlier refusal.
      await relays.switchAccount();
      expect(messages.read().isLoading, isTrue);
      expect(messages.read().value, isNull);

      // It fails another way. That is an error, not a refusal.
      relays.secondAccountQuery!.complete(
        http.Response('{"error":"query timed out"}', 503),
      );
      await _pendingWork();
      expect(messages.read().hasError, isTrue);
      expect(messages.read().value, isNull);
    });
  });

  group('forum thread', () {
    Future<ForumThreadResponse> readThread(_FakeRelaySession session) =>
        _container(session).read(
          forumThreadProvider((channelId: _forum, eventId: _id(1))).future,
        );

    test('shows agent, desktop and forum replies oldest first', () async {
      final session = _FakeRelaySession([
        _event(1, kind: _forumPost, createdAt: 100),
        _event(2, kind: _forumComment, createdAt: 400, replyTo: 1),
        _event(3, kind: _agentMessage, createdAt: 300, replyTo: 1),
        _event(4, kind: _desktopMessage, createdAt: 200, replyTo: 1),
      ]);

      final thread = await readThread(session);

      expect(thread.post.eventId, _id(1));
      expect(
        [for (final reply in thread.replies) reply.eventId],
        [_id(4), _id(3), _id(2)],
      );
      // The reply read keeps its default limit.
      expect(session.historyFilters.last.toJson(), {
        'kinds': [_desktopMessage, _agentMessage, _forumComment],
        'limit': 100,
        '#e': [_id(1)],
        '#h': [_forum],
      });
    });

    test('opens a thread whose root is a desktop or agent message', () async {
      for (final rootKind in [_desktopMessage, _agentMessage]) {
        final session = _FakeRelaySession([
          _event(1, kind: rootKind, createdAt: 100),
          _event(2, kind: _forumComment, createdAt: 200, replyTo: 1),
        ]);

        final thread = await readThread(session);

        expect(thread.post.kind, rootKind);
        expect([for (final reply in thread.replies) reply.eventId], [_id(2)]);
      }
    });
  });
}
