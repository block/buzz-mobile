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
      await tester.pumpWidget(
        _buildTestable(
          signingPubkey: 'bob',
          knownAgentPubkeys: const {'alice'},
          users: const {
            'alice': UserProfile(pubkey: 'alice', displayName: 'Alice'),
            'bob': UserProfile(pubkey: 'bob', displayName: 'Bob'),
          },
          messages: events,
          home: thread
              ? ThreadDetailPage(
                  threadHead: messages.firstWhere((m) => m.id == threadIdRoot),
                  allMessages: messages,
                  channelId: _channelId,
                  currentPubkey: 'bob',
                  isMember: true,
                  isArchived: false,
                )
              : null,
        ),
      );
      await tester.pumpAndSettle();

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
      if (!thread) {
        expect(full(threadIdA), findsOneWidget);
        expect(
          find.byKey(const ValueKey('thread-summary-$threadIdA')),
          findsOneWidget,
        );
      }
      expect(author, findsOneWidget);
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

      // A link that lands on the message opens it, so its highlight shows.
      if (thread) {
        await tester.pumpWidget(const SizedBox());
        await tester.pumpWidget(
          _buildTestable(
            messages: events,
            threadReplies: {threadIdRoot: events.skip(1).toList()},
            home: ThreadDetailPage(
              threadHead: messages.firstWhere((m) => m.id == threadIdRoot),
              allMessages: messages,
              channelId: _channelId,
              currentPubkey: 'bob',
              isMember: true,
              isArchived: false,
              initialMessageId: quietId,
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.pump(const Duration(milliseconds: 100));
        expect(full(quietId), findsOneWidget);
      }
      semantics.dispose();
    });
  }
}
