part of 'forum_widgets_test.dart';

/// The relay under a forum thread: it answers the read of the root by id,
/// and each read of replies with the newest [NostrFilter.limit] stored
/// replies of the kinds asked for.
class _ThreadRelay extends RelaySessionNotifier {
  _ThreadRelay(this.stored, {this.agentRepliesError});

  final List<NostrEvent> stored;

  /// What the read of agent replies fails with.
  final Object? agentRepliesError;

  @override
  SessionState build() => const SessionState(status: SessionStatus.connected);

  @override
  Future<List<NostrEvent>> fetchHistory(
    NostrFilter filter, {
    Duration timeout = const Duration(seconds: 8),
  }) async {
    if (filter.ids case final ids?) {
      return [
        for (final event in stored)
          if (ids.contains(event.id)) event,
      ];
    }
    final parents = filter.tags['#e'];
    if (parents == null) return const [];
    if (filter.kinds.contains(EventKind.streamMessageV2)) {
      if (agentRepliesError case final error?) throw error;
    }
    final replies = [
      for (final event in stored)
        if (filter.kinds.contains(event.kind) &&
            parents.contains(event.threadReference.parentId))
          event,
    ]..sort((a, b) => b.createdAt.compareTo(a.createdAt));
    return replies.take(filter.limit).toList();
  }

  @override
  Future<void Function()> subscribe(
    NostrFilter filter,
    void Function(NostrEvent) onEvent, {
    void Function(String message)? onClosed,
  }) async => () {};

  @override
  Future<void Function()> subscribeWithStatus(
    NostrFilter filter,
    void Function(NostrEvent) onEvent, {
    void Function(String message)? onClosed,
    required void Function(RelaySubscriptionStatus status) onStatusChanged,
    bool resumeSince = true,
  }) async => () {};
}

/// A forum post with a hundred desktop and forum replies, then five newer
/// agent replies.
List<NostrEvent> _longThread() => [
  _mobilePost(1, 'Opening post', createdAt: 100),
  for (var i = 0; i < 100; i++)
    _listEvent(
      100 + i,
      'Reply ${i + 1}',
      kind: i.isEven ? EventKind.streamMessage : EventKind.forumComment,
      createdAt: 1000 + i,
      replyTo: 1,
    ),
  for (var i = 0; i < 5; i++)
    _listEvent(
      200 + i,
      'Agent reply ${i + 1}',
      kind: EventKind.streamMessageV2,
      createdAt: 2000 + i,
      replyTo: 1,
    ),
];

Future<void> _openThread(WidgetTester tester, _ThreadRelay relay) async {
  await tester.pumpWidget(
    _buildLiveForum(
      relay,
      ForumThreadPage(
        channelId: _channelId,
        postEventId: _id(1),
        currentPubkey: 'self',
        isMember: true,
        isArchived: false,
      ),
    ),
  );
  // The reads answer, then the profiles of the authors are asked for.
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 100));
}

void _forumThreadJourneys() {
  group('forum thread replies', () {
    testWidgets('newer agent replies take no place from the hundred desktop '
        'and forum replies', (tester) async {
      await _openThread(tester, _ThreadRelay(_longThread()));

      expect(find.text('105 replies'), findsOneWidget);
      // The oldest reply is the first under the post.
      expect(find.text('Reply 1'), findsOneWidget);
      expect(find.text('Couldn’t load agent replies'), findsNothing);
      await tester.scrollUntilVisible(
        find.text('Agent reply 5'),
        2000,
        scrollable: find.byType(Scrollable).first,
        maxScrolls: 200,
      );
      expect(find.text('Agent reply 5'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('shows the other replies and says agent replies are missing '
        'when only their read fails', (tester) async {
      await _openThread(
        tester,
        _ThreadRelay(_longThread(), agentRepliesError: _bridgeDown),
      );

      expect(find.text('100 replies'), findsOneWidget);
      expect(find.text('Reply 1'), findsOneWidget);
      expect(find.text('Couldn’t load agent replies'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });
  });
}
