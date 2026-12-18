part of 'forum_widgets_test.dart';

/// What the channel has recorded of its edits and of the deletions
/// delivered to it.
ChannelEditEvidence _editEvidence(WidgetTester tester) =>
    ProviderScope.containerOf(
      tester.element(find.byType(ForumPostsView)),
    ).read(channelMessagesProvider(_channelId).notifier).editEvidence;

/// Lowers the bound of each of the channel's two records to [limit] for
/// one test, so a few events reach it.
void _limitEditRecords(int limit) {
  debugChannelEditEvidenceLimit = limit;
  addTearDown(() => debugChannelEditEvidenceLimit = channelEditEvidenceLimit);
}

/// The events the channel publishes now.
List<NostrEvent> _channelEvents(WidgetTester tester) =>
    ProviderScope.containerOf(
      tester.element(find.byType(ForumPostsView)),
    ).read(channelMessagesProvider(_channelId)).value!;

/// The ids of the events the channel publishes now.
Set<String> _channelEventIds(WidgetTester tester) => {
  for (final event in _channelEvents(tester)) event.id,
};

/// Reaction [n] to event [target]: an event that is not an edit.
NostrEvent _reactionTo(String target, int n) =>
    _signedEvent(EventKind.reaction, '+', createdAt: 400 + n, names: target);

/// The app publishes [event] itself and takes it back, as when the relay
/// rejects it, in one turn. The channel publishes twice, and the forum
/// builds only after the second, which no longer holds [event].
void _publishAndTakeBack(WidgetTester tester, NostrEvent event) {
  ProviderScope.containerOf(
      tester.element(find.byType(ForumPostsView)),
    ).read(channelMessagesProvider(_channelId).notifier)
    ..addLocalMessage(event)
    ..removeLocalMessage(event.id);
  expect(_channelEventIds(tester), isNot(contains(event.id)));
}

/// Opens a forum on [_lostPost], delivers its two edits, and fills the
/// channel's record of deletions, lowered to two ids, with one id more
/// than it holds.
Future<_ForumRelay> _fillDeletionRecord(WidgetTester tester) async {
  _limitEditRecords(2);
  final relay = _ForumRelay()..window = [_lostPost, _windowEnd()];
  await tester.pumpWidget(_buildForumList(relay));
  await _settle(tester);
  relay.emit(_earlierEdit);
  relay.emit(_laterEdit);
  for (var n = 0; n < 3; n++) {
    relay.emit(_deletionOfUnknown(n));
  }
  await _elapse(tester, seconds: 1);
  expect(_editEvidence(tester).deletionsUncertain, isTrue);
  expect(_lostCardText('Later edit'), findsOneWidget);
  expect(relay.lookupRequests, isEmpty);
  return relay;
}

/// The two records the channel keeps of its edits, once one is full: what
/// a forum card still shows from them, and what it can no longer tell.
void _forumEditRecordJourneys() {
  group('forum list edits under the channel\'s record of them', () {
    testWidgets('a deletion of the stored edit that comes and goes between '
        'two builds of the forum still leaves the text unavailable and '
        'asks once', (tester) async {
      final relay = _ForumRelay()..window = [_lostPost, _windowEnd()];
      await tester.pumpWidget(_buildForumList(relay));
      await _settle(tester);
      relay.emit(_laterEdit);
      await _elapse(tester, seconds: 1);
      await _rereadWindow(tester, relay, const []);
      expect(_lostCardText('Later edit'), findsOneWidget);
      final container = ProviderScope.containerOf(
        tester.element(find.byType(ForumPostsView)),
      );

      // The app publishes the deletion itself and drops its own copy, in
      // one turn. The channel publishes twice, and the forum builds only
      // after the second, which no longer holds the deletion.
      final deletion = _deletionOf(_laterEdit, createdAt: 330);
      container.read(channelMessagesProvider(_channelId).notifier)
        ..addLocalMessage(deletion)
        ..removeLocalMessage(deletion.id);
      expect(
        deletionTargets(
          container.read(channelMessagesProvider(_channelId)).value!,
        ),
        isEmpty,
      );
      expect(_editEvidence(tester).deletedIds, [_laterEdit.id]);

      await _elapse(tester, seconds: 1);
      expect(_lostCardText(_unavailable), findsOneWidget);
      expect(_lostCardText('Later edit'), findsNothing);
      expect(relay.lookupRequests, hasLength(1));
      await _unmount(tester);
    });

    testWidgets('the record of deletions takes its limit and no more, and '
        'then an edit deleted before its signer had authority stays hidden, '
        'an edit held from before still shows and stands in, and an edit '
        'that arrives leaves the text unavailable, all with no request', (
      tester,
    ) async {
      _limitEditRecords(4);
      final relayKey = 'e' * 64;
      final author = 'a' * 64;
      // Signed by the relay for the author it names, who may not edit it
      // until the relay's key is known to be its signer.
      final post = NostrEvent(
        id: _id(1),
        pubkey: relayKey,
        createdAt: 300,
        kind: EventKind.streamMessage,
        tags: [
          ['h', _channelId],
          ['actor', author],
        ],
        content: 'First post',
        sig: '',
      );
      final keyReads = <Completer<String?>>[];
      final relay = _ForumRelay()..window = [post, _windowEnd()];
      await tester.pumpWidget(
        _buildForumList(
          relay,
          overrides: [
            relayAuthorProvider.overrideWith(
              (ref, url) => (keyReads..add(Completer())).last.future,
            ),
            savedRelayAuthorProvider.overrideWith((ref) async => null),
          ],
        ),
      );
      await _settle(tester);

      final replayed = _edit(
        40,
        'Deleted edit',
        names: 1,
        createdAt: 440,
        pubkey: author,
      );
      final byAuthor = _edit(
        41,
        'Author edit',
        names: 1,
        createdAt: 430,
        pubkey: author,
      );
      final bySigner = _edit(
        42,
        'Signer edit',
        names: 1,
        createdAt: 320,
        pubkey: relayKey,
      );
      relay.emit(replayed);
      relay.emit(byAuthor);
      relay.emit(bySigner);
      await _elapse(tester, seconds: 1);
      expect(_shownPosts(tester), ['Signer edit']);

      // The author's later edit is deleted while the author may not edit.
      // With three more ids the record holds exactly its limit.
      relay.emit(_deletion(50, names: 40, createdAt: 450));
      for (var n = 0; n < 3; n++) {
        relay.emit(_deletionOfUnknown(n));
      }
      await _elapse(tester, seconds: 1);
      expect(_editEvidence(tester).deletedIds, hasLength(4));
      expect(_editEvidence(tester).deletedIds, contains(_id(40)));
      expect(_editEvidence(tester).deletionsUncertain, isFalse);

      // A second deletion of the same edit takes no room.
      relay.emit(_deletion(51, names: 40, createdAt: 451));
      await _elapse(tester, seconds: 1);
      expect(_editEvidence(tester).deletedIds, hasLength(4));
      expect(_editEvidence(tester).deletionsUncertain, isFalse);

      // The next id finds none, and nothing is dropped for it.
      relay.emit(_deletionOfUnknown(3));
      await _elapse(tester, seconds: 1);
      expect(_editEvidence(tester).deletedIds, hasLength(4));
      expect(_editEvidence(tester).deletedIds, contains(_id(40)));
      expect(_editEvidence(tester).deletionsUncertain, isTrue);
      expect(_editEvidence(tester).unrecordedDeletions, 1);
      expect(_shownPosts(tester), ['Signer edit']);
      expect(relay.lookupRequests, isEmpty);

      // The channel lets go of the deleted edit and of every deletion, and
      // holds the other two edits throughout. The relay's key then becomes
      // known, so the author's edit shows.
      await _rereadWindow(tester, relay, [post, byAuthor, bySigner]);
      keyReads.last.complete(relayKey);
      await _settle(tester);
      expect(_shownPosts(tester), ['Live post', 'Author edit']);

      // The deleted edit, delivered again by hand without its deletion.
      // The author may now edit, and it is dated after the one that shows.
      relay.emit(replayed);
      await _elapse(tester, seconds: 1);
      expect(_shownPosts(tester), ['Live post', 'Author edit']);

      // An edit by the post's signer arrives. The channel can no longer
      // tell whether a deletion of it was delivered first, so it does not
      // show, and neither does the edit below it.
      final late = _edit(
        43,
        'Late edit',
        names: 1,
        createdAt: 460,
        pubkey: relayKey,
      );
      relay.emit(late);
      await _elapse(tester, seconds: 1);
      expect(_shownPosts(tester), ['Live post', '']);
      expect(find.text(_unavailable), findsOneWidget);
      expect(relay.lookupRequests, isEmpty);

      // A deletion of an edit the channel holds is still recorded on that
      // edit, though the record has no room for its id. The app publishes
      // this one itself and drops its own copy in one turn, so the forum
      // never sees the deletion event. The author's edit shows again.
      final ofLate = _deletion(52, names: 43, createdAt: 470);
      ProviderScope.containerOf(
          tester.element(find.byType(ForumPostsView)),
        ).read(channelMessagesProvider(_channelId).notifier)
        ..addLocalMessage(ofLate)
        ..removeLocalMessage(ofLate.id);
      await _elapse(tester, seconds: 1);
      expect(
        _editEvidence(tester).heldEdits[late.id],
        ChannelEditStanding.deleted,
      );
      expect(_editEvidence(tester).deletedIds, isNot(contains(late.id)));
      expect(_shownPosts(tester), ['Live post', 'Author edit']);

      // When the author's edit is deleted too, the signer's edit, held
      // since it arrived, shows at once.
      relay.emit(_deletion(53, names: 41, createdAt: 471));
      await _elapse(tester, seconds: 1);
      expect(_shownPosts(tester), ['Live post', 'Signer edit']);
      expect(relay.lookupRequests, isEmpty);
      await _unmount(tester);
    });

    // How many reactions the channel holds are removed during the lookup,
    // before the deletion that names the edit the answer names.
    for (final removals in [0, 16]) {
      final after = removals == 0
          ? ''
          : 'after removals of $removals reactions the channel holds ';
      testWidgets('with the record of deletions full, a deletion of the '
          'stored edit, which the channel no longer holds, asks once, and a '
          'deletion that arrives during the lookup ${after}still discards '
          'the answer that names its edit', (tester) async {
        final relay = await _fillDeletionRecord(tester);
        await _rereadWindow(tester, relay, const []);
        expect(_lostCardText('Later edit'), findsOneWidget);
        final reactions = [
          for (var n = 0; n < removals; n++) _reactionTo(_id(9000), n),
        ];
        final reactionIds = {for (final reaction in reactions) reaction.id};
        reactions.forEach(relay.emit);
        await _elapse(tester, seconds: 1);
        expect(_channelEventIds(tester).intersection(reactionIds), reactionIds);

        relay.emit(_deletionOf(_laterEdit, createdAt: 330));
        await _elapse(tester, seconds: 1);
        expect(_lostCardText(_unavailable), findsOneWidget);
        expect(relay.lookupRequests, hasLength(1));

        for (final reaction in reactions) {
          relay.emit(_deletionOf(reaction, createdAt: 520));
        }
        await _elapse(tester, seconds: 1);
        expect(
          deletionTargets(_channelEvents(tester)),
          containsAll(reactionIds),
        );
        expect(_editEvidence(tester).unrecordedIds, [_laterEdit.id]);

        // The relay chose the earlier edit before that edit was deleted. The
        // record has no room for its id, and the channel lets the deletion
        // go.
        relay.emit(_deletionOf(_earlierEdit, createdAt: 335));
        await _elapse(tester, seconds: 1);
        await _rereadWindow(tester, relay, const []);
        relay.lookupReads.single.complete(
          _lookupBody(_effectiveEdit(_earlierEdit)),
        );
        await _settle(tester);
        expect(_lostCardText(_unavailable), findsOneWidget);
        expect(_lostCardText('Earlier edit'), findsNothing);
        expect(relay.lookupRequests, hasLength(1));
        await _unmount(tester);
      });
    }

    testWidgets('with the record of deletions full, a deletion that comes '
        'and goes between two builds of the forum leaves the text of a '
        'stored edit the channel does not hold unavailable, with no '
        'request', (tester) async {
      final relay = await _fillDeletionRecord(tester);
      await _rereadWindow(tester, relay, const []);
      expect(_lostCardText('Later edit'), findsOneWidget);
      final container = ProviderScope.containerOf(
        tester.element(find.byType(ForumPostsView)),
      );

      // The app publishes a deletion itself and takes it back, as when
      // the relay rejects it, in one turn. The channel publishes twice, and
      // the forum builds only after the second, which no longer holds the
      // deletion.
      final deletion = _deletionOfUnknown(9);
      container.read(channelMessagesProvider(_channelId).notifier)
        ..addLocalMessage(deletion)
        ..removeLocalMessage(deletion.id);
      expect(_editEvidence(tester).unrecordedDeletions, 2);
      expect(
        deletionTargets(
          container.read(channelMessagesProvider(_channelId)).value!,
        ),
        isEmpty,
      );

      await _elapse(tester, seconds: 1);
      expect(_lostCardText(_unavailable), findsOneWidget);
      expect(_lostCardText('Later edit'), findsNothing);
      expect(relay.lookupRequests, isEmpty);
      await _unmount(tester);
    });

    // Whether the channel holds the reactions in the list it published
    // before the one that delivers their deletions, and in that one.
    for (final (which, heldBefore, heldWith) in [
      ('that the channel holds', true, true),
      (
        'that leave the channel\'s data in the publish that delivers their '
            'deletions',
        true,
        false,
      ),
      ('that arrive in the publish that delivers their deletions', false, true),
    ]) {
      testWidgets('deletions of more reactions $which than the record of '
          'deletions has room for take no room in it, and an edit by the '
          'author that arrives afterwards shows', (tester) async {
        _limitEditRecords(2);
        final reactions = [
          for (var n = 0; n < 3; n++) _reactionTo(_lostPost.id, n),
        ];
        final reactionIds = {for (final reaction in reactions) reaction.id};
        final relay = _ForumRelay()
          ..window = [_lostPost, if (heldBefore) ...reactions, _windowEnd()];
        await tester.pumpWidget(_buildForumList(relay));
        await _settle(tester);
        if (!heldWith) {
          // The channel reads a window without the reactions, and still
          // publishes them until a live event makes it publish that
          // window.
          relay.window = [_lostPost, _windowEnd()];
          relay.dropAndReturn();
          await _settle(tester);
        }
        expect(
          _channelEventIds(tester).intersection(reactionIds),
          heldBefore ? reactionIds : isEmpty,
        );

        if (!heldBefore) reactions.forEach(relay.emit);
        for (final reaction in reactions) {
          relay.emit(_deletionOf(reaction, createdAt: 450));
        }
        await _elapse(tester, seconds: 1);
        expect(deletionTargets(_channelEvents(tester)), reactionIds);
        expect(
          _channelEventIds(tester).intersection(reactionIds),
          heldWith ? reactionIds : isEmpty,
        );
        expect(_editEvidence(tester).deletedIds, isEmpty);
        expect(_editEvidence(tester).deletionsUncertain, isFalse);
        expect(_editEvidence(tester).unrecordedDeletions, 0);

        relay.emit(_laterEdit);
        await _elapse(tester, seconds: 1);
        expect(
          _editEvidence(tester).heldEdits[_laterEdit.id],
          ChannelEditStanding.established,
        );
        expect(_lostCardText('Later edit'), findsOneWidget);
        expect(relay.lookupRequests, isEmpty);
        await _unmount(tester);
      });
    }

    // The relay serves no reaction that was removed, and a removal's
    // deletion names only the reaction. A window's `include_aux` reads the
    // deletions of the reactions it serves, so it sends neither. The
    // WebSocket read that follows a failed window asks for deletions by
    // channel, and the relay files a deletion under the channel of what it
    // deletes, so that read sends the deletions alone.
    testWidgets('deletions of reactions removed before the first read take '
        'room in the record of deletions, and an edit by the author that '
        'arrives afterwards leaves the text unavailable, with no request', (
      tester,
    ) async {
      _limitEditRecords(2);
      final reactions = [
        for (var n = 0; n < 3; n++) _reactionTo(_lostPost.id, n),
      ];
      final reactionIds = {for (final reaction in reactions) reaction.id};
      // As the app and the desktop publish a reaction's removal: one `e`
      // tag naming the reaction, and no channel tag.
      final deletions = [
        for (final (n, reaction) in reactions.indexed)
          NostrEvent(
            id: _id(80 + n),
            pubkey: 'alice',
            createdAt: 450 + n,
            kind: EventKind.deletion,
            tags: [
              ['e', reaction.id],
            ],
            content: '',
            sig: '',
          ),
      ];
      final relay = _ForumRelay()
        ..window = _bridgeDown
        ..history = [_lostPost, ...deletions];
      await tester.pumpWidget(_buildForumList(relay));
      await _settle(tester);
      expect(relay.historyReads, hasLength(1));
      expect(_shownPosts(tester), ['Original text']);
      expect(deletionTargets(_channelEvents(tester)), reactionIds);
      expect(_channelEventIds(tester).intersection(reactionIds), isEmpty);
      expect(_editEvidence(tester).deletedIds, hasLength(2));
      expect(_editEvidence(tester).deletionsUncertain, isTrue);
      expect(_editEvidence(tester).unrecordedDeletions, 1);

      relay.emit(_laterEdit);
      await _elapse(tester, seconds: 1);
      expect(
        _editEvidence(tester).heldEdits[_laterEdit.id],
        ChannelEditStanding.uncertain,
      );
      expect(_lostCardText(_unavailable), findsOneWidget);
      expect(_lostCardText('Later edit'), findsNothing);
      expect(relay.lookupRequests, isEmpty);
      await _unmount(tester);
    });

    testWidgets('a deletion that names a reaction the channel holds and an '
        'id it holds no event of takes room for one id in the record of '
        'deletions, a deletion of a post the channel holds takes none and '
        'the post still leaves the forum, and the record then takes its '
        'limit and no more', (tester) async {
      _limitEditRecords(2);
      final reaction = _reactionTo(_lostPost.id, 0);
      final post = _desktopPost(2, 'Second post', createdAt: 200);
      final relay = _ForumRelay()
        ..window = [_lostPost, reaction, post, _windowEnd()];
      await tester.pumpWidget(_buildForumList(relay));
      await _settle(tester);
      expect(_shownPosts(tester), ['Original text', 'Second post']);

      relay.emit(
        NostrEvent(
          id: _id(60),
          pubkey: 'alice',
          createdAt: 450,
          kind: EventKind.deletion,
          tags: [
            ['h', _channelId],
            ['e', reaction.id],
            ['e', _id(7000)],
          ],
          content: '',
          sig: '',
        ),
      );
      await _elapse(tester, seconds: 1);
      expect(_editEvidence(tester).deletedIds, [_id(7000)]);

      relay.emit(_deletion(61, names: 2, createdAt: 451));
      await _elapse(tester, seconds: 1);
      expect(_shownPosts(tester), ['Original text']);
      expect(_editEvidence(tester).deletedIds, [_id(7000)]);

      // The ids that took no room have left the record's bound where it
      // was: one more id fits, and the next finds no room.
      relay.emit(_deletionOfUnknown(1));
      await _elapse(tester, seconds: 1);
      expect(_editEvidence(tester).deletedIds, [_id(7000), _id(7001)]);
      expect(_editEvidence(tester).deletionsUncertain, isFalse);
      relay.emit(_deletionOfUnknown(2));
      await _elapse(tester, seconds: 1);
      expect(_editEvidence(tester).deletedIds, [_id(7000), _id(7001)]);
      expect(_editEvidence(tester).deletionsUncertain, isTrue);
      expect(_editEvidence(tester).unrecordedDeletions, 1);
      expect(_shownPosts(tester), ['Original text']);
      await _unmount(tester);
    });

    testWidgets('with the record of deletions full, deletions of reactions '
        'the channel holds, one that stays and one that comes and goes '
        'between two builds of the forum, leave a stored edit the channel '
        'does not hold showing, and leave a lookup pending, whose answer '
        'then shows', (tester) async {
      final relay = await _fillDeletionRecord(tester);
      await _rereadWindow(tester, relay, const []);
      expect(_lostCardText('Later edit'), findsOneWidget);
      final reactions = [for (var n = 0; n < 4; n++) _reactionTo(_id(9000), n)];
      reactions.forEach(relay.emit);
      await _elapse(tester, seconds: 1);
      expect(
        _channelEventIds(tester),
        containsAll([for (final reaction in reactions) reaction.id]),
      );

      relay.emit(_deletionOf(reactions[0], createdAt: 520));
      await _elapse(tester, seconds: 1);
      expect(_lostCardText('Later edit'), findsOneWidget);
      _publishAndTakeBack(tester, _deletionOf(reactions[1], createdAt: 521));
      await _elapse(tester, seconds: 1);
      expect(_lostCardText('Later edit'), findsOneWidget);
      expect(_editEvidence(tester).unrecordedDeletions, 1);
      expect(relay.lookupRequests, isEmpty);

      relay.emit(_deletionOf(_laterEdit, createdAt: 330));
      await _elapse(tester, seconds: 1);
      expect(_lostCardText(_unavailable), findsOneWidget);
      expect(relay.lookupRequests, hasLength(1));

      relay.emit(_deletionOf(reactions[2], createdAt: 522));
      await _elapse(tester, seconds: 1);
      _publishAndTakeBack(tester, _deletionOf(reactions[3], createdAt: 523));
      await _elapse(tester, seconds: 1);
      relay.lookupReads.single.complete(
        _lookupBody(_effectiveEdit(_earlierEdit)),
      );
      await _settle(tester);
      expect(_lostCardText('Earlier edit'), findsOneWidget);
      expect(relay.lookupRequests, hasLength(1));
      await _unmount(tester);
    });

    testWidgets('with the record of deletions full, a deletion of an id the '
        'channel holds no event of that comes and goes between two builds '
        'of the forum during a lookup gives the lookup up, and its answer '
        'is not used', (tester) async {
      final relay = await _fillDeletionRecord(tester);
      await _rereadWindow(tester, relay, const []);
      relay.emit(_deletionOf(_laterEdit, createdAt: 330));
      await _elapse(tester, seconds: 1);
      expect(_lostCardText(_unavailable), findsOneWidget);
      expect(relay.lookupRequests, hasLength(1));

      _publishAndTakeBack(tester, _deletionOfUnknown(9));
      await _elapse(tester, seconds: 1);
      relay.lookupReads.single.complete(
        _lookupBody(_effectiveEdit(_earlierEdit)),
      );
      await _settle(tester);
      expect(_lostCardText(_unavailable), findsOneWidget);
      expect(_lostCardText('Earlier edit'), findsNothing);
      expect(relay.lookupRequests, hasLength(1));
      await _unmount(tester);
    });

    testWidgets('the record of departed edits takes its limit and no more, '
        'and then an edit held from before still stands in with no request, '
        'while one that arrives shows only as the newest edit and needs the '
        'lookup to stand in', (tester) async {
      _limitEditRecords(2);
      final relay = _ForumRelay()..window = [_lostPost, _windowEnd()];
      await tester.pumpWidget(_buildForumList(relay));
      await _settle(tester);
      final held = [_lostPost, _earlierEdit, _laterEdit];
      // Edits of a post the forum does not hold, which come and go.
      NostrEvent passing(int n) =>
          _edit(600 + n, 'Passing edit $n', names: 77, createdAt: 310);
      relay.emit(_earlierEdit);
      relay.emit(_laterEdit);
      relay.emit(passing(0));
      relay.emit(passing(1));
      await _elapse(tester, seconds: 1);
      expect(_lostCardText('Later edit'), findsOneWidget);

      // Two edits leave: exactly the limit.
      await _rereadWindow(tester, relay, held);
      expect(_editEvidence(tester).heldEdits, hasLength(2));
      expect(_editEvidence(tester).departuresUncertain, isFalse);

      // One of them comes back and leaves again, which takes no room.
      relay.emit(passing(0));
      await _elapse(tester, seconds: 1);
      expect(
        _editEvidence(tester).heldEdits[passing(0).id],
        ChannelEditStanding.continuityUnverified,
      );
      await _rereadWindow(tester, relay, held);
      expect(_editEvidence(tester).departuresUncertain, isFalse);

      // A third leaves, and the record has no room for it.
      relay.emit(passing(2));
      await _elapse(tester, seconds: 1);
      await _rereadWindow(tester, relay, held);
      expect(_editEvidence(tester).departuresUncertain, isTrue);
      expect(_lostCardText('Later edit'), findsOneWidget);
      expect(relay.lookupRequests, isEmpty);

      // An edit that arrives now may have left before. It still shows as
      // the newest edit of a post whose text is known.
      final newest = _lostPostEdit('Newest edit', createdAt: 340);
      final lowest = _lostPostEdit('Lowest edit', createdAt: 305);
      relay.emit(newest);
      relay.emit(lowest);
      await _elapse(tester, seconds: 1);
      expect(_lostCardText('Newest edit'), findsOneWidget);
      expect(
        _editEvidence(tester).heldEdits[lowest.id],
        ChannelEditStanding.continuityUnverified,
      );

      // The two edits held from before stand in, one after the other.
      relay.emit(_deletionOf(newest, createdAt: 350));
      await _elapse(tester, seconds: 1);
      expect(_lostCardText('Later edit'), findsOneWidget);
      relay.emit(_deletionOf(_laterEdit, createdAt: 351));
      await _elapse(tester, seconds: 1);
      expect(_lostCardText('Earlier edit'), findsOneWidget);
      expect(relay.lookupRequests, isEmpty);

      // The one that arrived afterwards does not: the relay is asked.
      relay.emit(_deletionOf(_earlierEdit, createdAt: 352));
      await _elapse(tester, seconds: 1);
      expect(_lostCardText(_unavailable), findsOneWidget);
      expect(_lostCardText('Lowest edit'), findsNothing);
      expect(relay.lookupRequests, hasLength(1));
      relay.lookupReads.single.complete(_lookupBody(_effectiveEdit(lowest)));
      await _settle(tester);
      expect(_lostCardText('Lowest edit'), findsOneWidget);
      expect(relay.lookupRequests, hasLength(1));
      await _unmount(tester);
    });

    testWidgets('an earlier edit that left the channel\'s data and came '
        'back between two builds of the forum, which saw it held at both, '
        'needs the lookup to stand in', (tester) async {
      final relay = _ForumRelay()..window = [_lostPost, _windowEnd()];
      await tester.pumpWidget(_buildForumList(relay));
      await _settle(tester);
      relay.emit(_earlierEdit);
      relay.emit(_laterEdit);
      await _elapse(tester, seconds: 1);
      expect(_lostCardText('Later edit'), findsOneWidget);

      // The channel reads a window without the earlier edit, and still
      // publishes the edit until a live post makes it publish that window.
      relay.window = [_lostPost, _laterEdit, _windowEnd()];
      relay.dropAndReturn();
      await _settle(tester);
      expect(
        _editEvidence(tester).heldEdits[_earlierEdit.id],
        ChannelEditStanding.established,
      );

      // The live post is delivered, and in the same turn the app publishes
      // the earlier edit again itself. The channel publishes twice, first
      // without the edit and then with it, and the forum builds only after
      // the second.
      relay.emit(_desktopPost(9000, 'Live post', createdAt: 9000));
      ProviderScope.containerOf(tester.element(find.byType(ForumPostsView)))
          .read(channelMessagesProvider(_channelId).notifier)
          .addLocalMessage(_earlierEdit);
      expect(
        _editEvidence(tester).heldEdits[_earlierEdit.id],
        ChannelEditStanding.continuityUnverified,
      );
      await _elapse(tester, seconds: 1);
      expect(_lostCardText('Later edit'), findsOneWidget);

      relay.emit(_deletionOf(_laterEdit, createdAt: 330));
      await _elapse(tester, seconds: 1);
      expect(_lostCardText(_unavailable), findsOneWidget);
      expect(_lostCardText('Earlier edit'), findsNothing);
      expect(relay.lookupRequests, hasLength(1));
      await _unmount(tester);
    });
  });
}
