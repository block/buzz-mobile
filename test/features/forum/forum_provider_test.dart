import 'dart:async';

import 'package:buzz/features/forum/forum_models.dart';
import 'package:buzz/features/forum/forum_provider.dart';
import 'package:buzz/main.dart' show channelHistoryBinding;
import 'package:buzz/shared/relay/relay.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:nostr/nostr.dart' as nostr;

const _forum = 'forum-1';

const _desktopMessage = 9;
const _agentMessage = 40002;
const _forumPost = 45001;
const _forumComment = 45003;

/// A valid event id, so a reply's `e` tag naming it is read as its parent.
String _id(int n) => n.toRadixString(16).padLeft(64, '0');

NostrEvent _event(
  int n, {
  required int kind,
  required int createdAt,
  int? replyTo,
}) => NostrEvent(
  id: _id(n),
  pubkey: 'author',
  createdAt: createdAt,
  kind: kind,
  tags: [
    ['h', _forum],
    if (replyTo != null) ['e', _id(replyTo), '', 'reply'],
  ],
  content: 'event $n',
  sig: '',
);

/// A relay holding [stored]. It answers a read with the newest
/// [NostrFilter.limit] events the filter matches, as the Buzz relay does.
class _FakeRelaySession extends RelaySessionNotifier {
  _FakeRelaySession(this.stored, {this.agentRepliesError});

  final List<NostrEvent> stored;

  /// What the read of agent replies fails with, while set.
  Object? agentRepliesError;

  /// What the next read of agent replies waits for, before it answers with
  /// what was stored when it was asked.
  Completer<void>? agentRepliesHold;

  final historyFilters = <NostrFilter>[];

  @override
  SessionState build() => const SessionState(status: SessionStatus.connected);

  @override
  Future<List<NostrEvent>> fetchHistory(
    NostrFilter filter, {
    Duration timeout = const Duration(seconds: 8),
  }) async {
    historyFilters.add(filter);
    final error = agentRepliesError;
    if (error != null &&
        filter.kinds.contains(_agentMessage) &&
        !_isRoot(filter)) {
      throw error;
    }
    final matches = stored.where((event) {
      final hasEveryTag = filter.tags.entries.every(
        (wanted) => event.tags.any(
          (tag) => '#${tag[0]}' == wanted.key && wanted.value.contains(tag[1]),
        ),
      );
      return filter.kinds.contains(event.kind) &&
          (filter.ids?.contains(event.id) ?? true) &&
          hasEveryTag;
    }).toList()..sort(_newestFirst);
    final answer = matches.take(filter.limit).toList();
    if (filter.kinds.contains(_agentMessage) && !_isRoot(filter)) {
      final hold = agentRepliesHold;
      agentRepliesHold = null;
      await hold?.future;
    }
    return answer;
  }

  bool _isRoot(NostrFilter filter) => filter.ids != null;
}

/// The relay's order: newest first, then ascending id.
int _newestFirst(NostrEvent a, NostrEvent b) => a.createdAt != b.createdAt
    ? b.createdAt.compareTo(a.createdAt)
    : a.id.compareTo(b.id);

final _thread = forumThreadProvider((channelId: _forum, eventId: _id(1)));

/// A container over [session]'s relay, signed in to one account.
ProviderContainer _container(_FakeRelaySession session) {
  final container = ProviderContainer(
    // A failed read stays failed, so a test can read the error.
    retry: (_, _) => null,
    overrides: [
      ...channelHistoryBinding,
      relaySessionProvider.overrideWith(() => session),
      relayConfigProvider.overrideWithBuild(
        (_, _) => RelayConfig(
          baseUrl: 'https://relay.example.org',
          nsec: nostr.Keys.generate().nsec,
        ),
      ),
    ],
  );
  addTearDown(container.dispose);
  return container;
}

/// Reads the thread of event 1 from [session]'s relay.
Future<ForumThreadResponse> _readThread(_FakeRelaySession session) =>
    _container(session).read(_thread.future);

List<String> _replyIds(ForumThreadResponse thread) => [
  for (final reply in thread.replies) reply.eventId,
];

/// A hundred desktop and forum replies to event 1, ids 100 to 199, oldest
/// first.
List<NostrEvent> _hundredReplies() => [
  for (var i = 0; i < 100; i++)
    _event(
      100 + i,
      kind: i.isEven ? _desktopMessage : _forumComment,
      createdAt: 1000 + i,
      replyTo: 1,
    ),
];

void main() {
  group('forum thread', () {
    test('shows agent, desktop and forum replies oldest first, with the '
        'agent replies from a read of their own', () async {
      final session = _FakeRelaySession([
        _event(1, kind: _forumPost, createdAt: 100),
        _event(2, kind: _forumComment, createdAt: 400, replyTo: 1),
        _event(3, kind: _agentMessage, createdAt: 300, replyTo: 1),
        _event(4, kind: _desktopMessage, createdAt: 200, replyTo: 1),
      ]);

      final thread = await _readThread(session);

      expect(thread.post.eventId, _id(1));
      expect(_replyIds(thread), [_id(4), _id(3), _id(2)]);
      expect(thread.agentRepliesUnavailable, isFalse);
      // The root, then the two reads of replies, each with a hundred places.
      expect(
        [for (final filter in session.historyFilters.skip(1)) filter.toJson()],
        [
          {
            'kinds': [_desktopMessage, _forumComment],
            'limit': 100,
            '#e': [_id(1)],
            '#h': [_forum],
          },
          {
            'kinds': [_agentMessage],
            'limit': 100,
            '#e': [_id(1)],
            '#h': [_forum],
          },
        ],
      );
    });

    test('opens a thread whose root is a desktop or agent message', () async {
      for (final rootKind in [_desktopMessage, _agentMessage]) {
        final session = _FakeRelaySession([
          _event(1, kind: rootKind, createdAt: 100),
          _event(2, kind: _forumComment, createdAt: 200, replyTo: 1),
        ]);

        final thread = await _readThread(session);

        expect(thread.post.kind, rootKind);
        expect(_replyIds(thread), [_id(2)]);
      }
    });

    test('keeps all hundred desktop and forum replies when newer agent '
        'replies arrive', () async {
      final session = _FakeRelaySession([
        _event(1, kind: _forumPost, createdAt: 100),
        ..._hundredReplies(),
        for (var i = 0; i < 5; i++)
          _event(200 + i, kind: _agentMessage, createdAt: 2000 + i, replyTo: 1),
      ]);

      final thread = await _readThread(session);

      expect(_replyIds(thread), [
        for (var i = 0; i < 100; i++) _id(100 + i),
        for (var i = 0; i < 5; i++) _id(200 + i),
      ]);
    });

    test('shows the desktop and forum replies, and says agent replies are '
        'missing, when only the agent read fails', () async {
      final session = _FakeRelaySession(
        [
          _event(1, kind: _forumPost, createdAt: 100),
          _event(2, kind: _forumComment, createdAt: 400, replyTo: 1),
          _event(3, kind: _agentMessage, createdAt: 300, replyTo: 1),
          _event(4, kind: _desktopMessage, createdAt: 200, replyTo: 1),
        ],
        agentRepliesError: RelayQueryException(
          500,
          '{"error":"internal server error"}',
        ),
      );

      final thread = await _readThread(session);

      expect(_replyIds(thread), [_id(4), _id(2)]);
      expect(thread.agentRepliesUnavailable, isTrue);
    });

    group('after its agent read fails in an ordinary way on a later read', () {
      final bridgeDown = RelayQueryException(
        500,
        '{"error":"internal server error"}',
      );
      final agentReply = _event(
        3,
        kind: _agentMessage,
        createdAt: 300,
        replyTo: 1,
      );

      /// A thread read once with [agentReply], whose agent read then fails
      /// while a new forum reply arrives.
      Future<(_FakeRelaySession, ProviderContainer)>
      failedAfterSuccess() async {
        final session = _FakeRelaySession([
          _event(1, kind: _forumPost, createdAt: 100),
          _event(2, kind: _forumComment, createdAt: 200, replyTo: 1),
          agentReply,
        ]);
        final container = _container(session);
        expect(_replyIds(await container.read(_thread.future)), [
          _id(2),
          _id(3),
        ]);

        session
          ..agentRepliesError = bridgeDown
          ..stored.add(
            _event(4, kind: _forumComment, createdAt: 400, replyTo: 1),
          );
        return (session, container);
      }

      test('keeps the agent replies it had beside the other replies as just '
          'read, then takes the agent replies of the next read', () async {
        final (session, container) = await failedAfterSuccess();

        final failed = await container.refresh(_thread.future);
        expect(_replyIds(failed), [_id(2), _id(3), _id(4)]);
        expect(failed.agentRepliesUnavailable, isTrue);

        session
          ..agentRepliesError = null
          ..stored.add(
            _event(5, kind: _agentMessage, createdAt: 500, replyTo: 1),
          );
        final recovered = await container.refresh(_thread.future);
        expect(_replyIds(recovered), [_id(2), _id(3), _id(4), _id(5)]);
        expect(recovered.agentRepliesUnavailable, isFalse);
      });

      test(
        'shows no agent reply once the agent read succeeds with none',
        () async {
          final (session, container) = await failedAfterSuccess();
          expect(
            _replyIds(await container.refresh(_thread.future)),
            contains(_id(3)),
          );

          session
            ..agentRepliesError = null
            ..stored.remove(agentReply);
          final emptied = await container.refresh(_thread.future);
          expect(_replyIds(emptied), [_id(2), _id(4)]);
          expect(emptied.agentRepliesUnavailable, isFalse);

          // A failure after that has no agent reply to keep.
          session.agentRepliesError = bridgeDown;
          expect(_replyIds(await container.refresh(_thread.future)), [
            _id(2),
            _id(4),
          ]);
        },
      );

      test('keeps no agent reply of an account for the account that signs in '
          'next', () async {
        final (_, container) = await failedAfterSuccess();

        container
            .read(relayConfigProvider.notifier)
            .update(
              baseUrl: 'https://relay.example.org',
              nsec: nostr.Keys.generate().nsec,
            );
        final next = await container.read(_thread.future);
        expect(_replyIds(next), [_id(2), _id(4)]);
        expect(next.agentRepliesUnavailable, isTrue);
      });
    });

    test('keeps the agent replies of the latest read when an earlier read '
        'answers after it', () async {
      final earlier = _event(
        3,
        kind: _agentMessage,
        createdAt: 300,
        replyTo: 1,
      );
      final session = _FakeRelaySession([
        _event(1, kind: _forumPost, createdAt: 100),
        earlier,
      ]);
      final container = _container(session);

      // The first read's agent request is still out when the second read
      // starts and answers.
      final hold = session.agentRepliesHold = Completer<void>();
      container.listen(_thread, (_, _) {});
      await Future<void>.delayed(Duration.zero);
      session.stored
        ..remove(earlier)
        ..add(_event(5, kind: _agentMessage, createdAt: 500, replyTo: 1));
      expect(_replyIds(await container.refresh(_thread.future)), [_id(5)]);
      hold.complete();
      await Future<void>.delayed(Duration.zero);

      session.agentRepliesError = RelayQueryException(
        500,
        '{"error":"internal server error"}',
      );
      final failed = await container.refresh(_thread.future);
      expect(_replyIds(failed), [_id(5)]);
      expect(failed.agentRepliesUnavailable, isTrue);
    });

    test('fails when the agent read is refused access or meets the relay '
        'deadline', () async {
      final failures = <Object>[
        RelayClosedException(
          RelayCall.history,
          'restricted: not a channel member',
        ),
        Exception('error: query timed out'),
      ];
      for (final failure in failures) {
        final session = _FakeRelaySession([
          _event(1, kind: _forumPost, createdAt: 100),
          _event(2, kind: _forumComment, createdAt: 400, replyTo: 1),
        ], agentRepliesError: failure);

        await expectLater(_readThread(session), throwsA(same(failure)));
      }
    });
  });
}
