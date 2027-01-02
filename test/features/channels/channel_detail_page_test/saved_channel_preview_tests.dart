part of '../channel_detail_page_test.dart';

void _savedChannelPreviewTests() {
  final cached = _textMsg(
    id: 'cached-preview',
    pubkey: 'viewer',
    content: 'Saved preview before reconnect',
  );
  final fresh = _textMsg(
    id: 'fresh-relay-page',
    pubkey: 'viewer',
    content: 'Fresh history after reconnect',
    createdAt: 1001,
  );
  final outgoing = _textMsg(
    id: 'outgoing-message',
    pubkey: 'viewer',
    content: 'Message sent while history is pending',
    createdAt: 1002,
  );
  final preview = (
    events: [cached],
    summaries: <String, ChannelWindowThreadSummary>{},
    gapless: true,
    revision: _anyRevision,
  );

  testWidgets('a saved source opens before a slow relay answers', (
    tester,
  ) async {
    final relay = _DelayedSourceRelay();
    final root = _textMsg(id: 'a' * 64, pubkey: 'author', content: 'On disk');
    final reply = _textMsg(
      id: 'b' * 64,
      pubkey: 'author',
      content: 'In channel',
      createdAt: 1001,
      extraTags: [
        ['e', root.id, '', 'reply'],
        ['broadcast', '1'],
      ],
    );
    final disk = Completer<List<NostrEvent>?>();
    await tester.pumpWidget(
      _buildTestable(
        messages: [reply],
        relaySessionNotifier: relay,
        savedThreadPreview: disk.future,
        threadReplies: {
          root.id: [reply],
        },
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.bySemanticsLabel('Sent from Thread'));
    await tester.pump();
    expect(relay.lookups, 1);
    disk.complete([root, reply]);
    await tester.pumpAndSettle();
    expect(find.text(root.content), findsOneWidget);
    expect(find.byType(ThreadDetailPage), findsOneWidget);
    relay.result.completeError(TimeoutException('late'));
    await tester.pumpAndSettle();
    expect(find.text('Original thread unavailable'), findsNothing);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.byType(ThreadDetailPage), findsNothing);
  });

  testWidgets(
    'a saved source opens offline without requesting channel history',
    (tester) async {
      final root = _textMsg(
        id: 'a' * 64,
        pubkey: 'author',
        content: 'Saved original',
      );
      final reply = _textMsg(
        id: 'b' * 64,
        pubkey: 'author',
        content: 'Shared answer',
        createdAt: 1001,
        extraTags: [
          ['e', root.id, '', 'reply'],
          ['broadcast', '1'],
        ],
      );
      final messages = _FakeMessagesNotifier([], hasLoadedMessages: false);
      await tester.pumpWidget(
        _buildTestable(
          messages: [],
          messagesNotifier: messages,
          relaySessionNotifier: _ReconnectingRelaySession(),
          savedPreview: Future.value((
            events: [root, reply],
            summaries: preview.summaries,
            gapless: true,
            revision: _anyRevision,
          )),
          threadReplies: {
            root.id: [reply],
          },
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.bySemanticsLabel('Sent from Thread — Saved original'),
      );
      await tester.pumpAndSettle();
      expect(find.byType(ThreadDetailPage), findsOneWidget);
      expect(find.text(root.content), findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();
      messages.setMessages([reply]);
      await tester.pumpAndSettle();
      await tester.tap(find.bySemanticsLabel('Sent from Thread'));
      await tester.pumpAndSettle();
      expect(find.text('Original thread unavailable'), findsOneWidget);
      expect(messages.loadedEventIds, isEmpty);
    },
  );

  testWidgets(
    'a saved channel shows live updates and sends until relay history arrives',
    (tester) async {
      final relayMessages = _FakeMessagesNotifier([], hasLoadedMessages: false);
      await tester.pumpWidget(
        _buildTestable(
          messages: [],
          messagesNotifier: relayMessages,
          savedPreview: Future.value(preview),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text(cached.content), findsOneWidget);

      relayMessages.setMessages([cached, fresh], historyCompleted: false);
      relayMessages.addLocalMessage(outgoing);
      await tester.pumpAndSettle();
      expect(find.text(cached.content), findsOneWidget);
      expect(find.text(fresh.content), findsOneWidget);
      expect(find.text(outgoing.content), findsOneWidget);
      expect(
        tester.getCenter(find.text(outgoing.content)).dy,
        greaterThan(tester.getCenter(find.text(cached.content)).dy),
      );

      relayMessages.setMessages([fresh, outgoing]);
      await tester.pumpAndSettle();
      expect(find.text(fresh.content), findsOneWidget);
      expect(find.text(outgoing.content), findsOneWidget);
      expect(find.text(cached.content), findsNothing);
    },
  );

  testWidgets('a late disk read cannot replace an empty relay result', (
    tester,
  ) async {
    final pending = Completer<SavedChannelPreview?>();
    final relayMessages = _FakeMessagesNotifier([], hasLoadedMessages: false);
    await tester.pumpWidget(
      _buildTestable(
        messages: [],
        messagesNotifier: relayMessages,
        savedPreview: pending.future,
      ),
    );
    await tester.pumpAndSettle();

    relayMessages.setMessages([]);
    pending.complete(preview);
    await tester.pumpAndSettle();
    expect(find.text(cached.content), findsNothing);
  });

  testWidgets('saved messages stay marked while history refresh retries', (
    tester,
  ) async {
    final relayMessages = _FakeMessagesNotifier([], hasLoadedMessages: false);
    await tester.pumpWidget(
      _buildTestable(
        messages: [],
        relaySessionNotifier: _ReconnectingRelaySession(
          initialStatus: SessionStatus.connected,
        ),
        messagesNotifier: relayMessages,
        savedPreview: Future.value(preview),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text(cached.content), findsOneWidget);
    expect(find.text('Showing saved messages.'), findsOneWidget);
    expect(find.text('Retry'), findsNothing);

    relayMessages.historyRefreshFailed = true;
    relayMessages.setMessages([fresh], historyCompleted: false);
    await tester.pumpAndSettle();
    expect(find.text(cached.content), findsOneWidget);
    expect(
      find.text('Showing saved messages. Refresh failed.'),
      findsOneWidget,
    );
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(find.text('Retry'), findsNothing);
    expect(find.text(cached.content), findsOneWidget);
    expect(find.text('Showing saved messages.'), findsOneWidget);
    expect(find.text('Showing saved messages. Refresh failed.'), findsNothing);

    relayMessages.historyRefreshFailed = true;
    relayMessages.setMessages([fresh], historyCompleted: false);
    await tester.pumpAndSettle();
    expect(find.text('Retry'), findsOneWidget);
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(find.text('Showing saved messages.'), findsOneWidget);

    relayMessages.setMessages([fresh]);
    await tester.pumpAndSettle();
    expect(find.text(fresh.content), findsOneWidget);
    expect(find.text(cached.content), findsNothing);
    expect(find.text('Showing saved messages.'), findsNothing);
  });
}

class _DelayedSourceRelay extends _ReconnectingRelaySession {
  _DelayedSourceRelay() : super(initialStatus: SessionStatus.connected);
  final result = Completer<List<NostrEvent>>();
  int lookups = 0;

  @override
  Future<List<NostrEvent>> queryWhileEligible(
    List<NostrFilter> filters,
    bool Function() eligible,
  ) {
    lookups++;
    return result.future;
  }
}
