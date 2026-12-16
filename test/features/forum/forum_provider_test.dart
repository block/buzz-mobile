import 'package:buzz/features/forum/forum_models.dart';
import 'package:buzz/features/forum/forum_provider.dart';
import 'package:buzz/shared/relay/relay.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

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
  _FakeRelaySession(this.stored);

  final List<NostrEvent> stored;

  final historyFilters = <NostrFilter>[];

  @override
  SessionState build() => const SessionState(status: SessionStatus.connected);

  @override
  Future<List<NostrEvent>> fetchHistory(
    NostrFilter filter, {
    Duration timeout = const Duration(seconds: 8),
  }) async {
    historyFilters.add(filter);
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
    return matches.take(filter.limit).toList();
  }
}

/// The relay's order: newest first, then ascending id.
int _newestFirst(NostrEvent a, NostrEvent b) => a.createdAt != b.createdAt
    ? b.createdAt.compareTo(a.createdAt)
    : a.id.compareTo(b.id);

/// Reads the thread of event 1 from [session]'s relay.
Future<ForumThreadResponse> _readThread(_FakeRelaySession session) {
  final container = ProviderContainer(
    // A failed read stays failed, so a test can read the error.
    retry: (_, _) => null,
    overrides: [relaySessionProvider.overrideWith(() => session)],
  );
  addTearDown(container.dispose);
  return container.read(
    forumThreadProvider((channelId: _forum, eventId: _id(1))).future,
  );
}

List<String> _replyIds(ForumThreadResponse thread) => [
  for (final reply in thread.replies) reply.eventId,
];

void main() {
  group('forum thread', () {
    test('shows agent, desktop and forum replies oldest first', () async {
      final session = _FakeRelaySession([
        _event(1, kind: _forumPost, createdAt: 100),
        _event(2, kind: _forumComment, createdAt: 400, replyTo: 1),
        _event(3, kind: _agentMessage, createdAt: 300, replyTo: 1),
        _event(4, kind: _desktopMessage, createdAt: 200, replyTo: 1),
      ]);

      final thread = await _readThread(session);

      expect(thread.post.eventId, _id(1));
      expect(_replyIds(thread), [_id(4), _id(3), _id(2)]);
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

        final thread = await _readThread(session);

        expect(thread.post.kind, rootKind);
        expect(_replyIds(thread), [_id(2)]);
      }
    });
  });
}
