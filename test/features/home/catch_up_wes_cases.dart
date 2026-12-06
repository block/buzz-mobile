part of 'catch_up_page_test.dart';

void _wesRegressionTests() {
  FeedItem feedMessage(String id, String text, {bool mention = true}) =>
      FeedItem(
        id: id,
        kind: 9,
        pubkey: author,
        content: text,
        createdAt: 100,
        channelId: 'mobile',
        channelName: 'mobile',
        tags: [
          ['h', 'mobile'],
          if (!mention) ...[
            ['e', root, '', 'reply'],
            ['broadcast', '1'],
          ],
        ],
        category: mention ? 'mention' : 'activity',
      );

  testWidgets(
    'Home folds historical and live edits with the conversation edit authority',
    (tester) async {
      final relay = _ReactionRelay();
      final id = 'c' * 64;
      NostrEvent edit(String signer, int at, String content) => NostrEvent(
        id: 'edit-$at',
        kind: EventKind.streamMessageEdit,
        pubkey: signer,
        createdAt: at,
        tags: [
          ['h', 'mobile'],
          ['e', id],
        ],
        content: content,
        sig: '',
      );
      await _openHome(
        tester,
        inbox: buildInboxItems([feedMessage(id, 'original')]),
        relay: relay,
        history: [edit(author, 101, 'history edit')],
      );
      expect(find.text('history edit'), findsOneWidget);
      expect(find.text('original'), findsNothing);
      relay.deliver('mobile', edit('other', 103, 'unauthorized'));
      await tester.pumpAndSettle();
      expect(find.text('history edit'), findsOneWidget);
      relay.deliver('mobile', edit(author, 102, 'live edit'));
      await tester.pumpAndSettle();
      expect(find.text('live edit'), findsOneWidget);
      expect(find.text('unauthorized'), findsNothing);
    },
  );
  // The newest edit can reach either source first: Home's own history for
  // the message, or the channel cache. Edit seeds from the newest of both.
  for (final newestInChannel in [false, true]) {
    testWidgets('Edit opens the newest revision when it is in the '
        '${newestInChannel ? 'channel cache' : 'Home history'}', (
      tester,
    ) async {
      final id = 'c' * 64;
      final tags = [
        ['h', 'mobile'],
      ];
      final original = NostrEvent(
        id: id,
        kind: 9,
        pubkey: author,
        createdAt: 100,
        tags: tags,
        content: 'original',
        sig: '',
      );
      final edit = NostrEvent(
        id: 'edit',
        kind: EventKind.streamMessageEdit,
        pubkey: author,
        createdAt: 101,
        tags: [
          ...tags,
          ['e', id],
        ],
        content: 'latest revision',
        sig: '',
      );
      await _openHome(
        tester,
        viewer: author,
        inbox: buildInboxItems([feedMessage(id, 'original')]),
        timeline: [original, if (newestInChannel) edit],
        history: [if (!newestInChannel) edit],
      );
      final shown = newestInChannel ? 'original' : 'latest revision';
      await Scrollable.ensureVisible(
        tester.element(find.text(shown)),
        alignment: .5,
      );
      await tester.pumpAndSettle();
      await tester.longPress(find.text(shown));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Edit message'));
      await tester.tap(find.text('Edit message'));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<EditableText>(find.byType(EditableText).last)
            .controller
            .text,
        'latest revision',
      );
    });
  }
  testWidgets(
    'summary jump reaches Solo after twelve variable-height mentions',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await _openHome(
        tester,
        inbox: buildInboxItems([
          for (var i = 0; i < 12; i++)
            feedMessage(
              'mention-$i',
              List.filled(i % 4 * 5 + 1, 'mention $i').join('\n'),
            ),
        ]),
      );
      await tester.tap(find.text('1 Solo update'));
      await tester.pumpAndSettle();
      expect(
        find.text('Update in Walkthrough prep').hitTestable(),
        findsOneWidget,
      );
    },
  );
  testWidgets('group DM shows the participant cluster and each sender byline', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(320, 960));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final reactions = _Reactions();
    await _openHome(
      tester,
      includeDm: true,
      groupDm: true,
      reactions: reactions,
      viewer: root,
      inbox: buildInboxItems([
        for (var i = 0; i < 3; i++)
          FeedItem(
            id: 'older-$i',
            kind: 9,
            pubkey: 'peer-$i',
            content: 'Earlier note $i',
            createdAt: 80 + i,
            channelId: 'DM',
            channelName: 'DM',
            tags: const [],
            category: 'activity',
          ),
      ]),
    );
    final card = find.byKey(const ValueKey('source:DM'));
    await tester.scrollUntilVisible(
      card,
      250,
      scrollable: find.byType(Scrollable).first,
    );
    expect(
      find.descendant(
        of: card,
        matching: find.byKey(const ValueKey('typing-avatar-cluster')),
      ),
      findsOneWidget,
    );
    expect(find.text('2 other replies'), findsNothing);
    expect(find.text('Earlier note 0'), findsNothing);
    final messageRow = find
        .ancestor(of: find.text('Earlier note 2'), matching: find.byType(Row))
        .first;
    expect(
      find.descendant(of: messageRow, matching: find.byType(AvatarImage)),
      findsOneWidget,
    );
    expect(
      find.descendant(of: messageRow, matching: find.byType(MessageAuthorMeta)),
      findsOneWidget,
    );
    expect(
      find.descendant(of: card, matching: find.byType(MessageAuthorMeta)),
      findsNWidgets(3),
    );
    final previous = find.descendant(of: card, matching: find.text('Previous'));
    await Scrollable.ensureVisible(tester.element(previous), alignment: .5);
    await tester.pumpAndSettle();
    await tester.tap(previous);
    await tester.pumpAndSettle();
    expect(find.text('Earlier note 0'), findsOneWidget);
    final react = find.descendant(
      of: card,
      matching: find.byTooltip('React with emoji'),
    );
    await Scrollable.ensureVisible(tester.element(react), alignment: .5);
    await tester.pumpAndSettle();
    await tester.tap(react);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    tester
        .widget<EmojiPickerSheet>(find.byType(EmojiPickerSheet))
        .onSelect('👍');
    await tester.pump();
    await tester.pumpAndSettle();
    expect(reactions.target, 'older-1');
  });
  testWidgets(
    'a large thread pages its unread replies and reads only the current page',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1000, 2600));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final pane = ConversationPaneController();
      addTearDown(pane.dispose);
      final relay = _ReactionRelay();
      await _openHome(
        tester,
        pane: pane,
        relayParents: true,
        relay: relay,
        inbox: buildInboxItems([
          feedMessage(root, 'Mention at the start'),
          for (var i = 0; i < 15; i++)
            feedMessage(
              'reply-${i.toString().padLeft(2, '0')}',
              'Unread reply $i',
              mention: false,
            ),
        ]),
      );
      final card = find.ancestor(
        of: find.text('Mention at the start'),
        matching: find.byType(Card),
      );
      expect(card, findsOneWidget);
      expect(find.text('Unread reply 0'), findsOneWidget);
      expect(find.text('Unread reply 12'), findsNothing);
      Set<String> historyTargets() => {
        for (final batch in relay.queries)
          for (final filter in batch) ...?filter.tags['#e'],
      };
      expect(historyTargets(), contains('reply-00'));
      expect(historyTargets(), isNot(contains('reply-14')));
      final next = find.descendant(of: card, matching: find.text('Next'));
      await tester.ensureVisible(next);
      for (var i = 0; i < 4; i++) {
        await tester.tap(next);
        await tester.pumpAndSettle();
      }
      expect(find.text('Unread reply 0'), findsNothing);
      expect(find.text('Unread reply 14'), findsOneWidget);
      expect(historyTargets(), contains('reply-14'));
      final reply = find.descendant(of: card, matching: find.text('Reply'));
      await tester.ensureVisible(reply);
      await tester.tap(reply);
      await tester.pumpAndSettle();
      final context = tester.element(find.byType(CatchUpPage));
      expect(
        (pane.detailBuilder!(context) as ChannelDetailPage).initialThreadRootId,
        root,
      );
      final state = ProviderScope.containerOf(context);
      final visible = find.text('Unread reply 14');
      await tester.ensureVisible(visible);
      await tester.drag(visible, Offset(-tester.getSize(card).width * .85, 0));
      await tester.pumpAndSettle();
      expect(state.read(readStateProvider).contexts['msg:reply-14'], 100);
      expect(state.read(readStateProvider).contexts['msg:reply-00'], isNull);
    },
  );

  testWidgets('Reply on a nested DM opens the immediate parent', (
    tester,
  ) async {
    final pane = ConversationPaneController();
    addTearDown(pane.dispose);
    await _openHome(
      tester,
      pane: pane,
      includeDm: true,
      viewer: root,
      inbox: buildInboxItems([
        FeedItem(
          id: 'older-branch',
          kind: 9,
          pubkey: author,
          content: 'Earlier DM branch',
          createdAt: 119,
          channelId: 'DM',
          channelName: 'DM',
          tags: const [
            ['e', root, '', 'root'],
            ['e', root, '', 'reply'],
          ],
          category: 'activity',
        ),
        FeedItem(
          id: 'nested',
          kind: 9,
          pubkey: author,
          content: 'Nested DM note',
          createdAt: 120,
          channelId: 'DM',
          channelName: 'DM',
          tags: const [
            ['e', root, '', 'root'],
            ['e', nestedParentId, '', 'reply'],
          ],
          category: 'activity',
        ),
      ]),
    );
    final card = find.ancestor(
      of: find.text('Nested DM note'),
      matching: find.byType(Card),
    );
    final reply = find.descendant(of: card, matching: find.text('Reply'));
    await tester.scrollUntilVisible(
      reply,
      240,
      scrollable: find.byType(Scrollable).first,
    );
    await Scrollable.ensureVisible(tester.element(reply), alignment: .5);
    await tester.pumpAndSettle();
    await tester.tap(reply);
    await tester.pumpAndSettle();
    final dest =
        pane.detailBuilder!(tester.element(find.byType(CatchUpPage)))
            as ChannelDetailPage;
    expect(dest.initialThreadRootId, nestedParentId);
    expect(dest.initialMessageId, 'nested');
    final older = find.text('Earlier DM branch');
    await Scrollable.ensureVisible(tester.element(older), alignment: .5);
    await tester.pumpAndSettle();
    await tester.longPress(older);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Reply').hitTestable().last);
    await tester.pumpAndSettle();
    final branch =
        pane.detailBuilder!(tester.element(find.byType(CatchUpPage)))
            as ChannelDetailPage;
    expect(branch.initialThreadRootId, root);
    expect(branch.initialMessageId, 'older-branch');
  });

  testWidgets('swiping a thread card reads its channel-broadcast reply', (
    tester,
  ) async {
    await _openHome(
      tester,
      inbox: buildInboxItems([
        feedMessage('broadcast', 'broadcast reply', mention: false),
      ]),
    );
    final entry = ProviderScope.containerOf(
      tester.element(find.byType(CatchUpPage)),
      listen: false,
    );
    final thread = entry
        .read(catchUpFeedProvider)
        .singleWhere((e) => e.kind == 'Threads');
    final card = find.byKey(ValueKey(thread.id));
    await tester.scrollUntilVisible(
      card,
      250,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    await tester.drag(card, Offset(-tester.getSize(card).width * .8, 0));
    await tester.pumpAndSettle();
    expect(entry.read(readStateProvider).contexts['msg:broadcast'], 100);
    expect(
      entry.read(catchUpFeedProvider).where((e) => e.id == thread.id),
      isEmpty,
    );
  });

  testWidgets(
    'a message exposes its own accessible actions and Reply opens the existing thread',
    (tester) async {
      final pane = ConversationPaneController();
      await _openHome(tester, pane: pane);
      await tester.tap(find.text('1 thread reply'));
      await tester.pumpAndSettle();
      final id = CustomSemanticsAction.getIdentifier(
        const CustomSemanticsAction(label: 'Message actions'),
      );
      final nodes = <SemanticsNode>[];
      void visit(SemanticsNode node) {
        final data = node.getSemanticsData();
        if (data.customSemanticsActionIds?.contains(id) == true) {
          nodes.add(node);
        }
        node.visitChildren((child) {
          visit(child);
          return true;
        });
      }

      visit(
        tester
            .binding
            .renderViews
            .single
            .owner!
            .semanticsOwner!
            .rootSemanticsNode!,
      );
      final message = nodes.singleWhere(
        (n) => n.label.contains('Keep the wide shot.'),
      );
      expect(message.getSemanticsData().flagsCollection.isHeader, isFalse);
      message.owner!.performAction(
        message.id,
        SemanticsAction.customAction,
        id,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Reply').hitTestable().last);
      await tester.pumpAndSettle();
      final page =
          pane.detailBuilder!(tester.element(find.byType(CatchUpPage)))
              as ChannelDetailPage;
      expect(page.initialThreadRootId, root);
      expect(page.initialMessageId, 'reply');
      expect(page.focusComposer, isTrue);
    },
  );
}
