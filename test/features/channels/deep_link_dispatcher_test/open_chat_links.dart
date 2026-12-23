part of '../deep_link_dispatcher_test.dart';

Future<void> _openChatLinks(WidgetTester tester) async {
  final (open, navigator) = await _pumpChannelLinks(tester);
  open(_channelLink);
  await tester.pumpAndSettle();
  final channelPage = tester.element(find.byType(ChannelDetailPage));
  final message = find.text('Post 0').hitTestable();
  expect(message, findsNothing);

  open('$_messageLink&id=$_rootId');
  await tester.pumpAndSettle();
  expect(message, findsOneWidget);
  expect(tester.element(find.byType(ChannelDetailPage)), same(channelPage));

  final list = find.byKey(const ValueKey('channel-message-list'));
  await tester.drag(list, const Offset(0, -4500));
  await tester.pumpAndSettle();
  expect(find.text('Post 29').hitTestable(), findsOneWidget);
  expect(message, findsNothing);
  _linkMessagesOf(tester).insert('new-post', 1120, 'Live post');
  await tester.pump(); // Queue the arrival scroll before opening the link.
  open('$_messageLink&id=$_rootId');
  await tester.pumpAndSettle();
  expect(message, findsOneWidget);
  expect(tester.element(find.byType(ChannelDetailPage)), same(channelPage));

  // iOS delivers this tap through a native platform view.
  if (defaultTargetPlatform == TargetPlatform.android) {
    await tester.tap(find.byKey(const ValueKey('channel-jump-to-latest')));
    await tester.pumpAndSettle();
    expect(find.text('Live post').hitTestable(), findsOneWidget);
  }

  final threadLink = '$_messageLink&id=$_replyId&thread=$_rootId';
  for (var i = 0; i < 2; i++) {
    open(threadLink);
    await tester.pumpAndSettle();
    expect(find.byType(ThreadDetailPage), findsOneWidget);
    expect(find.text('Linked reply').hitTestable(), findsOneWidget);
    navigator.pop();
    await tester.pumpAndSettle();
    expect(tester.element(find.byType(ChannelDetailPage)), same(channelPage));
  }

  navigator.pop();
  await tester.pumpAndSettle();
  expect(find.text('Start'), findsOneWidget);
}

void _incomingDuringConnection() {
  for (final outcome in ['covered', 'HTTP', 'list', 'failed HTTP']) {
    testWidgets('incoming link during socket connection: $outcome', (
      tester,
    ) async {
      final fromList = outcome == 'failed HTTP' || outcome == 'list';
      final gate = Completer<void>();
      final session = _MetadataRelaySession(
        [_channelMeta('first', 'one', 'open')],
        gate: gate,
        initialStatus: SessionStatus.connecting,
      );
      final list = Completer<List<Channel>>();
      final pending = _RecordingPendingDeepLinkNotifier(
        ChannelDeepLink(channelId: fromList ? _channel.id : 'first'),
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            pendingDeepLinkProvider.overrideWith(() => pending),
            relaySessionProvider.overrideWith(() => session),
            channelsProvider.overrideWith(
              () => _FakeChannelsNotifier(list.future),
            ),
          ],
          child: MaterialApp(
            home: DeepLinkDispatcher(
              destinationBuilder: (channel, _) =>
                  Scaffold(body: Text(channel.name)),
              child: const Scaffold(body: Text('Home')),
            ),
          ),
        ),
      );
      await tester.pump();
      final nav = tester.state<NavigatorState>(find.byType(Navigator));
      if (outcome == 'covered') {
        nav.push(
          MaterialPageRoute<void>(
            builder: (_) => const Scaffold(body: Text('Other page')),
          ),
        );
      }
      await tester.pump();
      if (outcome == 'failed HTTP') {
        gate.completeError(StateError('unavailable'));
        await tester.pump();
      }
      if (fromList) {
        list.complete([_channel]);
      } else {
        gate.complete();
      }
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pumpAndSettle();
      if (outcome == 'covered') {
        expect(find.text('Other page'), findsOneWidget);
        expect(find.text('Could not open the conversation'), findsOneWidget);
      } else {
        expect(find.text(fromList ? _channel.name : 'one'), findsOneWidget);
      }
      expect(session.filters, hasLength(1));
      if (outcome == 'covered' || outcome == 'list') {
        expect(session.sent, isFalse);
      }
      if (!list.isCompleted) list.complete([]);
      if (!gate.isCompleted) gate.complete();
      await tester.pumpAndSettle();
    });
  }
}

void _openingNewDms() {
  for (final scenario in ['cold', 'saved', 'stale replica']) {
    final saved = scenario == 'saved';
    final stale = scenario == 'stale replica';
    testWidgets('opens new DMs during startup: $scenario', (tester) async {
      // A friend starts a DM while the app is closed, and its notification
      // launches the app. The saved channel list predates the DM.
      const general = '11111111-1111-4111-8111-111111111111';
      const firstDm = '44444444-4444-4444-8444-444444444444';
      const secondDm = '55555555-5555-4555-8555-555555555555';
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final relay = FakeRelay();
      var version = 0;
      List<NostrEvent> joined(String id, String name, String type) => [
        relay.sign(
          kind: 39002,
          createdAt: 1700000000 + ++version,
          tags: [
            ['d', id],
            ['p', relay.pubkey],
          ],
        ),
        relay.sign(
          kind: 39000,
          createdAt: 1700000000 + ++version,
          tags: [
            ['d', id],
            ['name', name],
            ['t', type],
            if (type == 'dm') ['private'] else ['public'],
          ],
        ),
      ];
      final storage = ChannelListSnapshotStorage(prefs);
      if (saved) {
        await storage.write(
          storage.capture(relay.pubkey, 'https://relay.test'),
          ChannelListSnapshot(
            channels: [
              Channel(
                id: general,
                name: 'general',
                channelType: 'stream',
                visibility: 'open',
                description: '',
                createdBy: relay.pubkey,
                createdAt: DateTime(2026),
                memberCount: 1,
                isMember: true,
              ).toJson(),
            ],
            hiddenDmIds: const {},
          ),
        );
      }
      final dm = joined(firstDm, 'friend', 'dm');
      relay.seed([...joined(general, 'general', 'stream'), ...dm]);
      final links = StreamController<Uri>();
      PendingDeepLinkNotifier.debugUriStreamOverride = links.stream;
      addTearDown(() async {
        PendingDeepLinkNotifier.debugUriStreamOverride = null;
        await links.close();
      });
      final auth = relay.holdAuth();
      final list = relay.holdQuery(
        matching: (f) =>
            f.containsKey('#p') &&
            !f.containsKey('#d') &&
            f['kinds'].contains(39002),
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            ...relay.overrides,
            savedPrefsProvider.overrideWithValue(prefs),
          ],
          child: MaterialApp(
            home: DeepLinkDispatcher(
              destinationBuilder: (channel, link) =>
                  _CapturedDestination(channel: channel, link: link),
              child: const Scaffold(body: SizedBox()),
            ),
          ),
        ),
      );
      final container = ProviderScope.containerOf(
        tester.element(find.byType(DeepLinkDispatcher)),
        listen: false,
      );
      if (saved || stale) {
        links.add(Uri.parse('buzz://channel/$firstDm'));
      } else {
        container.read(authProvider);
      }
      await tester.pump();
      container.read(channelsProvider);
      if (stale) await tester.pumpAndSettle();
      auth.complete();
      await tester.pump();
      await tester.pump();
      int listReads() => relay.queries
          .expand((q) => q)
          .where(
            (f) =>
                f.containsKey('#p') &&
                !f.containsKey('#d') &&
                f['kinds'].contains(39002) &&
                f['until'] == null,
          )
          .length;
      expect(listReads(), 1);
      if (!saved && !stale) {
        links.add(Uri.parse('buzz://channel/$firstDm'));
      }
      await tester.pumpAndSettle();

      String opened() => tester
          .widget<_CapturedDestination>(find.byType(_CapturedDestination).last)
          .channel
          .id;
      expect(opened(), firstDm);
      await tester.pump(const Duration(seconds: 3));
      expect(listReads(), 1);
      // A lagging replica can omit a recent membership from the first list.
      if (stale) relay.stored.removeWhere(dm.contains);
      list.complete();
      await tester.pumpAndSettle();
      if (stale) relay.seed(dm);
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
      expect(listReads(), stale ? 2 : 1);
      expect(
        container
            .read(channelsProvider.notifier)
            .channelForLink(firstDm)
            ?.isMember,
        isTrue,
      );
      expect(find.text('Could not open the conversation'), findsNothing);

      // While the app is open, another friend starts a DM. Its notification
      // arrives before any list change notice does.
      relay.seed(joined(secondDm, 'other friend', 'dm'));
      links.add(Uri.parse('buzz://message?channel=$secondDm&id=${'c' * 64}'));
      await tester.pumpAndSettle();

      expect(opened(), secondDm);
      expect(find.text('Conversation not found here'), findsNothing);
    });
  }
}
