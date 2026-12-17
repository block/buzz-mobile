part of 'forum_widgets_test.dart';

/// A valid event id, so an edit's or a reply's `e` tag can name it.
String _id(int n) => n.toRadixString(16).padLeft(64, '0');

/// An event of [_channelId]: a post unless [replyTo] names its parent.
NostrEvent _listEvent(
  int n,
  String content, {
  required int kind,
  required int createdAt,
  String pubkey = 'alice',
  String channelId = _channelId,
  int? replyTo,
  int? names,
}) => NostrEvent(
  id: _id(n),
  pubkey: pubkey,
  createdAt: createdAt,
  kind: kind,
  tags: [
    ['h', channelId],
    if (replyTo != null) ['e', _id(replyTo), '', 'reply'],
    if (names != null) ['e', _id(names)],
  ],
  content: content,
  sig: '',
);

NostrEvent _mobilePost(int n, String content, {required int createdAt}) =>
    _listEvent(n, content, kind: EventKind.forumPost, createdAt: createdAt);

NostrEvent _desktopPost(int n, String content, {required int createdAt}) =>
    _listEvent(n, content, kind: EventKind.streamMessage, createdAt: createdAt);

NostrEvent _agentPost(int n, String content, {required int createdAt}) =>
    _listEvent(
      n,
      content,
      kind: EventKind.streamMessageV2,
      createdAt: createdAt,
    );

/// The event the relay ends a page of the channel's top-level window with.
NostrEvent _windowEnd() => NostrEvent(
  id: 'window-end',
  pubkey: 'relay',
  createdAt: 0,
  kind: EventKind.channelWindowBounds,
  tags: const [
    ['d', '$_channelId:head'],
  ],
  content: jsonEncode({'has_more': false, 'next_cursor': null}),
  sig: '',
);

/// The relay's HTTP query endpoint failing in a way that starts the
/// WebSocket read of the channel's messages.
final _bridgeDown = RelayQueryException(
  500,
  '{"error":"internal server error"}',
);

/// The relay refusing a reader who is not a member of the channel.
final _notAMember = RelayClosedException(
  RelayCall.history,
  'restricted: not a channel member',
);

/// A read the test answers: events, or the error it fails with.
typedef _Read = Completer<List<NostrEvent>>;

/// The relay under a forum: the forum-post read, the read of the channel's
/// top-level window, the WebSocket read that follows a window that failed,
/// and the channel's live subscription.
///
/// Each kind of read answers what the test set for it, or waits for the
/// test when that is null.
class _ForumRelay extends RelaySessionNotifier {
  _ForumRelay({this.offline = false, this.dropsOnAccountChange = false});

  /// Whether the session starts disconnected.
  final bool offline;

  /// Whether the session starts disconnected again when the account
  /// changes, as the app's session does.
  final bool dropsOnAccountChange;
  bool _built = false;

  /// What a forum-post read answers: its events or the error it fails
  /// with. Null leaves the read in [postReads] for the test to answer.
  Object? posts = const <NostrEvent>[];

  /// As [posts], for the read of the channel's top-level window.
  Object? window;

  /// As [posts], for the WebSocket read that follows a failed window.
  Object? history = RelayClosedException(
    RelayCall.history,
    'error: could not connect to the database',
  );

  final postReads = <_Read>[];
  final windowReads = <_Read>[];
  final historyReads = <_Read>[];

  /// The filter of every request for history that can hold a desktop or an
  /// agent message, oldest first.
  final messageRequests = <NostrFilter>[];

  /// What an effective-edit lookup answers: the JSON the relay would send,
  /// or the error the request fails with. Null leaves the request in
  /// [lookupReads] for the test to answer.
  Object? lookup;

  /// The filter of every effective-edit lookup, oldest first.
  final lookupRequests = <Map<String, Object?>>[];
  final lookupReads = <Completer<RelayQueryBody>>[];
  final _listeners =
      <({NostrFilter filter, void Function(NostrEvent) deliver})>[];

  /// The key the app signs with, and so the person using it.
  final keys = nostr.Keys.generate();

  @override
  SessionState build() {
    if (dropsOnAccountChange) ref.watch(relayConfigProvider);
    final first = !_built;
    _built = true;
    return SessionState(
      status: (first && !offline) || (!first && !dropsOnAccountChange)
          ? SessionStatus.connected
          : SessionStatus.disconnected,
    );
  }

  void connect() => state = const SessionState(status: SessionStatus.connected);

  void disconnect() =>
      state = const SessionState(status: SessionStatus.disconnected);

  /// Loses the connection and gets it back, which reads the channel again.
  void dropAndReturn() {
    state = const SessionState(status: SessionStatus.reconnecting);
    connect();
  }

  /// The live subscriptions open now, so a test can deliver on one after
  /// the app closed it.
  List<void Function(NostrEvent)> get liveListeners => [
    for (final listener in _listeners) listener.deliver,
  ];

  /// The relay delivers [event] on the live subscriptions that ask for it.
  void emit(NostrEvent event) {
    for (final listener in List.of(_listeners)) {
      if (listener.filter.kinds.contains(event.kind)) listener.deliver(event);
    }
  }

  Future<List<NostrEvent>> _answer(Object? answer, List<_Read> reads) {
    final read = _Read();
    reads.add(read);
    if (state.status != SessionStatus.connected) {
      read.completeError(RelayNotConnectedError());
    } else if (answer is List<NostrEvent>) {
      read.complete(answer);
    } else if (answer != null) {
      read.completeError(answer);
    }
    return read.future;
  }

  @override
  Future<List<NostrEvent>> queryRelay(
    List<NostrFilter> filters, {
    Duration timeout = const Duration(seconds: 8),
  }) {
    final filter = filters.single;
    if (_holdsMessages(filter)) messageRequests.add(filter);
    if (filter.extensions['top_level'] != true) return Future.value(const []);
    return _answer(window, windowReads);
  }

  @override
  Future<RelayQueryBody> queryRelayBody(
    List<Map<String, Object?>> filters, {
    required int maxBytes,
    Duration timeout = const Duration(seconds: 8),
  }) {
    lookupRequests.add(filters.single);
    // A forum that asks again for every answer fails its test here, where
    // it would otherwise never settle.
    if (lookupRequests.length > 8) throw StateError('lookup asked 9 times');
    final read = Completer<RelayQueryBody>();
    lookupReads.add(read);
    switch (lookup) {
      case null:
        break;
      case final Exception error:
        read.completeError(error);
      case final answer:
        read.complete(_lookupBody(answer));
    }
    return read.future;
  }

  @override
  Future<List<NostrEvent>> fetchHistory(
    NostrFilter filter, {
    Duration timeout = const Duration(seconds: 8),
  }) {
    if (filter.ids != null) return Future.value(const []);
    if (_holdsMessages(filter)) {
      messageRequests.add(filter);
      return _answer(history, historyReads);
    }
    if (filter.kinds.contains(EventKind.forumPost)) {
      return _answer(posts, postReads);
    }
    return Future.value(const []);
  }

  bool _holdsMessages(NostrFilter filter) =>
      filter.kinds.contains(EventKind.streamMessage) ||
      filter.kinds.contains(EventKind.streamMessageV2);

  @override
  Future<void Function()> subscribe(
    NostrFilter filter,
    void Function(NostrEvent) onEvent, {
    void Function(String message)? onClosed,
  }) async {
    final listener = (filter: filter, deliver: onEvent);
    _listeners.add(listener);
    return () => _listeners.remove(listener);
  }

  @override
  Future<void Function()> subscribeWithStatus(
    NostrFilter filter,
    void Function(NostrEvent) onEvent, {
    void Function(String message)? onClosed,
    required void Function(RelaySubscriptionStatus status) onStatusChanged,
    bool resumeSince = true,
  }) => subscribe(filter, onEvent);

  @override
  Future<NostrEvent> publish(
    NostrEvent event, {
    Duration timeout = const Duration(seconds: 8),
    Future<bool> Function()? mayPublish,
  }) async => event;
}

/// The body of the relay's answer to an effective-edit lookup that holds
/// [answer] as JSON.
RelayQueryBody _lookupBody(Object answer) =>
    (bytes: utf8.encode(jsonEncode(answer)), contentType: 'application/json');

/// Stands for the channel page, which shows the forum list and reads the
/// channel's messages for every channel it shows.
class _ChannelPage extends ConsumerWidget {
  const _ChannelPage({required this.currentPubkey});

  final String currentPubkey;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(channelMessagesProvider(_channelId));
    return ForumPostsView(channel: _forumChannel, currentPubkey: currentPubkey);
  }
}

/// The forum list over [relay], with the app's provider retry policy unless
/// [retry] replaces it.
Widget _buildForumList(
  _ForumRelay relay, {
  Duration? Function(int retryCount, Object error) retry = relayProviderRetry,
  List<Override> overrides = const [],
}) => _buildLiveForum(
  relay,
  _ChannelPage(currentPubkey: relay.keys.public),
  retry: retry,
  overrides: [
    ...overrides,
    relayConfigProvider.overrideWithBuild(
      (_, _) => RelayConfig(
        baseUrl: 'https://relay.example.org',
        nsec: relay.keys.nsec,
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
        baseUrl: 'https://relay.example.org',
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

Finder _loading(String label) => find.byWidgetPredicate(
  (widget) => widget is BuzzLoadingIndicator && widget.semanticLabel == label,
);

/// What the list showed in each frame since this was made: its posts, and
/// whether it reported a refusal or a failure with Retry.
class _Frames {
  _Frames(this._tester) {
    _tester.binding.addPersistentFrameCallback((_) {
      if (_stopped) return;
      _seen.add((
        posts: _shownPosts(_tester),
        failed: find.text('Failed to load posts').evaluate().isNotEmpty,
        retry: find.text('Retry').evaluate().isNotEmpty,
      ));
    });
    addTearDown(() => _stopped = true);
  }

  final WidgetTester _tester;
  final _seen = <({List<String> posts, bool failed, bool retry})>[];
  bool _stopped = false;

  /// Every post shown in any frame.
  Set<String> get posts => {for (final frame in _seen) ...frame.posts};

  /// Whether no frame reported a failed load.
  bool get neverFailed => _seen.isNotEmpty && _seen.every((f) => !f.failed);

  /// Whether every frame offered Retry.
  bool get alwaysRetry => _seen.isNotEmpty && _seen.every((f) => f.retry);
}

/// The forum list journeys: the post list over a relay that answers the
/// forum-post read, and the channel's messages that the channel page reads.
void _forumListJourneys() {
  final retryStatus = find.widgetWithText(TextButton, 'Retry');
  final retryPage = find.byKey(const ValueKey('load-error-retry'));
  final pageLoading = _loading('Loading posts');
  final statusLoading = _loading('Loading more posts');
  const partlyFailed = 'Couldn’t load all posts';
  const failed = 'Failed to load posts';
  const noConnection = 'No connection';
  const empty = 'No posts yet';

  group('forum list requests', () {
    testWidgets('opening, the timer and pull to refresh read desktop and agent '
        'posts once, in the channel\'s own window', (tester) async {
      final relay = _ForumRelay()
        ..posts = [_mobilePost(1, 'Mobile post', createdAt: 200)];
      await tester.pumpWidget(_buildForumList(relay));
      await _settle(tester);

      final request = relay.messageRequests.single;
      expect(request.extensions['top_level'], isTrue);
      expect(request.tags['#h'], [_channelId]);
      expect(request.limit, 50);
      relay.windowReads.single.complete([
        _desktopPost(2, 'Desktop post', createdAt: 300),
        _agentPost(3, 'Agent post', createdAt: 100),
        _windowEnd(),
      ]);
      await _settle(tester);
      expect(_shownPosts(tester), [
        'Desktop post',
        'Mobile post',
        'Agent post',
      ]);

      // Four turns of the timer read the forum posts and nothing else.
      await _elapse(tester, seconds: 60);
      expect(relay.postReads, hasLength(5));
      expect(relay.messageRequests, hasLength(1));

      await tester.fling(
        find.byType(ForumPostCard).first,
        const Offset(0, 300),
        1000,
      );
      await tester.pumpAndSettle();
      expect(relay.postReads, hasLength(6));
      expect(relay.messageRequests, hasLength(1));

      // A new desktop post arrives on the channel's live subscription.
      relay.emit(_desktopPost(4, 'Live post', createdAt: 400));
      await _elapse(tester, seconds: 1);
      expect(_shownPosts(tester).first, 'Live post');
      expect(relay.messageRequests, hasLength(1));
      expect(relay.lookupRequests, isEmpty);
      await _unmount(tester);
    });

    testWidgets('keeps the newest fifty posts of both sources, and the '
        'newest fifty again as posts and replies arrive live', (tester) async {
      final relay = _ForumRelay()
        ..posts = [
          for (var i = 0; i < 40; i++)
            _mobilePost(100 + i, 'Mobile post $i', createdAt: 1000 + 2 * i),
        ]
        ..window = [
          // Newest first, as the relay gives a page of the window.
          for (var i = 39; i >= 0; i--)
            _desktopPost(200 + i, 'Desktop post $i', createdAt: 1001 + 2 * i),
          _windowEnd(),
        ];
      await tester.pumpWidget(_buildForumList(relay));
      await _settle(tester);
      List<String> listed() => [
        for (final post in ProviderScope.containerOf(
          tester.element(find.byType(ForumPostsView)),
        ).read(forumPostListProvider(_channelId)))
          post.eventId,
      ];
      // The newest fifty of the eighty, which alternate in time.
      final newestFifty = [
        for (var i = 39; i >= 15; i--) ...[_id(200 + i), _id(100 + i)],
      ];
      expect(listed(), newestFifty);

      // Sixty newer agent posts arrive: the list holds the newest fifty.
      for (var i = 0; i < 60; i++) {
        relay.emit(_agentPost(300 + i, 'Agent post $i', createdAt: 2000 + i));
      }
      await _elapse(tester, seconds: 1);
      final newestAgentPosts = [for (var i = 59; i >= 10; i--) _id(300 + i)];
      expect(listed(), newestAgentPosts);

      // Newer replies take no place in the fifty.
      for (var i = 0; i < 60; i++) {
        relay.emit(
          _listEvent(
            400 + i,
            'Reply $i',
            kind: EventKind.streamMessage,
            createdAt: 3000 + i,
            replyTo: 359,
          ),
        );
      }
      await _elapse(tester, seconds: 1);
      expect(listed(), newestAgentPosts);
      await _unmount(tester);
    });

    testWidgets('after a failed window, the WebSocket read of every kind '
        'shows one card for each post', (tester) async {
      final mobilePost = _mobilePost(1, 'Mobile post', createdAt: 200);
      final relay = _ForumRelay()
        ..posts = [mobilePost]
        ..window = _bridgeDown
        ..history = [
          // The forum post the forum-post read returns too.
          mobilePost,
          _desktopPost(2, 'Desktop post', createdAt: 300),
          _agentPost(3, 'Agent post', createdAt: 100),
          _listEvent(
            4,
            'Desktop reply',
            kind: EventKind.streamMessage,
            createdAt: 400,
            replyTo: 2,
          ),
          _listEvent(
            5,
            'Forum comment',
            kind: EventKind.forumComment,
            createdAt: 410,
            replyTo: 1,
          ),
          _listEvent(6, '+', kind: 7, createdAt: 420, names: 2),
          _listEvent(
            7,
            'Post of another channel',
            kind: EventKind.streamMessage,
            createdAt: 430,
            channelId: 'other-channel',
          ),
        ];
      await tester.pumpWidget(_buildForumList(relay));
      await _settle(tester);

      expect(relay.historyReads, hasLength(1));
      expect(_shownPosts(tester), [
        'Desktop post',
        'Mobile post',
        'Agent post',
      ]);
      expect(find.byKey(const ValueKey('forum-list-status')), findsNothing);
      await _unmount(tester);
    });
  });

  group('forum list edits and deletions', () {
    testWidgets('an edit the channel timeline accepts changes the same card, '
        'and one it rejects, a reply and a reaction change nothing', (
      tester,
    ) async {
      final relay = _ForumRelay()
        ..window = [
          _desktopPost(1, 'Desktop post', createdAt: 300),
          _windowEnd(),
        ];
      await tester.pumpWidget(_buildForumList(relay));
      await _settle(tester);
      final card = tester.element(find.byType(ForumPostCard));
      final opened = relay.messageRequests.length;

      // The author edits the post.
      relay.emit(
        _listEvent(
          2,
          'Edited post',
          kind: EventKind.streamMessageEdit,
          createdAt: 310,
          names: 1,
        ),
      );
      await _elapse(tester, seconds: 1);
      expect(_shownPosts(tester), ['Edited post']);
      expect(tester.element(find.byType(ForumPostCard)), same(card));

      // Someone else, who does not own the author, tries to.
      relay.emit(
        _listEvent(
          3,
          'Taken over',
          kind: EventKind.streamMessageEdit,
          createdAt: 320,
          pubkey: 'mallory',
          names: 1,
        ),
      );
      relay.emit(
        _listEvent(
          4,
          'A reply',
          kind: EventKind.streamMessage,
          createdAt: 330,
          replyTo: 1,
        ),
      );
      relay.emit(_listEvent(5, '+', kind: 7, createdAt: 340, names: 1));
      await _elapse(tester, seconds: 1);
      expect(_shownPosts(tester), ['Edited post']);
      expect(relay.messageRequests, hasLength(opened));
      await _unmount(tester);
    });

    testWidgets('a deletion event removes its card, and a later read that '
        'leaves a loaded post out does not', (tester) async {
      final relay = _ForumRelay()
        ..window = [
          _desktopPost(1, 'Deleted by its author', createdAt: 300),
          _agentPost(2, 'Left out later', createdAt: 200),
          _desktopPost(3, 'Deleted by an admin', createdAt: 100),
          _windowEnd(),
        ];
      await tester.pumpWidget(_buildForumList(relay));
      await _settle(tester);
      expect(_shownPosts(tester), hasLength(3));

      relay.emit(
        _listEvent(4, '', kind: EventKind.deletion, createdAt: 310, names: 1),
      );
      relay.emit(
        _listEvent(
          5,
          '',
          kind: EventKind.nip29DeleteEvent,
          createdAt: 320,
          pubkey: 'admin',
          names: 3,
        ),
      );
      await _elapse(tester, seconds: 1);
      expect(_shownPosts(tester), ['Left out later']);

      // The channel reads its window again, and the post is not in it.
      relay.window = [
        _desktopPost(6, 'Newer post', createdAt: 400),
        _windowEnd(),
      ];
      relay.dropAndReturn();
      await _settle(tester);
      expect(relay.windowReads, hasLength(2));
      // A live post makes the channel publish the window it now holds.
      relay.emit(_desktopPost(7, 'Live post', createdAt: 500));
      await _elapse(tester, seconds: 1);
      expect(_shownPosts(tester), [
        'Live post',
        'Newer post',
        'Left out later',
      ]);
      await _unmount(tester);
    });
  });

  group('forum list with no posts', () {
    for (final postsFirst in [true, false]) {
      final first = postsFirst ? 'the forum-post read' : 'the channel';
      testWidgets('says the forum is empty only once both sources have '
          'answered, $first first', (tester) async {
        final relay = _ForumRelay()..posts = null;
        await tester.pumpWidget(_buildForumList(relay));
        await _settle(tester);
        expect(pageLoading, findsOneWidget);
        expect(find.text(empty), findsNothing);

        void answerPosts() => relay.postReads.single.complete(const []);
        void answerChannel() =>
            relay.windowReads.single.complete([_windowEnd()]);
        postsFirst ? answerPosts() : answerChannel();
        await _settle(tester);
        expect(pageLoading, findsOneWidget);
        expect(find.text(empty), findsNothing);

        postsFirst ? answerChannel() : answerPosts();
        await _settle(tester);
        expect(pageLoading, findsNothing);
        expect(find.text(empty), findsOneWidget);
        await _unmount(tester);
      });
    }

    testWidgets('says there is no connection while offline, then loads', (
      tester,
    ) async {
      final relay = _ForumRelay(offline: true)
        ..posts = [_mobilePost(1, 'Mobile post', createdAt: 200)];
      await tester.pumpWidget(_buildForumList(relay));
      await _settle(tester);
      expect(find.text(noConnection), findsOneWidget);
      expect(pageLoading, findsNothing);
      expect(retryPage, findsNothing);
      expect(find.text(empty), findsNothing);

      relay.connect();
      await _settle(tester);
      // The forum post shows while the channel's window is still out.
      expect(find.text(noConnection), findsNothing);
      expect(_shownPosts(tester), ['Mobile post']);
      expect(statusLoading, findsOneWidget);

      relay.windowReads.last.complete([
        _desktopPost(2, 'Desktop post', createdAt: 300),
        _windowEnd(),
      ]);
      await _settle(tester);
      expect(_shownPosts(tester), ['Desktop post', 'Mobile post']);
      expect(statusLoading, findsNothing);
      await _unmount(tester);
    });

    testWidgets('reports a failed source, not an empty forum, until Retry '
        'reads it', (tester) async {
      final relay = _ForumRelay()..window = _bridgeDown;
      await tester.pumpWidget(_buildForumList(relay));
      await _settle(tester);
      expect(find.text(failed), findsOneWidget);
      expect(find.text(empty), findsNothing);

      relay.window = [_windowEnd()];
      await tester.tap(retryPage);
      await _settle(tester);
      expect(relay.windowReads, hasLength(2));
      expect(find.text(failed), findsNothing);
      expect(find.text(empty), findsOneWidget);
      await _unmount(tester);
    });
  });

  group('forum list while a source is pending, failed or refused', () {
    testWidgets('shows the forum posts while the channel is pending, keeps '
        'them beside Retry when it fails, and adds its posts after Retry', (
      tester,
    ) async {
      final relay = _ForumRelay()
        ..posts = [_mobilePost(1, 'Mobile post', createdAt: 200)];
      await tester.pumpWidget(_buildForumList(relay));
      await _settle(tester);
      expect(_shownPosts(tester), ['Mobile post']);
      expect(statusLoading, findsOneWidget);

      // The window fails, and so does the WebSocket read that follows it.
      relay.windowReads.single.completeError(_bridgeDown);
      await _settle(tester);
      expect(relay.historyReads, hasLength(1));
      expect(find.text(partlyFailed), findsOneWidget);
      expect(_shownPosts(tester), ['Mobile post']);

      await tester.tap(retryStatus);
      await _settle(tester);
      expect(relay.windowReads, hasLength(2));
      expect(retryStatus, findsNothing);
      expect(statusLoading, findsOneWidget);

      relay.windowReads.last.complete([
        _desktopPost(2, 'Desktop post', createdAt: 300),
        _agentPost(3, 'Agent post', createdAt: 100),
        _windowEnd(),
      ]);
      await _settle(tester);
      expect(_shownPosts(tester), [
        'Desktop post',
        'Mobile post',
        'Agent post',
      ]);
      expect(find.byKey(const ValueKey('forum-list-status')), findsNothing);
      await _unmount(tester);
    });

    testWidgets('shows the channel\'s posts beside Retry when the forum-post '
        'read fails', (tester) async {
      final relay = _ForumRelay()
        ..posts = Exception('reset')
        ..window = [
          _desktopPost(2, 'Desktop post', createdAt: 300),
          _windowEnd(),
        ];
      await tester.pumpWidget(_buildForumList(relay, retry: _noRetry));
      await _settle(tester);
      expect(_shownPosts(tester), ['Desktop post']);
      expect(find.text(partlyFailed), findsOneWidget);

      relay.posts = [_mobilePost(1, 'Mobile post', createdAt: 200)];
      await tester.tap(retryStatus);
      await _settle(tester);
      expect(_shownPosts(tester), ['Desktop post', 'Mobile post']);
      expect(find.byKey(const ValueKey('forum-list-status')), findsNothing);
      expect(relay.messageRequests, hasLength(1));
      await _unmount(tester);
    });

    for (final channelRefused in [true, false]) {
      final source = channelRefused ? 'the channel' : 'the forum-post read';
      testWidgets('after $source is refused access, hides every post and '
          'stops the timer until Retry succeeds', (tester) async {
        final mobilePost = _mobilePost(1, 'Mobile post', createdAt: 200);
        final window = [
          _desktopPost(2, 'Desktop post', createdAt: 300),
          _windowEnd(),
        ];
        final relay = _ForumRelay()
          ..posts = [mobilePost]
          ..window = window;
        await tester.pumpWidget(_buildForumList(relay));
        await _settle(tester);
        expect(_shownPosts(tester), ['Desktop post', 'Mobile post']);

        if (channelRefused) {
          relay.window = _notAMember;
          relay.dropAndReturn();
          await _settle(tester);
        } else {
          relay.posts = _notAMember;
          await _elapse(tester, seconds: 15);
        }
        expect(find.byType(ForumPostCard), findsNothing);
        expect(find.text(failed), findsOneWidget);

        final postReads = relay.postReads.length;
        final messageRequests = relay.messageRequests.length;
        await _elapse(tester, seconds: 60);
        expect(relay.postReads, hasLength(postReads));
        expect(relay.messageRequests, hasLength(messageRequests));
        expect(find.byType(ForumPostCard), findsNothing);

        // A channel that was refused answers Retry with a later post only:
        // the post from before the refusal does not come back with it.
        relay
          ..posts = [mobilePost]
          ..window = channelRefused
              ? [
                  _desktopPost(3, 'Later desktop post', createdAt: 400),
                  _windowEnd(),
                ]
              : window;
        await tester.tap(retryPage);
        await _settle(tester);
        expect(find.text(failed), findsNothing);
        expect(_shownPosts(tester), [
          channelRefused ? 'Later desktop post' : 'Desktop post',
          'Mobile post',
        ]);
        await _unmount(tester);
      });
    }
  });

  group('forum list under a route that covers it', () {
    // What the channel answers once the route is over the list, and what the
    // list shows when the route is gone.
    final cases = <String, (Object, void Function(WidgetTester))>{
      'is refused access': (
        _notAMember,
        (tester) {
          expect(find.byType(ForumPostCard), findsNothing);
          expect(find.text(failed), findsOneWidget);
        },
      ),
      'fails': (
        _bridgeDown,
        (tester) {
          expect(_shownPosts(tester), ['Desktop post', 'Mobile post']);
          expect(find.text(partlyFailed), findsOneWidget);
          expect(retryStatus, findsOneWidget);
        },
      ),
      'answers': (
        [_desktopPost(2, 'Desktop post', createdAt: 300), _windowEnd()],
        (tester) {
          expect(_shownPosts(tester), ['Desktop post', 'Mobile post']);
          expect(find.text(partlyFailed), findsNothing);
        },
      ),
    };
    for (final MapEntry(key: channel, value: (answer, shows))
        in cases.entries) {
      testWidgets('sends no request while the channel $channel, and one read '
          'of the channel when the route is gone', (tester) async {
        final relay = _ForumRelay()
          ..posts = [_mobilePost(1, 'Mobile post', createdAt: 200)]
          ..window = [
            _desktopPost(2, 'Desktop post', createdAt: 300),
            _windowEnd(),
          ];
        await tester.pumpWidget(_buildForumList(relay));
        await _settle(tester);
        final navigator = Navigator.of(
          tester.element(find.byType(ForumPostsView)),
        );
        unawaited(
          navigator.push(
            MaterialPageRoute<void>(
              builder: (_) => const Scaffold(body: Text('Covering route')),
            ),
          ),
        );
        await _elapse(tester, seconds: 1);
        expect(find.text('Covering route'), findsOneWidget);

        // The connection drops and returns under the route.
        relay.window = answer;
        relay.dropAndReturn();
        await _settle(tester);
        final messageRequests = relay.messageRequests.length;
        final postReads = relay.postReads.length;
        final windowReads = relay.windowReads.length;
        // Five minutes: long enough for the channel to close its live
        // subscription and for twenty turns of the forum's timer.
        await _elapse(tester, seconds: 300);
        expect(relay.messageRequests, hasLength(messageRequests));
        expect(relay.postReads, hasLength(postReads));

        navigator.pop();
        await _elapse(tester, seconds: 1);
        shows(tester);
        // The channel reads again once, as it does under any channel page
        // that comes back, and a failure is not read again by itself.
        final afterReturn = relay.windowReads.length;
        expect(afterReturn, lessThanOrEqualTo(windowReads + 1));
        await _elapse(tester, seconds: 120);
        expect(relay.windowReads, hasLength(afterReturn));
        shows(tester);
        await _unmount(tester);
      });
    }
  });

  group('forum list after another account signs in on the same relay', () {
    const firstAccount = 'First account';

    /// The second account's reads answer, and its posts show.
    Future<void> secondAccountLoads(
      WidgetTester tester,
      _ForumRelay relay,
    ) async {
      relay.postReads.last.complete([
        _mobilePost(21, 'Second account mobile post', createdAt: 600),
      ]);
      relay.windowReads.last.complete([
        _desktopPost(22, 'Second account desktop post', createdAt: 700),
        _windowEnd(),
      ]);
      await _settle(tester);
      expect(_shownPosts(tester), [
        'Second account desktop post',
        'Second account mobile post',
      ]);
    }

    for (final drops in [true, false]) {
      final session = drops
          ? 'the session reconnects'
          : 'the session stays connected';

      testWidgets('shows none of the first account\'s posts, whatever answers '
          'late, then the second account\'s ($session)', (tester) async {
        final relay = _ForumRelay(dropsOnAccountChange: drops)..posts = null;
        await tester.pumpWidget(_buildForumList(relay));
        await _settle(tester);
        relay.postReads.single.complete([
          _mobilePost(1, '$firstAccount mobile post', createdAt: 200),
        ]);
        relay.windowReads.single.complete([
          _desktopPost(2, '$firstAccount desktop post', createdAt: 300),
          _windowEnd(),
        ]);
        await _settle(tester);
        relay.emit(_agentPost(3, '$firstAccount live post', createdAt: 400));
        await _elapse(tester, seconds: 1);
        expect(_shownPosts(tester), hasLength(3));
        // A forum-post read and a read of the channel are out at the switch.
        await _elapse(tester, seconds: 15);
        relay.dropAndReturn();
        await _settle(tester);
        final firstAccountPosts = relay.postReads.last;
        final firstAccountWindow = relay.windowReads.last;
        final firstAccountLive = relay.liveListeners;
        expect(firstAccountPosts.isCompleted, isFalse);
        expect(firstAccountWindow.isCompleted, isFalse);

        final frames = _Frames(tester);
        _switchAccount(tester);
        await _settle(tester);
        if (drops) {
          expect(find.text(noConnection), findsOneWidget);
          relay.connect();
          await _settle(tester);
        }
        expect(pageLoading, findsOneWidget);

        // Everything of the first account that was still out comes back.
        firstAccountPosts.complete([
          _mobilePost(4, '$firstAccount late mobile post', createdAt: 500),
        ]);
        firstAccountWindow.complete([
          _desktopPost(5, '$firstAccount late desktop post', createdAt: 510),
          _windowEnd(),
        ]);
        for (final deliver in firstAccountLive) {
          deliver(
            _agentPost(6, '$firstAccount late live post', createdAt: 520),
          );
        }
        await _elapse(tester, seconds: 1);
        expect(pageLoading, findsOneWidget);

        await secondAccountLoads(tester, relay);
        expect(frames.posts, isNot(contains(startsWith(firstAccount))));
        expect(frames.posts, hasLength(2));
        await _unmount(tester);
      });

      for (final channelRefused in [true, false]) {
        final source = channelRefused ? 'the channel' : 'the forum-post read';
        testWidgets('shows neither the first account\'s refusal of $source '
            'nor its posts, then the second account\'s ($session)', (
          tester,
        ) async {
          final relay = _ForumRelay(dropsOnAccountChange: drops)
            ..posts = [
              _mobilePost(1, '$firstAccount mobile post', createdAt: 200),
            ]
            ..window = [
              _desktopPost(2, '$firstAccount desktop post', createdAt: 300),
              _windowEnd(),
            ];
          await tester.pumpWidget(_buildForumList(relay));
          await _settle(tester);
          expect(_shownPosts(tester), hasLength(2));
          if (channelRefused) {
            relay.window = _notAMember;
            relay.dropAndReturn();
            await _settle(tester);
          } else {
            relay.posts = _notAMember;
            await _elapse(tester, seconds: 15);
          }
          expect(find.text(failed), findsOneWidget);
          expect(find.byType(ForumPostCard), findsNothing);
          final firstAccountLive = relay.liveListeners;

          relay
            ..posts = null
            ..window = null;
          final frames = _Frames(tester);
          _switchAccount(tester);
          await _settle(tester);
          if (drops) {
            relay.connect();
            await _settle(tester);
          }
          for (final deliver in firstAccountLive) {
            deliver(
              _agentPost(6, '$firstAccount late live post', createdAt: 520),
            );
          }
          await _elapse(tester, seconds: 1);
          expect(pageLoading, findsOneWidget);

          await secondAccountLoads(tester, relay);
          expect(frames.neverFailed, isTrue);
          expect(frames.posts, isNot(contains(startsWith(firstAccount))));
          expect(frames.posts, hasLength(2));
          await _unmount(tester);
        });
      }
    }
  });

  group('forum list cards', () {
    testWidgets('a press that a status change falls in opens the post it '
        'began on, which did not move', (tester) async {
      final relay = _ForumRelay()
        ..posts = [_mobilePost(1, 'Mobile post', createdAt: 200)]
        ..window = [
          _desktopPost(2, 'Desktop post', createdAt: 300),
          _agentPost(3, 'Agent post', createdAt: 100),
          _windowEnd(),
        ];
      await tester.pumpWidget(_buildForumList(relay));
      await _settle(tester);
      final card = find.widgetWithText(ForumPostCard, 'Mobile post');
      final place = tester.getRect(card);

      final press = await tester.startGesture(place.center);
      await tester.pump(const Duration(milliseconds: 20));
      // The channel's next read fails while the finger is down.
      relay.window = _bridgeDown;
      relay.dropAndReturn();
      await _settle(tester);
      expect(retryStatus, findsOneWidget);
      expect(tester.getRect(card), place);
      // The status is over the list, not a row of it.
      expect(
        find.descendant(of: find.byType(ListView), matching: retryStatus),
        findsNothing,
      );

      await press.up();
      await _settle(tester);
      expect(
        tester
            .widget<ForumThreadPage>(find.byType(ForumThreadPage))
            .postEventId,
        _id(1),
      );
      await _unmount(tester);
    });

    testWidgets('each card is keyed by its event', (tester) async {
      final relay = _ForumRelay()
        ..posts = [_mobilePost(1, 'Mobile post', createdAt: 200)]
        ..window = [
          _desktopPost(2, 'Desktop post', createdAt: 300),
          _windowEnd(),
        ];
      await tester.pumpWidget(_buildForumList(relay));
      await _settle(tester);
      final mobileCard = tester.element(
        find.widgetWithText(ForumPostCard, 'Mobile post'),
      );
      expect(find.byKey(ValueKey(_id(1))), findsOneWidget);
      expect(find.byKey(ValueKey(_id(2))), findsOneWidget);

      // A newer post arrives above: the card below it is the same one.
      relay.emit(_desktopPost(3, 'Live post', createdAt: 400));
      await _elapse(tester, seconds: 1);
      expect(_shownPosts(tester), ['Live post', 'Desktop post', 'Mobile post']);
      expect(
        tester.element(find.widgetWithText(ForumPostCard, 'Mobile post')),
        same(mobileCard),
      );
      await _unmount(tester);
    });

    for (final channelFails in [true, false]) {
      final source = channelFails ? 'the channel' : 'the forum-post read';
      testWidgets('Retry stays while $source is read again in the '
          'background and fails again', (tester) async {
        final relay = _ForumRelay();
        if (channelFails) {
          relay
            ..posts = [_mobilePost(1, 'Mobile post', createdAt: 200)]
            ..window = _bridgeDown;
        } else {
          relay
            ..posts = Exception('reset')
            ..window = [
              _desktopPost(2, 'Desktop post', createdAt: 300),
              _windowEnd(),
            ];
        }
        await tester.pumpWidget(_buildForumList(relay));
        await _settle(tester);
        expect(_shownPosts(tester), hasLength(1));
        expect(retryStatus, findsOneWidget);
        final retry = tester.element(retryStatus);
        final postReads = relay.postReads.length;
        final windowReads = relay.windowReads.length;

        final frames = _Frames(tester);
        if (channelFails) {
          // The channel reads again by itself; the read is out for a while.
          relay.window = null;
          relay.dropAndReturn();
          await _elapse(tester, seconds: 2);
          expect(relay.windowReads, hasLength(windowReads + 1));
          relay.windowReads.last.completeError(_bridgeDown);
        }
        // The timer and the app's retry policy read the forum posts again.
        await _elapse(tester, seconds: 30);
        expect(relay.postReads.length, greaterThan(postReads));
        expect(frames.alwaysRetry, isTrue);
        expect(tester.element(retryStatus), same(retry));
        expect(_shownPosts(tester), hasLength(1));
        await _unmount(tester);
      });
    }

    testWidgets('reads that return the same posts as new objects build no '
        'card again, and an edit then shows', (tester) async {
      List<NostrEvent> forumPosts() => [
        _mobilePost(1, 'Mobile post', createdAt: 200),
      ];
      List<NostrEvent> window() => [
        _desktopPost(2, 'Desktop post', createdAt: 300),
        _agentPost(3, 'Agent post', createdAt: 100),
        _windowEnd(),
      ];
      final relay = _ForumRelay()
        ..posts = forumPosts()
        ..window = window();
      await tester.pumpWidget(_buildForumList(relay));
      await _settle(tester);
      expect(_shownPosts(tester), hasLength(3));

      var cardBuilds = 0;
      final previous = debugOnRebuildDirtyWidget;
      debugOnRebuildDirtyWidget = (element, _) {
        if (element.widget is ForumPostCard) cardBuilds++;
      };
      addTearDown(() => debugOnRebuildDirtyWidget = previous);

      // Four turns of the timer, then the channel reads its window again
      // after a reconnect, and the page above builds the forum again.
      relay
        ..posts = forumPosts()
        ..window = window();
      await _elapse(tester, seconds: 60);
      relay.dropAndReturn();
      await _elapse(tester, seconds: 1);
      expect(relay.postReads, hasLength(5));
      expect(relay.windowReads, hasLength(2));
      expect(cardBuilds, 0);

      relay.emit(
        _listEvent(
          4,
          'Edited desktop post',
          kind: EventKind.streamMessageEdit,
          createdAt: 310,
          names: 2,
        ),
      );
      await _elapse(tester, seconds: 1);
      expect(_shownPosts(tester), [
        'Edited desktop post',
        'Mobile post',
        'Agent post',
      ]);
      expect(cardBuilds, greaterThan(0));
      debugOnRebuildDirtyWidget = previous;
      await _unmount(tester);
    });
  });
}
