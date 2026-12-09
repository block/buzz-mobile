part of '../channels_page_test.dart';

void _messagesActivityJourney(
  Widget Function({
    required List<Override> overrides,
    bool messages,
    VoidCallback? onSearch,
    ConversationPaneController? pane,
    ConversationStepperSlot? conversationStepper,
    Widget? soloSliver,
  })
  buildTestable,
  SharedPreferences Function() prefs,
  List<Channel> testChannels,
) {
  testWidgets('Messages promotes and routes unread conversation activity', (
    tester,
  ) async {
    final pane = ConversationPaneController();
    addTearDown(pane.dispose);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(800, 900);
    addTearDown(tester.view.reset);
    final stepper = ConversationStepperSlot();
    final pins = _ActivityPins();
    final mutes = _FakeChannelMutesNotifier();
    final general = testChannels.first;
    final threadOnly = Channel(
      id: 'threads-channel',
      name: 'team-updates',
      channelType: 'stream',
      visibility: 'private',
      description: '',
      createdBy: 'alice',
      createdAt: DateTime(2025),
      memberCount: 2,
      isMember: true,
    );
    final dm = testChannels.last;
    final solo = Channel(
      id: 'solo',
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
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final read = _FakeReadStateNotifier(
      ReadStateState(
        isReady: true,
        pubkey: 'aabb',
        contexts: {
          general.id: now - 60,
          threadOnly.id: now - 60,
          solo.id: now - 60,
        },
        version: 1,
        forcedUnreadContexts: {dm.id: dm.id},
      ),
    );
    FeedItem event({
      required String id,
      required Channel channel,
      required int secondsAgo,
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
    final dmMessages = [
      for (final age in [12, 8])
        event(
          id: 'dm-message-$age',
          channel: dm,
          secondsAgo: age,
          category: 'mention',
          tags: const [
            ['p', 'aabb'],
          ],
        ),
    ];
    final dmReplies = [
      for (final root in [threadIdRoot, threadIdRoot1])
        event(
          id: 'dm-reply-$root',
          channel: dm,
          secondsAgo: 14,
          tags: [
            ['e', root, '', 'reply'],
          ],
        ),
    ];
    final olderMention = event(
      id: threadIdOldDashRoot,
      channel: general,
      secondsAgo: 40,
      category: 'mention',
    );
    final latestMention = event(
      id: threadIdR1,
      channel: general,
      secondsAgo: 30,
      category: 'mention',
      tags: const [
        ['e', threadIdRoot, '', 'root'],
        ['e', threadIdParent, '', 'reply'],
      ],
    );
    final generalReply = event(
      id: threadIdA,
      channel: general,
      secondsAgo: 20,
      tags: const [
        ['e', threadIdRoot, '', 'root'],
        ['e', threadIdParent, '', 'reply'],
      ],
    );
    // A post in a Solo chat needs you like any other, as in Activity.
    final soloPost = event(id: 'solo-activity', channel: solo, secondsAgo: 5);
    final otherReply = event(
      id: threadIdBroadcast,
      channel: threadOnly,
      secondsAgo: 10,
      tags: const [
        ['e', threadIdRoot1, '', 'reply'],
        ['broadcast', '1'],
      ],
    );
    await prefs().setString('messages-display.v1:test', '{"mode":"all"}');
    await tester.pumpWidget(
      buildTestable(
        messages: true,
        onSearch: () {},
        pane: pane,
        soloSliver: const MePage(sliver: true),
        conversationStepper: stepper,
        overrides: [
          mobileSectionOrderKeyProvider.overrideWithValue('test'),
          channelPinsProvider.overrideWith(() => pins),
          channelMutesProvider.overrideWith(() => mutes),
          channelsProvider.overrideWith(
            () => _FakeNotifier(
              [general, threadOnly, dm, solo],
              observedEventsByChannel: {
                solo.id: [_observed(id: 'solo-post', createdAt: now - 5)],
              },
            ),
          ),
          meGroupsProvider.overrideWith((_) => Stream.value(const MeGroups())),
          readStateProvider.overrideWith(() => read),
          activityProvider.overrideWith(
            () => _MessagesActivityTestFeed(
              HomeFeedResponse(
                mentions: [olderMention, latestMention, ...dmMessages],
                needsAction: const [],
                activity: [generalReply, otherReply, soloPost, ...dmReplies],
                agentActivity: const [],
              ),
            ),
          ),
        ],
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Mentions'), findsNothing);
    expect(find.text('Threads'), findsNothing);
    expect(find.text('2'), findsOneWidget);
    expect(find.text('Team'), findsOneWidget);
    expect(find.text('Direct messages'), findsOneWidget);
    expect(find.text('general'), findsOneWidget);
    expect(find.byKey(ValueKey(dm.id)), findsOneWidget);
    expect(
      find.byKey(ValueKey('channel-attention-dot-${dm.id}')),
      findsNothing,
    );
    // Unreads lists only what needs you, Solo chats included.
    await tester.tap(find.text('Unreads'));
    await tester.pumpAndSettle();
    expect(find.text('general'), findsOneWidget);
    expect(find.text(threadOnly.name), findsOneWidget);
    expect(find.byKey(ValueKey(dm.id)), findsOneWidget);
    expect(find.text(solo.name), findsOneWidget);
    for (final name in ['general', threadOnly.name, solo.name]) {
      expect(
        tester.widget<Text>(find.text(name)).style?.fontWeight,
        FontWeight.w600,
      );
    }
    expect(
      tester
          .widget<ConversationRowIcon>(
            find.ancestor(
              of: find.byKey(ValueKey('channel-icon-${general.id}')),
              matching: find.byType(ConversationRowIcon),
            ),
          )
          .emphasized,
      isTrue,
    );
    expect(
      tester
          .widget<ConversationRowIcon>(
            find.descendant(
              of: find.byKey(ValueKey(solo.id)),
              matching: find.byType(ConversationRowIcon),
            ),
          )
          .emphasized,
      isTrue,
    );
    await tester.tap(find.text('All'));
    await tester.pumpAndSettle();
    expect(find.text(solo.name), findsNothing);

    void expectDestination(Channel channel, String? eventId, String? parent) {
      expect(pane.selectedId, channel.id);
      final detail =
          pane.detailBuilder!(tester.element(find.byType(ChannelsPage)))
              as ChannelDetailPage;
      expect(detail.initialMessageId, eventId);
      expect(detail.initialThreadRootId, parent);
    }

    pins.show({general.id, threadOnly.id, solo.id});
    await tester.pumpAndSettle();
    expect(find.bySemanticsLabel('Open pinned general'), findsOneWidget);
    expect(find.text(solo.name), findsOneWidget);
    final pin = find.byTooltip('general');
    await tester.tap(find.byTooltip('general'));
    await tester.pumpAndSettle();
    expectDestination(general, null, null);
    expect(pane.selectedId, general.id);
    // A pinned chat is shown once, in the pins, not again in its section.
    expect(find.text(threadOnly.name), findsOneWidget);
    await tester.tap(pin);
    await tester.pumpAndSettle();
    final existingPage = pane.selectionKey;
    await tester.tap(pin);
    await tester.pumpAndSettle();
    expect(pane.selectionKey, existingPage);
    expect(find.text('No stream channels yet'), findsNothing);
    final allPinnedTeam = find.bySemanticsLabel('See all Team');
    await tester.ensureVisible(allPinnedTeam);
    await tester.tap(allPinnedTeam);
    await tester.pumpAndSettle();
    expect(find.text(general.name), findsOneWidget);
    expect(find.text(threadOnly.name), findsOneWidget);
    Navigator.of(tester.element(find.text(general.name))).pop();
    await tester.pumpAndSettle();
    pins.show({});
    pane.clear();
    await tester.pumpAndSettle();
    // Unreads rows open what needs you; All rows just open the chat.
    await tester.tap(find.text('Unreads'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(ValueKey(dm.id)));
    expectDestination(dm, dmMessages.last.id, null);
    for (final message in dmMessages) {
      read.markContextRead(msgContextKey(message.id), now);
    }
    await tester.pumpAndSettle();
    final dmRow = find.byKey(ValueKey(dm.id));
    expect(
      find.descendant(of: dmRow, matching: find.text('2')),
      findsOneWidget,
    );
    await tester.tap(dmRow);
    final dmContext = tester.element(find.byType(ChannelsPage));
    final dmPage = pane.detailBuilder!(dmContext);
    Navigator.of(
      dmContext,
    ).push(MaterialPageRoute<void>(builder: (_) => dmPage));
    await tester.pumpAndSettle();
    expect(find.byType(ChannelUnreadsPage), findsOneWidget);
    final mounted = ProviderScope.containerOf(dmContext);
    (mounted.read(activityProvider.notifier) as _MessagesActivityTestFeed)
        .deliverMention(
          event(
            id: 'incoming-dm',
            channel: dm,
            secondsAgo: 0,
            category: 'mention',
            tags: const [
              ['p', 'aabb'],
            ],
          ),
        );
    await tester.pumpAndSettle();
    for (final reply in dmReplies) {
      expect(find.byKey(ValueKey(('unread-reply', reply.id))), findsOneWidget);
    }
    final firstReply = find.byKey(
      ValueKey(('unread-reply', dmReplies.first.id)),
    );
    await Scrollable.ensureVisible(tester.element(firstReply), alignment: .5);
    await tester.pumpAndSettle();
    final threadCard = find.ancestor(
      of: firstReply,
      matching: find.byType(Card),
    );
    await tester.drag(
      firstReply,
      Offset(-tester.getSize(threadCard).width * .85, 0),
    );
    await tester.pumpAndSettle();
    expect(
      read.markedContexts[msgContextKey(dmReplies.first.id)],
      dmReplies.first.createdAt,
    );
    expect(read.markedContexts[msgContextKey(dmReplies.last.id)], isNull);
    expect(read.markedContexts[msgContextKey('incoming-dm')], isNull);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tester.tap(find.text(threadOnly.name));
    expectDestination(threadOnly, otherReply.id, null);
    await tester.tap(find.text('general'));
    expect(pane.selectedId, general.id);
    final context = tester.element(find.byType(ChannelsPage));
    final groupedPage = pane.detailBuilder!(context);
    Navigator.of(
      context,
    ).push(MaterialPageRoute<void>(builder: (_) => groupedPage));
    await tester.pumpAndSettle();
    expect(find.text('Unreads'), findsOneWidget);
    expect(find.byType(Card), findsNWidgets(2));
    final listBounds = tester.getRect(
      find.descendant(
        of: find.byType(ChannelUnreadsPage),
        matching: find.byType(ListView),
      ),
    );
    for (final card in find.byType(Card).evaluate()) {
      final bounds = tester.getRect(find.byWidget(card.widget));
      expect(bounds.left - listBounds.left, 4);
      expect(listBounds.right - bounds.right, 4);
    }
    expect(find.text('#general'), findsNothing);
    expect(find.text('Thread in #general'), findsNothing);
    final renderedCard = tester.widget<Card>(find.byType(Card).first);
    read.markContextRead(msgContextKey('unrelated-update'), now);
    await tester.pumpAndSettle();
    expect(tester.widget<Card>(find.byType(Card).first), same(renderedCard));
    expect(find.text('Thread reply'), findsOneWidget);
    expect(find.textContaining('mentioned you'), findsOneWidget);
    final titleNode = tester.getSemantics(
      find.bySemanticsLabel('Unreads, open general'),
    );
    expect(
      titleNode.getSemanticsData().hasAction(ui.SemanticsAction.tap),
      isTrue,
    );
    titleNode.owner!.performAction(titleNode.id, ui.SemanticsAction.tap);
    await tester.pumpAndSettle();
    final fromTitle = tester.widget<ChannelDetailPage>(
      find.byType(ChannelDetailPage),
    );
    expect(fromTitle.channel.id, general.id);
    expect(fromTitle.initialMessageId, isNull);
    expect(fromTitle.initialThreadRootId, isNull);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Unreads'), findsOneWidget);

    final standalone = find.text('Update ${olderMention.id}');
    await tester.ensureVisible(standalone);
    await tester.tap(standalone);
    await tester.pumpAndSettle();
    final channelPage = tester.widget<ChannelDetailPage>(
      find.byType(ChannelDetailPage).last,
    );
    expect(channelPage.initialMessageId, olderMention.id);
    expect(channelPage.initialThreadRootId, isNull);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    final mentionCard = find.text('Update ${latestMention.id}');
    final laterReply = find.byKey(ValueKey(('unread-reply', generalReply.id)));
    expect(
      tester.getTopLeft(mentionCard).dy,
      lessThan(tester.getTopLeft(laterReply).dy),
    );
    await tester.ensureVisible(mentionCard);
    await tester.tap(mentionCard);
    await tester.pumpAndSettle();
    final destination = tester.widget<ChannelDetailPage>(
      find.byType(ChannelDetailPage, skipOffstage: false).last,
    );
    expect(destination.initialMessageId, latestMention.id);
    expect(destination.initialThreadRootId, threadIdParent);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    read.markContextRead(msgContextKey(latestMention.id), now);
    read.markContextRead(msgContextKey(olderMention.id), now);
    await tester.pumpAndSettle();
    pane.clear();
    await tester.tap(find.text('general'));
    expectDestination(general, generalReply.id, threadIdParent);

    await tester.longPress(find.text('general'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Mark read'));
    await tester.pumpAndSettle();
    expect(read.markedContexts[general.id], generalReply.createdAt);
    expect(find.text('general'), findsNothing);
    Navigator.of(
      context,
    ).push(MaterialPageRoute<void>(builder: (_) => groupedPage));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Go to channel'));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<ChannelDetailPage>(find.byType(ChannelDetailPage))
          .channel
          .id,
      general.id,
    );
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(ChannelUnreadsPage), findsNothing);
    expect(find.byType(ChannelsPage), findsOneWidget);

    await tester.tap(find.text('All'));
    await tester.pumpAndSettle();
    expect(find.text('Team'), findsOneWidget);
    expect(find.text('general'), findsOneWidget);

    read.markContextRead(solo.id, now);
    await tester.pumpAndSettle();
    expect(find.text('Solo'), findsOneWidget);
    expect(find.text(solo.name), findsOneWidget);
    expect(
      tester.widget<Text>(find.text(solo.name)).style?.fontWeight,
      FontWeight.w400,
    );
    pins.show({solo.id});
    pane.clear();
    await tester.pumpAndSettle();
    expect(stepper.step!(forward: true, unreadOnly: false), isTrue);
    expectDestination(solo, null, null);
    expect(stepper.step!(forward: true, unreadOnly: false), isTrue);
    expect(pane.selectedId, isNot(solo.id));
    expect(stepper.step!(forward: false, unreadOnly: false), isTrue);
    expectDestination(solo, null, null);
  });

  testWidgets('Unreads follows what needs you, muted or not', (tester) async {
    final general = testChannels.first;
    final dm = testChannels.last;
    Channel chat(String id, String name, {List<String> labels = const []}) =>
        Channel(
          id: id,
          name: name,
          channelType: labels.isEmpty ? 'dm' : 'stream',
          labels: labels,
          visibility: 'private',
          description: '',
          createdBy: 'alice',
          createdAt: DateTime(2025),
          memberCount: 2,
          participants: const ['Alice', 'Test'],
          participantPubkeys: const ['alice', 'aabb'],
          isMember: true,
        );
    final quietDm = chat('quiet-dm', 'Quiet DM');
    final solo = chat('solo', 'Personal planning', labels: ['buzz.solo']);
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final mutes = _FakeChannelMutesNotifier();
    FeedItem item(
      String id,
      Channel channel,
      int secondsAgo,
      String category,
    ) => FeedItem(
      id: id,
      kind: 9,
      pubkey: 'alice',
      content: 'Update $id',
      createdAt: now - secondsAgo,
      channelId: channel.id,
      channelName: channel.name,
      tags: const [],
      category: category,
    );
    await prefs().setString('messages-display.v1:test', '{"mode":"all"}');
    await tester.pumpWidget(
      buildTestable(
        messages: true,
        onSearch: () {},
        soloSliver: const MePage(sliver: true),
        overrides: [
          mobileSectionOrderKeyProvider.overrideWithValue('test'),
          channelMutesProvider.overrideWith(() => mutes),
          channelsProvider.overrideWith(
            () => _FakeNotifier([general, dm, quietDm, solo]),
          ),
          meGroupsProvider.overrideWith((_) => Stream.value(const MeGroups())),
          readStateProvider.overrideWith(
            () => _FakeReadStateNotifier(
              ReadStateState(
                isReady: true,
                pubkey: 'aabb',
                contexts: {
                  general.id: now - 60,
                  dm.id: now - 60,
                  quietDm.id: now - 60,
                  solo.id: now - 60,
                },
                version: 1,
                forcedUnreadContexts: {dm.id: dm.id},
              ),
            ),
          ),
          activityProvider.overrideWith(
            () => _MessagesActivityTestFeed(
              HomeFeedResponse(
                mentions: [item(threadIdR1, general, 30, 'mention')],
                needsAction: const [],
                // An ordinary message in a DM that is about to be muted.
                activity: [item('quiet-message', quietDm, 10, 'activity')],
                agentActivity: const [],
              ),
            ),
          ),
        ],
      ),
    );
    await tester.pumpAndSettle();
    mutes.setMute(muted: true, relayMuted: true, ids: {general.id, quietDm.id});
    await tester.pumpAndSettle();
    await tester.tap(find.text('Unreads'));
    await tester.pumpAndSettle();

    // A mention reaches you even in a muted chat, and a DM marked unread
    // has no Activity item yet is still unread. A plain message in a muted
    // DM stays quiet.
    expect(find.text(general.name), findsOneWidget);
    expect(find.byKey(ValueKey(dm.id)), findsOneWidget);
    expect(find.byKey(ValueKey(quietDm.id)), findsNothing);
    expect(find.byKey(ValueKey(solo.id)), findsNothing);

    // An agent post in your Solo chat arrives live.
    final feed =
        ProviderScope.containerOf(
              tester.element(find.byType(ChannelsPage)),
            ).read(activityProvider.notifier)
            as _MessagesActivityTestFeed;
    feed.deliverActivity(item('solo-post', solo, 0, 'activity'));
    await tester.pumpAndSettle();
    expect(find.byKey(ValueKey(solo.id)), findsOneWidget);
    expect(find.byKey(ValueKey(quietDm.id)), findsNothing);
  });
}

class _MessagesActivityTestFeed extends ActivityNotifier {
  _MessagesActivityTestFeed(this.feed);

  final HomeFeedResponse feed;

  void deliverMention(FeedItem message) {
    state = AsyncData(
      HomeFeedResponse(
        mentions: [message, ...feed.mentions],
        activity: feed.activity,
        agentActivity: feed.agentActivity,
        needsAction: feed.needsAction,
      ),
    );
  }

  void deliverActivity(FeedItem message) {
    state = AsyncData(
      HomeFeedResponse(
        mentions: feed.mentions,
        activity: [message, ...feed.activity],
        agentActivity: feed.agentActivity,
        needsAction: feed.needsAction,
      ),
    );
  }

  @override
  Future<HomeFeedResponse> build() async => feed;
}

class _ActivityPins extends _LandingStars {
  void show(Set<String> ids) => state = ChannelStarsState(
    isReady: true,
    store: ChannelStarStore(
      channels: {
        for (final id in ids)
          id: const ChannelStarEntry(starred: true, updatedAt: 1),
      },
    ),
  );
}
