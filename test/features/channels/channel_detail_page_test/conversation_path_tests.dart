part of '../channel_detail_page_test.dart';

/// The routes on the navigators it observes, oldest first.
class _RouteStack extends NavigatorObserver {
  final routes = <Route<dynamic>>[];

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      routes.add(route);

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      routes.remove(route);

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      routes.remove(route);

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    final at = routes.indexOf(oldRoute!);
    routes[at] = newRoute!;
  }
}

void _conversationPathTests() {
  group('One path into conversations', () {
    final root = _textMsg(
      id: threadIdRoot,
      pubkey: 'alice',
      content: 'Thread root',
      createdAt: 1000,
    );
    final users = {
      'alice': const UserProfile(pubkey: 'alice', displayName: 'Alice'),
    };
    final threadTimeline = formatTimeline([root]);
    ThreadDetailPage thread() => ThreadDetailPage(
      threadHead: threadTimeline.single,
      allMessages: threadTimeline,
      channelId: _channelId,
      currentPubkey: 'self',
      isMember: true,
      isArchived: false,
    );
    final title = find.byKey(const ValueKey('thread-app-bar-title-button'));

    testWidgets('the thread title returns to the channel under it', (
      tester,
    ) async {
      final stack = _RouteStack();
      await tester.pumpWidget(
        _buildTestable(
          messages: [root],
          threadReplies: const {threadIdRoot: []},
          users: users,
          navigatorObservers: [stack],
        ),
      );
      await tester.pumpAndSettle();
      final channel = tester.element(find.byType(ChannelDetailPage));
      unawaited(pushThreadPage(channel, thread()));
      await tester.pumpAndSettle();
      expect(stack.routes, hasLength(2));

      await tester.tap(title);
      await tester.pumpAndSettle();

      expect(stack.routes, hasLength(1));
      expect(find.byType(ThreadDetailPage), findsNothing);
      expect(tester.element(find.byType(ChannelDetailPage)), same(channel));
    });

    testWidgets("a non-member's thread title returns to the channel it "
        'opened over', (tester) async {
      final stack = _RouteStack();
      final open = _testChannel.copyWith(isMember: false);
      await tester.pumpWidget(
        _buildTestable(
          messages: [root],
          threadReplies: const {threadIdRoot: []},
          users: users,
          channel: open,
          initialThreadRootId: threadIdRoot,
          navigatorObservers: [stack],
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(ThreadDetailPage), findsOneWidget);
      expect(stack.routes, hasLength(2));
      final channel = tester.element(
        find.byType(ChannelDetailPage, skipOffstage: false),
      );

      await tester.tap(title);
      await tester.pumpAndSettle();

      expect(stack.routes, hasLength(1));
      expect(find.byType(ThreadDetailPage), findsNothing);
      expect(tester.element(find.byType(ChannelDetailPage)), same(channel));
    });

    testWidgets('a plain open keeps the chat on top, even one opened at a '
        'message', (tester) async {
      final stack = _RouteStack();
      final message = _textMsg(
        id: 'msg1',
        pubkey: 'alice',
        content: 'Hello',
        createdAt: 1000,
      );
      await tester.pumpWidget(
        _buildTestable(
          messages: [message],
          users: users,
          initialMessageId: 'msg1',
          navigatorObservers: [stack],
        ),
      );
      await tester.pumpAndSettle();
      final page = find.byType(ChannelDetailPage);
      final shown = tester.element(page);
      // A row, a pin or Home, and an inline link from a page over it.
      await openConversation(shown, ConversationTarget(channel: _testChannel));
      await openConversation(
        shown,
        ConversationTarget(channel: _testChannel),
        usePane: false,
        routeBuilder: (builder) =>
            ConversationPageRoute<void>(builder: builder),
      );
      await tester.pumpAndSettle();

      expect(stack.routes, hasLength(1));
      expect(tester.element(page), same(shown));

      // Another message in it is its own page.
      unawaited(
        openConversation(
          shown,
          ConversationTarget(channel: _testChannel, messageId: 'msg2'),
        ),
      );
      await tester.pumpAndSettle();
      expect(stack.routes, hasLength(2));
    });

    Future<_RouteStack> pumpThreadWork(WidgetTester tester) async {
      final stack = _RouteStack();
      await tester.pumpWidget(
        _buildTestable(
          messages: [root],
          threadReplies: const {threadIdRoot: []},
          users: users,
          navigatorObservers: [stack],
          extraOverrides: [
            mediaUploadServiceProvider.overrideWithValue(
              _StagingUploadService(),
            ),
            voiceNoteRecorderFactoryProvider.overrideWithValue(
              _HeldRecorder.new,
            ),
          ],
        ),
      );
      await tester.pumpAndSettle();
      return stack;
    }

    final recording = find.byKey(const ValueKey('voice-note-recorder-stop'));
    for (final (work, start, held) in [
      ('a staged photo', _stagePhoto, find.byTooltip('Remove attachment')),
      ('a recording', _startRecording, recording),
    ]) {
      testWidgets('the thread title stays put while the thread holds $work', (
        tester,
      ) async {
        final stack = await pumpThreadWork(tester);
        final channel = tester.element(find.byType(ChannelDetailPage));
        unawaited(pushThreadPage(channel, thread()));
        await tester.pumpAndSettle();
        final routes = [...stack.routes];
        await start(tester);

        await tester.tap(title);
        await tester.pumpAndSettle();

        expect(stack.routes, routes);
        expect(held, findsOneWidget);
      });
    }

    testWidgets('the thread title stays put rather than cover a recording', (
      tester,
    ) async {
      final stack = await pumpThreadWork(tester);
      // A thread not over its channel opens the channel over itself.
      unawaited(
        Navigator.of(
          tester.element(find.byType(ChannelDetailPage)),
        ).push(MaterialPageRoute<void>(builder: (_) => thread())),
      );
      await tester.pumpAndSettle();
      final routes = [...stack.routes];
      await _startRecording(tester);

      await tester.tap(title);
      await tester.pumpAndSettle();

      expect(stack.routes, routes);
      expect(recording, findsOneWidget);
    });

    testWidgets('in a pane, a row or pin keeps a selected chat holding '
        'staged work', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1024, 768);
      addTearDown(tester.view.reset);
      final pane = ConversationPaneController();
      addTearDown(pane.dispose);
      final uploads = _StagingUploadService();
      final message = _textMsg(
        id: 'msg1',
        pubkey: 'alice',
        content: 'Hello',
        createdAt: 1000,
      );
      await tester.pumpWidget(
        _buildTestable(
          messages: [message],
          users: users,
          extraOverrides: [
            mediaUploadServiceProvider.overrideWithValue(uploads),
          ],
          home: AdaptiveConversationPane(
            controller: pane,
            list: Builder(
              builder: (context) => Column(
                children: [
                  for (final (label, target, selection, pin) in [
                    // The Messages list highlights an Unread row by channel.
                    (
                      'Unread row',
                      ConversationTarget(
                        channel: _testChannel,
                        messageId: 'msg1',
                      ),
                      _testChannel.id,
                      false,
                    ),
                    (
                      'Row',
                      ConversationTarget(channel: _testChannel),
                      null,
                      false,
                    ),
                    (
                      'Pin',
                      ConversationTarget(channel: _testChannel),
                      null,
                      true,
                    ),
                  ])
                    TextButton(
                      onPressed: () => openConversation(
                        context,
                        target,
                        selectionId: selection,
                        returnToChat: pin,
                      ),
                      child: Text(label),
                    ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Unread row'));
      await tester.pumpAndSettle();
      final chat = tester.element(find.byType(ChannelDetailPage));
      final chatRoute = ModalRoute.of(chat)!;
      final pages = find.byType(ChannelDetailPage, skipOffstage: false);
      await _stagePhoto(tester);

      for (final tap in ['Row', 'Pin', 'Row']) {
        await tester.tap(find.text(tap));
        await tester.pumpAndSettle();
        expect(tester.element(find.byType(ChannelDetailPage)), same(chat));
        expect(chatRoute.isCurrent, isTrue, reason: tap);
        expect(pages, findsOneWidget, reason: tap);
        expect(find.byTooltip('Remove attachment'), findsOneWidget);
      }
    });
  });
}

/// Picks one photo and uploads it, so the composer holds a staged
/// attachment until it is sent or removed.
class _StagingUploadService extends MediaUploadService {
  _StagingUploadService()
    : super(
        baseUrl: 'https://relay.example',
        nsec: null,
        pickGalleryImage: () async => null,
        pickGalleryVideo: () async => null,
      );

  @override
  Future<List<XFile>> pickGalleryImages() async => [
    XFile.fromData(
      base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==',
      ),
      name: 'photo.png',
      mimeType: 'image/png',
    ),
  ];

  @override
  Future<BlobDescriptor> uploadImage(
    XFile image, {
    ValueChanged<double>? onProgress,
    UploadCancellationToken? cancellationToken,
  }) async => const BlobDescriptor(
    url: 'https://relay.example/photo.png',
    sha256: 'photo',
    size: 10,
    type: 'image/png',
    uploaded: 1,
  );
}

/// A recorder that keeps recording until stopped.
class _HeldRecorder implements VoiceNoteRecorder {
  final _levels = StreamController<double>.broadcast(sync: true);

  @override
  Stream<double> get levels => _levels.stream;

  @override
  Future<void> start() async => _levels.add(0.5);

  @override
  Future<VoiceNoteRecording> stop() async => VoiceNoteRecording(
    file: XFile('/tmp/held-voice-note.m4a', mimeType: 'audio/mp4'),
    duration: const Duration(seconds: 1),
    waveform: const [0.5],
  );

  @override
  Future<void> cancel() async {}

  @override
  Future<void> dispose() => _levels.close();
}

Future<void> _startRecording(WidgetTester tester) async {
  await tester.tap(find.byTooltip('Add attachment').last);
  await tester.pumpAndSettle();
  await tester.tap(
    find.byKey(const ValueKey('attachment-menu-item-voice note')),
  );
  await tester.pumpAndSettle();
  expect(
    find.byKey(const ValueKey('voice-note-recorder-stop')),
    findsOneWidget,
  );
}

Future<void> _stagePhoto(WidgetTester tester) async {
  await tester.tap(find.byTooltip('Add attachment').last);
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(const ValueKey('attachment-menu-item-photos')));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
  await tester.tap(find.text('All photos'));
  await tester.pumpAndSettle();
  expect(find.byTooltip('Remove attachment'), findsOneWidget);
}
