part of '../channel_detail_page_test.dart';

/// An author's typing row directly under their own latest message is the
/// last row of that message's group. Everywhere else it stays a separate
/// block with its own name and avatar.
void joinedTypingTests() {
  for (final (surface, kind) in const [
    ('timeline', 'channel'),
    ('timeline', 'dm'),
    ('timeline', 'solo'),
    ('thread', 'channel'),
    ('thread', 'dm'),
  ]) {
    testWidgets("typing joins its author's group: $surface in a $kind", (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      final inThread = surface == 'thread';
      // Two confirmed people: messages hide the name and the avatar.
      final pair = kind != 'channel';
      // Ahead of the clock, so no typing entry expires on a slow run.
      final start = DateTime.now().millisecondsSinceEpoch ~/ 1000 + 30;
      const request = threadIdRoot;
      final participants = ['self', 'scout'];
      final channel = !pair
          ? _testChannel
          : Channel(
              id: _channelId,
              name: 'Conversation',
              channelType: kind == 'solo' ? 'stream' : 'dm',
              labels: kind == 'solo' ? const ['buzz.solo'] : const [],
              visibility: 'private',
              description: '',
              createdBy: 'self',
              createdAt: DateTime(2025),
              memberCount: 2,
              participantPubkeys: participants,
              isMember: true,
            );
      NostrEvent message(String id, String pubkey, int at) => _textMsg(
        id: id,
        pubkey: pubkey,
        content: 'Message $id',
        createdAt: start + at,
        extraTags: [
          if (inThread && id != request) ['e', request, '', 'reply'],
        ],
      );
      TypingEntry typingBy(String pubkey, int at, {String? thread}) =>
          TypingEntry(
            pubkey: pubkey,
            threadHeadId: thread ?? (inThread ? request : null),
            expiresAtMs: (start + at) * 1000 + 8000,
          );
      final history = [message(request, 'self', 0)];
      final messages = _FakeMessagesNotifier(history);
      final typing = _FakeTypingNotifier(const []);
      await tester.pumpWidget(
        _buildTestable(
          channel: channel,
          channelsNotifier: _FakeChannelsNotifier([channel]),
          personalChat: kind == 'solo',
          messages: history,
          messagesNotifier: messages,
          typingNotifier: typing,
          disableAnimations: true,
          signingPubkey: 'self',
          huddleCurrentPubkey: 'self',
          knownAgentPubkeys: const {'scout'},
          inventoryAgents: const {'scout'},
          members: [
            if (pair)
              for (final pubkey in participants)
                ChannelMember(
                  pubkey: pubkey,
                  role: 'member',
                  joinedAt: DateTime(2025),
                ),
          ],
          users: const {
            'scout': UserProfile(pubkey: 'scout', displayName: 'Scout'),
            'alice': UserProfile(pubkey: 'alice', displayName: 'Alice'),
          },
        ),
      );
      await tester.pumpAndSettle();
      if (inThread) {
        final head = formatTimeline(history).single;
        unawaited(
          Navigator.of(tester.element(find.byType(ChannelDetailPage))).push(
            MaterialPageRoute<void>(
              builder: (_) => ThreadDetailPage(
                threadHead: head,
                allMessages: [head],
                channelId: _channelId,
                currentPubkey: 'self',
                isMember: true,
                isArchived: false,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
      }

      final page = find.byType(inThread ? ThreadDetailPage : ChannelDetailPage);
      Finder onPage(Finder finder) =>
          find.descendant(of: page, matching: finder);
      final prefix = inThread ? 'thread-message' : 'message';
      Finder row(String id) => onPage(find.byKey(ValueKey('$prefix-row-$id')));
      Finder avatarOf(String id) =>
          find.descendant(of: row(id), matching: find.byType(AvatarImage));
      // The line over a group's first row: the time, after any name.
      Finder nameLine(String id) =>
          onPage(find.byKey(ValueKey('$prefix-timestamp-$id')));
      Rect bubble(String id) => tester.getRect(
        find
            .descendant(
              of: row(id),
              matching: find.byKey(const ValueKey('message-text-bubble-0')),
            )
            .first,
      );
      final typingRow = onPage(find.byType(InlineAgentTyping));
      final typingAvatar = onPage(
        find.byKey(const ValueKey('inline-agent-typing-scout')),
      );
      final dots = onPage(find.byKey(const ValueKey('agent-typing-bubble')));
      Finder typingName(String name) =>
          find.descendant(of: typingRow, matching: find.text(name));
      Finder spoken(String label) => find.bySemanticsLabel(
        RegExp('^${RegExp.escape(label)}\$', multiLine: true),
      );
      final pill = find.byKey(const ValueKey('thread-working-dots'));

      /// One frame after [change]: the avatar moves within it, not later.
      Future<void> frame(void Function() change) async {
        change();
        await tester.pump();
      }

      /// The typing row is a separate block under [above]: its own name and
      /// avatar, and [above] keeps whatever avatar it shows without typing.
      void expectSeparate(
        String above,
        String name, {
        required bool avatar,
        bool underDivider = false,
      }) {
        expect(typingName(name), findsOneWidget);
        expect(typingAvatar, findsOneWidget);
        expect(
          avatarOf(above),
          avatar && !pair ? findsOneWidget : findsNothing,
        );
        final gap = tester.getRect(dots).top - bubble(above).bottom;
        expect(gap, underDivider ? greaterThan(43) : closeTo(43, 0.01));
      }

      /// The typing row is the last row of [above]'s group.
      void expectJoined(String above) {
        expect(typingRow, findsOneWidget);
        expect(typingName('Scout'), findsNothing);
        expect(spoken('Scout is typing'), findsOneWidget);
        expect(avatarOf(above), findsNothing);
        expect(typingAvatar, pair ? findsNothing : findsOneWidget);
        final dotsRect = tester.getRect(dots);
        expect(dotsRect.top - bubble(above).bottom, closeTo(1, 0.01));
        expect(dotsRect.left, bubble(above).left);
        if (!pair) {
          final avatar = tester.getRect(typingAvatar);
          expect(avatar.size, const Size(messageAvatarSize, messageAvatarSize));
          expect(avatar.bottom, dotsRect.bottom);
          expect(
            avatar.right + messageAvatarContentGap,
            closeTo(dotsRect.left, 0.01),
          );
        }
      }

      /// No typing row, and [id] ends its group with the avatar.
      void expectAvatarBack(String id) {
        expect(typingRow, findsNothing);
        expect(avatarOf(id), pair ? findsNothing : findsOneWidget);
      }

      // Under a request, the row is a separate block, in a pair too. A
      // thread's head has the replies divider between it and the row.
      await frame(() => typing.setEntries([typingBy('scout', 1)]));
      expectSeparate(request, 'Scout', avatar: false, underDivider: inThread);
      expect(spoken('Scout is typing'), findsOneWidget);

      // The reply ends the typing, as the provider's quiet period does.
      history.add(message('reply1', 'scout', 2));
      await frame(() {
        typing.setEntries(const []);
        messages.setMessages([...history]);
      });
      await tester.pumpAndSettle();
      expectAvatarBack('reply1');
      expect(nameLine('reply1'), findsOneWidget);
      final avatarLeft = pair ? null : tester.getRect(avatarOf('reply1')).left;
      TextStyle? initialStyle(Finder avatar) => tester
          .widget<Text>(find.descendant(of: avatar, matching: find.text('S')))
          .style;
      final messageInitial = pair ? null : initialStyle(avatarOf('reply1'));

      // Typing again under its author's own reply joins that reply's group.
      await frame(() => typing.setEntries([typingBy('scout', 3)]));
      expectJoined('reply1');
      if (!pair) {
        // The same avatar, in the same place, one row down.
        expect(tester.getRect(typingAvatar).left, avatarLeft);
        expect(initialStyle(typingAvatar), messageInitial);
      }
      await tester.pumpAndSettle();
      expectJoined('reply1');

      // A row for several typers is a separate block, as before.
      await frame(
        () => typing.setEntries([typingBy('scout', 3), typingBy('alice', 3)]),
      );
      expectSeparate('reply1', 'Scout and 1 other', avatar: true);
      expect(spoken('Scout and 1 other are typing'), findsOneWidget);

      // The work ends: the reply shows its avatar again in the same frame.
      await frame(() => typing.setEntries([typingBy('scout', 3)]));
      expectJoined('reply1');
      await frame(() => typing.setEntries(const []));
      expectAvatarBack('reply1');

      // A second reply arriving under the joined row joins the group at once
      // and stays joined, with no name line of its own.
      await frame(() => typing.setEntries([typingBy('scout', 4)]));
      expectJoined('reply1');
      history.add(message('reply2', 'scout', 5));
      await frame(() => messages.setMessages([...history]));
      if (!inThread) {
        // The timeline still grows the reply out of the typing bubble.
        expect(
          tester
              .widget<AgentReplyHandoff>(
                find.byKey(const ValueKey('reply-handoff-reply2')),
              )
              .animate,
          isTrue,
        );
      }
      for (final settled in [false, true]) {
        if (settled) {
          await frame(() => typing.setEntries(const []));
          await tester.pumpAndSettle();
        }
        expect(nameLine('reply1'), findsOneWidget);
        expect(nameLine('reply2'), findsNothing);
        expect(avatarOf('reply1'), findsNothing);
        // One avatar for the group. Until the typing ends, a thread keeps it
        // on the joined row; the timeline hands the row over to the reply.
        final onTyping = !pair && typingRow.evaluate().isNotEmpty;
        expect(onTyping, inThread && !settled && !pair);
        expect(typingAvatar, onTyping ? findsOneWidget : findsNothing);
        expect(
          avatarOf('reply2'),
          pair || onTyping ? findsNothing : findsOneWidget,
        );
        expect(
          bubble('reply2').top - bubble('reply1').bottom,
          closeTo(1, 0.01),
        );
      }
      if (!inThread) {
        // Work tagged to the request keeps its pill: alone in a DM, with the
        // end row in a channel, and never in a flat Solo chat.
        await frame(
          () => typing.setEntries([typingBy('scout', 6, thread: request)]),
        );
        await tester.pumpAndSettle();
        expect(pill, kind == 'solo' ? findsNothing : findsOneWidget);
        if (kind == 'dm') {
          expectAvatarBack('reply2');
        } else {
          expectJoined('reply2');
        }
      }

      // Someone else posts: the row stays at the end, under their message,
      // as a separate block, and the reply above has its avatar back.
      await frame(() => typing.setEntries([typingBy('scout', 7)]));
      expectJoined('reply2');
      final other = pair ? 'self' : 'alice';
      history.add(message('other', other, 8));
      await frame(() => messages.setMessages([...history]));
      expectSeparate('other', 'Scout', avatar: true);
      expect(avatarOf('reply2'), pair ? findsNothing : findsOneWidget);
      expect(typingRow, findsOneWidget);
      expect(tester.takeException(), isNull);
      semantics.dispose();
    });
  }
}
