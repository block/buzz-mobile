part of '../channels_page_test.dart';

/// Messages has no Unread section: a row that needs you stays in its own
/// section and carries the signal itself, so the bold label, the dot, the
/// tap target and the Unreads chip all read one per-row state.
void _messagesRowUnreadTests(
  Widget Function({
    required List<Override> overrides,
    bool messages,
    VoidCallback? onSearch,
    ConversationPaneController? pane,
    Widget? soloSliver,
    SharedPreferences? prefs,
  })
  buildTestable,
  SharedPreferences Function() prefs,
) {
  final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
  Channel stream(String id, String name) => Channel(
    id: id,
    name: name,
    channelType: 'stream',
    visibility: 'open',
    description: '',
    createdBy: 'alice',
    createdAt: DateTime(2025),
    memberCount: 2,
    isMember: true,
  );
  final mention = stream('row-mention', 'mentioned');
  final reply = stream('row-reply', 'replied');
  final badge = stream('row-badge', 'two-mentions');
  final mutedMention = stream('row-muted-mention', 'muted-mention');
  final mutedBacklog = stream('row-muted-backlog', 'muted-backlog');
  final backlog = stream('row-backlog', 'backlog');
  final quiet = stream('row-quiet', 'quiet');
  final dm = Channel(
    id: 'row-dm',
    name: 'DM',
    channelType: 'dm',
    visibility: 'open',
    description: '',
    createdBy: 'alice',
    createdAt: DateTime(2025),
    memberCount: 2,
    participants: const ['Alice', 'Test'],
    participantPubkeys: const ['alice', 'aabb'],
    isMember: true,
  );
  final solo = Channel(
    id: 'row-solo',
    name: 'Personal planning',
    channelType: 'stream',
    labels: const ['buzz.solo'],
    visibility: 'private',
    description: '',
    createdBy: 'aabb',
    createdAt: DateTime(2025),
    memberCount: 1,
    isMember: true,
  );
  final channels = [
    mention,
    reply,
    badge,
    mutedMention,
    mutedBacklog,
    backlog,
    quiet,
    dm,
    solo,
  ];
  // Every row an unread-looking row can be, and the ones that must not be.
  final lookUnread = {
    mention.id,
    reply.id,
    badge.id,
    mutedMention.id,
    backlog.id,
    dm.id,
    solo.id,
  };
  FeedItem event(
    String id,
    Channel channel,
    int secondsAgo, {
    String category = 'activity',
    List<List<String>> tags = const [],
  }) => FeedItem(
    id: id,
    kind: 9,
    pubkey: 'alice',
    content: 'Update $id',
    createdAt: now - secondsAgo,
    channelId: channel.id,
    channelName: channel.name,
    tags: tags,
    category: category,
  );
  final mentionEvent = event('mention-event', mention, 30, category: 'mention');
  // A thread reply to the reader, with nothing unread in the channel itself.
  final replyEvent = event(
    'reply-event',
    reply,
    20,
    tags: const [
      ['e', threadIdRoot, '', 'root'],
      ['e', threadIdParent, '', 'reply'],
    ],
  );
  final badgeEvents = [
    event('badge-event-1', badge, 40, category: 'mention'),
    event('badge-event-2', badge, 35, category: 'mention'),
  ];
  final mutedMentionEvent = event(
    'muted-event',
    mutedMention,
    25,
    category: 'mention',
  );
  final soloEvent = event('solo-event', solo, 15, category: 'mention');

  Future<ConversationPaneController> pumpMessages(WidgetTester tester) async {
    final pane = ConversationPaneController();
    addTearDown(pane.dispose);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(800, 1400);
    addTearDown(tester.view.reset);
    await prefs().setString(
      'messages-display.v1:rows',
      '{"mode":"all","count":0}',
    );
    final read = _FakeReadStateNotifier(
      ReadStateState(
        isReady: true,
        pubkey: 'aabb',
        contexts: {for (final c in channels) c.id: now - 60},
        version: 1,
        forcedUnreadContexts: {dm.id: dm.id},
      ),
    );
    await tester.pumpWidget(
      buildTestable(
        messages: true,
        onSearch: () {},
        pane: pane,
        soloSliver: const MePage(sliver: true),
        prefs: prefs(),
        overrides: [
          mobileSectionOrderKeyProvider.overrideWithValue('rows'),
          channelMutesProvider.overrideWith(
            () => _RowMutes({mutedMention.id, mutedBacklog.id}),
          ),
          channelsProvider.overrideWith(
            () => _FakeNotifier(
              channels,
              observedEventsByChannel: {
                backlog.id: [_observed(id: 'backlog-post', createdAt: now - 5)],
                mutedBacklog.id: [
                  _observed(id: 'muted-backlog-post', createdAt: now - 5),
                ],
              },
            ),
          ),
          meGroupsProvider.overrideWith((_) => Stream.value(const MeGroups())),
          readStateProvider.overrideWith(() => read),
          activityProvider.overrideWith(
            () => _MessagesActivityTestFeed(
              HomeFeedResponse(
                mentions: [
                  mentionEvent,
                  ...badgeEvents,
                  mutedMentionEvent,
                  soloEvent,
                ],
                needsAction: const [],
                activity: [replyEvent],
                agentActivity: const [],
              ),
            ),
          ),
        ],
      ),
    );
    await tester.pumpAndSettle();
    return pane;
  }

  Finder rowOf(Channel channel) => find.byKey(ValueKey(channel.id));
  Finder labelOf(Channel channel) => find.descendant(
    of: rowOf(channel),
    matching: find.byWidgetPredicate(
      (w) =>
          w is Text && w.maxLines == 1 && w.overflow == TextOverflow.ellipsis,
    ),
  );
  bool isBold(WidgetTester tester, Channel channel) =>
      tester.widget<Text>(labelOf(channel).first).style?.fontWeight ==
      FontWeight.w600;
  bool hasDot(Channel channel) => find
      .byKey(ValueKey('channel-attention-dot-${channel.id}'))
      .evaluate()
      .isNotEmpty;
  bool hasBadge(Channel channel) => find
      .descendant(of: rowOf(channel), matching: find.byType(UnreadCountBadge))
      .evaluate()
      .isNotEmpty;
  // What a person sees on the row: a bold label, a dot or a count.
  bool looksUnread(WidgetTester tester, Channel channel) =>
      isBold(tester, channel) || hasDot(channel) || hasBadge(channel);
  Set<String> shownRows() => {
    for (final channel in channels)
      if (rowOf(channel).evaluate().isNotEmpty) channel.id,
  };
  double headingY(WidgetTester tester, String label) =>
      tester.getTopLeft(find.text(label)).dy;
  double rowY(WidgetTester tester, Channel channel) =>
      tester.getTopLeft(rowOf(channel)).dy;

  void expectDestination(
    WidgetTester tester,
    ConversationPaneController pane,
    Channel channel,
    String? messageId,
    String? threadRootId,
  ) {
    expect(pane.selectedId, channel.id);
    final detail =
        pane.detailBuilder!(tester.element(find.byType(ChannelsPage)))
            as ChannelDetailPage;
    expect(detail.initialMessageId, messageId);
    expect(detail.initialThreadRootId, threadRootId);
  }

  testWidgets('All has no Unread section; rows stay in their own sections', (
    tester,
  ) async {
    await pumpMessages(tester);
    expect(find.text('Unread'), findsNothing);
    expect(find.byKey(const ValueKey('activity-Unread')), findsNothing);
    final team = headingY(tester, 'Team');
    final dms = headingY(tester, 'Direct messages');
    final soloHeading = headingY(tester, 'Solo');
    for (final channel in [mention, reply, badge, mutedMention, backlog]) {
      expect(rowY(tester, channel), greaterThan(team), reason: channel.name);
    }
    expect(rowY(tester, dm), greaterThan(dms));
    expect(rowY(tester, solo), greaterThan(soloHeading));
  });

  testWidgets('a mention or reply to you is bold with a dot in its section', (
    tester,
  ) async {
    await pumpMessages(tester);
    final team = headingY(tester, 'Team');
    for (final channel in [mention, reply]) {
      expect(rowY(tester, channel), greaterThan(team), reason: channel.name);
      expect(isBold(tester, channel), isTrue, reason: channel.name);
      expect(hasDot(channel), isTrue, reason: channel.name);
    }
    // Other rows keep the look they had: backlog is bold without a dot, a
    // row with a count shows the count, a caught-up row stays plain.
    expect(isBold(tester, backlog), isTrue);
    expect(hasDot(backlog), isFalse);
    expect(hasBadge(badge), isTrue);
    expect(
      find.descendant(of: rowOf(badge), matching: find.text('2')),
      findsOneWidget,
    );
    expect(isBold(tester, quiet), isFalse);
    expect(hasDot(quiet), isFalse);
    expect(looksUnread(tester, quiet), isFalse);
  });

  testWidgets('tapping a mention or reply row opens that message', (
    tester,
  ) async {
    final pane = await pumpMessages(tester);
    final team = headingY(tester, 'Team');
    expect(rowY(tester, mention), greaterThan(team));
    expect(rowY(tester, reply), greaterThan(team));

    await tester.tap(rowOf(mention));
    await tester.pumpAndSettle();
    expectDestination(tester, pane, mention, mentionEvent.id, null);

    pane.clear();
    await tester.pumpAndSettle();
    await tester.tap(rowOf(reply));
    await tester.pumpAndSettle();
    expectDestination(tester, pane, reply, replyEvent.id, threadIdParent);

    // A Solo chat opens its mention the same way.
    pane.clear();
    await tester.pumpAndSettle();
    expect(rowY(tester, solo), greaterThan(headingY(tester, 'Solo')));
    await tester.tap(rowOf(solo));
    await tester.pumpAndSettle();
    expectDestination(tester, pane, solo, soloEvent.id, null);
  });

  testWidgets('a muted channel with a mention stays in its section, unread', (
    tester,
  ) async {
    await pumpMessages(tester);
    expect(rowOf(mutedMention), findsOneWidget);
    expect(rowY(tester, mutedMention), greaterThan(headingY(tester, 'Team')));
    expect(isBold(tester, mutedMention), isTrue);
    expect(hasDot(mutedMention), isTrue);
    // Muting still quiets everything that doesn't name you.
    expect(rowOf(mutedBacklog), findsNothing);
  });

  testWidgets('Unreads lists exactly the rows that look unread', (
    tester,
  ) async {
    await pumpMessages(tester);
    final onAll = {
      for (final channel in channels)
        if (rowOf(channel).evaluate().isNotEmpty &&
            looksUnread(tester, channel))
          channel.id,
    };
    expect(onAll, lookUnread);

    final chipBar = find.byWidgetPredicate((w) => w is FilterChipBar);
    await tester.tap(
      find.descendant(of: chipBar, matching: find.text('Unreads')),
    );
    await tester.pumpAndSettle();
    expect(find.text('Unread'), findsNothing);
    final listed = shownRows();
    expect(listed, onAll);
    for (final id in listed) {
      final channel = channels.firstWhere((c) => c.id == id);
      expect(looksUnread(tester, channel), isTrue, reason: channel.name);
    }
    // A read row and a muted chat that doesn't name you stay out.
    expect(rowOf(quiet), findsNothing);
    expect(rowOf(mutedBacklog), findsNothing);
  });
}

class _RowMutes extends ChannelMutesNotifier {
  _RowMutes(this.ids);

  final Set<String> ids;

  @override
  ChannelMutesState build() => ChannelMutesState(
    isReady: true,
    store: ChannelMuteStore(
      channels: {
        for (final id in ids) id: ChannelMuteEntry(muted: true, updatedAt: 40),
      },
    ),
    confirmedMutedChannelIds: ids,
  );
}
