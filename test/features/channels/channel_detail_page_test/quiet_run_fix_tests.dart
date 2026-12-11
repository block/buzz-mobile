part of '../channel_detail_page_test.dart';

void quietRunFixTests() {
  testWidgets('an edit keeps a quiet update in its folded line', (
    tester,
  ) async {
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    String id(int i) => i.toRadixString(16).padLeft(64, 'f');
    final updates = [
      for (var i = 0; i < 3; i++)
        _textMsg(
          id: id(i),
          pubkey: 'alice',
          content: 'Progress: step $i',
          createdAt: now - 60 + i,
          extraTags: const [
            ['audience', 'agents'],
          ],
        ),
    ];
    final messages = _FakeMessagesNotifier(updates);
    await tester.pumpWidget(
      _buildTestable(
        messages: updates,
        messagesNotifier: messages,
        disableAnimations: true,
        knownAgentPubkeys: const {'alice'},
        inventoryAgents: const {'alice'},
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(QuietAgentMessage), findsOneWidget);

    // An agent's edit carries only its `h` and `e` tags, not the audience.
    messages.setMessages([
      ...updates,
      _edit(
        id: id(10),
        targetId: id(1),
        content: 'Progress: step 1, revised',
        createdAt: now - 10,
      ),
    ]);
    await tester.pumpAndSettle();
    expect(find.byType(QuietAgentMessage), findsOneWidget);
    expect(find.byKey(ValueKey('quiet-agent-run-${id(2)}')), findsOneWidget);
    expect(find.byKey(ValueKey('message-row-${id(1)}')), findsNothing);
  });

  testWidgets('opening a run already in place scrolls to its last update '
      'once, and live replies leave it there', (tester) async {
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    String id(int i) => i.toRadixString(16).padLeft(64, 'd');
    const reply = ['e', threadIdRoot, '', 'reply'];
    final head = _textMsg(
      id: threadIdRoot,
      pubkey: 'bob',
      content: 'Can you look into it?',
      createdAt: now - 500,
    );
    final replies = [
      for (var i = 0; i < 3; i++)
        _textMsg(
          id: id(100 + i),
          pubkey: 'bob',
          content: 'Earlier post $i',
          createdAt: now - 480 + i,
          extraTags: const [reply],
        ),
      for (var i = 0; i < 30; i++)
        _textMsg(
          id: id(i),
          pubkey: 'alice',
          content: 'Progress: step $i',
          createdAt: now - 400 + i,
          extraTags: const [
            reply,
            ['audience', 'agents'],
          ],
        ),
      for (var i = 0; i < 20; i++)
        _textMsg(
          id: id(200 + i),
          pubkey: 'bob',
          content: 'Later post $i',
          createdAt: now - 300 + i,
          extraTags: const [reply],
        ),
    ];
    final events = [head, ...replies];
    final messages = _FakeMessagesNotifier(events);
    final timeline = formatTimeline(events);
    await tester.pumpWidget(
      _buildTestable(
        signingPubkey: 'carol',
        messages: events,
        messagesNotifier: messages,
        disableAnimations: true,
        knownAgentPubkeys: const {'alice'},
        inventoryAgents: const {'alice'},
        threadReplies: {threadIdRoot: replies},
        initialMessageId: threadIdRoot,
        home: ThreadDetailPage(
          threadHead: timeline.firstWhere((m) => m.id == threadIdRoot),
          allMessages: timeline,
          channelId: _channelId,
          currentPubkey: 'carol',
          isMember: true,
          isArchived: false,
          initialMessageId: threadIdRoot,
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pumpAndSettle();
    Finder row(int i) => find.byKey(ValueKey('thread-message-row-${id(i)}'));
    final composeTop = tester.getRect(find.byType(ComposeBar).last).top;

    await tester.tap(find.byKey(ValueKey('quiet-agent-run-${id(29)}')));
    await tester.pumpAndSettle();
    expect(row(29), findsOneWidget);
    expect(tester.getRect(row(29)).bottom, lessThanOrEqualTo(composeTop + 0.5));

    // A live reply at the tail moves nothing.
    final moves = debugQuietRunPlaceMoves;
    final before = tester.getRect(row(29));
    messages.setMessages([
      ...events,
      _textMsg(
        id: id(300),
        pubkey: 'bob',
        content: 'Live reply',
        createdAt: now - 10,
        extraTags: const [reply],
      ),
    ]);
    await tester.pumpAndSettle();
    expect(debugQuietRunPlaceMoves, moves);
    expect(tester.getRect(row(29)), before);
  });

  for (final width in [390.0, 320.0]) {
    testWidgets('a folded line keeps room for its text at large text sizes, '
        'width=$width', (tester) async {
      tester.view.physicalSize = Size(width, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      String id(int i) => i.toRadixString(16).padLeft(64, 'e');
      final quiet = _textMsg(
        id: threadIdRoot,
        pubkey: 'alice',
        content: 'Progress: checking the build logs for the failing job',
        createdAt: now - 600,
        extraTags: const [
          ['audience', 'agents'],
        ],
      );
      final replies = [
        for (var i = 0; i < 120; i++)
          _textMsg(
            id: id(i),
            pubkey: 'bob',
            content: 'Reply $i',
            createdAt: now - 500 + i,
            extraTags: const [
              ['e', threadIdRoot, '', 'reply'],
            ],
          ),
      ];
      final events = [quiet, ...replies];
      await tester.pumpWidget(
        _buildTestable(
          messages: events,
          typingNotifier: _FakeTypingNotifier([
            TypingEntry(
              pubkey: 'alice',
              threadHeadId: threadIdRoot,
              expiresAtMs: (now + 8) * 1000,
            ),
          ]),
          disableAnimations: true,
          knownAgentPubkeys: const {'alice'},
          inventoryAgents: const {'alice'},
          textScaler: const TextScaler.linear(3),
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));
      expect(tester.takeException(), isNull);
      final line = find.byKey(const ValueKey('quiet-agent-run-$threadIdRoot'));
      expect(line, findsOneWidget);
      expect(
        find.byKey(const ValueKey('quiet-agent-run-replies-$threadIdRoot')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('quiet-agent-run-working-$threadIdRoot')),
        findsOneWidget,
      );
      final preview = find.descendant(
        of: line,
        matching: find.byType(MessagePreview),
      );
      expect(tester.getSize(preview).width, greaterThan(60));
    });
  }
}
