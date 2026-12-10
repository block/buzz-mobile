part of '../channel_detail_page_test.dart';

/// Opening a conversation never drops what a composer holds: each way of
/// replacing a page that holds staged work is refused or, for a thread that
/// loads by itself, dropped.
void _conversationPathWorkTests() {
  group('Conversations opened over staged work', () {
    final root = _textMsg(
      id: threadIdRoot,
      pubkey: 'alice',
      content: 'Thread root',
      createdAt: 1000,
    );
    final users = {
      'alice': const UserProfile(pubkey: 'alice', displayName: 'Alice'),
    };
    const attachmentsNotice = 'Send or remove your attachments first';
    final staged = find.byTooltip('Remove attachment');
    final recording = find.byKey(const ValueKey('voice-note-recorder-stop'));

    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    // One unread reply in the thread: Messages shows a row that opens it.
    final unreadReply = FeedItem(
      id: threadIdA,
      kind: 9,
      pubkey: 'alice',
      content: 'Unread reply',
      createdAt: now - 10,
      channelId: _channelId,
      channelName: _testChannel.name,
      tags: const [
        ['e', threadIdRoot, '', 'reply'],
      ],
      category: 'activity',
    );

    List<Override> overrides({
      List<Reminder> reminders = const [],
      bool unreadThread = false,
    }) => [
      mediaUploadServiceProvider.overrideWithValue(_StagingUploadService()),
      voiceNoteRecorderFactoryProvider.overrideWithValue(_HeldRecorder.new),
      activityProvider.overrideWith(
        () => _FeedActivity([if (unreadThread) unreadReply]),
      ),
      if (unreadThread) ...[
        mobileSectionOrderKeyProvider.overrideWithValue('test'),
        readStateProvider.overrideWith(
          () => _SynchronousReadStateNotifier(
            ReadStateState(
              isReady: true,
              pubkey: 'self',
              contexts: {_channelId: now - 60},
              version: 1,
            ),
          ),
        ),
      ],
      inboxHasUnreadProvider.overrideWithValue(false),
      remindersProvider.overrideWith(() => _FixedReminders(reminders)),
    ];

    Widget home() => HomePage(
      settingsPageBuilder: (_) => const Scaffold(),
      onAgents: (_) {},
      mePageBuilder: (_, _, _) => const SliverToBoxAdapter(child: SizedBox()),
      openBestieConversation: (_, _, _) async {},
    );

    Future<void> pumpHome(
      WidgetTester tester, {
      List<Reminder> reminders = const [],
      bool pinned = false,
      bool unreadThread = false,
      MobileTab tab = MobileTab.messages,
    }) async {
      if (unreadThread) {
        await _testPrefs.setString(
          'messages-display.v1:test',
          '{"mode":"all"}',
        );
      }
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1024, 768);
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        _buildTestable(
          messages: [root],
          threadReplies: const {threadIdRoot: []},
          users: users,
          extraOverrides: overrides(
            reminders: reminders,
            unreadThread: unreadThread,
          ),
          pinsNotifier: pinned ? _PinnedChannel.new : null,
          home: home(),
        ),
      );
      await tester.pumpAndSettle();
      tester
          .widget<MessagesNavigationBar>(
            find.byType(MessagesNavigationBar).first,
          )
          .selectTab(tab);
      await tester.pumpAndSettle();
    }

    // The thread of an unread row, opened as the row opens it. Once the
    // thread is open, tapping that row again opens the thread again, so the
    // row that returns to the channel can't be the one that opened it.
    Future<void> openThreadRow(WidgetTester tester) async {
      unawaited(
        openConversation(
          tester.element(find.byType(ChannelsPage)),
          ConversationTarget(channel: _testChannel, threadRootId: threadIdRoot),
          selectionId: _testChannel.id,
        ),
      );
      await tester.pumpAndSettle();
    }

    for (final (label, start, held) in [
      ('a staged photo', _stagePhoto, staged),
      ('a recording', _startRecording, recording),
    ]) {
      testWidgets('a thread that loads is dropped when the page holds '
          '$label', (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(1024, 768);
        addTearDown(tester.view.reset);
        final messages = _FakeMessagesNotifier(const []);
        final pane = ConversationPaneController();
        addTearDown(pane.dispose);
        await tester.pumpWidget(
          _buildTestable(
            messages: const [],
            messagesNotifier: messages,
            threadReplies: const {threadIdRoot: []},
            users: users,
            extraOverrides: overrides(),
            home: AdaptiveConversationPane(
              controller: pane,
              list: Builder(
                builder: (context) => TextButton(
                  onPressed: () => openConversation(
                    context,
                    ConversationTarget(
                      channel: _testChannel,
                      threadRootId: threadIdRoot,
                    ),
                    selectionId: _testChannel.id,
                  ),
                  child: const Text('Thread row'),
                ),
              ),
            ),
          ),
        );
        // Opened from a reply: the thread's root is not in the window yet.
        await tester.tap(find.text('Thread row'));
        await tester.pumpAndSettle();
        await start(tester);

        messages.setMessages([root]);
        await tester.pumpAndSettle();

        // The page keeps its work and the thread is gone for good.
        expect(
          find.byType(ThreadDetailPage, skipOffstage: false),
          findsNothing,
        );
        expect(held, findsOneWidget);

        if (held == recording) {
          // Letting go of the work doesn't bring the thread back, not even
          // when the list changes again.
          await tester.tap(find.byTooltip('Discard voice note'));
          await tester.pumpAndSettle();
          expect(held, findsNothing);
          messages.setMessages([
            root,
            _textMsg(
              id: threadIdA,
              pubkey: 'alice',
              content: 'Another message',
              createdAt: 1001,
            ),
          ]);
          await tester.pumpAndSettle();
          expect(
            find.byType(ThreadDetailPage, skipOffstage: false),
            findsNothing,
          );
          expect(find.byType(ChannelDetailPage), findsOneWidget);
        }
      });
    }

    testWidgets('a thread that loads takes the page when it holds no work', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1024, 768);
      addTearDown(tester.view.reset);
      final messages = _FakeMessagesNotifier(const []);
      await tester.pumpWidget(
        _buildTestable(
          messages: const [],
          messagesNotifier: messages,
          threadReplies: const {threadIdRoot: []},
          users: users,
          initialThreadRootId: threadIdRoot,
          initialThreadRouteBehavior: InitialThreadRouteBehavior.inPlace,
        ),
      );
      await tester.pumpAndSettle();
      messages.setMessages([root]);
      await tester.pumpAndSettle();
      expect(find.byType(ThreadDetailPage), findsOneWidget);
      expect(find.byType(ChannelDetailPage), findsOneWidget);
    });

    testWidgets('a channel link in a chat that is recording keeps the '
        'recording, and otherwise opens', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1024, 768);
      addTearDown(tester.view.reset);
      final observer = _TestNavigatorObserver();
      await tester.pumpWidget(
        _buildTestable(
          messages: [
            _textMsg(
              id: 'msg1',
              pubkey: 'alice',
              content: 'Take this to #random',
              createdAt: 1000,
            ),
          ],
          users: users,
          channels: [
            _testChannel,
            _channel(id: 'random-channel', name: 'random'),
          ],
          extraOverrides: overrides(),
          navigatorObservers: [observer],
        ),
      );
      await tester.pumpAndSettle();
      await _startRecording(tester);
      final pushes = observer.pushCount;

      await tester.tap(find.text('random'));
      await tester.pumpAndSettle();

      expect(find.text('Finish or discard your voice note first'), findsOne);
      expect(recording, findsOneWidget);
      expect(observer.pushCount, pushes);

      // Without the recording, the same link opens. The notice covers the
      // recorder until it goes.
      await tester.pump(const Duration(seconds: 10));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Discard voice note'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('random'));
      await tester.pumpAndSettle();
      expect(observer.pushCount, pushes + 1);
    });

    testWidgets('opening a thread over a chat that is recording keeps the '
        'recording', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1024, 768);
      addTearDown(tester.view.reset);
      final observer = _TestNavigatorObserver();
      await tester.pumpWidget(
        _buildTestable(
          messages: [
            _textMsg(id: threadIdRoot, pubkey: 'alice', content: 'Root'),
            _textMsg(
              id: threadIdR1,
              pubkey: 'bob',
              content: 'Reply',
              extraTags: [
                ['e', threadIdRoot, '', 'reply'],
              ],
            ),
          ],
          users: users,
          extraOverrides: overrides(),
          navigatorObservers: [observer],
        ),
      );
      await tester.pumpAndSettle();
      await _startRecording(tester);
      final pushes = observer.pushCount;

      await tester.tap(find.text('1 reply'));
      await tester.pumpAndSettle();

      expect(find.text('Finish or discard your voice note first'), findsOne);
      expect(recording, findsOneWidget);
      expect(observer.pushCount, pushes);
      expect(find.byType(ThreadDetailPage), findsNothing);
    });

    testWidgets('tapping the open reminder again keeps its staged work', (
      tester,
    ) async {
      final reminder = Reminder(
        id: 'reminder',
        notBefore: 1,
        status: 'pending',
        target: ReminderTarget(
          eventId: threadIdRoot,
          channelId: _channelId,
          preview: 'Remember this',
          authorPubkey: 'alice',
        ),
        note: 'Remember this',
        createdAt: 1,
        eventId: 'reminder-event',
      );
      await pumpHome(tester, reminders: [reminder], tab: MobileTab.activity);
      await _chooseTypeInActivity(tester, 'Reminders');
      await tester.tap(find.textContaining('Remember this'));
      await tester.pumpAndSettle();
      final chat = tester.element(find.byType(ChannelDetailPage));
      await _stagePhoto(tester);

      await tester.tap(find.textContaining('Remember this'));
      await tester.pumpAndSettle();

      expect(find.text(attachmentsNotice), findsOneWidget);
      expect(staged, findsOneWidget);
      expect(tester.element(find.byType(ChannelDetailPage)), same(chat));

      // Without work, the same tap opens it afresh.
      await tester.tap(staged);
      await tester.pumpAndSettle();
      await tester.tap(find.textContaining('Remember this'));
      await tester.pumpAndSettle();
      expect(tester.element(find.byType(ChannelDetailPage)), isNot(same(chat)));
    });

    for (final pin in [false, true]) {
      testWidgets('a ${pin ? 'pin' : 'row'} over a thread shown in place '
          'keeps the thread\'s staged work', (tester) async {
        final semantics = tester.ensureSemantics();
        await pumpHome(tester, pinned: pin, unreadThread: pin);
        if (pin) {
          // The channel's unread row, whose one unread reply is in a thread.
          await tester.tap(find.byKey(ValueKey(_channelId)).last);
          await tester.pumpAndSettle();
        } else {
          await openThreadRow(tester);
        }
        expect(find.byType(ThreadDetailPage), findsOneWidget);
        await _stagePhoto(tester);
        final trigger = pin
            ? find.bySemanticsLabel('Open pinned general')
            : find.byKey(ValueKey(_channelId));

        await tester.tap(trigger);
        await tester.pumpAndSettle();

        expect(find.text(attachmentsNotice), findsOneWidget);
        expect(find.byType(ThreadDetailPage), findsOneWidget);
        expect(staged, findsOneWidget);

        // Without work, it returns to the channel.
        await tester.tap(staged);
        await tester.pumpAndSettle();
        await tester.tap(trigger);
        await tester.pumpAndSettle();
        expect(find.byType(ThreadDetailPage), findsNothing);
        expect(find.byType(ChannelDetailPage), findsOneWidget);
        semantics.dispose();
      });
    }
  });
}

Future<void> _chooseTypeInActivity(WidgetTester tester, String label) async {
  await tester.tap(find.byKey(const ValueKey('activity-type-menu')));
  await tester.pumpAndSettle();
  await tester.tap(
    find.descendant(
      of: find.byKey(const ValueKey('activity-type-popover')),
      matching: find.text(label),
    ),
  );
  await tester.pumpAndSettle();
}

class _FeedActivity extends ActivityNotifier {
  _FeedActivity(this._activity);
  final List<FeedItem> _activity;

  @override
  Future<HomeFeedResponse> build() async => HomeFeedResponse(
    mentions: [],
    needsAction: [],
    activity: _activity,
    agentActivity: [],
  );
}

class _FixedReminders extends RemindersNotifier {
  _FixedReminders(this._reminders);
  final List<Reminder> _reminders;

  @override
  Future<List<Reminder>> build() async => _reminders;

  @override
  Future<void> refresh() async {}
}

class _PinnedChannel extends ChannelStarsNotifier {
  @override
  ChannelStarsState build() => ChannelStarsState(
    isReady: true,
    store: ChannelStarStore(
      channels: {
        _channelId: const ChannelStarEntry(starred: true, updatedAt: 1),
      },
    ),
  );
}
