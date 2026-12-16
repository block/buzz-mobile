part of 'forum_widgets_test.dart';

/// The relay under a forum thread: it answers the read of the root by id,
/// and each read of replies with the newest [NostrFilter.limit] stored
/// replies of the kinds asked for.
class _ThreadRelay extends RelaySessionNotifier {
  _ThreadRelay(this.stored, {this.agentRepliesError});

  final List<NostrEvent> stored;

  /// What the read of agent replies fails with, while set.
  Object? agentRepliesError;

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

/// A forum post with a desktop, a forum and an agent reply, oldest first.
List<NostrEvent> _shortThread() => [
  _mobilePost(1, 'Opening post', createdAt: 100),
  _listEvent(
    2,
    'Desktop reply',
    kind: EventKind.streamMessage,
    createdAt: 200,
    replyTo: 1,
  ),
  _listEvent(
    3,
    'Forum reply',
    kind: EventKind.forumComment,
    createdAt: 300,
    replyTo: 1,
  ),
  _listEvent(
    4,
    'Agent reply',
    kind: EventKind.streamMessageV2,
    createdAt: 400,
    replyTo: 1,
  ),
];

void _forumThreadJourneys() {
  const notice = 'Couldn’t load agent replies';

  group('forum thread whose agent read fails on a poll', () {
    const replies = ['Desktop reply', 'Forum reply', 'Agent reply'];
    List<Rect> places(WidgetTester tester) => [
      for (final reply in replies) tester.getRect(find.text(reply)),
    ];

    testWidgets('keeps the agent replies it showed, and moves no reply as '
        'the notice comes and goes', (tester) async {
      final relay = _ThreadRelay(_shortThread());
      await _openThread(tester, relay);
      expect(find.text('3 replies'), findsOneWidget);
      expect(find.text(notice), findsNothing);
      final before = places(tester);

      // The next poll's agent read fails, and a new forum reply arrives.
      relay
        ..agentRepliesError = _bridgeDown
        ..stored.add(
          _listEvent(
            5,
            'Newer forum reply',
            kind: EventKind.forumComment,
            createdAt: 500,
            replyTo: 1,
          ),
        );
      await tester.pump(const Duration(seconds: 10));
      await tester.pump();
      expect(find.text(notice), findsOneWidget);
      expect(find.text('4 replies'), findsOneWidget);
      expect(find.text('Newer forum reply'), findsOneWidget);
      expect(places(tester), before);
      // The notice is over the list, not a row of it.
      expect(
        find.descendant(of: find.byType(ListView), matching: find.text(notice)),
        findsNothing,
      );

      relay.agentRepliesError = null;
      await tester.pump(const Duration(seconds: 10));
      await tester.pump();
      expect(find.text(notice), findsNothing);
      expect(places(tester), before);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a press that the notice arrives in acts on the reply it '
        'began on', (tester) async {
      String? copied;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copied = (call.arguments as Map)['text'] as String;
          }
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      final relay = _ThreadRelay(_shortThread());
      await _openThread(tester, relay);
      // Just before the poll, ten seconds after the thread opened.
      await tester.pump(const Duration(milliseconds: 9800));
      relay.agentRepliesError = _bridgeDown;

      // The second reply's actions.
      final actions = find.byTooltip('Reply actions').at(1);
      final place = tester.getRect(actions);
      final press = await tester.startGesture(place.center);
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pump();
      expect(find.text(notice), findsOneWidget);
      expect(tester.getRect(actions), place);

      await press.up();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.tap(find.text('Copy text'));
      await tester.pump();
      expect(copied, 'Forum reply');
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pumpWidget(const SizedBox());
    });
  });

  group('forum thread replies', () {
    testWidgets('newer agent replies take no place from the hundred desktop '
        'and forum replies', (tester) async {
      await _openThread(tester, _ThreadRelay(_longThread()));

      expect(find.text('105 replies'), findsOneWidget);
      // The oldest reply is the first under the post.
      expect(find.text('Reply 1'), findsOneWidget);
      expect(find.text(notice), findsNothing);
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
      expect(find.text(notice), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });
  });
}
