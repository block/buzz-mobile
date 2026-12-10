part of '../channel_detail_page_test.dart';

void quietAgentMessageTests() {
  for (final thread in [false, true]) {
    testWidgets('quiet agent message reads as one line, thread=$thread', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      const quietId =
          'a1f0c4f9e3d24b7c9e1d5b2a6c8f0e3d7b9a1c2e4f6a8b0c2d4e6f8a0b2c4d6e';
      const doneId =
          'b2e1d5a0f4e35c8d0f2e6c3b7d9a1f4e8c0b2d3f5a7b9c1d3e5f7a9b1c3d5e7f';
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
        // A quiet root with replies keeps its bubble, so its reply count
        // stays in view.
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
          id: doneId,
          pubkey: 'alice',
          content: 'Done: it was the cache',
          createdAt: 1010,
          extraTags: reply,
        ),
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

      final line = find.byKey(const ValueKey('quiet-agent-line-$quietId'));
      Finder full(String id) => find.byKey(
        ValueKey('${thread ? 'thread-message-row' : 'message-row'}-$id'),
      );
      final author = find.byKey(
        ValueKey(
          '${thread ? 'thread-message-author' : 'message-author'}-$doneId',
        ),
      );
      // Folded: one plain line, not its bubble, and the reply after it from
      // the same agent still names its author.
      expect(line, findsOneWidget);
      expect(
        find.descendant(
          of: line,
          matching: find.text(
            'Progress: checked the build logs',
            findRichText: true,
          ),
        ),
        findsOneWidget,
      );
      expect(full(quietId), findsNothing);
      expect(full(doneId), findsOneWidget);
      // A full tap target, so stacked lines are easy to tell apart.
      expect(tester.getSize(line).height, greaterThanOrEqualTo(44));
      if (!thread) {
        expect(full(threadIdA), findsOneWidget);
        expect(
          find.byKey(const ValueKey('thread-summary-$threadIdA')),
          findsOneWidget,
        );
      }
      expect(author, findsOneWidget);
      // The first row names its author.
      expect(
        find.byKey(const ValueKey('quiet-agent-author-$quietId')),
        findsOneWidget,
      );
      expect(
        tester.getSemantics(line),
        isSemantics(
          label: 'Alice\nProgress: checked the build logs',
          isButton: true,
          hasExpandedState: true,
          isExpanded: false,
        ),
      );

      // Opening it shows the message in full; Collapse folds it again.
      await tester.tap(line);
      await tester.pumpAndSettle();
      expect(full(quietId), findsOneWidget);
      expect(
        tester.getSemantics(line),
        isSemantics(
          label: 'Alice\nCollapse',
          isButton: true,
          hasExpandedState: true,
          isExpanded: true,
        ),
      );
      await tester.tap(find.text('Collapse'));
      await tester.pumpAndSettle();
      expect(full(quietId), findsNothing);

      // A long press offers the message's actions, as its bubble does.
      await tester.longPress(line);
      await tester.pumpAndSettle();
      expect(find.text('Copy link'), findsOneWidget);

      // The folded line replies like its bubble: by swipe, and through a
      // screen reader's Reply action.
      ThreadDetailPage openedThread() =>
          tester.widget<ThreadDetailPage>(find.byType(ThreadDetailPage).last);
      await pumpPage();
      final drag = await tester.startGesture(
        tester.getCenter(
          find.text('Progress: checked the build logs', findRichText: true),
        ),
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
      final node = tester.getSemantics(line);
      expect(node.getSemanticsData().customSemanticsActionIds, [replyId]);
      node.owner!.performAction(node.id, SemanticsAction.customAction, replyId);
      await tester.pumpAndSettle();
      expect(openedThread().threadHead.id, quietId);

      // A link that lands on the message opens it, so its highlight shows.
      await pumpPage(landOn: quietId);
      await tester.pump(const Duration(milliseconds: 100));
      expect(full(quietId), findsOneWidget);
      semantics.dispose();
    });
  }

  testWidgets('quiet thread head stays in full; lines name a new author', (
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
      for (final (index, id) in [threadIdReplyZero, threadIdMid].indexed)
        _textMsg(
          id: id,
          pubkey: 'alice',
          content: 'Progress: step $index',
          // Past the five minutes that name a bubble's author again.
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
        knownAgentPubkeys: const {'alice'},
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
      find.byKey(const ValueKey('quiet-agent-line-$threadIdRoot')),
      findsNothing,
    );
    // Alice's second line follows her first, so only the first names her,
    // however long after it comes.
    expect(
      find.byKey(const ValueKey('quiet-agent-author-$threadIdReplyZero')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('quiet-agent-author-$threadIdMid')),
      findsNothing,
    );
  });

  for (final dm in [false, true]) {
    testWidgets('quiet line lines up with the bubbles, dm=$dm', (tester) async {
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
          users: const {
            'alice': UserProfile(
              pubkey: 'alice',
              displayName:
                  'Alice the research assistant with a very long agent name',
            ),
          },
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
      // A two-person conversation drops the avatar space beside bubbles,
      // and its line names no one.
      final lineText = find
          .descendant(
            of: find.byKey(
              const ValueKey('quiet-agent-line-$threadIdReplyZero'),
            ),
            matching: find.byType(RichText),
          )
          .first;
      expect(
        tester.getTopLeft(lineText).dx,
        tester.getTopLeft(find.text('Looking', findRichText: true)).dx,
      );
      final name = find.byKey(
        const ValueKey('quiet-agent-author-$threadIdReplyZero'),
      );
      expect(name, dm ? findsNothing : findsOneWidget);
      // A long name takes at most half the line and leaves the preview
      // visible.
      final preview = find.text('Progress: step one', findRichText: true);
      if (!dm) {
        final line = find.byKey(
          const ValueKey('quiet-agent-line-$threadIdReplyZero'),
        );
        expect(
          tester.getSize(name).width,
          lessThanOrEqualTo(tester.getSize(line).width / 2),
        );
      }
      expect(tester.getSize(preview).width, greaterThan(100));
    });
  }

  testWidgets('each link to a quiet message opens its line again', (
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
    final full = find.byKey(const ValueKey('message-row-$quietId'));
    expect(full, findsOneWidget);
    // Links to the shown channel reuse its page, as the deep link
    // dispatcher does.
    final page = tester.element(find.byType(ChannelDetailPage));
    final open = ProviderScope.containerOf(
      page,
    ).read(openChannelRoutesProvider).latest(_channelId)!;
    for (var link = 0; link < 2; link++) {
      await tester.tap(find.text('Collapse'));
      await tester.pumpAndSettle();
      expect(full, findsNothing);
      open.messageTarget.value = ChannelMessageTarget(quietId, null);
      await tester.pumpAndSettle();
      expect(full, findsOneWidget);
    }
  });
}
