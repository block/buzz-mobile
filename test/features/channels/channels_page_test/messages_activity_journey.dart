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
      content: 'Update',
      createdAt: now - secondsAgo,
      channelId: channel.id,
      channelName: channel.name,
      tags: tags,
      category: category,
    );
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
    final otherReply = event(
      id: threadIdBroadcast,
      channel: threadOnly,
      secondsAgo: 10,
      tags: const [
        ['e', threadIdRoot1, '', 'reply'],
        ['broadcast', '1'],
      ],
    );
    final secondThread = event(
      id: 'second-reply',
      channel: threadOnly,
      secondsAgo: 15,
      tags: const [
        ['e', threadIdOldDashRoot, '', 'reply'],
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
                mentions: [olderMention, latestMention],
                needsAction: const [],
                activity: [generalReply, otherReply, secondThread],
                agentActivity: const [],
              ),
            ),
          ),
        ],
      ),
    );
    await tester.pumpAndSettle();

    double headingY(String label) => tester.getTopLeft(find.text(label)).dy;
    expect(headingY('Mentions'), lessThan(headingY('Threads')));
    expect(headingY('Threads'), lessThan(headingY('Unread')));
    expect(find.text('Team'), findsOneWidget);
    expect(find.text('Direct messages'), findsOneWidget);
    expect(find.text('Solo'), findsOneWidget);
    expect(find.text('general'), findsOneWidget);
    expect(find.text(solo.name), findsOneWidget);
    expect(find.byKey(ValueKey(dm.id)), findsOneWidget);
    expect(
      tester.widget<Text>(find.text(threadOnly.name)).style?.fontWeight,
      FontWeight.w600,
    );
    expect(
      find.descendant(
        of: find.byKey(ValueKey(threadOnly.id)),
        matching: find.text('2'),
      ),
      findsOneWidget,
    );
    final title = tester.widget<Text>(find.text('general'));
    expect(title.style?.fontWeight, FontWeight.w400);
    expect(
      tester.widget<Text>(find.text(solo.name)).style?.fontWeight,
      FontWeight.w600,
    );
    expect(
      tester
          .widget<ConversationRowIcon>(
            find.ancestor(
              of: find.byKey(ValueKey('channel-icon-${general.id}')),
              matching: find.byType(ConversationRowIcon),
            ),
          )
          .emphasized,
      isFalse,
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
    expect(find.text(solo.name), findsNWidgets(2));
    final search = find
        .ancestor(of: find.text('Search...'), matching: find.byType(InkWell))
        .first;
    final pin = find.byTooltip('general');
    final artwork = find
        .descendant(
          of: pin,
          matching: find.byWidgetPredicate(
            (w) => w is SizedBox && w.width == 64 && w.height == 64,
          ),
        )
        .first;
    final above =
        tester.getTopLeft(artwork).dy - tester.getBottomLeft(search).dy;
    final below =
        tester.getTopLeft(find.text('Mentions')).dy -
        tester
            .getBottomLeft(
              find.descendant(of: pin, matching: find.text('general')),
            )
            .dy;
    expect(below, closeTo(above, 1));
    await tester.tap(find.byTooltip('general'));
    await tester.pumpAndSettle();
    expectDestination(general, null, null);
    await tester.tap(find.text('general').last);
    await tester.pumpAndSettle();
    expectDestination(general, latestMention.id, threadIdParent);
    expect(find.text(threadOnly.name), findsNWidgets(2));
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
    expect(stepper.step!(forward: true, unreadOnly: true), isTrue);
    expectDestination(general, latestMention.id, threadIdParent);
    await tester.pump();
    expect(stepper.step!(forward: true, unreadOnly: true), isTrue);
    await tester.pumpAndSettle();
    expect(pane.selectedId, threadOnly.id);
    final wrapper =
        pane.detailBuilder!(tester.element(find.byType(ChannelsPage)))
            as CoveredRouteKeyboardInsets;
    final threads = wrapper.child as ChannelThreadsPage;
    expect(threads.channelId, threadOnly.id);
    read.markContextRead(msgContextKey(secondThread.id), now);
    threads.onGoToChannel!();
    await tester.pumpAndSettle();
    expectDestination(threadOnly, null, null);
    await tester.pumpAndSettle();

    await tester.tap(find.text(threadOnly.name));
    await tester.pumpAndSettle();
    expectDestination(threadOnly, otherReply.id, null);
    read.markContextRead(msgContextKey(otherReply.id), now);
    await tester.pumpAndSettle();

    mutes.setMute(muted: true, relayMuted: true);
    await tester.pumpAndSettle();
    expect(find.text('Mentions'), findsOneWidget);
    read.markContextRead(msgContextKey(latestMention.id), now);
    await tester.pumpAndSettle();
    await tester.tap(find.text('general'));
    expectDestination(general, olderMention.id, null);

    read.markContextRead(msgContextKey(olderMention.id), now);
    await tester.pumpAndSettle();
    expect(find.text('Mentions'), findsNothing);
    expect(
      find.descendant(
        of: find.byKey(ValueKey(general.id)),
        matching: find.text('1'),
      ),
      findsNothing,
    );
    await tester.tap(find.text('general'));
    await tester.pumpAndSettle();
    expectDestination(general, generalReply.id, threadIdParent);
    await tester.pumpAndSettle();

    await tester.longPress(find.text('general'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Mark read'));
    await tester.pumpAndSettle();
    expect(read.markedContexts[general.id], generalReply.createdAt);
    expect(find.text('general'), findsNothing);
    final seeAllTeam = find.bySemanticsLabel('See all Team');
    await tester.ensureVisible(seeAllTeam);
    await tester.tap(seeAllTeam);
    await tester.pumpAndSettle();
    expect(find.text('general'), findsOneWidget);
    expect(find.text('team-updates'), findsOneWidget);
    Navigator.of(tester.element(find.text('general'))).pop();
    await tester.pumpAndSettle();
    mutes.setMute(muted: false, relayMuted: false);
    await tester.pumpAndSettle();
    expect(find.text('Team'), findsOneWidget);
    expect(find.text('general'), findsOneWidget);
    expect(headingY('Team'), greaterThan(headingY('Unread')));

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
}

class _MessagesActivityTestFeed extends ActivityNotifier {
  _MessagesActivityTestFeed(this.feed);

  final HomeFeedResponse feed;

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
