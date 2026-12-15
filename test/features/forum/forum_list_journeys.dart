part of 'forum_widgets_test.dart';

const _desktopMessage = 9;
const _agentMessage = 40002;

NostrEvent _listEvent(
  String content, {
  required int kind,
  required int createdAt,
  String pubkey = 'alice',
}) => NostrEvent(
  id: 'id of $content',
  pubkey: pubkey,
  createdAt: createdAt,
  kind: kind,
  tags: const [
    ['h', _channelId],
  ],
  content: content,
  sig: '',
);

/// A relay whose forum-post read answers [forumPosts], and whose desktop and
/// agent query waits for the test to answer it.
class _ForumListSession extends RelaySessionNotifier {
  _ForumListSession({this.forumPosts = const []});

  final List<NostrEvent> forumPosts;

  /// What the forum-post read fails with, when set.
  Object? forumPostsError;

  /// What the forum-post read waits for before it finishes, when set.
  Completer<void>? forumPostsHeld;

  /// The desktop and agent queries the list sent, oldest first.
  final messageQueries = <Completer<List<NostrEvent>>>[];

  /// What the WebSocket read that follows a failed query fails with.
  Object fallbackError = RelayClosedException(
    RelayCall.history,
    'error: could not connect to the database',
  );

  int forumPostReads = 0;
  int fallbackReads = 0;

  /// The key the app signs with, and so the person using it.
  final keys = nostr.Keys.generate();

  /// The events the app published to the relay, oldest first.
  final published = <NostrEvent>[];

  @override
  SessionState build() => const SessionState(status: SessionStatus.connected);

  @override
  Future<NostrEvent> publish(
    NostrEvent event, {
    Duration timeout = const Duration(seconds: 8),
    Future<bool> Function()? mayPublish,
  }) async {
    published.add(event);
    return event;
  }

  @override
  Future<List<NostrEvent>> queryRelay(
    List<NostrFilter> filters, {
    Duration timeout = const Duration(seconds: 8),
  }) {
    if (!filters.single.kinds.contains(_desktopMessage)) {
      return Future.value(const []);
    }
    final query = Completer<List<NostrEvent>>();
    messageQueries.add(query);
    return query.future;
  }

  @override
  Future<List<NostrEvent>> fetchHistory(
    NostrFilter filter, {
    Duration timeout = const Duration(seconds: 8),
  }) async {
    if (filter.kinds.contains(EventKind.forumPost)) {
      forumPostReads++;
      await forumPostsHeld?.future;
      if (forumPostsError case final error?) throw error;
      return forumPosts;
    }
    if (filter.kinds.contains(_desktopMessage)) {
      fallbackReads++;
      throw fallbackError;
    }
    return const [];
  }
}

/// The relay's HTTP query endpoint failing in a way that starts the fallback.
final _bridgeDown = RelayQueryException(
  500,
  '{"error":"internal server error"}',
);

/// The forum list over [session], with the app's provider retry policy
/// unless [retry] replaces it. Building it with [open] false and then true
/// leaves the forum and returns.
Widget _buildForumList(
  _ForumListSession session, {
  bool open = true,
  Duration? Function(int retryCount, Object error) retry = relayProviderRetry,
}) => _buildLiveForum(
  session,
  open
      ? ForumPostsView(
          channel: _forumChannel,
          currentPubkey: session.keys.public,
        )
      : const SizedBox(),
  retry: retry,
  overrides: [
    relayConfigProvider.overrideWithBuild(
      (_, _) => RelayConfig(
        baseUrl: 'https://relay.example',
        nsec: session.keys.nsec,
      ),
    ),
  ],
);

/// Signs another account in on the same relay while the forum list stays on
/// screen.
void _switchAccount(WidgetTester tester) {
  ProviderScope.containerOf(tester.element(find.byType(ForumPostsView)))
      .read(relayConfigProvider.notifier)
      .update(
        baseUrl: 'https://relay.example',
        nsec: nostr.Keys.generate().nsec,
      );
}

/// The posts the list shows, top to bottom.
List<String> _shownPosts(WidgetTester tester) => [
  for (final card in tester.widgetList<ForumPostCard>(
    find.byType(ForumPostCard),
  ))
    card.post.content,
];

/// Lets answered reads, and reads that a tap or the timer started, reach the
/// screen. The clock moves a tick because a read started outside a frame can
/// wait for a zero-length timer.
Future<void> _settle(WidgetTester tester) async {
  await tester.pump(const Duration(milliseconds: 1));
  await tester.pump();
}

/// Lets [seconds] pass one second at a time, so the screen follows each
/// timer before the next one fires.
Future<void> _elapse(WidgetTester tester, {required int seconds}) async {
  for (var second = 0; second < seconds; second++) {
    await tester.pump(const Duration(seconds: 1));
  }
  await _settle(tester);
}

/// Unmounts the list once the live subscriptions its post cards opened have
/// stopped waiting for the relay to confirm them.
Future<void> _unmount(WidgetTester tester) async {
  await tester.pump(const Duration(seconds: 1));
  await tester.pumpWidget(const SizedBox());
}

/// The forum list journeys: the post list over a relay that answers the
/// forum-post read and the desktop and agent read separately.
void _forumListJourneys() {
  group('forum list with desktop and agent posts', () {
    const messagesFailed = 'Couldn’t load desktop and agent posts';
    final retryMessages = find.widgetWithText(TextButton, 'Retry');
    final messagesLoading = find.byWidgetPredicate(
      (widget) =>
          widget is BuzzLoadingIndicator &&
          widget.semanticLabel == 'Loading desktop and agent posts',
    );
    final mobilePost = _listEvent(
      'Mobile post',
      kind: EventKind.forumPost,
      createdAt: 200,
    );

    testWidgets('shows mobile posts while the desktop and agent read is '
        'pending, then its failure, then its posts after Retry', (
      tester,
    ) async {
      final session = _ForumListSession(forumPosts: [mobilePost]);
      await tester.pumpWidget(_buildForumList(session));
      await _settle(tester);

      // The mobile post shows before the desktop and agent query answers.
      expect(_shownPosts(tester), ['Mobile post']);
      expect(messagesLoading, findsOneWidget);
      expect(session.messageQueries, hasLength(1));

      // The timer reads the forum posts again and leaves the pending query
      // alone.
      await tester.pump(const Duration(seconds: 15));
      await _settle(tester);
      expect(session.forumPostReads, 2);
      expect(session.messageQueries, hasLength(1));

      // The query fails, and so does the WebSocket read that follows it.
      session.messageQueries.last.completeError(_bridgeDown);
      await _settle(tester);
      expect(session.fallbackReads, 1);
      expect(find.text(messagesFailed), findsOneWidget);
      expect(messagesLoading, findsNothing);
      expect(_shownPosts(tester), ['Mobile post']);
      // The failure stays until Retry or the timer; it is not retried at once.
      await tester.pump(const Duration(seconds: 1));
      expect(session.messageQueries, hasLength(1));
      expect(find.text(messagesFailed), findsOneWidget);

      await tester.tap(retryMessages);
      await _settle(tester);
      expect(session.messageQueries, hasLength(2));
      expect(find.text(messagesFailed), findsNothing);
      expect(messagesLoading, findsOneWidget);

      session.messageQueries.last.complete([
        _listEvent('Agent post', kind: _agentMessage, createdAt: 100),
        _listEvent('Desktop post', kind: _desktopMessage, createdAt: 300),
      ]);
      await _settle(tester);
      expect(find.text(messagesFailed), findsNothing);
      expect(messagesLoading, findsNothing);
      expect(_shownPosts(tester), [
        'Desktop post',
        'Mobile post',
        'Agent post',
      ]);
      await _unmount(tester);
    });

    testWidgets('shows the failure, not an empty forum, when there are no '
        'mobile posts', (tester) async {
      final session = _ForumListSession();
      await tester.pumpWidget(_buildForumList(session));
      await _settle(tester);

      // The forum is not empty until the desktop and agent read says so too.
      expect(find.text('No posts yet'), findsNothing);

      session.messageQueries.last.completeError(_bridgeDown);
      await _settle(tester);
      expect(find.text(messagesFailed), findsOneWidget);
      expect(find.text('No posts yet'), findsNothing);

      await tester.tap(find.byKey(const ValueKey('load-error-retry')));
      await _settle(tester);
      expect(session.messageQueries, hasLength(2));
      // A read that finds no desktop or agent posts is not a failure.
      session.messageQueries.last.complete(const []);
      await _settle(tester);
      expect(find.text(messagesFailed), findsNothing);
      expect(find.text('No posts yet'), findsOneWidget);
      await _unmount(tester);
    });

    testWidgets('keeps the desktop and agent posts that loaded beside the '
        'error when a later read of them fails', (tester) async {
      final session = _ForumListSession(forumPosts: [mobilePost]);
      await tester.pumpWidget(_buildForumList(session));
      await _settle(tester);
      session.messageQueries.last.complete([
        _listEvent('Desktop post', kind: _desktopMessage, createdAt: 300),
        _listEvent('Agent post', kind: _agentMessage, createdAt: 100),
      ]);
      await _settle(tester);

      // The next read on the timer fails.
      await tester.pump(const Duration(seconds: 15));
      await _settle(tester);
      session.messageQueries.last.completeError(_bridgeDown);
      await _settle(tester);

      expect(session.messageQueries, hasLength(2));
      expect(_shownPosts(tester), [
        'Desktop post',
        'Mobile post',
        'Agent post',
      ]);
      expect(find.text(messagesFailed), findsOneWidget);
      expect(retryMessages, findsOneWidget);
      await _unmount(tester);
    });

    testWidgets('after the desktop and agent read is refused access, hides '
        'the posts and stops the timer until reopening or Retry succeeds', (
      tester,
    ) async {
      final desktopPost = _listEvent(
        'Desktop post',
        kind: _desktopMessage,
        createdAt: 300,
      );
      final session = _ForumListSession(forumPosts: [mobilePost]);
      final readFailed = session.fallbackError;
      await tester.pumpWidget(_buildForumList(session));
      await _settle(tester);
      session.messageQueries.last.complete([desktopPost]);
      await _settle(tester);
      expect(_shownPosts(tester), ['Desktop post', 'Mobile post']);

      // The next read on the timer is refused access to the channel.
      session.fallbackError = RelayClosedException(
        RelayCall.history,
        'restricted: not a channel member',
      );
      await tester.pump(const Duration(seconds: 15));
      await _settle(tester);
      session.messageQueries.last.completeError(_bridgeDown);
      await _settle(tester);
      expect(_shownPosts(tester), isEmpty);
      expect(find.text('Failed to load posts'), findsOneWidget);

      // The timer sends neither read after a refusal.
      for (var tick = 0; tick < 2; tick++) {
        await tester.pump(const Duration(seconds: 15));
        await _settle(tester);
      }
      expect(session.forumPostReads, 2);
      expect(session.messageQueries, hasLength(2));
      expect(find.text('Failed to load posts'), findsOneWidget);

      // Reopening the forum reads both again. The posts from before the
      // refusal stay hidden while that is pending, and when it fails for
      // another reason.
      session.fallbackError = readFailed;
      await tester.pumpWidget(_buildForumList(session, open: false));
      await tester.pumpWidget(_buildForumList(session));
      await _settle(tester);
      expect(session.forumPostReads, 3);
      expect(session.messageQueries, hasLength(3));
      expect(_shownPosts(tester), isEmpty);
      session.messageQueries.last.completeError(_bridgeDown);
      await _settle(tester);
      expect(_shownPosts(tester), isEmpty);
      expect(find.text('Failed to load posts'), findsOneWidget);
      expect(find.text(messagesFailed), findsNothing);

      // Retry reads both again, and a read that succeeds shows the posts.
      await tester.tap(find.byKey(const ValueKey('load-error-retry')));
      await _settle(tester);
      expect(session.forumPostReads, 4);
      expect(session.messageQueries, hasLength(4));
      session.messageQueries.last.complete([desktopPost]);
      await _settle(tester);
      expect(_shownPosts(tester), ['Desktop post', 'Mobile post']);
      await _unmount(tester);
    });

    testWidgets('after the forum-post read is refused access, hides the '
        'posts and reads again only on reopening or Retry, until a Retry '
        'succeeds', (tester) async {
      final desktopPost = _listEvent(
        'Desktop post',
        kind: _desktopMessage,
        createdAt: 300,
      );
      final session = _ForumListSession(forumPosts: [mobilePost]);
      // The app's own retry policy for failed reads applies throughout.
      Widget list({bool open = true}) => _buildForumList(session, open: open);
      await tester.pumpWidget(list());
      await _settle(tester);
      session.messageQueries.last.complete([desktopPost]);
      await _settle(tester);
      expect(_shownPosts(tester), ['Desktop post', 'Mobile post']);

      // On the next timer read the relay refuses the forum-post read, and
      // answers the desktop and agent query with no posts.
      session.forumPostsError = RelayClosedException(
        RelayCall.history,
        'restricted: not a channel member',
      );
      await tester.pump(const Duration(seconds: 15));
      await _settle(tester);
      session.messageQueries.last.complete(const []);
      await _settle(tester);
      expect(_shownPosts(tester), isEmpty);
      expect(find.text('Failed to load posts'), findsOneWidget);

      // Nothing reads again on its own: not the retry policy, which repeats
      // an ordinary failure for most of a minute, and not the timer.
      await _elapse(tester, seconds: 90);
      expect(session.forumPostReads, 2);
      expect(session.messageQueries, hasLength(2));
      expect(_shownPosts(tester), isEmpty);
      expect(find.text('Failed to load posts'), findsOneWidget);

      // Reopening the forum reads both again, and is refused again.
      await tester.pumpWidget(list(open: false));
      await tester.pumpWidget(list());
      await _settle(tester);
      session.messageQueries.last.complete(const []);
      await _settle(tester);
      expect(session.forumPostReads, 3);
      expect(session.messageQueries, hasLength(3));
      expect(_shownPosts(tester), isEmpty);
      expect(find.text('Failed to load posts'), findsOneWidget);

      // Retry reads both again, and the forum-post read times out. With the
      // refusal standing that is one request: the failure is back at once,
      // and neither read is sent again through the time the retry policy
      // would repeat a failed read, or by the timer.
      session.forumPostsError = RelayTimeoutException(
        RelayCall.history,
        'Relay history request timed out',
      );
      final forumPostsHeld = session.forumPostsHeld = Completer<void>();
      await tester.tap(find.byKey(const ValueKey('load-error-retry')));
      await _settle(tester);
      session.messageQueries.last.complete(const []);
      await _settle(tester);
      // The list shows loading while the refused read is pending.
      expect(find.byType(BuzzLoadingIndicator), findsOneWidget);
      expect(find.text('Failed to load posts'), findsNothing);
      forumPostsHeld.complete();
      session.forumPostsHeld = null;
      await _settle(tester);
      for (var checked = 0; checked < 3; checked++) {
        expect(session.forumPostReads, 4);
        expect(session.messageQueries, hasLength(4));
        expect(_shownPosts(tester), isEmpty);
        expect(find.text('Failed to load posts'), findsOneWidget);
        expect(find.byKey(const ValueKey('load-error-retry')), findsOneWidget);
        await _elapse(tester, seconds: 30);
      }

      // With access back, Retry reads both again and shows the posts.
      session.forumPostsError = null;
      await tester.tap(find.byKey(const ValueKey('load-error-retry')));
      await _settle(tester);
      expect(session.forumPostReads, 5);
      expect(session.messageQueries, hasLength(5));
      session.messageQueries.last.complete([desktopPost]);
      await _settle(tester);
      expect(_shownPosts(tester), ['Desktop post', 'Mobile post']);

      // The timer reads both again.
      await _elapse(tester, seconds: 15);
      expect(session.forumPostReads, greaterThan(5));
      expect(session.messageQueries.length, greaterThan(5));
      session.messageQueries.last.complete([desktopPost]);

      // With no refusal standing, a timeout is an ordinary failure again:
      // the forum-post read is repeated.
      session.forumPostsError = RelayTimeoutException(
        RelayCall.history,
        'Relay history request timed out',
      );
      await _elapse(tester, seconds: 15);
      session.messageQueries.last.complete([desktopPost]);
      final readsAfterTimeout = session.forumPostReads;
      await _elapse(tester, seconds: 10);
      expect(session.forumPostReads, greaterThan(readsAfterTimeout));
      await _unmount(tester);
    });

    testWidgets('after another account signs in on the same relay, shows '
        'none of the posts the earlier account loaded', (tester) async {
      final desktopPost = _listEvent(
        'Desktop post',
        kind: _desktopMessage,
        createdAt: 300,
      );
      final session = _ForumListSession(forumPosts: [mobilePost]);
      await tester.pumpWidget(_buildForumList(session));
      await _settle(tester);
      session.messageQueries.last.complete([desktopPost]);
      await _settle(tester);
      expect(_shownPosts(tester), ['Desktop post', 'Mobile post']);

      // Both reads start again for the new account. Nothing the earlier
      // account loaded shows while they are pending.
      final forumPostsHeld = session.forumPostsHeld = Completer<void>();
      _switchAccount(tester);
      await _settle(tester);
      expect(session.forumPostReads, 2);
      expect(session.messageQueries, hasLength(2));
      expect(_shownPosts(tester), isEmpty);
      expect(find.byType(BuzzLoadingIndicator), findsOneWidget);

      // The new account's desktop and agent read fails. The earlier
      // account's desktop post is not shown in its place.
      forumPostsHeld.complete();
      session.forumPostsHeld = null;
      session.messageQueries.last.completeError(_bridgeDown);
      await _settle(tester);
      expect(_shownPosts(tester), ['Mobile post']);
      expect(find.text(messagesFailed), findsOneWidget);

      // The timer reads again, and the new account's own posts show.
      await _elapse(tester, seconds: 15);
      session.messageQueries.last.complete([desktopPost]);
      await _settle(tester);
      expect(_shownPosts(tester), ['Desktop post', 'Mobile post']);

      // They stay on screen through the new account's later reads, pending
      // or failed, as posts do when no account changed.
      final laterReadHeld = session.forumPostsHeld = Completer<void>();
      await _elapse(tester, seconds: 15);
      expect(_shownPosts(tester), ['Desktop post', 'Mobile post']);
      session.messageQueries.last.completeError(_bridgeDown);
      await _settle(tester);
      expect(_shownPosts(tester), ['Desktop post', 'Mobile post']);
      expect(find.text(messagesFailed), findsOneWidget);
      laterReadHeld.complete();
      await _unmount(tester);
    });

    testWidgets('after another account signs in on the same relay, a failed '
        'read is not treated as the earlier account\'s refusal of access', (
      tester,
    ) async {
      final session = _ForumListSession(forumPosts: [mobilePost])
        ..forumPostsError = RelayClosedException(
          RelayCall.history,
          'restricted: not a channel member',
        );
      await tester.pumpWidget(_buildForumList(session));
      await _settle(tester);
      session.messageQueries.last.complete(const []);
      await _settle(tester);
      expect(find.text('Failed to load posts'), findsOneWidget);
      // The refusal stops the timer for the account that was refused.
      await _elapse(tester, seconds: 30);
      expect(session.forumPostReads, 1);
      expect(session.messageQueries, hasLength(1));

      // The new account's forum-post read times out. That is an ordinary
      // failure: the retry policy repeats the read, and the timer keeps
      // sending the desktop and agent read.
      session.forumPostsError = RelayTimeoutException(
        RelayCall.history,
        'Relay history request timed out',
      );
      _switchAccount(tester);
      await _settle(tester);
      expect(session.forumPostReads, 2);
      expect(session.messageQueries, hasLength(2));
      session.messageQueries.last.complete(const []);
      await _elapse(tester, seconds: 30);
      expect(session.forumPostReads, greaterThan(2));
      expect(session.messageQueries.length, greaterThan(2));
      session.messageQueries.last.complete(const []);
      await _unmount(tester);
    });

    testWidgets('a forum-post read that answers after a newer read was '
        'refused access does not end the refusal', (tester) async {
      final session = _ForumListSession(forumPosts: [mobilePost]);
      await tester.pumpWidget(_buildForumList(session));
      await _settle(tester);
      session.messageQueries.last.complete(const []);
      await _settle(tester);
      expect(_shownPosts(tester), ['Mobile post']);

      // The read the timer starts gets no answer yet.
      final olderRead = session.forumPostsHeld = Completer<void>();
      await _elapse(tester, seconds: 15);
      session.messageQueries.last.complete(const []);
      expect(session.forumPostReads, 2);

      // The next timer read starts while that one is waiting, and is
      // refused.
      session.forumPostsHeld = null;
      session.forumPostsError = RelayClosedException(
        RelayCall.history,
        'restricted: not a channel member',
      );
      await _elapse(tester, seconds: 15);
      session.messageQueries.last.complete(const []);
      await _settle(tester);
      expect(session.forumPostReads, 3);
      expect(find.text('Failed to load posts'), findsOneWidget);

      // The older read now answers with posts. Its answer is not used.
      session.forumPostsError = null;
      olderRead.complete();
      await _settle(tester);
      expect(_shownPosts(tester), isEmpty);
      expect(find.text('Failed to load posts'), findsOneWidget);

      // The refusal still stands, so a Retry that times out is one request.
      session.forumPostsError = RelayTimeoutException(
        RelayCall.history,
        'Relay history request timed out',
      );
      await tester.tap(find.byKey(const ValueKey('load-error-retry')));
      await _settle(tester);
      session.messageQueries.last.complete(const []);
      await _settle(tester);
      for (var checked = 0; checked < 3; checked++) {
        expect(session.forumPostReads, 4);
        expect(session.messageQueries, hasLength(4));
        expect(find.text('Failed to load posts'), findsOneWidget);
        expect(find.byKey(const ValueKey('load-error-retry')), findsOneWidget);
        await _elapse(tester, seconds: 30);
      }
      await _unmount(tester);
    });

    testWidgets('a forum-post read that is refused access after a newer '
        'read succeeded does not start a refusal', (tester) async {
      final session = _ForumListSession(forumPosts: [mobilePost]);
      await tester.pumpWidget(_buildForumList(session));
      await _settle(tester);
      session.messageQueries.last.complete(const []);
      await _settle(tester);

      // The read the timer starts gets no answer yet, and the next timer
      // read succeeds while it is waiting.
      final olderRead = session.forumPostsHeld = Completer<void>();
      await _elapse(tester, seconds: 15);
      session.messageQueries.last.complete(const []);
      session.forumPostsHeld = null;
      await _elapse(tester, seconds: 15);
      session.messageQueries.last.complete(const []);
      await _settle(tester);
      expect(session.forumPostReads, 3);

      // The older read is now refused. Its answer is not used.
      session.forumPostsError = RelayClosedException(
        RelayCall.history,
        'restricted: not a channel member',
      );
      olderRead.complete();
      await _settle(tester);
      expect(_shownPosts(tester), ['Mobile post']);

      // With no refusal standing, a timeout is an ordinary failure: the
      // forum-post read is repeated.
      session.forumPostsError = RelayTimeoutException(
        RelayCall.history,
        'Relay history request timed out',
      );
      await _elapse(tester, seconds: 15);
      session.messageQueries.last.complete(const []);
      final readsAfterTimeout = session.forumPostReads;
      await _elapse(tester, seconds: 10);
      expect(session.forumPostReads, greaterThan(readsAfterTimeout));
      await _unmount(tester);
    });

    testWidgets('after another account signs in, a forum-post read that '
        'answers after a newer read failed does not bring back the earlier '
        'account\'s refusal', (tester) async {
      final session = _ForumListSession(forumPosts: [mobilePost])
        ..forumPostsError = RelayClosedException(
          RelayCall.history,
          'restricted: not a channel member',
        );
      await tester.pumpWidget(_buildForumList(session, retry: _noRetry));
      await _settle(tester);
      session.messageQueries.last.complete(const []);
      await _settle(tester);
      expect(find.text('Failed to load posts'), findsOneWidget);

      // The new account's first read gets no answer yet.
      final olderRead = session.forumPostsHeld = Completer<void>();
      session.forumPostsError = null;
      _switchAccount(tester);
      await _settle(tester);
      session.messageQueries.last.complete(const []);
      expect(session.forumPostReads, 2);

      // The timer starts a newer read, which times out.
      session.forumPostsHeld = null;
      session.forumPostsError = RelayTimeoutException(
        RelayCall.history,
        'Relay history request timed out',
      );
      await _elapse(tester, seconds: 15);
      session.messageQueries.last.complete(const []);
      await _settle(tester);
      expect(session.forumPostReads, 3);

      // The older read answers with posts. Its answer is not used.
      session.forumPostsError = null;
      olderRead.complete();
      await _settle(tester);
      expect(_shownPosts(tester), isEmpty);

      // The next timer read times out as well. Both timeouts are ordinary
      // failures, so the timer keeps reading, and a read that succeeds
      // shows the posts.
      session.forumPostsError = RelayTimeoutException(
        RelayCall.history,
        'Relay history request timed out',
      );
      await _elapse(tester, seconds: 15);
      session.messageQueries.last.complete(const []);
      await _settle(tester);
      expect(session.forumPostReads, 4);
      session.forumPostsError = null;
      await _elapse(tester, seconds: 15);
      session.messageQueries.last.complete(const []);
      await _settle(tester);
      expect(session.forumPostReads, 5);
      expect(_shownPosts(tester), ['Mobile post']);
      await _unmount(tester);
    });

    testWidgets('after another account signs in, a desktop and agent read '
        'that answers after a newer read failed does not bring back the '
        'earlier account\'s refusal', (tester) async {
      final session = _ForumListSession(forumPosts: [mobilePost]);
      final readFailed = session.fallbackError;
      session.fallbackError = RelayClosedException(
        RelayCall.history,
        'restricted: not a channel member',
      );
      await tester.pumpWidget(_buildForumList(session));
      await _settle(tester);
      session.messageQueries.last.completeError(_bridgeDown);
      await _settle(tester);
      expect(find.text('Failed to load posts'), findsOneWidget);

      // The new account's first desktop and agent read gets no answer yet.
      session.fallbackError = readFailed;
      _switchAccount(tester);
      await _settle(tester);
      final olderRead = session.messageQueries.last;

      // A newer read starts, as it does after a post is deleted, and fails.
      ProviderScope.containerOf(
        tester.element(find.byType(ForumPostsView)),
      ).invalidate(forumMessagesProvider(_channelId));
      await _settle(tester);
      expect(session.messageQueries, hasLength(3));
      session.messageQueries.last.completeError(_bridgeDown);
      await _settle(tester);
      expect(_shownPosts(tester), ['Mobile post']);
      expect(find.text(messagesFailed), findsOneWidget);

      // The older read answers. Its answer is not used: when the timer read
      // fails too, the posts stay on screen with the failure beside them.
      olderRead.complete(const []);
      await _settle(tester);
      await _elapse(tester, seconds: 15);
      expect(session.messageQueries, hasLength(4));
      session.messageQueries.last.completeError(_bridgeDown);
      await _settle(tester);
      expect(_shownPosts(tester), ['Mobile post']);
      expect(find.text(messagesFailed), findsOneWidget);
      await _unmount(tester);
    });

    testWidgets('after another account signs in, a desktop and agent read '
        'that is refused access after a newer read failed does not bring '
        'back the earlier account\'s posts', (tester) async {
      final desktopPost = _listEvent(
        'Desktop post',
        kind: _desktopMessage,
        createdAt: 300,
      );
      final session = _ForumListSession(forumPosts: [mobilePost]);
      await tester.pumpWidget(_buildForumList(session));
      await _settle(tester);
      session.messageQueries.last.complete([desktopPost]);
      await _settle(tester);
      expect(_shownPosts(tester), ['Desktop post', 'Mobile post']);

      // The new account's first desktop and agent read gets no answer yet.
      _switchAccount(tester);
      await _settle(tester);
      final olderRead = session.messageQueries.last;

      // A newer read starts, as it does after a post is deleted, and fails.
      ProviderScope.containerOf(
        tester.element(find.byType(ForumPostsView)),
      ).invalidate(forumMessagesProvider(_channelId));
      await _settle(tester);
      expect(session.messageQueries, hasLength(3));
      session.messageQueries.last.completeError(_bridgeDown);
      await _settle(tester);
      expect(_shownPosts(tester), ['Mobile post']);
      expect(find.text(messagesFailed), findsOneWidget);

      // The older read is now refused. Its answer is not used: when the
      // timer read fails too, the earlier account's desktop post is still
      // left out.
      olderRead.completeError(
        RelayQueryException(
          403,
          '{"error":"restricted: not a channel member"}',
        ),
      );
      await _settle(tester);
      await _elapse(tester, seconds: 15);
      expect(session.messageQueries, hasLength(4));
      session.messageQueries.last.completeError(_bridgeDown);
      await _settle(tester);
      expect(_shownPosts(tester), ['Mobile post']);
      expect(find.text(messagesFailed), findsOneWidget);
      await _unmount(tester);
    });

    testWidgets('after another account signs in and is refused the '
        'forum-post read, keeps that refusal through a later failed read', (
      tester,
    ) async {
      final session = _ForumListSession(forumPosts: [mobilePost]);
      await tester.pumpWidget(_buildForumList(session));
      await _settle(tester);
      session.messageQueries.last.complete(const []);
      await _settle(tester);
      expect(_shownPosts(tester), ['Mobile post']);

      session.forumPostsError = RelayClosedException(
        RelayCall.history,
        'restricted: not a channel member',
      );
      _switchAccount(tester);
      await _settle(tester);
      session.messageQueries.last.complete(const []);
      await _settle(tester);
      expect(_shownPosts(tester), isEmpty);
      expect(find.text('Failed to load posts'), findsOneWidget);

      // Retry: the forum-post read waits long enough for the timer to
      // fire, and then times out. The timer sends neither read meanwhile.
      final retryHeld = session.forumPostsHeld = Completer<void>();
      session.forumPostsError = RelayTimeoutException(
        RelayCall.history,
        'Relay history request timed out',
      );
      await tester.tap(find.byKey(const ValueKey('load-error-retry')));
      await _settle(tester);
      session.messageQueries.last.complete(const []);
      await _elapse(tester, seconds: 20);
      expect(session.forumPostReads, 3);
      expect(session.messageQueries, hasLength(3));
      expect(find.byType(BuzzLoadingIndicator), findsOneWidget);

      retryHeld.complete();
      session.forumPostsHeld = null;
      await _elapse(tester, seconds: 30);
      expect(session.forumPostReads, 3);
      expect(session.messageQueries, hasLength(3));
      expect(_shownPosts(tester), isEmpty);
      expect(find.text('Failed to load posts'), findsOneWidget);
      await _unmount(tester);
    });

    testWidgets('after another account signs in and is refused the desktop '
        'and agent read, keeps that refusal through a later failed read', (
      tester,
    ) async {
      final session = _ForumListSession(forumPosts: [mobilePost]);
      final readFailed = session.fallbackError;
      await tester.pumpWidget(_buildForumList(session));
      await _settle(tester);
      session.messageQueries.last.complete(const []);
      await _settle(tester);
      expect(_shownPosts(tester), ['Mobile post']);

      session.fallbackError = RelayClosedException(
        RelayCall.history,
        'restricted: not a channel member',
      );
      _switchAccount(tester);
      await _settle(tester);
      session.messageQueries.last.completeError(_bridgeDown);
      await _settle(tester);
      expect(_shownPosts(tester), isEmpty);
      expect(find.text('Failed to load posts'), findsOneWidget);

      // Retry: the desktop and agent read fails another way. The list stays
      // hidden, and the timer sends neither read.
      session.fallbackError = readFailed;
      await tester.tap(find.byKey(const ValueKey('load-error-retry')));
      await _settle(tester);
      session.messageQueries.last.completeError(_bridgeDown);
      await _elapse(tester, seconds: 30);
      expect(session.forumPostReads, 3);
      expect(session.messageQueries, hasLength(3));
      expect(_shownPosts(tester), isEmpty);
      expect(find.text('Failed to load posts'), findsOneWidget);
      await _unmount(tester);
    });

    testWidgets('stops reading desktop and agent posts on the timer after a '
        'relay deadline, until the forum is reopened or Retry', (tester) async {
      final deadline = RelayQueryException(503, '{"error":"query timed out"}');
      final session = _ForumListSession(forumPosts: [mobilePost]);
      await tester.pumpWidget(_buildForumList(session));
      await _settle(tester);

      session.messageQueries.last.completeError(deadline);
      await _settle(tester);
      expect(find.text(messagesFailed), findsOneWidget);
      expect(_shownPosts(tester), ['Mobile post']);

      for (var tick = 0; tick < 2; tick++) {
        await tester.pump(const Duration(seconds: 15));
        await _settle(tester);
      }
      // The forum-post read is not paused by the other read's deadline.
      expect(session.forumPostReads, 3);
      expect(session.messageQueries, hasLength(1));
      expect(session.fallbackReads, 0);

      await tester.pumpWidget(_buildForumList(session, open: false));
      await tester.pumpWidget(_buildForumList(session));
      await _settle(tester);
      expect(session.messageQueries, hasLength(2));

      session.messageQueries.last.completeError(deadline);
      await _settle(tester);
      await tester.tap(retryMessages);
      await _settle(tester);
      expect(session.messageQueries, hasLength(3));
      await _unmount(tester);
    });

    testWidgets('pull to refresh reads both kinds of post again', (
      tester,
    ) async {
      final session = _ForumListSession(forumPosts: [mobilePost]);
      await tester.pumpWidget(_buildForumList(session));
      await _settle(tester);
      session.messageQueries.last.complete(const []);
      await _settle(tester);

      await tester.timedDrag(
        find.byType(ListView),
        const Offset(0, 320),
        const Duration(milliseconds: 500),
      );
      await tester.pump(const Duration(milliseconds: 300));
      await _settle(tester);
      expect(session.forumPostReads, 2);
      expect(session.messageQueries, hasLength(2));

      session.messageQueries.last.complete([
        _listEvent('Desktop post', kind: _desktopMessage, createdAt: 300),
      ]);
      await _settle(tester);
      expect(_shownPosts(tester), ['Desktop post', 'Mobile post']);
      await _unmount(tester);
    });

    testWidgets('reads the desktop and agent posts again after one is '
        'deleted', (tester) async {
      final session = _ForumListSession();
      await tester.pumpWidget(_buildForumList(session));
      await _settle(tester);
      session.messageQueries.last.complete([
        _listEvent(
          'Desktop post',
          kind: _desktopMessage,
          createdAt: 100,
          pubkey: session.keys.public,
        ),
      ]);
      await _settle(tester);

      await tester.longPress(find.byType(ForumPostCard));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete post'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
      await tester.pumpAndSettle();

      // The deletion reached the relay, signed by the post's author.
      final deletion = session.published.single;
      expect(deletion.kind, EventKind.deletion);
      expect(deletion.pubkey, session.keys.public);
      expect(deletion.tags, [
        ['h', _channelId],
        ['e', 'id of Desktop post'],
      ]);
      // The list then reads the desktop and agent posts again.
      expect(session.messageQueries, hasLength(2));
      session.messageQueries.last.complete(const []);
      await _settle(tester);
      expect(find.text('No posts yet'), findsOneWidget);
      await _unmount(tester);
    });
  });
}
