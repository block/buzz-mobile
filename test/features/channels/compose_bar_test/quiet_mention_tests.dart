part of '../compose_bar_test.dart';

/// `@.name` names someone without notifying them (buzz-app
/// `quiet-mentions.ts`): a dashed chip, a two-field `mention` tag, no `p`.
void quietMentionTests() {
  final mary = 'a' * 64;
  final ned = 'b' * 64;
  ChannelMember member(String pubkey, String name) => ChannelMember(
    pubkey: pubkey,
    displayName: name,
    role: 'member',
    joinedAt: DateTime(2025),
  );
  Finder rows(String name) => find.descendant(
    of: find.byKey(const ValueKey('mention-suggestions-popover')),
    matching: find.text(name),
  );
  // Each chip in the draft: its label, and whether it is dashed.
  List<(String, bool)> chips(WidgetTester tester) => [
    for (final pill in tester.widgetList<MessageMentionPill>(
      find.byType(MessageMentionPill),
    ))
      (pill.label, pill.quiet),
  ];
  String draftText(WidgetTester tester) =>
      tester.widget<TextField>(find.byType(TextField)).controller!.text;
  Future<void> type(WidgetTester tester, String text) async {
    await tester.enterText(find.byType(TextField), text);
    await tester.pumpAndSettle();
  }

  testWidgets('a quiet name is a dashed chip that is sent without a p tag', (
    tester,
  ) async {
    final signer = nostr.Keys.generate();
    String? sentContent;
    List<String>? sentRecipients;
    List<List<String>>? sentTags;
    await tester.pumpWidget(
      _buildComposeBar(
        uploadService: _testUploadService(signer.nsec),
        currentPubkey: signer.public,
        relayConfig: () => _SwitchableRelayConfigNotifier(
          RelayConfig(baseUrl: 'https://relay.example', nsec: signer.nsec),
        ),
        members: [
          member(signer.public, 'Viewer'),
          member(mary, 'Mary'),
          member(ned, 'Ned'),
        ],
        channels: [_makeCurrentChannel()],
        onSend: (content, recipients, {mediaTags = const []}) async {
          sentContent = content;
          sentRecipients = recipients;
          sentTags = mediaTags;
        },
      ),
    );
    await _expandComposer(tester);

    // The chooser leaves out the viewer, and every row says it won't notify.
    await type(tester, 'hi @.');
    expect(rows('Mary'), findsOneWidget);
    expect(rows('Viewer'), findsNothing);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('mention-suggestions-popover')),
        matching: find.textContaining("won't be notified"),
      ),
      findsNWidgets(2),
    );
    await type(tester, 'hi @.Ma');
    await tester.tap(rows('Mary'));
    await tester.pumpAndSettle();
    expect(draftText(tester), 'hi @Mary ');
    expect(chips(tester), [('Mary', true)]);
    expect(
      find.bySemanticsLabel(RegExp("Mention: Mary, won't be notified")),
      findsOneWidget,
    );

    // Ned is named both ways: the normal mention wins, so his quiet chip,
    // settled by Space after his exact name, draws as an ordinary one.
    await type(tester, 'hi @Mary and @Ne');
    await tester.tap(rows('Ned'));
    await tester.pumpAndSettle();
    await type(tester, 'hi @Mary and @Ned @.Ned');
    await type(tester, 'hi @Mary and @Ned @.Ned ');
    expect(draftText(tester), 'hi @Mary and @Ned @Ned ');
    expect(chips(tester), [('Mary', true), ('Ned', false), ('Ned', false)]);

    // An unpicked `@.name` stays text, dot and all. So does Mary's typed but
    // unpicked name: it is text on desktop, and her chip says she won't be
    // notified.
    await type(tester, 'hi @Mary and @Ned @Ned @.nobody @Mary');
    expect(chips(tester), [('Mary', true), ('Ned', false), ('Ned', false)]);

    // The saved draft keeps quiet names apart and spells them as picked, so
    // an older build shows `@.Mary` as text that notifies nobody. Her typed
    // name, text here, is saved the same way.
    final saved =
        (jsonDecode(
                  _testPrefs.getString(
                    'compose_drafts_v1:https://relay.example:${signer.public}',
                  )!,
                )
                as List)
            .single;
    expect(saved['text'], 'hi @.Mary and @Ned @.Ned @.nobody @.Mary');
    expect(saved['mentions'], [
      {'start': 14, 'end': 18, 'pubkey': ned},
    ]);
    expect(saved['quiet_mentions'], [
      {'start': 3, 'end': 9, 'pubkey': mary, 'quiet': true},
      {'start': 19, 'end': 24, 'pubkey': ned, 'quiet': true},
    ]);

    await tester.tap(find.byIcon(BuzzIcons.arrowUp));
    await tester.pumpAndSettle();
    expect(sentContent, 'hi @Mary and @Ned @Ned @.nobody @Mary');
    expect(sentRecipients, [ned]);
    expect(sentTags, [
      ['mention', mary],
    ]);
  });

  for (final where in ['dm', 'solo']) {
    testWidgets('$where: whoever the send notifies anyway is never quiet', (
      tester,
    ) async {
      final signer = nostr.Keys.generate();
      final partner = 'c' * 64;
      final prefsKey =
          'compose_drafts_v1:https://relay.example:${signer.public}';
      // A draft from before the partner or agent could be refused.
      await _testPrefs.setString(
        prefsKey,
        jsonEncode([
          {
            'key': 'channel-1',
            'channel_id': 'channel-1',
            'text': '@.Pat ',
            'mentions': <Object>[],
            'quiet_mentions': [
              {'start': 0, 'end': 5, 'pubkey': partner},
            ],
            'updated_at': 1,
          },
        ]),
      );
      var sent = false;
      await tester.pumpWidget(
        _buildComposeBar(
          uploadService: _testUploadService(signer.nsec),
          currentPubkey: signer.public,
          relayConfig: () => _SwitchableRelayConfigNotifier(
            RelayConfig(baseUrl: 'https://relay.example', nsec: signer.nsec),
          ),
          members: [
            member(signer.public, 'Viewer'),
            member(partner, 'Pat'),
            if (where == 'solo') member(mary, 'Mary'),
          ],
          channels: [
            _makeCurrentChannel(
              channelType: where == 'dm' ? 'dm' : 'stream',
              participantPubkeys: [signer.public, partner],
            ),
          ],
          soloAgent: where == 'solo' ? partner : null,
          onSend: (_, _, {mediaTags = const []}) async => sent = true,
        ),
      );
      await tester.tap(_collapsedInput);
      await tester.pumpAndSettle();
      expect(chips(tester), [('Pat', true)]);

      await tester.tap(find.byIcon(BuzzIcons.arrowUp));
      await tester.pumpAndSettle();
      expect(sent, isFalse);
      expect(
        find.text(
          where == 'dm'
              ? "Pat already gets every message in this DM, so you can't name them without notifying them."
              : "Pat is already the agent you're sending to, so you can't name them without notifying them. Choose another agent in the chat header first.",
        ),
        findsOneWidget,
      );
      expect(draftText(tester), '@Pat ');

      // Nor does the chooser offer them, by a pick or by their exact name.
      await type(tester, '@.');
      expect(rows('Pat'), findsNothing);
      await type(tester, '@.Pat');
      await type(tester, '@.Pat ');
      expect(chips(tester), isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 5));
    });
  }

  testWidgets('solo: switching agents moves who the chooser leaves out', (
    tester,
  ) async {
    final signer = nostr.Keys.generate();
    final pat = 'c' * 64;
    Widget build(String agent) => _buildComposeBar(
      uploadService: _testUploadService(signer.nsec),
      currentPubkey: signer.public,
      relayConfig: () => _SwitchableRelayConfigNotifier(
        RelayConfig(baseUrl: 'https://relay.example', nsec: signer.nsec),
      ),
      members: [
        member(signer.public, 'Viewer'),
        member(pat, 'Pat'),
        member(mary, 'Mary'),
      ],
      channels: [_makeCurrentChannel()],
      soloAgent: agent,
      onSend: (_, _, {mediaTags = const []}) async {},
    );
    await tester.pumpWidget(build(pat));
    await _expandComposer(tester);
    await tester.pumpWidget(build(mary));
    await tester.pumpAndSettle();

    // Pat is no longer the agent, so their exact name picks them quietly.
    await type(tester, '@.Pat');
    expect(rows('Pat'), findsOneWidget);
    expect(rows('Mary'), findsNothing);
    await type(tester, '@.Pat ');
    expect(chips(tester), [('Pat', true)]);

    await type(tester, '@.Mary');
    await type(tester, '@.Mary ');
    expect(chips(tester), isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 5));
  });

  // Restores one saved draft for channel-1, as reopening the composer does.
  /// Saves a draft the way the composer does, from editor offsets.
  Future<void> saveDraft(
    String viewer,
    String text, {
    List<Map<String, Object>> mentions = const [],
    required List<Map<String, Object>> quiet,
  }) => _testPrefs.setString(
    'compose_drafts_v1:https://relay.example:$viewer',
    jsonEncode([
      ComposeDraft(
        key: 'channel-1',
        channelId: 'channel-1',
        threadHeadId: null,
        text: text,
        updatedAt: 1,
        mentions: [
          for (final raw in mentions) ComposeDraftMention.fromJson(raw, text)!,
          for (final raw in quiet)
            ComposeDraftMention.fromJson(raw, text, quiet: true)!,
        ],
      ).toJson(),
    ]),
  );

  testWidgets('solo: a message for another agent may name the agent quietly', (
    tester,
  ) async {
    final signer = nostr.Keys.generate();
    final pat = 'c' * 64;
    List<String>? sentRecipients;
    List<List<String>>? sentTags;
    await tester.pumpWidget(
      _buildComposeBar(
        uploadService: _testUploadService(signer.nsec),
        currentPubkey: signer.public,
        relayConfig: () => _SwitchableRelayConfigNotifier(
          RelayConfig(baseUrl: 'https://relay.example', nsec: signer.nsec),
        ),
        members: [
          member(signer.public, 'Viewer'),
          member(pat, 'Pat'),
          member(mary, 'Mary'),
        ],
        channels: [_makeCurrentChannel()],
        soloAgent: pat,
        onSend: (_, recipients, {mediaTags = const []}) async {
          sentRecipients = recipients;
          sentTags = mediaTags;
        },
      ),
    );
    await _expandComposer(tester);
    await type(tester, '@.Pa');
    expect(rows('Pat'), findsNothing);

    // Tagging Mary sends the message to her, not to Pat, as on desktop.
    await type(tester, '@Ma');
    await tester.tap(rows('Mary'));
    await tester.pumpAndSettle();
    await type(tester, '@Mary cc @.Pa');
    await tester.tap(rows('Pat'));
    await tester.pumpAndSettle();
    expect(chips(tester), [('Mary', false), ('Pat', true)]);

    await tester.tap(find.byIcon(BuzzIcons.arrowUp));
    await tester.pumpAndSettle();
    expect(sentRecipients, [mary]);
    expect(sentTags, [
      ['mention', pat],
    ]);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('solo: the agent is refused when its tags all become references', (
    tester,
  ) async {
    final signer = nostr.Keys.generate();
    final pat = 'c' * 64;
    final dana = 'd' * 64;
    // Dana is outside the chat, so "Do nothing" sends her as a reference
    // and the message goes to Pat after all.
    await saveDraft(
      signer.public,
      '@Dana cc @Pat',
      mentions: [
        {'start': 0, 'end': 5, 'pubkey': dana},
      ],
      quiet: [
        {'start': 9, 'end': 13, 'pubkey': pat},
      ],
    );
    var sent = false;
    await tester.pumpWidget(
      _buildComposeBar(
        uploadService: _testUploadService(signer.nsec),
        currentPubkey: signer.public,
        relayConfig: () => _SwitchableRelayConfigNotifier(
          RelayConfig(baseUrl: 'https://relay.example', nsec: signer.nsec),
        ),
        members: [member(signer.public, 'Viewer'), member(pat, 'Pat')],
        channels: [_makeCurrentChannel()],
        soloAgent: pat,
        onSend: (_, _, {mediaTags = const []}) async => sent = true,
      ),
    );
    ProviderScope.containerOf(tester.element(find.byType(ComposeBar)))
        .read(userCacheProvider.notifier)
        .put(UserProfile(pubkey: dana, displayName: 'Dana'));
    await tester.tap(_collapsedInput);
    await tester.pumpAndSettle();
    expect(chips(tester), [('Dana', false), ('Pat', true)]);

    await tester.tap(find.byIcon(BuzzIcons.arrowUp));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Do nothing'));
    await tester.pumpAndSettle();
    expect(sent, isFalse);
    expect(
      find.text(
        "Pat is already the agent you're sending to, so you can't name them without notifying them. Choose another agent in the chat header first.",
      ),
      findsOneWidget,
    );
    expect(chips(tester), [('Dana', false), ('Pat', true)]);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('solo: an invite that adds no one keeps the quiet agent quiet', (
    tester,
  ) async {
    final signer = nostr.Keys.generate();
    final pat = 'c' * 64;
    final helper = 'b' * 64;
    final answers = [
      (ok: false, message: 'restricted: not allowed'),
      (ok: true, message: 'pending: stored for the authority'),
      (ok: true, message: ''),
    ];
    final sent = <(List<String>, List<List<String>>)>[];
    await tester.pumpWidget(
      _buildComposeBar(
        uploadService: _testUploadService(signer.nsec),
        currentPubkey: signer.public,
        relayConfig: () => _SwitchableRelayConfigNotifier(
          RelayConfig(baseUrl: 'https://relay.example', nsec: signer.nsec),
        ),
        relayAgents: [_testAgent(helper)],
        members: [member(signer.public, 'Viewer'), member(pat, 'Pat')],
        channels: [_makeCurrentChannel(), _makeSharedMemberChannel()],
        soloAgent: pat,
        onSend: (_, recipients, {mediaTags = const []}) async =>
            sent.add((recipients, mediaTags)),
      ),
    );
    final session = ProviderScope.containerOf(
      tester.element(find.byType(ComposeBar)),
    ).read(relaySessionProvider.notifier);
    final events = <Map<String, dynamic>>[];
    session.debugAttachSocketForTest(
      _RecordingRelaySocket(
        events,
        session.debugHandleSocketMessageForTest,
        answer: (event) => event['kind'] == 9000
            ? answers.removeAt(0)
            : (ok: true, message: ''),
      ),
    );
    await _expandComposer(tester);
    await type(tester, '@hel');
    await tester.tap(find.text('Helper Bot'));
    await tester.pumpAndSettle();
    await type(tester, '@Helper Bot cc @.Pa');
    await tester.tap(rows('Pat'));
    await tester.pumpAndSettle();
    expect(chips(tester), [('Helper Bot', false), ('Pat', true)]);

    // A refused invite, then one only requested, leave the message for Pat.
    for (final _ in [1, 2]) {
      await tester.tap(find.byIcon(BuzzIcons.arrowUp));
      await _inviteOutside(tester);
      await tester.pumpAndSettle();
      expect(sent, isEmpty);
      // The invite's own outcome shows first, then why nothing was sent.
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      expect(
        find.text(
          "Not sent: Pat is already the agent you're sending to, so you can't name them without notifying them. Choose another agent in the chat header first.",
        ),
        findsOneWidget,
      );
      expect(chips(tester), [('Helper Bot', false), ('Pat', true)]);
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
    }

    await tester.tap(find.byIcon(BuzzIcons.arrowUp));
    await _inviteOutside(tester);
    await tester.pumpAndSettle();
    expect(sent.single.$1, [helper]);
    expect(sent.single.$2, [
      ['mention', pat],
    ]);
    expect(events.where((event) => event['kind'] == 9000), hasLength(3));
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets("a new Solo chat's first message never names its agent quietly", (
    tester,
  ) async {
    final signer = nostr.Keys.generate();
    final pat = 'c' * 64;
    // Pat was picked quietly under another agent, then chosen in the header.
    // The first message goes to Pat whatever it tags, so the owner's own
    // typed name doesn't take it from Pat.
    await saveDraft(
      signer.public,
      '@Viewer cc @Pat',
      quiet: [
        {'start': 11, 'end': 15, 'pubkey': pat},
      ],
    );
    var sent = false;
    final members = [
      member(signer.public, 'Viewer'),
      member(pat, 'Pat'),
      member(mary, 'Mary'),
    ];
    await tester.pumpWidget(
      _buildComposeBar(
        uploadService: _testUploadService(signer.nsec),
        currentPubkey: signer.public,
        relayConfig: () => _SwitchableRelayConfigNotifier(
          RelayConfig(baseUrl: 'https://relay.example', nsec: signer.nsec),
        ),
        members: members,
        draftMembers: members,
        channels: [_makeCurrentChannel()],
        soloAgent: pat,
        onSend: (_, _, {mediaTags = const []}) async => sent = true,
      ),
    );
    await tester.tap(_collapsedInput);
    await tester.pumpAndSettle();
    expect(chips(tester), [('Pat', true)]);

    await tester.tap(find.byIcon(BuzzIcons.arrowUp));
    await tester.pumpAndSettle();
    expect(sent, isFalse);
    expect(
      find.text(
        "Pat is already the agent you're sending to, so you can't name them without notifying them. Choose another agent in the chat header first.",
      ),
      findsOneWidget,
    );

    // Nor is Pat offered quietly once a chip notifies someone else.
    await type(tester, '@Ma');
    await tester.tap(rows('Mary'));
    await tester.pumpAndSettle();
    await type(tester, '@Mary cc @.Pa');
    expect(chips(tester), [('Mary', false)]);
    expect(rows('Pat'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('a broken quiet chip leaves a name that never notifies', (
    tester,
  ) async {
    final signer = nostr.Keys.generate();
    final prefsKey = 'compose_drafts_v1:https://relay.example:${signer.public}';
    final sent = <(String, List<String>, List<List<String>>)>[];
    var fail = false;
    Widget build() => _buildComposeBar(
      uploadService: _testUploadService(signer.nsec),
      currentPubkey: signer.public,
      relayConfig: () => _SwitchableRelayConfigNotifier(
        RelayConfig(baseUrl: 'https://relay.example', nsec: signer.nsec),
      ),
      members: [
        member(signer.public, 'Viewer'),
        member(mary, 'Mary'),
        member(ned, 'Ned'),
      ],
      channels: [_makeCurrentChannel()],
      onSend: (content, recipients, {mediaTags = const []}) async {
        if (fail) {
          // The composer clears once the message shows, then puts it back.
          ComposerSendOrigin.didInsertLocalMessage();
          throw Exception('relay rejected');
        }
        sent.add((content, recipients, mediaTags));
      },
    );
    Future<void> send() async {
      await tester.tap(find.byIcon(BuzzIcons.arrowUp));
      await tester.pumpAndSettle();
    }

    await tester.pumpWidget(build());
    await _expandComposer(tester);
    await type(tester, 'hi @.Ma');
    await tester.tap(rows('Mary'));
    await tester.pumpAndSettle();
    // A letter typed against the chip and deleted again leaves `@Mary`.
    await type(tester, 'hi @Maryx ');
    await type(tester, 'hi @Mary ');
    expect(chips(tester), isEmpty);
    // Cut and pasted back further on, beside a name that does notify.
    await type(tester, 'hi ');
    await type(tester, 'hi @Ned and @Mary');
    // Saved as her chip was, so a build that ignores who the draft named
    // quietly reads text, not a name to notify.
    final saved = (jsonDecode(_testPrefs.getString(prefsKey)!) as List).single;
    expect(saved['text'], 'hi @Ned and @.Mary');
    expect(saved['quiet_keys'], [
      {'key': mary, 'name': 'Mary'},
    ]);
    expect(saved.containsKey('quiet_mentions'), isFalse);

    // The draft keeps her quiet after a restart too.
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(build());
    await tester.tap(_collapsedInput);
    await tester.pumpAndSettle();
    expect(draftText(tester), 'hi @Ned and @Mary');
    // So does the draft a failed send puts back.
    fail = true;
    await send();
    expect(draftText(tester), 'hi @Ned and @Mary');
    fail = false;
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    await send();
    expect(sent.single.$2, [ned]);
    expect(sent.single.$3, isEmpty);

    // Cut, her chip goes to the clipboard as it was picked, and the emptied
    // draft forgets her: her typed name notifies her again.
    String? clipboard;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
          if (call.method == 'Clipboard.setData') {
            clipboard = (call.arguments as Map)['text'] as String;
          }
          return switch (call.method) {
            'Clipboard.getData' => {'text': clipboard},
            'Clipboard.hasStrings' => {'value': clipboard != null},
            _ => null,
          };
        });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null),
    );
    TextEditingController field() =>
        tester.widget<TextField>(find.byType(TextField)).controller!;
    Future<void> menu(String item, {required bool selectAll}) async {
      if (selectAll) {
        field().selection = TextSelection(
          baseOffset: 0,
          extentOffset: field().text.length,
        );
      }
      await tester.pump();
      tester.state<EditableTextState>(find.byType(EditableText)).showToolbar();
      await tester.pumpAndSettle();
      await tester.tap(find.text(item));
      await tester.pumpAndSettle();
    }

    await type(tester, 'hi @.Ma');
    await tester.tap(rows('Mary'));
    await tester.pumpAndSettle();
    await menu('Cut', selectAll: true);
    expect(clipboard, 'hi @.Mary ');
    expect(draftText(tester), isEmpty);
    await type(tester, 'hi @Mary');
    await send();
    expect(sent.last.$2, [mary]);
    // Pasted into another draft, it still names her without notifying her.
    await menu('Paste', selectAll: false);
    expect(draftText(tester), 'hi @.Mary ');
    await send();
    expect(sent.last.$2, isEmpty);
    // The keyboard's copy spells her quiet chip the same way.
    await type(tester, 'cc @.Ma');
    await tester.tap(rows('Mary'));
    await tester.pumpAndSettle();
    field().selection = const TextSelection(baseOffset: 3, extentOffset: 8);
    await tester.pump();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    expect(clipboard, '@.Mary');
    expect(draftText(tester), 'cc @Mary ');

    // Cleared and then undone, her chip comes back still quiet: broken, it
    // leaves a name that notifies nobody.
    await tester.pump(const Duration(seconds: 1));
    await type(tester, '');
    await tester.pump(const Duration(seconds: 1));
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump(const Duration(seconds: 1));
    expect(draftText(tester), 'cc @Mary ');
    expect(chips(tester), [('Mary', true)]);
    await type(tester, 'cc @Maryx ');
    await type(tester, 'cc @Mary ');
    expect(chips(tester), isEmpty);
    // Copied, her typed name is spelled quiet like her chip was, so pasted
    // into another draft it can't notify her.
    await menu('Copy', selectAll: true);
    expect(clipboard, 'cc @.Mary ');
    await send();
    expect(sent.last.$2, isEmpty);

    // Picked again as usual, the draft forgets she was named quietly.
    await type(tester, 'cc @.Ma');
    await tester.tap(rows('Mary'));
    await tester.pumpAndSettle();
    await type(tester, 'cc @Maryx ');
    await type(tester, 'cc @Mary and @Ma');
    await tester.tap(rows('Mary'));
    await tester.pumpAndSettle();
    await type(tester, 'cc @Mary and @Maryx ');
    await type(tester, 'cc @Mary and @Mary ');
    expect(chips(tester), isEmpty);
    await send();
    expect(sent.last.$2, [mary]);

    // A new draft starts afresh: her typed name notifies her again.
    await type(tester, 'hi @Mary');
    await send();
    expect(sent.last.$2, [mary]);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('a queued edit keeps who its draft named quietly', (
    tester,
  ) async {
    final signer = nostr.Keys.generate();
    final pat = 'c' * 64;
    List<QuietKey>? queuedQuiet;
    List<String>? sentRecipients;
    QueuedEditBindings? recorded;
    Widget build({String? editText}) => _buildComposeBar(
      uploadService: _testUploadService(signer.nsec),
      currentPubkey: signer.public,
      relayConfig: () => _SwitchableRelayConfigNotifier(
        RelayConfig(baseUrl: 'https://relay.example', nsec: signer.nsec),
      ),
      members: [
        member(signer.public, 'Viewer'),
        member(pat, 'Pat'),
        member(mary, 'Mary'),
      ],
      channels: [_makeCurrentChannel()],
      soloAgent: pat,
      queuedEditText: editText,
      queuedBindings: (bindings: const [], quietKeys: queuedQuiet ?? const []),
      onQueuedBindingsChanged: (edit) => recorded = edit,
      onSend: (_, recipients, {mediaTags = const []}) async {
        // What Solo saves with a queued follow-up.
        queuedQuiet ??= ComposerSendOrigin.draft?.quietKeys;
        sentRecipients = recipients;
      },
    );
    await tester.pumpWidget(build());
    await _expandComposer(tester);
    await type(tester, 'hi @.Ma');
    await tester.tap(rows('Mary'));
    await tester.pumpAndSettle();
    await type(tester, 'hi @Maryx ');
    await type(tester, 'hi @Mary ');
    await tester.tap(find.byIcon(BuzzIcons.arrowUp));
    await tester.pumpAndSettle();
    expect(queuedQuiet, [(key: mary, name: 'Mary')]);

    // Editing the queued follow-up still leaves her typed name as text, and
    // the edit saves who it names quietly as it changes.
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(build(editText: 'hi @Mary '));
    await tester.pumpAndSettle();
    await type(tester, 'hi @Mary again');
    expect(recorded?.quietKeys, [(key: mary, name: 'Mary')]);
    await tester.tap(find.byIcon(BuzzIcons.arrowUp));
    await tester.pumpAndSettle();
    expect(sentRecipients, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets("a new Solo chat's plain send reads no channel roster", (
    tester,
  ) async {
    final signer = nostr.Keys.generate();
    var rosterReads = 0;
    var sent = false;
    await tester.pumpWidget(
      _buildComposeBar(
        uploadService: _testUploadService(signer.nsec),
        currentPubkey: signer.public,
        relayConfig: () => _SwitchableRelayConfigNotifier(
          RelayConfig(baseUrl: 'https://relay.example', nsec: signer.nsec),
        ),
        // A new Solo chat has only its local draft key, no channel yet.
        draftMembers: [member(signer.public, 'Viewer'), member(mary, 'Mary')],
        loadMembers: () async {
          rosterReads++;
          return const [];
        },
        soloAgent: mary,
        onSend: (_, _, {mediaTags = const []}) async => sent = true,
      ),
    );
    await _expandComposer(tester);
    await type(tester, 'hi');
    await tester.tap(find.byIcon(BuzzIcons.arrowUp));
    await tester.pumpAndSettle();
    expect(sent, isTrue);
    expect(rosterReads, 0);
  });

  testWidgets('a longer quiet name never hides a typed name that notifies', (
    tester,
  ) async {
    final signer = nostr.Keys.generate();
    final ann = 'd' * 64;
    final annMarie = 'e' * 64;
    // A pasted `@Ann Marie can review` for Ann, the only member it can be,
    // and a quiet pick of Ann Marie, who is not in the channel.
    await saveDraft(
      signer.public,
      '@Ann Marie can review, cc @Ann Marie',
      quiet: [
        {'start': 26, 'end': 36, 'pubkey': annMarie},
      ],
    );
    String? sentContent;
    List<String>? sentRecipients;
    List<List<String>>? sentTags;
    await tester.pumpWidget(
      _buildComposeBar(
        uploadService: _testUploadService(signer.nsec),
        currentPubkey: signer.public,
        relayConfig: () => _SwitchableRelayConfigNotifier(
          RelayConfig(baseUrl: 'https://relay.example', nsec: signer.nsec),
        ),
        members: [member(signer.public, 'Viewer'), member(ann, 'Ann')],
        channels: [_makeCurrentChannel()],
        onSend: (content, recipients, {mediaTags = const []}) async {
          sentContent = content;
          sentRecipients = recipients;
          sentTags = mediaTags;
        },
      ),
    );
    await tester.tap(_collapsedInput);
    await tester.pumpAndSettle();
    expect(chips(tester), [('Ann Marie', true)]);

    await tester.tap(find.byIcon(BuzzIcons.arrowUp));
    await tester.pumpAndSettle();
    expect(sentRecipients, [ann]);
    // Qualified, or the bubble's longest-name match draws Ann Marie there.
    expect(sentContent, '@Ann ($ann) Marie can review, cc @Ann Marie');
    expect(sentTags, [
      ['mention', annMarie],
    ]);
  });

  testWidgets('a typed name and a quiet namesake are both qualified', (
    tester,
  ) async {
    final signer = nostr.Keys.generate();
    final other = 'f' * 64;
    // A typed `@Mary` for the member, and a quiet chip for another Mary
    // outside the channel.
    await saveDraft(
      signer.public,
      'hi @Mary, cc @Mary',
      quiet: [
        {'start': 13, 'end': 18, 'pubkey': other},
      ],
    );
    String? sentContent;
    List<String>? sentRecipients;
    await tester.pumpWidget(
      _buildComposeBar(
        uploadService: _testUploadService(signer.nsec),
        currentPubkey: signer.public,
        relayConfig: () => _SwitchableRelayConfigNotifier(
          RelayConfig(baseUrl: 'https://relay.example', nsec: signer.nsec),
        ),
        members: [member(signer.public, 'Viewer'), member(mary, 'Mary')],
        channels: [_makeCurrentChannel()],
        onSend: (content, recipients, {mediaTags = const []}) async {
          sentContent = content;
          sentRecipients = recipients;
        },
      ),
    );
    await tester.tap(_collapsedInput);
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(BuzzIcons.arrowUp));
    await tester.pumpAndSettle();
    expect(sentRecipients, [mary]);
    expect(sentContent, 'hi @Mary ($mary), cc @Mary ($other)');
  });

  testWidgets('a new Solo chat finds directory people for a quiet name', (
    tester,
  ) async {
    final signer = nostr.Keys.generate();
    final dana = UserProfile(pubkey: 'f' * 64, displayName: 'Dana');
    await tester.pumpWidget(
      _buildComposeBar(
        uploadService: _testUploadService(signer.nsec),
        currentPubkey: signer.public,
        relayConfig: () => _SwitchableRelayConfigNotifier(
          RelayConfig(baseUrl: 'https://relay.example', nsec: signer.nsec),
        ),
        draftMembers: [member(signer.public, 'Viewer'), member(mary, 'Mary')],
        searchPeople: (query) async => query == 'Da' ? [dana] : const [],
        soloAgent: mary,
        onSend: (_, _, {mediaTags = const []}) async {},
      ),
    );
    await _expandComposer(tester);
    // As on desktop, anyone may be named quietly; a recipient may not.
    await tester.enterText(find.byType(TextField), '@Da');
    await tester.pump(mentionSearchDebounce * 2);
    await tester.pumpAndSettle();
    expect(rows('Dana'), findsNothing);
    await type(tester, '');
    await tester.enterText(find.byType(TextField), '@.Da');
    await tester.pump(mentionSearchDebounce * 2);
    await tester.pumpAndSettle();
    expect(rows('Dana'), findsOneWidget);
  });

  testWidgets('a quiet pick past the limit is refused whole', (tester) async {
    final signer = nostr.Keys.generate();
    String key(int i) => '9${i.toRadixString(16).padLeft(63, '0')}';
    final names = [for (var i = 0; i < maxQuietMentions; i++) 'P$i'];
    // Beside an outside agent, whom "Do nothing" would make a 33rd reference.
    final text =
        '@Helper Bot ${[for (final name in names) '@$name'].join(' ')} ';
    final quiet = <Map<String, Object>>[];
    var start = '@Helper Bot '.length;
    for (final (i, name) in names.indexed) {
      final end = start + name.length + 1;
      quiet.add({'start': start, 'end': end, 'pubkey': key(i)});
      start = end + 1;
    }
    await saveDraft(
      signer.public,
      text,
      mentions: [
        {'start': 0, 'end': 11, 'pubkey': 'b' * 64},
      ],
      quiet: quiet,
    );
    var sent = false;
    await tester.pumpWidget(
      _buildComposeBar(
        uploadService: _testUploadService(signer.nsec),
        currentPubkey: signer.public,
        relayConfig: () => _SwitchableRelayConfigNotifier(
          RelayConfig(baseUrl: 'https://relay.example', nsec: signer.nsec),
        ),
        members: [member(signer.public, 'Viewer'), member(mary, 'Mary')],
        relayAgents: [_testAgent('b' * 64)],
        channels: [_makeCurrentChannel(), _makeSharedMemberChannel()],
        onSend: (_, _, {mediaTags = const []}) async => sent = true,
      ),
    );
    await tester.tap(_collapsedInput);
    await tester.pumpAndSettle();
    expect(chips(tester), hasLength(maxQuietMentions + 1));
    await type(tester, '$text@.Ma');
    await tester.tap(rows('Mary'));
    await tester.pumpAndSettle();
    expect(find.text(quietMentionLimit), findsOneWidget);
    expect(chips(tester), hasLength(maxQuietMentions + 1));
    expect(draftText(tester), '$text@.Ma');
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();

    await tester.tap(find.byIcon(BuzzIcons.arrowUp));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Do nothing'));
    await tester.pumpAndSettle();
    expect(sent, isFalse);
    expect(find.text(quietMentionLimit), findsOneWidget);
    expect(chips(tester), hasLength(maxQuietMentions + 1));
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 5));
  });

  /// Chips for each of [keys] in turn, one per `@[name]` of [text] from
  /// [from].
  List<Map<String, Object>> chipsFor(
    String text,
    String name,
    List<String> keys, {
    int from = 0,
  }) => [
    for (
      var at = text.indexOf('@$name', from), i = 0;
      at >= 0 && i < keys.length;
      at = text.indexOf('@$name', at + 1), i++
    )
      {'start': at, 'end': at + name.length + 1, 'pubkey': keys[i]},
  ];

  testWidgets('names that add too many qualifiers are refused, keeping them', (
    tester,
  ) async {
    final ann = 'd' * 64;
    final annMarie = 'e' * 64;
    final mary = 'f' * 64;
    final outsideMary = '9' * 64;
    final samA = '7' * 64;
    final samB = '8' * 64;
    const over = maxAddedQualifications + 1;
    // Each typed `@Ann Marie` is Ann, and needs her key beside a quiet pick
    // of Ann Marie, who is not in the channel.
    final pasted = '@Ann Marie ${List.filled(over, '@Ann Marie').join(' ')}';
    // Each quiet pick of an outside Mary needs her key beside one typed
    // `@Mary` for the member Mary.
    final picked = '${List.filled(over, '@Mary').join(' ')} cc @Mary';
    // Chips alone qualify with no limit, as on desktop: ordinary namesakes,
    // and quiet picks of an outside Mary beside a picked member Mary.
    final ordinary = List.filled(over + 1, '@Sam').join(' ');
    final chips = '${List.filled(over, '@Mary').join(' ')} cc @Mary';
    for (final (text, mentions, quiet, refused) in [
      (
        pasted,
        const <Map<String, Object>>[],
        [
          {'start': 0, 'end': 10, 'pubkey': annMarie},
        ],
        true,
      ),
      (
        picked,
        const <Map<String, Object>>[],
        chipsFor(picked, 'Mary', List.filled(over, outsideMary)),
        true,
      ),
      (
        ordinary,
        chipsFor(ordinary, 'Sam', [
          for (var i = 0; i <= over; i++) i.isEven ? samA : samB,
        ]),
        const <Map<String, Object>>[],
        false,
      ),
      (
        chips,
        [
          {'start': chips.length - 5, 'end': chips.length, 'pubkey': mary},
        ],
        chipsFor(chips, 'Mary', List.filled(over, outsideMary)),
        false,
      ),
    ]) {
      final signer = nostr.Keys.generate();
      await saveDraft(signer.public, text, mentions: mentions, quiet: quiet);
      var sent = false;
      await tester.pumpWidget(
        _buildComposeBar(
          uploadService: _testUploadService(signer.nsec),
          currentPubkey: signer.public,
          relayConfig: () => _SwitchableRelayConfigNotifier(
            RelayConfig(baseUrl: 'https://relay.example', nsec: signer.nsec),
          ),
          members: [
            member(signer.public, 'Viewer'),
            member(ann, 'Ann'),
            member(mary, 'Mary'),
            member(samA, 'Sam'),
            member(samB, 'Sam'),
          ],
          channels: [_makeCurrentChannel()],
          onSend: (_, _, {mediaTags = const []}) async => sent = true,
        ),
      );
      await tester.tap(_collapsedInput);
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(BuzzIcons.arrowUp));
      await tester.pumpAndSettle();
      expect(sent, !refused, reason: text);
      expect(
        find.text(
          'Too many names in this message could read as someone else. Split '
          'it into shorter messages.',
        ),
        refused ? findsOneWidget : findsNothing,
      );
      if (refused) expect(draftText(tester), text);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 5));
    }
  });

  testWidgets("a name inside a quiet chip's label notifies nobody", (
    tester,
  ) async {
    final signer = nostr.Keys.generate();
    final bob = 'd' * 64;
    final sam = 'e' * 64;
    // A quiet pick of someone named `Sam @Bob`, beside the member Bob.
    await saveDraft(
      signer.public,
      'hi @Sam @Bob',
      quiet: [
        {'start': 3, 'end': 12, 'pubkey': sam},
      ],
    );
    List<String>? sentRecipients;
    List<List<String>>? sentTags;
    await tester.pumpWidget(
      _buildComposeBar(
        uploadService: _testUploadService(signer.nsec),
        currentPubkey: signer.public,
        relayConfig: () => _SwitchableRelayConfigNotifier(
          RelayConfig(baseUrl: 'https://relay.example', nsec: signer.nsec),
        ),
        members: [member(signer.public, 'Viewer'), member(bob, 'Bob')],
        channels: [_makeCurrentChannel()],
        onSend: (content, recipients, {mediaTags = const []}) async {
          sentRecipients = recipients;
          sentTags = mediaTags;
        },
      ),
    );
    String? clipboard;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
          if (call.method == 'Clipboard.setData') {
            clipboard = (call.arguments as Map)['text'] as String;
          }
          return switch (call.method) {
            'Clipboard.getData' => {'text': clipboard},
            'Clipboard.hasStrings' => {'value': clipboard != null},
            _ => null,
          };
        });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null),
    );
    Future<void> shortcut(LogicalKeyboardKey key) async {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(key);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
    }

    await tester.tap(_collapsedInput);
    await tester.pumpAndSettle();
    // Copied, every name in her label is spelled quiet.
    tester.widget<TextField>(find.byType(TextField)).controller!.selection =
        const TextSelection(baseOffset: 0, extentOffset: 12);
    await tester.pump();
    await shortcut(LogicalKeyboardKey.keyC);
    expect(clipboard, 'hi @.Sam @.Bob');
    await tester.tap(find.byIcon(BuzzIcons.arrowUp));
    await tester.pumpAndSettle();
    expect(sentRecipients, isEmpty);
    expect(sentTags, [
      ['mention', sam],
    ]);
    // So pasting it back notifies neither of them.
    await shortcut(LogicalKeyboardKey.keyV);
    expect(draftText(tester), 'hi @.Sam @.Bob');
    sentRecipients = null;
    await tester.tap(find.byIcon(BuzzIcons.arrowUp));
    await tester.pumpAndSettle();
    expect(sentRecipients, isEmpty);
  });

  testWidgets('quiet chips read the notified keys once per binding change', (
    tester,
  ) async {
    final signer = nostr.Keys.generate();
    // Repeated picks of one person are not bounded by the 32 distinct names.
    await saveDraft(
      signer.public,
      '@Mary @Mary @Mary @Ned',
      mentions: [
        {'start': 18, 'end': 22, 'pubkey': ned},
      ],
      quiet: [
        for (final start in [0, 6, 12])
          {'start': start, 'end': start + 5, 'pubkey': mary},
      ],
    );
    final before = notifiedKeyScans;
    await tester.pumpWidget(
      _buildComposeBar(
        uploadService: _testUploadService(signer.nsec),
        currentPubkey: signer.public,
        relayConfig: () => _SwitchableRelayConfigNotifier(
          RelayConfig(baseUrl: 'https://relay.example', nsec: signer.nsec),
        ),
        members: [
          member(signer.public, 'Viewer'),
          member(mary, 'Mary'),
          member(ned, 'Ned'),
        ],
        channels: [_makeCurrentChannel()],
        onSend: (_, _, {mediaTags = const []}) async {},
      ),
    );
    await tester.tap(_collapsedInput);
    await tester.pumpAndSettle();
    expect(chips(tester), [
      ('Mary', true),
      ('Mary', true),
      ('Mary', true),
      ('Ned', false),
    ]);
    expect(notifiedKeyScans - before, 1);
  });
}
