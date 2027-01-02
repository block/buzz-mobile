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

  final missingForcedRow = ValueVariant({'channel', 'thread', 'broadcast'});
  testWidgets('a known unread divider is present on the first saved frame '
      'only when its cached position is final', (tester) async {
    final threadOnly = missingForcedRow.currentValue == 'thread';
    final broadcast = missingForcedRow.currentValue == 'broadcast';
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final relay = FakeRelay();
    final author = nostr.Keys('a' * 64);
    final now = clock.now().millisecondsSinceEpoch ~/ 1000;
    NostrEvent post(
      String content,
      int createdAt,
      nostr.Keys keys, {
      List<List<String>> tags = const [],
    }) => relay.sign(
      kind: EventKind.streamMessageV2,
      content: content,
      createdAt: createdAt,
      author: keys,
      tags: [
        ['h', _channelId],
        ...tags,
      ],
    );
    final previouslyRead = post('Read before opening', now - 30, author);
    final oldForce = post(
      'Older message marked unread',
      now - 35,
      author,
      tags: [
        if (threadOnly || broadcast) ['e', previouslyRead.id, '', 'reply'],
        if (broadcast) ['broadcast', '1'],
      ],
    );
    final target = post('First unread message', now - 20, author);
    final latest = post('A more recent message', now - 10, relay.keys);
    final events = [previouslyRead, target, latest];
    relay.seed([
      relay.sign(
        kind: 39002,
        tags: [
          ['d', _channelId],
          ['p', relay.pubkey],
          ['p', author.public],
        ],
      ),
      relay.sign(
        kind: 39000,
        tags: [
          ['d', _channelId],
          ['name', _testChannel.name],
          ['t', 'stream'],
          ['public'],
        ],
      ),
      oldForce,
      ...events,
    ]);

    final open = ValueNotifier(false);
    addTearDown(open.dispose);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          ...relay.overrides,
          savedPrefsProvider.overrideWithValue(prefs),
          appLifecycleProvider.overrideWith(_TestAppLifecycleNotifier.new),
          savedChannelPreviewProvider(_channelId).overrideWith(
            (_) async => (
              events: events,
              summaries: <String, ChannelWindowThreadSummary>{},
              gapless: true,
              revision: null,
            ),
          ),
        ],
        child: MaterialApp(
          theme: AppTheme.light(),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: TextScaler.linear(2)),
            child: child!,
          ),
          home: Consumer(
            builder: (_, ref, _) {
              ref.watch(channelsProvider);
              return ValueListenableBuilder(
                valueListenable: open,
                builder: (_, show, _) => show
                    ? ChannelDetailPage(channel: _testChannel)
                    : const Scaffold(),
              );
            },
          ),
        ),
      ),
    );
    final container = ProviderScope.containerOf(
      tester.element(find.byType(Scaffold)),
    );
    await tester.pumpAndSettle();
    expect(container.read(channelsProvider).requireValue, isNotEmpty);
    final channels = container.read(channelsProvider.notifier);
    await channels.waitForUnreadCatchUp();
    expect(
      channels.observedUnreadEventsByChannel[_channelId],
      contains(target.id),
    );
    container
        .read(readStateProvider.notifier)
        .markContextRead(_channelId, previouslyRead.createdAt);
    expect(
      container
          .read(readStateProvider.notifier)
          .markContextUnread(
            msgContextKey(oldForce.id),
            channelId: _channelId,
            threadRootId: threadOnly || broadcast ? previouslyRead.id : null,
            isBroadcast: broadcast,
          ),
      isTrue,
    );
    await tester.pump();

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    addTearDown(
      () => tester.binding.handleAppLifecycleStateChanged(
        AppLifecycleState.resumed,
      ),
    );
    final history = relay.holdQuery();
    open.value = true;
    final divider = find.byType(UnreadMessagesDivider);
    final row = find.byKey(ValueKey('channel-message-group-${target.id}'));
    for (var frame = 0; frame < 12 && row.evaluate().isEmpty; frame++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(row, findsOneWidget);
    expect(divider, threadOnly ? findsOneWidget : findsNothing);
    expect(
      container
          .read(channelMessagesProvider(_channelId).notifier)
          .hasLoadedHistory,
      isFalse,
    );
    final savedTop = tester.getTopLeft(row).dy;
    final rowHeight = tester.getSize(row).height;
    final cachedDividerHeight = threadOnly
        ? tester.getSize(divider).height
        : null;

    history.complete();
    await tester.pump();
    await tester.pump();
    expect(
      container
          .read(channelMessagesProvider(_channelId).notifier)
          .hasLoadedHistory,
      isTrue,
    );
    expect(divider, findsOneWidget);
    expect(tester.getTopLeft(row).dy, closeTo(savedTop, 1));
    final dividerRowId = threadOnly ? target.id : oldForce.id;
    expect(
      find.ancestor(
        of: divider,
        matching: find.byKey(ValueKey('channel-message-group-$dividerRowId')),
      ),
      findsOneWidget,
    );
    if (!threadOnly) return;
    final dividerHeight = cachedDividerHeight!;

    final longMessage = post(
      List.filled(16, 'More below').join('\n'),
      now + 1,
      author,
    );
    relay.deliver(longMessage);
    await tester.pump(const Duration(milliseconds: 20));
    await tester.pump();

    final headerBottom = tester.getBottomLeft(find.byType(FrostedAppBar)).dy;
    final messageList = find.byKey(const ValueKey('channel-message-list'));
    final viewport = tester.getRect(messageList);
    final desiredTop = headerBottom - dividerHeight / 2;
    tester
        .widget<ScrollablePositionedList>(messageList)
        .itemScrollController!
        .jumpTo(
          index: 2,
          alignment:
              (viewport.bottom - desiredTop - rowHeight) / viewport.height,
        );
    await tester.pump();
    expect(tester.getTopLeft(divider).dy, lessThan(headerBottom));
    expect(tester.getBottomLeft(divider).dy, greaterThan(headerBottom));
    final mark = msgContextKey(target.id);
    expect(container.read(readStateProvider).contexts[mark], isNull);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(container.read(readStateProvider).contexts[mark], target.createdAt);
  }, variant: missingForcedRow);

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
