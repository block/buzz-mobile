part of '../channel_live_work_budget_journey_test.dart';

/// The forum list's entry in the live work budget: its requests, and what
/// a burst of live events publishes and builds.
void _forumListBudget() {
  testWidgets('a forum takes its desktop and agent posts from the page\'s '
      'window read, and live bursts build cards once per flush', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    tester.view.physicalSize = const Size(390, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final relay = FakeRelay();
    final alice = nostr.Keys('a' * 64);
    const baseTime = 1700000000;
    NostrEvent event(int kind, String text, int createdAt, {String? replyTo}) =>
        relay.sign(
          kind: kind,
          content: text,
          createdAt: createdAt,
          author: alice,
          tags: [
            ['h', _channelId],
            if (replyTo != null) ['e', replyTo, '', 'reply'],
          ],
        );

    final desktopPost = event(
      EventKind.streamMessage,
      'Desktop post',
      baseTime + 20,
    );
    relay.seed([
      relay.sign(
        kind: 39002,
        createdAt: baseTime,
        tags: [
          ['d', _channelId],
          ['p', relay.pubkey],
          ['p', alice.public],
        ],
      ),
      relay.sign(
        kind: 39000,
        createdAt: baseTime,
        tags: [
          ['d', _channelId],
          ['name', 'ideas'],
          ['t', 'forum'],
          ['public'],
        ],
      ),
      event(EventKind.forumPost, 'Forum post', baseTime + 10),
      desktopPost,
      event(EventKind.streamMessageV2, 'Agent post', baseTime + 30),
      event(
        EventKind.streamMessage,
        'Desktop reply',
        baseTime + 40,
        replyTo: desktopPost.id,
      ),
    ]);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          ...relay.overrides,
          ...channelHistoryBinding,
          savedPrefsProvider.overrideWithValue(prefs),
          appLifecycleProvider.overrideWith(_Resumed.new),
        ],
        child: MaterialApp(
          theme: AppTheme.light(),
          home: ChannelDetailPage(
            channel: Channel(
              id: _channelId,
              name: 'ideas',
              channelType: 'forum',
              visibility: 'open',
              description: 'Ideas',
              createdBy: 'abc123',
              createdAt: DateTime(2025),
              memberCount: 2,
              isMember: true,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final container = ProviderScope.containerOf(
      tester.element(find.byType(ChannelDetailPage)),
    );
    await container.read(channelsProvider.future);
    await container.read(channelsProvider.notifier).waitForUnreadCatchUp();
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump();

    expect(find.byType(ForumPostCard), findsNWidgets(3));
    expect(find.text('Agent post'), findsOneWidget);
    expect(find.text('Desktop post'), findsOneWidget);
    expect(find.text('Forum post'), findsOneWidget);
    expect(find.text('Desktop reply'), findsNothing);

    // Every request for this forum's stored desktop or agent messages: the
    // HTTP queries, and the WebSocket reads that are not live subscriptions.
    bool asksForMessages(Map<String, dynamic> filter) {
      final kinds = filter['kinds'] as List? ?? const [];
      final channels = filter['#h'] as List? ?? const [];
      return channels.contains(_channelId) &&
          (kinds.contains(EventKind.streamMessage) ||
              kinds.contains(EventKind.streamMessageV2));
    }

    Iterable<Map<String, dynamic>> historyReqs() => relay.reqs
        .expand((req) => req.skip(2).cast<Map<String, dynamic>>())
        .where((filter) => filter['since'] is! int && filter['limit'] != 0);
    List<Map<String, dynamic>> messageReads() => [
      ...relay.queries.expand((filters) => filters).where(asksForMessages),
      ...historyReqs().where(asksForMessages),
    ];
    int forumPostReads() => historyReqs()
        .where(
          (filter) => (filter['kinds'] as List).contains(EventKind.forumPost),
        )
        .length;

    // The live subscriptions to the channel's timeline, which alone ask for
    // its thread summaries.
    int timelineSubscriptions() => relay.reqs
        .expand((req) => req.skip(2).cast<Map<String, dynamic>>())
        .where(
          (filter) =>
              asksForMessages(filter) &&
              filter['since'] is int &&
              (filter['kinds'] as List).contains(
                EventKind.channelThreadSummary,
              ),
        )
        .length;

    // Opening the forum reads the channel's top-level window once, as the
    // page does for every channel. The other reads of messages are the
    // channel list's unread catch-up.
    final opened = messageReads();
    expect(opened.where((filter) => filter['top_level'] == true), hasLength(1));
    expect(historyReqs().where(asksForMessages), isEmpty);
    // The page and the forum list both watch the channel's messages, and
    // share its one live subscription.
    expect(timelineSubscriptions(), 1);
    // Two turns of the forum's timer read the forum posts, and nothing else.
    final forumPostReadsWhenOpened = forumPostReads();
    await tester.pump(const Duration(seconds: 15));
    await tester.pump();
    await tester.pump(const Duration(seconds: 15));
    await tester.pump();
    expect(forumPostReads(), forumPostReadsWhenOpened + 2);
    expect(messageReads(), opened);

    var listPublishes = 0;
    final list = container.listen(
      forumPostListProvider(_channelId),
      (_, _) => listPublishes++,
    );
    addTearDown(list.close);
    var cardBuilds = 0;
    final previous = debugOnRebuildDirtyWidget;
    debugOnRebuildDirtyWidget = (element, _) {
      if (element.widget is ForumPostCard) cardBuilds++;
    };
    addTearDown(() => debugOnRebuildDirtyWidget = previous);
    Future<void> flush() async {
      // Drive the session's 16ms buffer flush, then microtasks and frames.
      await tester.pump(const Duration(milliseconds: 20));
      await tester.pump();
      await tester.pump();
    }

    final liveTs =
        relay.reqs
            .expand((req) => req.skip(2).cast<Map<String, dynamic>>())
            .where((filter) => filter['since'] is int)
            .map((filter) => filter['since'] as int)
            .reduce((a, b) => a > b ? a : b) +
        10;

    // Replies and reactions change the channel's messages, so the page
    // builds the forum again, and no card is built.
    for (var i = 0; i < 8; i++) {
      relay.deliver(
        i.isEven
            ? event(
                EventKind.streamMessage,
                'Live reply $i',
                liveTs + i,
                replyTo: desktopPost.id,
              )
            : relay.sign(
                kind: 7,
                content: '+',
                createdAt: liveTs + i,
                author: alice,
                tags: [
                  ['h', _channelId],
                  ['e', desktopPost.id],
                ],
              ),
      );
    }
    await flush();
    expect(
      container.read(channelMessagesProvider(_channelId)).value!.length,
      greaterThan(3),
      reason: 'the burst must reach the channel before asserting no work',
    );
    expect(listPublishes, 0, reason: 'replies and reactions are not posts');
    expect(cardBuilds, 0, reason: 'replies and reactions build no card');

    // Six posts in one flush: the list changes once, and each card, new
    // or already there, is built at most once.
    for (var i = 0; i < 6; i++) {
      relay.deliver(
        event(
          i.isEven ? EventKind.streamMessage : EventKind.streamMessageV2,
          'Live post $i',
          liveTs + 20 + i,
        ),
      );
    }
    await flush();
    expect(find.byType(ForumPostCard), findsNWidgets(9));
    expect(find.text('Live post 5'), findsOneWidget);
    expect(listPublishes, 1, reason: 'one list per flush, not per event');
    expect(cardBuilds, inInclusiveRange(6, 9), reason: 'one build per card');
    expect(messageReads(), opened);
    expect(timelineSubscriptions(), 1);
    debugOnRebuildDirtyWidget = previous;
  });
}
