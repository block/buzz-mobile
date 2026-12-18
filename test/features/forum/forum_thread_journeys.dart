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

/// The reads a forum thread makes each time it loads.
enum _ThreadRead { root, replies, agentReplies }

/// A [_ThreadRelay] that counts the reads of the thread, and fails those
/// named in [failing] with [failure].
class _CountedThreadRelay extends _ThreadRelay {
  _CountedThreadRelay(
    super.stored, {
    required this.failure,
    required this.failing,
  });

  /// What a read named in [failing] fails with.
  final Object failure;

  Set<_ThreadRead> failing;

  /// The reads of the thread so far: three each time it loads.
  int reads = 0;

  @override
  Future<List<NostrEvent>> fetchHistory(
    NostrFilter filter, {
    Duration timeout = const Duration(seconds: 8),
  }) async {
    final read = switch (filter) {
      NostrFilter(ids: _?) => _ThreadRead.root,
      _ when !filter.tags.containsKey('#e') => null,
      _ when filter.kinds.contains(EventKind.streamMessageV2) =>
        _ThreadRead.agentReplies,
      _ => _ThreadRead.replies,
    };
    if (read == null) return super.fetchHistory(filter, timeout: timeout);
    // The journeys here end within a few hundred reads. More is a thread
    // that reads without stopping.
    if (++reads > 600) throw StateError('The thread read $reads times');
    if (failing.contains(read)) throw failure;
    return super.fetchHistory(filter, timeout: timeout);
  }
}

Future<void> _openThread(
  WidgetTester tester,
  _ThreadRelay relay, {
  TextScaler textScaler = TextScaler.noScaling,
  Duration? Function(int retryCount, Object error) retry = _noRetry,
}) async {
  await tester.pumpWidget(
    _buildLiveForum(
      relay,
      retry: retry,
      Builder(
        builder: (context) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: textScaler),
          child: ForumThreadPage(
            channelId: _channelId,
            postEventId: _id(1),
            currentPubkey: 'self',
            isMember: true,
            isArchived: false,
          ),
        ),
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
  // The notice over the list. A copy of it that is never shown keeps its
  // room at the end of the list, so the text alone does not find it.
  final notice = find.byKey(
    const ValueKey('forum-thread-agent-replies-notice'),
  );

  group('forum thread whose load fails, under the retry policy of the '
      'app', () {
    final failed = find.text('Failed to load thread');
    final retry = find.byKey(const ValueKey('load-error-retry'));

    /// Taps Retry and lets the reads it makes answer.
    Future<void> tapRetry(WidgetTester tester) async {
      await tester.tap(retry);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
    }

    for (final (name, refused) in [
      ('its root read', {_ThreadRead.root}),
      ('its read of desktop and forum replies', {_ThreadRead.replies}),
      ('its read of agent replies', {_ThreadRead.agentReplies}),
      ('all three of its reads', _ThreadRead.values.toSet()),
    ]) {
      testWidgets('with $name refused access to the channel, shows the '
          'failure and reads nothing more until Retry is tapped', (
        tester,
      ) async {
        final relay = _CountedThreadRelay(
          _shortThread(),
          failure: _notAMember,
          failing: refused,
        );
        await _openThread(tester, relay, retry: relayProviderRetry);
        expect(failed, findsOneWidget);
        expect(retry, findsOneWidget);
        expect(relay.reads, 3);

        // A minute: six of the page's polls, and longer than the app keeps
        // retrying a failed read.
        await _elapse(tester, seconds: 60);
        expect(relay.reads, 3);
        expect(failed, findsOneWidget);

        // A Retry that is refused again reads once more and stops again.
        await tapRetry(tester);
        expect(relay.reads, 6);
        expect(failed, findsOneWidget);
        await _elapse(tester, seconds: 60);
        expect(relay.reads, 6);

        // Access is back. Retry shows the thread, and the page polls again.
        relay.failing = const {};
        await tapRetry(tester);
        expect(relay.reads, 9);
        expect(failed, findsNothing);
        expect(find.text('Opening post'), findsOneWidget);
        expect(find.text('3 replies'), findsOneWidget);
        await _elapse(tester, seconds: 10);
        expect(relay.reads, 12);
        await tester.pumpWidget(const SizedBox());
      });
    }

    testWidgets('with a read that fails in an ordinary way, keeps retrying '
        'and polling, and shows the thread once a poll reads it', (
      tester,
    ) async {
      final relay = _CountedThreadRelay(
        _shortThread(),
        failure: Exception('reset'),
        failing: {_ThreadRead.root},
      );
      await _openThread(tester, relay, retry: relayProviderRetry);
      expect(relay.reads, 3);

      await _elapse(tester, seconds: 60);
      expect(relay.reads, 51);
      expect(failed, findsOneWidget);

      relay.failing = const {};
      await _elapse(tester, seconds: 10);
      expect(failed, findsNothing);
      expect(find.text('Opening post'), findsOneWidget);
      // The profiles of the authors are asked for.
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pumpWidget(const SizedBox());
    });
  });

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
      expect(notice, findsNothing);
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
      expect(notice, findsOneWidget);
      expect(find.text('4 replies'), findsOneWidget);
      expect(find.text('Newer forum reply'), findsOneWidget);
      expect(places(tester), before);
      expect(
        find.descendant(
          of: notice,
          matching: find.text('Couldn’t load agent replies'),
        ),
        findsOneWidget,
      );
      // The notice is over the list, not a row of it.
      expect(
        find.descendant(of: find.byType(ListView), matching: notice),
        findsNothing,
      );

      relay.agentRepliesError = null;
      await tester.pump(const Duration(seconds: 10));
      await tester.pump();
      expect(notice, findsNothing);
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
      expect(notice, findsOneWidget);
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

  group('forum thread scrolled to its end, narrow and at a large text '
      'size', () {
    /// Opens the short thread 320 wide at twice the text size, where
    /// the notice wraps, and scrolls to the end of the replies.
    Future<_ThreadRelay> openAtEnd(WidgetTester tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final relay = _ThreadRelay(_shortThread());
      await _openThread(tester, relay, textScaler: const TextScaler.linear(2));
      final position = tester
          .state<ScrollableState>(find.byType(Scrollable).first)
          .position;
      // The list measures its rows as it reaches them.
      for (var i = 0; i < 3; i++) {
        position.jumpTo(position.maxScrollExtent);
        await tester.pump();
      }
      expect(position.pixels, position.maxScrollExtent);
      expect(position.pixels, greaterThan(0));
      return relay;
    }

    final lastReply = find.text('Agent reply');

    testWidgets('the last reply is clear of the notice and keeps its place '
        'as the notice comes and goes', (tester) async {
      final relay = await openAtEnd(tester);
      expect(notice, findsNothing);
      final place = tester.getRect(lastReply);

      relay.agentRepliesError = _bridgeDown;
      await tester.pump(const Duration(seconds: 10));
      await tester.pump();
      expect(notice, findsOneWidget);
      // The notice wrapped: it is taller than one line of it.
      expect(tester.getSize(notice).height, greaterThan(Grid.xl));
      expect(tester.getRect(lastReply), place);
      expect(
        tester.getRect(lastReply).bottom,
        lessThanOrEqualTo(tester.getRect(notice).top),
      );

      relay.agentRepliesError = null;
      await tester.pump(const Duration(seconds: 10));
      await tester.pump();
      expect(notice, findsNothing);
      expect(tester.getRect(lastReply), place);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('the last reply is clear of a notice that is there when the '
        'thread opens', (tester) async {
      final relay = _ThreadRelay(
        _shortThread(),
        agentRepliesError: _bridgeDown,
      );
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await _openThread(tester, relay, textScaler: const TextScaler.linear(2));
      final position = tester
          .state<ScrollableState>(find.byType(Scrollable).first)
          .position;
      for (var i = 0; i < 3; i++) {
        position.jumpTo(position.maxScrollExtent);
        await tester.pump();
      }

      expect(notice, findsOneWidget);
      expect(
        tester.getRect(find.text('Forum reply')).bottom,
        lessThanOrEqualTo(tester.getRect(notice).top),
      );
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
      expect(notice, findsNothing);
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
      expect(notice, findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a thread with no reply to show does not say it has none '
        'while the read of agent replies fails, and says so once that read '
        'answers with none', (tester) async {
      const empty = 'No replies yet. Be the first to respond.';
      final total = find.textContaining(RegExp(r'^\d+ repl'));
      final relay = _ThreadRelay([
        _mobilePost(1, 'Opening post', createdAt: 100),
      ], agentRepliesError: _bridgeDown);
      await _openThread(tester, relay);

      // The other read answered with no reply. The thread may have agent
      // replies, so it gives no count and does not say it is empty.
      expect(find.text('Opening post'), findsOneWidget);
      expect(notice, findsOneWidget);
      expect(find.text(empty), findsNothing);
      expect(total, findsNothing);

      // The next poll's reads all answer, with no reply.
      relay.agentRepliesError = null;
      await tester.pump(const Duration(seconds: 10));
      await tester.pump();
      expect(notice, findsNothing);
      expect(find.text('0 replies'), findsOneWidget);
      expect(find.text(empty), findsOneWidget);

      // The agent read fails again, with nothing saved to show.
      relay.agentRepliesError = _bridgeDown;
      await tester.pump(const Duration(seconds: 10));
      await tester.pump();
      expect(notice, findsOneWidget);
      expect(find.text(empty), findsNothing);
      expect(total, findsNothing);
      await tester.pumpWidget(const SizedBox());
    });
  });
}
