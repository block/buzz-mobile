part of '../channel_detail_page_test.dart';

void quietAgentMessageTests() {
  for (final thread in [false, true]) {
    testWidgets('quiet agent run folds into one line, thread=$thread', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      const quietId =
          'a1f0c4f9e3d24b7c9e1d5b2a6c8f0e3d7b9a1c2e4f6a8b0c2d4e6f8a0b2c4d6e';
      const doneId =
          'b2e1d5a0f4e35c8d0f2e6c3b7d9a1f4e8c0b2d3f5a7b9c1d3e5f7a9b1c3d5e7f';
      const firstId =
          'c3f2e6b1a5f46d9e1a3f7d4c8e0b2a5f9d1c3e4a6b8c0d2e4f6a8b0c2d4e6f8a';
      final reply = [
        if (thread) ['e', threadIdRoot, '', 'reply'],
      ];
      final events = [
        if (thread)
          _textMsg(
            id: threadIdRoot,
            pubkey: 'bob',
            content: 'Can you look into it?',
            createdAt: 900,
          ),
        // A quiet root with replies keeps its bubble, so its reply count
        // stays in view, and its avatar beside the run below it.
        if (!thread) ...[
          _textMsg(
            id: threadIdA,
            pubkey: 'alice',
            content: 'Progress: asked a helper',
            createdAt: 990,
            extraTags: const [
              ['audience', 'agents'],
            ],
          ),
          _textMsg(
            id: threadIdReplyZero,
            pubkey: 'bob',
            content: 'Thanks',
            createdAt: 995,
            extraTags: const [
              ['e', threadIdA, '', 'reply'],
            ],
          ),
        ],
        _textMsg(
          id: firstId,
          pubkey: 'alice',
          content: 'Progress: started',
          createdAt: 998,
          extraTags: [
            ...reply,
            ['audience', 'agents'],
          ],
        ),
        _textMsg(
          id: quietId,
          pubkey: 'alice',
          content: 'Progress: **checked** the `build` logs',
          createdAt: 1000,
          extraTags: [
            ...reply,
            ['audience', 'agents'],
          ],
        ),
        _textMsg(
          id: doneId,
          pubkey: 'alice',
          content: 'Done: it was the cache',
          createdAt: 1010,
          extraTags: reply,
        ),
        _reaction(id: 'quiet-reaction', targetId: firstId),
      ];
      final messages = formatTimeline(events);
      Future<void> pumpPage({String? landOn}) async {
        await tester.pumpWidget(const SizedBox());
        await tester.pumpWidget(
          _buildTestable(
            signingPubkey: 'bob',
            knownAgentPubkeys: const {'alice'},
            users: const {
              'alice': UserProfile(pubkey: 'alice', displayName: 'Alice'),
              'bob': UserProfile(pubkey: 'bob', displayName: 'Bob'),
            },
            messages: events,
            threadReplies: thread
                ? {threadIdRoot: events.skip(1).toList()}
                : const {},
            initialMessageId: landOn,
            home: thread
                ? ThreadDetailPage(
                    threadHead: messages.firstWhere(
                      (m) => m.id == threadIdRoot,
                    ),
                    allMessages: messages,
                    channelId: _channelId,
                    currentPubkey: 'bob',
                    isMember: true,
                    isArchived: false,
                    initialMessageId: landOn,
                  )
                : null,
          ),
        );
        await tester.pumpAndSettle();
      }

      await pumpPage();

      final line = find.byKey(const ValueKey('quiet-agent-run-$quietId'));
      Finder full(String id) => find.byKey(
        ValueKey('${thread ? 'thread-message-row' : 'message-row'}-$id'),
      );
      Finder author(String id) => find.byKey(
        ValueKey('${thread ? 'thread-message-author' : 'message-author'}-$id'),
      );
      final collapse = find.byKey(
        const ValueKey('quiet-agent-collapse-$firstId'),
      );
      const latest = 'Progress: checked the build logs';
      // Folded: the run is one outlined line beside its agent's avatar,
      // showing the latest update, and neither update shows its bubble.
      expect(line, findsOneWidget);
      expect(
        find.descendant(
          of: line,
          matching: find.text(latest, findRichText: true),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(of: line, matching: find.byType(AvatarImage)),
        findsOneWidget,
      );
      expect(find.text('Progress: started', findRichText: true), findsNothing);
      // One list item: the run's hidden updates are not built.
      expect(find.byType(QuietAgentMessage), findsOneWidget);
      expect(full(firstId), findsNothing);
      expect(full(quietId), findsNothing);
      expect(full(doneId), findsOneWidget);
      // The reply after the run names its author again.
      expect(author(doneId), findsOneWidget);
      // A full tap target.
      expect(tester.getSize(line).height, greaterThanOrEqualTo(44));
      if (!thread) {
        expect(full(threadIdA), findsOneWidget);
        expect(
          find.byKey(const ValueKey('thread-summary-$threadIdA')),
          findsOneWidget,
        );
        // The bubble just above the run keeps its avatar.
        expect(
          find.descendant(
            of: full(threadIdA),
            matching: find.byType(MessageMediaAvatar),
          ),
          findsOneWidget,
        );
      }
      final lineNode = find.descendant(
        of: line,
        matching: find.bySemanticsLabel(RegExp('^Alice, agent updates')),
      );
      expect(
        tester.getSemantics(lineNode),
        isSemantics(
          label: 'Alice, agent updates\n$latest',
          isButton: true,
          hasExpandedState: true,
          isExpanded: false,
        ),
      );

      // Opening the run shows each update's ordinary row under Collapse,
      // grouped by author as anywhere else, with its reactions.
      await tester.tap(line);
      await tester.pumpAndSettle();
      expect(line, findsNothing);
      expect(collapse, findsOneWidget);
      expect(full(firstId), findsOneWidget);
      expect(full(quietId), findsOneWidget);
      expect(author(firstId), findsOneWidget);
      expect(author(quietId), findsNothing);
      expect(
        find.descendant(of: full(firstId), matching: find.byType(ReactionRow)),
        findsOneWidget,
      );
      expect(tester.getSize(collapse).height, greaterThanOrEqualTo(44));
      await tester.tap(collapse);
      await tester.pumpAndSettle();
      expect(full(firstId), findsNothing);
      expect(line, findsOneWidget);

      // A long press offers the latest update's actions, as its bubble does.
      await tester.longPress(line);
      await tester.pumpAndSettle();
      expect(find.text('Copy link'), findsOneWidget);

      // The folded line replies to the latest update like its bubble: by
      // swipe, and through a screen reader's Reply action.
      ThreadDetailPage openedThread() =>
          tester.widget<ThreadDetailPage>(find.byType(ThreadDetailPage).last);
      await pumpPage();
      final drag = await tester.startGesture(
        tester.getCenter(find.text(latest, findRichText: true)),
      );
      await drag.moveBy(const Offset(-25, 0));
      await drag.moveBy(const Offset(-100, 0));
      await tester.pump();
      expect(find.byKey(const ValueKey('swipe-reply-circle')), findsOneWidget);
      await drag.up();
      await tester.pumpAndSettle();
      expect(openedThread().threadHead.id, quietId);

      await pumpPage();
      const replyAction = CustomSemanticsAction(label: 'Reply');
      final replyId = CustomSemanticsAction.getIdentifier(replyAction);
      final node = tester.getSemantics(lineNode);
      expect(node.getSemanticsData().customSemanticsActionIds, [replyId]);
      node.owner!.performAction(node.id, SemanticsAction.customAction, replyId);
      await tester.pumpAndSettle();
      expect(openedThread().threadHead.id, quietId);

      // A link that lands on an earlier update opens the run at it.
      await pumpPage(landOn: firstId);
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pumpAndSettle();
      expect(collapse, findsOneWidget);
      expect(full(firstId), findsOneWidget);
      semantics.dispose();
    });
  }

  for (final thread in [false, true]) {
    testWidgets('a link into a long quiet run shows its update, '
        'thread=$thread', (tester) async {
      String id(int i) => i.toRadixString(16).padLeft(64, 'a');
      final head = _textMsg(
        id: threadIdRoot,
        pubkey: 'bob',
        content: 'Can you look into it?',
        createdAt: 900,
      );
      final updates = [
        for (var i = 0; i < 40; i++)
          _textMsg(
            id: id(i),
            pubkey: 'alice',
            content: 'Progress: step $i',
            createdAt: 1000 + i,
            extraTags: [
              if (thread) ['e', threadIdRoot, '', 'reply'],
              ['audience', 'agents'],
            ],
          ),
      ];
      final events = [if (thread) head, ...updates];
      final messages = formatTimeline(events);
      final target = id(10);
      await tester.pumpWidget(
        _buildTestable(
          signingPubkey: 'bob',
          knownAgentPubkeys: const {'alice'},
          messages: events,
          threadReplies: thread ? {threadIdRoot: updates} : const {},
          initialMessageId: target,
          home: thread
              ? ThreadDetailPage(
                  threadHead: messages.firstWhere((m) => m.id == threadIdRoot),
                  allMessages: messages,
                  channelId: _channelId,
                  currentPubkey: 'bob',
                  isMember: true,
                  isArchived: false,
                  initialMessageId: target,
                )
              : null,
        ),
      );
      final row = find.byKey(
        ValueKey('${thread ? 'thread-message-row' : 'message-row'}-$target'),
      );
      final screen = tester.getRect(find.byType(Scaffold).first);
      // No frame shows the run's later updates before the link lands.
      Future<void> landsWithoutStrayFrame() async {
        for (var frame = 0; frame < 8; frame++) {
          await tester.pump(const Duration(milliseconds: 16));
          if (row.evaluate().isNotEmpty) break;
          for (var i = 25; i < 40; i++) {
            expect(find.byKey(ValueKey('message-row-${id(i)}')), findsNothing);
          }
        }
        await tester.pumpAndSettle();
      }

      if (!thread) await landsWithoutStrayFrame();
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pumpAndSettle();
      // Each update of the open run is its own list row, so the link lands
      // on the update rather than the run's edge.
      expect(row, findsOneWidget);
      final rect = tester.getRect(row);
      expect(rect.top, greaterThanOrEqualTo(screen.top));
      expect(rect.bottom, lessThanOrEqualTo(screen.bottom));
      // Rows far from the target are left unbuilt.
      expect(
        find.byKey(
          ValueKey(
            '${thread ? 'thread-message-row' : 'message-row'}-${id(39)}',
          ),
        ),
        findsNothing,
      );

      // Folding the run leaves one line, which opens again in place.
      ProviderScope.containerOf(tester.element(row))
          .read(quietRunsOpenProvider(_channelId).notifier)
          .collapse([for (var i = 0; i < 40; i++) id(i)]);
      await tester.pumpAndSettle();
      final line = find.byKey(ValueKey('quiet-agent-run-${id(39)}'));
      await tester.tap(line);
      await tester.pumpAndSettle();
      expect(line, findsNothing);
      // A thread opens in place, at the first update below Collapse; the
      // channel keeps the link's target placed until the reader scrolls.
      expect(thread ? find.byType(QuietRunCollapse) : row, findsOneWidget);

      if (!thread) {
        // A new link from the mounted channel keeps the folded line until
        // the frame that lands on the update.
        ProviderScope.containerOf(tester.element(row))
            .read(quietRunsOpenProvider(_channelId).notifier)
            .collapse([for (var i = 0; i < 40; i++) id(i)]);
        await tester.pumpAndSettle();
        expect(line, findsOneWidget);
        ProviderScope.containerOf(tester.element(line))
            .read(openChannelRoutesProvider)
            .latest(_channelId)!
            .messageTarget
            .value = ChannelMessageTarget(
          target,
          null,
        );
        await landsWithoutStrayFrame();
        expect(row, findsOneWidget);
      }
    });
  }

  testWidgets('quiet thread head stays in full; a shared run names its agent', (
    tester,
  ) async {
    final events = [
      _textMsg(
        id: threadIdRoot,
        pubkey: 'alice',
        content: 'Progress: started the run',
        createdAt: 900,
        extraTags: const [
          ['audience', 'agents'],
        ],
      ),
      for (final (index, (id, pubkey)) in [
        (threadIdReplyZero, 'alice'),
        (threadIdMid, 'carol'),
      ].indexed)
        _textMsg(
          id: id,
          pubkey: pubkey,
          content: 'Progress: step $index',
          createdAt: 1000 + index * 400,
          extraTags: const [
            ['e', threadIdRoot, '', 'reply'],
            ['audience', 'agents'],
          ],
        ),
    ];
    final messages = formatTimeline(events);
    await tester.pumpWidget(
      _buildTestable(
        signingPubkey: 'bob',
        knownAgentPubkeys: const {'alice', 'carol'},
        users: const {
          'carol': UserProfile(pubkey: 'carol', displayName: 'Carol'),
        },
        messages: events,
        threadReplies: {threadIdRoot: events.skip(1).toList()},
        home: ThreadDetailPage(
          threadHead: messages.first,
          allMessages: messages,
          channelId: _channelId,
          currentPubkey: 'bob',
          isMember: true,
          isArchived: false,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('thread-message-row-$threadIdRoot')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('quiet-agent-run-$threadIdRoot')),
      findsNothing,
    );
    // Two agents' updates share one run, which names its latest agent.
    final line = find.byKey(const ValueKey('quiet-agent-run-$threadIdMid'));
    expect(line, findsOneWidget);
    expect(
      find.descendant(of: line, matching: find.text('Carol: ')),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: line,
        matching: find.text('Progress: step 1', findRichText: true),
      ),
      findsOneWidget,
    );
  });

  for (final dm in [false, true]) {
    testWidgets('quiet run lines up with the bubbles, dm=$dm', (tester) async {
      final channel = Channel(
        id: _channelId,
        name: 'Conversation',
        channelType: dm ? 'dm' : 'stream',
        visibility: 'private',
        description: '',
        createdBy: 'self',
        createdAt: DateTime(2025),
        memberCount: dm ? 2 : 3,
        participantPubkeys: ['self', 'alice', if (!dm) 'bob'],
        isMember: true,
      );
      await tester.pumpWidget(
        _buildTestable(
          channel: channel,
          channelsNotifier: _FakeChannelsNotifier([channel]),
          signingPubkey: 'self',
          knownAgentPubkeys: const {'alice'},
          members: [
            for (final pubkey in ['self', 'alice', if (!dm) 'bob'])
              ChannelMember(
                pubkey: pubkey,
                role: 'member',
                joinedAt: DateTime(2025),
              ),
          ],
          messages: [
            _textMsg(id: threadIdRoot, pubkey: 'alice', content: 'Looking'),
            _textMsg(
              id: threadIdMid,
              pubkey: 'self',
              content: 'Thanks',
              createdAt: 1001,
            ),
            _textMsg(
              id: threadIdReplyZero,
              pubkey: 'alice',
              content: 'Progress: step one',
              createdAt: 1002,
              extraTags: const [
                ['audience', 'agents'],
              ],
            ),
          ],
        ),
      );
      await tester.pumpAndSettle();
      // A two-person conversation drops the avatars beside bubbles, so the
      // line drops its avatar too; either way its text lines up with theirs.
      final line = find.byKey(
        const ValueKey('quiet-agent-run-$threadIdReplyZero'),
      );
      expect(
        find.descendant(of: line, matching: find.byType(AvatarImage)),
        dm ? findsNothing : findsOneWidget,
      );
      expect(
        tester
            .getTopLeft(find.text('Progress: step one', findRichText: true))
            .dx,
        moreOrLessEquals(
          tester.getTopLeft(find.text('Looking', findRichText: true)).dx,
          epsilon: 1,
        ),
      );
    });
  }

  testWidgets('each link to a quiet message opens its run again', (
    tester,
  ) async {
    const quietId = threadIdReplyZero;
    final events = [
      _textMsg(id: threadIdRoot, pubkey: 'alice', content: 'Looking'),
      _textMsg(
        id: quietId,
        pubkey: 'alice',
        content: 'Progress: step one',
        createdAt: 1001,
        extraTags: const [
          ['audience', 'agents'],
        ],
      ),
    ];
    await tester.pumpWidget(
      _buildTestable(
        signingPubkey: 'bob',
        knownAgentPubkeys: const {'alice'},
        messages: events,
        initialMessageId: quietId,
      ),
    );
    await tester.pumpAndSettle();
    final entry = find.byKey(const ValueKey('message-row-$quietId'));
    expect(entry, findsOneWidget);
    // Links to the shown channel reuse its page, as the deep link
    // dispatcher does.
    final page = tester.element(find.byType(ChannelDetailPage));
    final open = ProviderScope.containerOf(
      page,
    ).read(openChannelRoutesProvider).latest(_channelId)!;
    for (var link = 0; link < 2; link++) {
      await tester.tap(find.text('Collapse'));
      await tester.pumpAndSettle();
      expect(entry, findsNothing);
      open.messageTarget.value = ChannelMessageTarget(quietId, null);
      await tester.pumpAndSettle();
      expect(entry, findsOneWidget);
    }
  });

  testWidgets('a quiet run keeps an agent\'s work and older updates in view', (
    tester,
  ) async {
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    NostrEvent quiet(String id, String content, int createdAt) => _textMsg(
      id: id,
      pubkey: 'alice',
      content: content,
      createdAt: createdAt,
      extraTags: const [
        ['audience', 'agents'],
      ],
    );
    const olderId = threadIdReplyZero;
    final older = quiet(olderId, 'Progress: queued', now - 60);
    final first = quiet(threadIdRoot, 'Progress: started', now - 50);
    final latest = quiet(threadIdMid, 'Progress: halfway', now - 40);
    final typing = _FakeTypingNotifier(const []);
    final messages = _FakeMessagesNotifier([first, latest]);
    await tester.pumpWidget(
      _buildTestable(
        messages: [first, latest],
        messagesNotifier: messages,
        typingNotifier: typing,
        disableAnimations: true,
        knownAgentPubkeys: const {'alice'},
        inventoryAgents: const {'alice'},
        users: const {
          'alice': UserProfile(pubkey: 'alice', displayName: 'Alice'),
        },
      ),
    );
    await tester.pumpAndSettle();
    final line = find.byKey(const ValueKey('quiet-agent-run-$threadIdMid'));
    final working = find.byKey(const ValueKey('thread-summary-$threadIdRoot'));
    expect(line, findsOneWidget);

    // While the agent works under an update, the update keeps its bubble so
    // the working indicator stays in view.
    typing.setEntries([
      TypingEntry(
        pubkey: 'alice',
        threadHeadId: threadIdRoot,
        expiresAtMs: (now + 8) * 1000,
      ),
    ]);
    await tester.pumpAndSettle();
    expect(working, findsOneWidget);
    expect(
      find.byKey(const ValueKey('message-row-$threadIdRoot')),
      findsOneWidget,
    );
    typing.setEntries(const []);
    await tester.pumpAndSettle();
    expect(working, findsNothing);
    expect(line, findsOneWidget);

    // An older page that extends the open run leaves it open.
    await tester.tap(line);
    await tester.pumpAndSettle();
    messages.setMessages([older, first, latest]);
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('quiet-agent-collapse-$olderId')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('message-row-$olderId')), findsOneWidget);
  });

  for (final size in [1, 3]) {
    testWidgets('a channel link to a run\'s newest update lands, '
        'size=$size', (tester) async {
      String id(int i) => i.toRadixString(16).padLeft(64, 'b');
      final events = [
        for (var i = 0; i < size; i++)
          _textMsg(
            id: id(i),
            pubkey: 'alice',
            content: 'Progress: step $i',
            createdAt: 1000 + i,
            extraTags: const [
              ['audience', 'agents'],
            ],
          ),
        for (var i = 0; i < 30; i++)
          _textMsg(
            id: id(100 + i),
            pubkey: 'bob',
            content: 'Ordinary post $i',
            createdAt: 2000 + i,
          ),
      ];
      final target = id(size - 1);
      await tester.pumpWidget(
        _buildTestable(
          signingPubkey: 'bob',
          knownAgentPubkeys: const {'alice'},
          messages: events,
          initialMessageId: target,
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pumpAndSettle();
      // Opening the run leaves the target's index unchanged, so the jump
      // must not wait for it to move.
      final row = find.byKey(ValueKey('message-row-$target'));
      expect(row, findsOneWidget);
      final screen = tester.getRect(find.byType(Scaffold).first);
      final rect = tester.getRect(row);
      expect(rect.top, greaterThanOrEqualTo(screen.top));
      expect(rect.bottom, lessThanOrEqualTo(screen.bottom));
      expect(find.byKey(ValueKey('message-row-${id(129)}')), findsNothing);
    });
  }

  // A touch while the run opens or after the merge stops the jump. A reader
  // who had dragged lands from anywhere: below the folded run, with it on
  // screen, or above it, and also when runs regrouped a frame before the
  // tap.
  for (final (:touch, :drag) in [
    (touch: 'none', drag: 0.0),
    (touch: 'opening', drag: 0.0),
    (touch: 'merged', drag: 0.0),
    for (final drag in [1200.0, 1300.0, 1400.0, 1500.0])
      (touch: 'grown', drag: drag),
    for (final drag in [120.0, 1300.0, 1500.0, 1900.0])
      (touch: 'none', drag: drag),
    for (final drag in [300.0, 900.0, 1500.0, 1900.0])
      (touch: 'regrouped', drag: drag),
  ]) {
    testWidgets('Jump to unread lands on a run\'s update as runs merge, '
        'touch=$touch, drag=$drag', (tester) async {
      final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      String id(int i) => i.toRadixString(16).padLeft(64, 'd');
      final grown = touch == 'grown';
      final unread = grown ? 50 : 5;
      final events = [
        for (var i = 0; i < 30; i++)
          _textMsg(
            id: id(300 + i),
            pubkey: 'bob',
            content: 'Earlier post $i',
            createdAt: now - 900 + i,
          ),
        for (var i = 0; i < 60; i++)
          _textMsg(
            id: id(i),
            pubkey: 'alice',
            content: 'Progress: step $i',
            createdAt: now - 600 + i,
            extraTags: const [
              ['audience', 'agents'],
            ],
          ),
        for (var i = 0; i < 30; i++)
          _textMsg(
            id: id(100 + i),
            pubkey: 'bob',
            content: 'Ordinary post $i',
            createdAt: now - 300 + i,
          ),
      ];
      // Agent work under update 20 keeps it a bubble between two runs.
      final typing = _FakeTypingNotifier([
        TypingEntry(
          pubkey: 'alice',
          threadHeadId: id(grown ? 58 : 20),
          expiresAtMs: (now + 8) * 1000,
        ),
      ]);
      await tester.pumpWidget(
        _buildTestable(
          signingPubkey: 'carol',
          messages: events,
          typingNotifier: typing,
          knownAgentPubkeys: const {'alice'},
          inventoryAgents: const {'alice'},
          channelsNotifier: _FakeChannelsNotifier(
            [_testChannel],
            observedUnread: {
              _channelId: [
                makeObservedUnreadEvent(
                  id: id(unread),
                  createdAt: now - 600 + unread,
                  rootId: null,
                  highPriority: false,
                  channelType: 'stream',
                  isThreadedReply: false,
                ),
              ],
            },
          ),
          readStateNotifier: _SynchronousReadStateNotifier(
            ReadStateState(
              isReady: true,
              pubkey: 'carol',
              contexts: {_channelId: now - 601 + unread},
              version: 0,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final list = find.byKey(const ValueKey('channel-message-list'));
      Future<void> touchList() async {
        final gesture = await tester.startGesture(tester.getCenter(list));
        await gesture.up();
      }

      if (touch == 'regrouped') {
        // With the newer run open, the work ending merges both runs into it
        // and the place hold moves the list a frame before the tap.
        await tester.drag(list, const Offset(0, 1200));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(ValueKey('quiet-agent-run-${id(59)}')));
        await tester.pumpAndSettle();
        await tester.drag(list, Offset(0, drag));
        await tester.pumpAndSettle();
        typing.setEntries(const []);
        await tester.pump();
      } else if (drag > 0) {
        await tester.drag(list, Offset(0, drag));
        await tester.pumpAndSettle();
      }
      await tester.tap(
        find.byKey(const ValueKey('channel-jump-to-oldest-unread')),
      );
      if (touch == 'opening') await touchList();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      // Unless the reader dragged, the work ends mid-animation, so the runs
      // merge and the newer one's updates become rows below the target. When
      // grown, the rows below the target change height but not its index.
      if (drag == 0 || grown) typing.setEntries(const []);
      await tester.pump(const Duration(milliseconds: 16));
      if (touch == 'merged') await touchList();
      await tester.pumpAndSettle();
      final row = find.byKey(ValueKey('message-row-${id(unread)}'));
      final view = tester.getRect(list);
      // Jump to unread aims the row's bottom 35% of the way up the list.
      final aim = view.bottom - 0.35 * view.height;
      bool landed() =>
          row.evaluate().isNotEmpty &&
          (tester.getRect(row).bottom - aim).abs() < 0.1 * view.height;
      expect(landed(), const {'none', 'regrouped', 'grown'}.contains(touch));
    });
  }

  for (final work in [false, true]) {
    testWidgets('Jump to unread rests at the top of a long channel '
        '${work ? 'as work starts mid-scroll' : 'with no activity'}', (
      tester,
    ) async {
      final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      String id(int i) => i.toRadixString(16).padLeft(64, 'e');
      final typing = _FakeTypingNotifier(const []);
      await tester.pumpWidget(
        _buildTestable(
          signingPubkey: 'carol',
          messages: [
            for (var i = 0; i < 200; i++)
              _textMsg(
                id: id(i),
                pubkey: 'bob',
                content: 'Post $i',
                createdAt: now - 600 + i,
              ),
          ],
          typingNotifier: typing,
          knownAgentPubkeys: const {'alice'},
          inventoryAgents: const {'alice'},
          channelsNotifier: _FakeChannelsNotifier(
            [_testChannel],
            observedUnread: {
              _channelId: [
                makeObservedUnreadEvent(
                  id: id(0),
                  createdAt: now - 600,
                  rootId: null,
                  highPriority: false,
                  channelType: 'stream',
                  isThreadedReply: false,
                ),
              ],
            },
          ),
          readStateNotifier: _SynchronousReadStateNotifier(
            ReadStateState(
              isReady: true,
              pubkey: 'carol',
              contexts: {_channelId: now - 601},
              version: 0,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final list = find.byKey(const ValueKey('channel-message-list'));
      await tester.drag(list, const Offset(0, 1700));
      await tester.pumpAndSettle();
      final row = find.byKey(ValueKey('message-row-${id(0)}'));
      await tester.tap(
        find.byKey(const ValueKey('channel-jump-to-oldest-unread')),
      );
      final bottoms = <double>[];
      for (var frame = 0; frame < 30; frame++) {
        // Agent work under another post starts mid-scroll.
        if (work && frame == 1) {
          typing.setEntries([
            TypingEntry(
              pubkey: 'alice',
              threadHeadId: id(50),
              expiresAtMs: (now + 8) * 1000,
            ),
          ]);
        }
        await tester.pump(const Duration(milliseconds: 16));
        if (row.evaluate().isNotEmpty) bottoms.add(tester.getRect(row).bottom);
      }
      await tester.pumpAndSettle();
      // The oldest post can't reach the aim, so it rests where the list stops
      // and, once there, never jumps past it.
      final rest = tester.getRect(row).bottom;
      expect(rest, lessThan(tester.getRect(list).center.dy));
      final arrived = bottoms.indexWhere((bottom) => (bottom - rest).abs() < 4);
      expect(arrived, greaterThanOrEqualTo(0));
      expect(bottoms.skip(arrived), everyElement(lessThan(rest + 4)));
    });
  }

  testWidgets('an open run stays open when it splits', (tester) async {
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    NostrEvent quiet(String id, String content, int createdAt) => _textMsg(
      id: id,
      pubkey: 'alice',
      content: content,
      createdAt: createdAt,
      extraTags: const [
        ['audience', 'agents'],
      ],
    );
    final first = quiet(threadIdReplyZero, 'Progress: queued', now - 60);
    final middle = quiet(threadIdRoot, 'Progress: started', now - 50);
    final last = quiet(threadIdMid, 'Progress: halfway', now - 40);
    final typing = _FakeTypingNotifier(const []);
    await tester.pumpWidget(
      _buildTestable(
        messages: [first, middle, last],
        typingNotifier: typing,
        disableAnimations: true,
        knownAgentPubkeys: const {'alice'},
        inventoryAgents: const {'alice'},
        users: const {
          'alice': UserProfile(pubkey: 'alice', displayName: 'Alice'),
        },
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('quiet-agent-run-$threadIdMid')),
    );
    await tester.pumpAndSettle();

    // Work under the middle update splits the run in two; both halves stay
    // open rather than folding under the reader.
    typing.setEntries([
      TypingEntry(
        pubkey: 'alice',
        threadHeadId: threadIdRoot,
        expiresAtMs: (now + 8) * 1000,
      ),
    ]);
    await tester.pumpAndSettle();
    for (final id in [threadIdReplyZero, threadIdRoot, threadIdMid]) {
      expect(find.byKey(ValueKey('message-row-$id')), findsOneWidget);
    }
    expect(
      find.byWidgetPredicate((w) => '${w.key}'.contains('quiet-agent-run-')),
      findsNothing,
    );
  });

  for (final thread in [false, true]) {
    testWidgets('a quiet run keeps the reader\'s place as it regroups, '
        'thread=$thread', (tester) async {
      final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      String id(int i) => i.toRadixString(16).padLeft(64, 'c');
      final reply = [
        if (thread) ['e', threadIdRoot, '', 'reply'],
      ];
      final head = _textMsg(
        id: threadIdRoot,
        pubkey: 'bob',
        content: 'Can you look into it?',
        createdAt: now - 500,
      );
      final replies = [
        for (var i = 0; i < 40; i++)
          _textMsg(
            id: id(i),
            pubkey: 'alice',
            content: 'Progress: step $i',
            createdAt: now - 400 + i,
            extraTags: [
              ...reply,
              ['audience', 'agents'],
            ],
          ),
        for (var i = 0; i < 30; i++)
          _textMsg(
            id: id(100 + i),
            pubkey: 'bob',
            content: 'Ordinary post $i',
            createdAt: now - 300 + i,
            extraTags: reply,
          ),
      ];
      final events = [if (thread) head, ...replies];
      final typing = _FakeTypingNotifier(const []);
      await tester.pumpWidget(
        _buildTestable(
          signingPubkey: 'carol',
          messages: events,
          typingNotifier: typing,
          disableAnimations: true,
          knownAgentPubkeys: const {'alice'},
          inventoryAgents: const {'alice'},
          threadReplies: thread ? {threadIdRoot: replies} : const {},
          home: thread
              ? ThreadDetailPage(
                  threadHead: formatTimeline(
                    events,
                  ).firstWhere((m) => m.id == threadIdRoot),
                  allMessages: formatTimeline(events),
                  channelId: _channelId,
                  currentPubkey: 'carol',
                  isMember: true,
                  isArchived: false,
                )
              : null,
        ),
      );
      await tester.pumpAndSettle();
      double top(Finder finder) => tester.getRect(finder).top;
      final rowKey = thread ? 'thread-message-row' : 'message-row';
      final line = find.byKey(ValueKey('quiet-agent-run-${id(39)}'));
      final list = find.byKey(
        ValueKey(thread ? 'thread-message-list' : 'channel-message-list'),
      );
      await tester.dragUntilVisible(line, list, const Offset(0, 200));
      // Clear of the header, so the reader can tap it.
      await tester.drag(list, const Offset(0, 150));
      await tester.pumpAndSettle();

      // Opening the run starts it where its line was.
      final lineTop = top(line);
      await tester.tap(line);
      await tester.pumpAndSettle();
      final collapse = find.byKey(ValueKey('quiet-agent-collapse-${id(0)}'));
      expect(top(collapse), moreOrLessEquals(lineTop, epsilon: 1));

      if (!thread) {
        // Agent work under an update above the reader splits the run; the
        // reader's update stays put.
        final reading = find.byKey(ValueKey('$rowKey-${id(3)}'));
        final readingTop = top(reading);
        typing.setEntries([
          TypingEntry(
            pubkey: 'alice',
            threadHeadId: id(1),
            expiresAtMs: (now + 8) * 1000,
          ),
        ]);
        await tester.pumpAndSettle();
        expect(find.byKey(ValueKey('quiet-agent-collapse-${id(2)}')), findsOne);
        expect(top(reading), moreOrLessEquals(readingTop, epsilon: 1));
        typing.setEntries(const []);
        await tester.pumpAndSettle();
        expect(top(reading), moreOrLessEquals(readingTop, epsilon: 1));
      }

      // Collapse leaves the folded line where the Collapse row was, rather
      // than jumping elsewhere in the conversation.
      final collapseTop = top(collapse);
      await tester.tap(collapse);
      await tester.pumpAndSettle();
      expect(top(line), moreOrLessEquals(collapseTop, epsilon: 1));

      if (!thread) {
        // A regroup mid-fling leaves the fling to the reader rather than
        // holding a row still.
        await tester.tap(line);
        await tester.pumpAndSettle();
        final scroll = tester
            .state<ScrollableState>(
              find.descendant(of: list, matching: find.byType(Scrollable)),
            )
            .position;
        await tester.fling(list, const Offset(0, -200), 1500);
        await tester.pump(const Duration(milliseconds: 16));
        final moves = debugQuietRunPlaceMoves;
        typing.setEntries([
          TypingEntry(
            pubkey: 'alice',
            threadHeadId: id(1),
            expiresAtMs: (now + 8) * 1000,
          ),
        ]);
        for (var frame = 0; frame < 3; frame++) {
          await tester.pump(const Duration(milliseconds: 16));
        }
        expect(debugQuietRunPlaceMoves, moves);
        expect(scroll.isScrollingNotifier.value, isTrue);
        typing.setEntries(const []);
        await tester.pumpAndSettle();
      }
    });
  }
}
