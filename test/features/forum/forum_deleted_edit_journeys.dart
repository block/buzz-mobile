part of 'forum_widgets_test.dart';

/// A signed edit of [_lostPost] by its author.
NostrEvent _lostPostEdit(String text, {required int createdAt}) => _signedEvent(
  EventKind.streamMessageEdit,
  text,
  createdAt: createdAt,
  names: _lostPost.id,
);

/// A signed deletion of [event].
NostrEvent _deletionOf(NostrEvent event, {required int createdAt}) =>
    _signedEvent(EventKind.deletion, '', createdAt: createdAt, names: event.id);

/// A deleted edit of a kept post, when the channel later carries that edit
/// without its deletion. No relay sends a deleted event again: each journey
/// delivers the stale copy by hand, through the fake relay's live
/// subscription.
void _forumDeletedEditJourneys() {
  group('forum list edits a deletion took', () {
    testWidgets('the text of the one edit seen does not return when the '
        'channel reads again, without the post or with the edit alone', (
      tester,
    ) async {
      final post = _desktopPost(1, 'Original text', createdAt: 300);
      final edit = _edit(3, 'Edit B', names: 1, createdAt: 320);
      final relay = _ForumRelay()..window = [post, edit, _windowEnd()];
      await tester.pumpWidget(_buildForumList(relay));
      await _settle(tester);
      final card = _card(tester, 1);
      expect(_shownPosts(tester), ['Edit B']);

      // The lookup is left unanswered, so nothing establishes the text.
      relay.emit(_deletion(8, names: 3, createdAt: 510));
      await _elapse(tester, seconds: 1);
      expect(_shownPosts(tester), ['']);
      expect(find.text(_unavailable), findsOneWidget);
      expect(relay.lookupRequests, hasLength(1));

      // The channel's window no longer returns the post.
      await _rereadWindow(tester, relay, const []);
      expect(_shownPosts(tester), ['Live post', '']);

      // A read returns the post and the edit, and not the deletion.
      await _rereadWindow(tester, relay, [post, edit]);
      expect(_shownPosts(tester), ['Live post', '']);
      expect(find.text(_unavailable), findsOneWidget);
      expect(_card(tester, 1), same(card));
      expect(relay.lookupRequests, hasLength(1));
      await _unmount(tester);
    });

    for (final reconnects in [false, true]) {
      final held = reconnects ? 'through a reconnect' : 'since it arrived';
      testWidgets('with the later of two edits deleted, the earlier one, '
          'which the channel has held $held, shows at once with no request', (
        tester,
      ) async {
        final relay = _ForumRelay()..window = [_lostPost, _windowEnd()];
        await tester.pumpWidget(_buildForumList(relay));
        await _settle(tester);
        final card = tester.element(_lostCard());
        relay.emit(_earlierEdit);
        relay.emit(_laterEdit);
        await _elapse(tester, seconds: 1);
        expect(_lostCardText('Later edit'), findsOneWidget);
        if (reconnects) {
          // The read that follows returns the post and both edits, so the
          // channel's data holds the earlier edit throughout. The forum
          // asks for the deletions of its posts, which says nothing of an
          // edit.
          await _rereadWindow(tester, relay, [
            _lostPost,
            _earlierEdit,
            _laterEdit,
          ]);
          expect(relay.deletionRequests, hasLength(1));
        }

        relay.emit(_deletionOf(_laterEdit, createdAt: 330));
        await _elapse(tester, seconds: 1);
        expect(_lostCardText('Earlier edit'), findsOneWidget);
        expect(_lostCardText(_unavailable), findsNothing);
        expect(tester.element(_lostCard()), same(card));
        expect(relay.lookupRequests, isEmpty);

        // The channel lets everything go, and the deleted later edit is
        // delivered again by hand. It ranks above the earlier one, and
        // still does not show.
        await _rereadWindow(tester, relay, const []);
        relay.emit(_laterEdit);
        await _elapse(tester, seconds: 1);
        expect(_lostCardText('Earlier edit'), findsOneWidget);
        expect(relay.lookupRequests, isEmpty);

        // No edit stands behind the earlier one, so its deletion asks.
        relay.emit(_deletionOf(_earlierEdit, createdAt: 340));
        await _elapse(tester, seconds: 1);
        expect(_lostCardText(_unavailable), findsOneWidget);
        expect(relay.lookupRequests, hasLength(1));
        await _unmount(tester);
      });
    }

    testWidgets('an earlier edit by the author that arrives after the later '
        'one, and after an edit that someone who may not edit dated ahead, '
        'shows at once with no request when the later one is deleted', (
      tester,
    ) async {
      final relay = _ForumRelay()..window = [_lostPost, _windowEnd()];
      await tester.pumpWidget(_buildForumList(relay));
      await _settle(tester);
      final card = tester.element(_lostCard());
      relay.emit(
        _signedEvent(
          EventKind.streamMessageEdit,
          'Stranger edit',
          createdAt: 400,
          names: _lostPost.id,
          by: _stranger,
        ),
      );
      relay.emit(_laterEdit);
      await _elapse(tester, seconds: 1);
      expect(_lostCardText('Later edit'), findsOneWidget);

      // It ranks below both edits the channel already holds.
      relay.emit(_earlierEdit);
      await _elapse(tester, seconds: 1);
      expect(_lostCardText('Later edit'), findsOneWidget);

      relay.emit(_deletionOf(_laterEdit, createdAt: 330));
      await _elapse(tester, seconds: 1);
      expect(_lostCardText('Earlier edit'), findsOneWidget);
      expect(_lostCardText(_unavailable), findsNothing);
      expect(tester.element(_lostCard()), same(card));
      expect(relay.lookupRequests, isEmpty);
      await _unmount(tester);
    });

    testWidgets('of three edits the channel has held since they arrived, '
        'each shows at once with no request when the one above it is '
        'deleted', (tester) async {
      final relay = _ForumRelay()..window = [_lostPost, _windowEnd()];
      await tester.pumpWidget(_buildForumList(relay));
      await _settle(tester);
      final latest = _lostPostEdit('Latest edit', createdAt: 325);
      relay.emit(_earlierEdit);
      relay.emit(_laterEdit);
      relay.emit(latest);
      await _elapse(tester, seconds: 1);
      expect(_lostCardText('Latest edit'), findsOneWidget);

      relay.emit(_deletionOf(latest, createdAt: 330));
      await _elapse(tester, seconds: 1);
      expect(_lostCardText('Later edit'), findsOneWidget);
      expect(relay.lookupRequests, isEmpty);

      relay.emit(_deletionOf(_laterEdit, createdAt: 331));
      await _elapse(tester, seconds: 1);
      expect(_lostCardText('Earlier edit'), findsOneWidget);
      expect(_lostCardText(_unavailable), findsNothing);
      expect(relay.lookupRequests, isEmpty);
      await _unmount(tester);
    });

    testWidgets('with the later of two edits deleted, an earlier one that '
        'left the channel\'s data and came back shows only once the relay '
        'names it, and stops once it is deleted too', (tester) async {
      final relay = _ForumRelay()..window = [_lostPost, _windowEnd()];
      await tester.pumpWidget(_buildForumList(relay));
      await _settle(tester);
      final card = tester.element(_lostCard());
      relay.emit(_earlierEdit);
      relay.emit(_laterEdit);
      await _elapse(tester, seconds: 1);
      expect(_lostCardText('Later edit'), findsOneWidget);

      // The channel lets both edits go, and the earlier one is delivered
      // again by hand. That the channel holds it does not establish that
      // it is in effect: its deletion may have named it while it was not
      // held.
      await _rereadWindow(tester, relay, const []);
      relay.emit(_earlierEdit);
      await _elapse(tester, seconds: 1);
      expect(_lostCardText('Later edit'), findsOneWidget);

      relay.emit(_deletionOf(_laterEdit, createdAt: 330));
      await _elapse(tester, seconds: 1);
      expect(_lostCardText(_unavailable), findsOneWidget);
      expect(_lostCardText('Earlier edit'), findsNothing);
      relay.lookupReads.single.complete(
        _lookupBody(_effectiveEdit(_earlierEdit)),
      );
      await _settle(tester);
      expect(_lostCardText('Earlier edit'), findsOneWidget);

      // The channel lets everything go, and the deleted later edit is
      // delivered again by hand. It ranks above the earlier one, and still
      // does not show.
      await _rereadWindow(tester, relay, const []);
      relay.emit(_laterEdit);
      await _elapse(tester, seconds: 1);
      expect(_lostCardText('Earlier edit'), findsOneWidget);
      expect(relay.lookupRequests, hasLength(1));

      // A deletion of the earlier edit asks once more. The channel lets
      // that deletion go, and the earlier edit is delivered again by hand.
      relay.emit(_deletionOf(_earlierEdit, createdAt: 340));
      await _elapse(tester, seconds: 1);
      expect(_lostCardText(_unavailable), findsOneWidget);
      expect(relay.lookupRequests, hasLength(2));
      await _rereadWindow(tester, relay, const []);
      relay.emit(_earlierEdit);
      await _elapse(tester, seconds: 1);
      expect(_lostCardText(_unavailable), findsOneWidget);

      // Nor does it show when the second answer names it, and the later
      // edit, delivered once more, still does not show either.
      relay.lookupReads.last.complete(
        _lookupBody(_effectiveEdit(_earlierEdit)),
      );
      await _settle(tester);
      expect(_lostCardText(_unavailable), findsOneWidget);
      expect(_lostCardText('Earlier edit'), findsNothing);
      await _rereadWindow(tester, relay, const []);
      relay.emit(_laterEdit);
      await _elapse(tester, seconds: 1);
      expect(_lostCardText(_unavailable), findsOneWidget);
      expect(tester.element(_lostCard()), same(card));
      expect(relay.lookupRequests, hasLength(2));
      await _unmount(tester);
    });

    testWidgets('with the later of two edits deleted, an earlier one that '
        'left the channel\'s data and came back does not show once the relay '
        'says no edit applies, and an edit that arrives below both does', (
      tester,
    ) async {
      final relay = _ForumRelay()..window = [_lostPost, _windowEnd()];
      await tester.pumpWidget(_buildForumList(relay));
      await _settle(tester);
      relay.emit(_earlierEdit);
      relay.emit(_laterEdit);
      await _elapse(tester, seconds: 1);
      await _rereadWindow(tester, relay, const []);
      relay.emit(_earlierEdit);
      await _elapse(tester, seconds: 1);
      expect(_lostCardText('Later edit'), findsOneWidget);

      relay.emit(_deletionOf(_laterEdit, createdAt: 330));
      await _elapse(tester, seconds: 1);
      expect(_lostCardText(_unavailable), findsOneWidget);
      relay.lookupReads.single.complete(_lookupBody(_effectiveEdit(null)));
      await _settle(tester);
      expect(_lostCardText('Original text'), findsOneWidget);

      // A later publish still holds the earlier edit. The relay's answer
      // has settled that it is not in effect.
      relay.emit(_desktopPost(9, 'Last post', createdAt: 9100));
      await _elapse(tester, seconds: 1);
      expect(_lostCardText('Original text'), findsOneWidget);
      expect(_lostCardText('Earlier edit'), findsNothing);

      // An edit the channel has not held before, dated below both.
      relay.emit(_lostPostEdit('Lowest edit', createdAt: 305));
      await _elapse(tester, seconds: 1);
      expect(_lostCardText('Lowest edit'), findsOneWidget);
      expect(relay.lookupRequests, hasLength(1));
      await _unmount(tester);
    });

    testWidgets('with the later of two edits deleted, an earlier one whose '
        'deletion the forum saw does not show, though the channel holds it '
        'again without that deletion', (tester) async {
      final relay = _ForumRelay()..window = [_lostPost, _windowEnd()];
      await tester.pumpWidget(_buildForumList(relay));
      await _settle(tester);
      relay.emit(_earlierEdit);
      relay.emit(_laterEdit);
      await _elapse(tester, seconds: 1);
      relay.emit(_deletionOf(_earlierEdit, createdAt: 325));
      await _elapse(tester, seconds: 1);
      expect(_lostCardText('Later edit'), findsOneWidget);

      // A read returns the post and both edits, and not the deletion: the
      // earlier edit never left the channel's data.
      await _rereadWindow(tester, relay, [_lostPost, _earlierEdit, _laterEdit]);
      expect(_lostCardText('Later edit'), findsOneWidget);

      relay.emit(_deletionOf(_laterEdit, createdAt: 330));
      await _elapse(tester, seconds: 1);
      expect(_lostCardText(_unavailable), findsOneWidget);
      expect(_lostCardText('Earlier edit'), findsNothing);
      expect(relay.lookupRequests, hasLength(1));

      // A later publish still holds the earlier edit, and changes nothing.
      relay.emit(_desktopPost(9, 'Last post', createdAt: 9100));
      await _elapse(tester, seconds: 1);
      expect(_lostCardText(_unavailable), findsOneWidget);
      expect(_lostCardText('Earlier edit'), findsNothing);
      expect(relay.lookupRequests, hasLength(1));
      await _unmount(tester);
    });

    testWidgets('a deleted edit by a signer who may not edit, dated ahead, '
        'keeps no later edit from showing, and does not show when its '
        'signer is found to have authority and the channel carries it '
        'again', (tester) async {
      final relayKey = 'e' * 64;
      final author = 'a' * 64;
      // Signed by the relay for the author it names.
      NostrEvent relayPost(int n, String content) => NostrEvent(
        id: _id(n),
        pubkey: relayKey,
        createdAt: 300 + n,
        kind: EventKind.streamMessage,
        tags: [
          ['h', _channelId],
          ['actor', author],
        ],
        content: content,
        sig: '',
      );
      final keyReads = <Completer<String?>>[];
      final relay = _ForumRelay()
        ..window = [
          relayPost(2, 'Second post'),
          relayPost(1, 'First post'),
          _windowEnd(),
        ];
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

      // Three people with no right to edit the first post, and the author
      // it names, who has none until the relay's key is known to be the
      // post's signer. Each edits it, dated ahead, and deletes the edit.
      final byAuthor = _edit(
        40,
        'Deleted edit',
        names: 1,
        createdAt: 440,
        pubkey: author,
      );
      final dated = [
        for (final (n, signer) in ['b' * 64, 'c' * 64, 'd' * 64].indexed)
          _edit(
            10 + n,
            'Edit $n',
            names: 1,
            createdAt: 410 + n,
            pubkey: signer,
          ),
        byAuthor,
      ];
      for (final edit in dated) {
        relay.emit(edit);
        await _elapse(tester, seconds: 1);
        expect(_shownPosts(tester), ['Second post', 'First post']);
        relay.emit(_deletionOf(edit, createdAt: 450));
        await _elapse(tester, seconds: 1);
      }

      // An edit by the post's signer, dated before all four, shows.
      relay.emit(
        _edit(50, 'Signer edit', names: 1, createdAt: 320, pubkey: relayKey),
      );
      await _elapse(tester, seconds: 1);
      expect(_shownPosts(tester), ['Second post', 'Signer edit']);

      // The channel lets go of the edits and their deletions. The relay's
      // key then becomes known, so the author's edit of the second post
      // shows.
      await _rereadWindow(tester, relay, const []);
      relay.emit(
        _edit(60, 'Author edit', names: 2, createdAt: 330, pubkey: author),
      );
      await _elapse(tester, seconds: 1);
      keyReads.last.complete(relayKey);
      await _settle(tester);
      expect(_shownPosts(tester), ['Live post', 'Author edit', 'Signer edit']);

      // The author's deleted edit, delivered again by hand without its
      // deletion. The author may now edit the first post, and the edit is
      // dated after the one that shows.
      relay.emit(byAuthor);
      await _elapse(tester, seconds: 1);
      expect(_shownPosts(tester), ['Live post', 'Author edit', 'Signer edit']);
      expect(relay.lookupRequests, isEmpty);
      await _unmount(tester);
    });

    testWidgets('an edit deleted before it ever showed does not show when '
        'the channel carries it again', (tester) async {
      final relay = _ForumRelay()
        ..window = [
          _desktopPost(1, 'Original text', createdAt: 300),
          _windowEnd(),
        ];
      await tester.pumpWidget(_buildForumList(relay));
      await _settle(tester);
      final edit = _edit(2, 'Edit A', names: 1, createdAt: 310);

      // The edit and its deletion reach the forum in one publish, so the
      // edit is never the one stored.
      relay.emit(edit);
      relay.emit(_deletion(3, names: 2, createdAt: 320));
      await _elapse(tester, seconds: 1);
      expect(_shownPosts(tester), ['Original text']);

      await _rereadWindow(tester, relay, const []);
      relay.emit(edit);
      await _elapse(tester, seconds: 1);
      expect(_shownPosts(tester), ['Live post', 'Original text']);
      // The card never showed an edit, so no deletion left its text unknown.
      expect(relay.lookupRequests, isEmpty);
      await _unmount(tester);
    });

    testWidgets('the first of nine edits deleted in turn does not show when '
        'the channel carries it again', (tester) async {
      final edits = [
        for (var i = 0; i < 9; i++)
          _lostPostEdit('Edit $i', createdAt: 310 + i),
      ];
      final relay = _ForumRelay()
        ..window = [_lostPost, _windowEnd()]
        ..lookup = _effectiveEdit(null)
        ..lookupLimit = edits.length;
      await tester.pumpWidget(_buildForumList(relay));
      await _settle(tester);

      for (final (i, edit) in edits.indexed) {
        relay.emit(edit);
        await _elapse(tester, seconds: 1);
        expect(_lostCardText('Edit $i'), findsOneWidget);
        relay.emit(_deletionOf(edit, createdAt: 400 + i));
        await _elapse(tester, seconds: 1);
        expect(_lostCardText('Original text'), findsOneWidget);
      }

      // The channel lets go of the post, its edits and their deletions.
      await _rereadWindow(tester, relay, const []);
      relay.emit(edits.first);
      await _elapse(tester, seconds: 1);
      expect(_lostCardText('Edit 0'), findsNothing);
      expect(_lostCardText('Original text'), findsOneWidget);
      // One lookup for each deletion, and none for the stale edit.
      expect(relay.lookupRequests, hasLength(edits.length));
      await _unmount(tester);
    });

    for (final heldWhenDeleted in [true, false]) {
      final when = heldWhenDeleted
          ? 'while the channel held it'
          : 'after the channel let it go';
      testWidgets('an earlier edit deleted $when, under a later edit that '
          'showed, does not show once the later edit is deleted too', (
        tester,
      ) async {
        final relay = _ForumRelay()
          ..window = [
            _desktopPost(1, 'Original text', createdAt: 300),
            _windowEnd(),
          ];
        await tester.pumpWidget(_buildForumList(relay));
        await _settle(tester);
        String editedPost() => tester
            .widget<ForumPostCard>(
              find.descendant(
                of: find.byKey(ValueKey(_id(1))),
                matching: find.byType(ForumPostCard),
              ),
            )
            .post
            .content;
        final editA = _edit(2, 'Edit A', names: 1, createdAt: 310);
        final deletionOfA = _deletion(4, names: 2, createdAt: 330);
        relay.emit(editA);
        relay.emit(_edit(3, 'Edit B', names: 1, createdAt: 320));
        await _elapse(tester, seconds: 1);
        expect(editedPost(), 'Edit B');

        if (heldWhenDeleted) {
          relay.emit(deletionOfA);
          await _elapse(tester, seconds: 1);
        }
        // The post leaves the channel's window, with its edits.
        await _rereadWindow(tester, relay, const []);
        if (!heldWhenDeleted) {
          // The deletion names an edit the channel no longer holds, and
          // the channel then lets the deletion go as well.
          relay.emit(deletionOfA);
          await _elapse(tester, seconds: 1);
          await _rereadWindow(tester, relay, const []);
        }
        expect(editedPost(), 'Edit B');

        // The stale copy of edit A, delivered by hand.
        relay.emit(editA);
        await _elapse(tester, seconds: 1);
        expect(editedPost(), 'Edit B');

        relay.emit(_deletion(8, names: 3, createdAt: 510));
        await _elapse(tester, seconds: 1);
        expect(editedPost(), isEmpty);
        expect(find.text(_unavailable), findsOneWidget);
        expect(relay.lookupRequests, hasLength(1));

        // A later publish still holds the stale edit, and changes nothing.
        relay.emit(_desktopPost(9, 'Last post', createdAt: 9100));
        await _elapse(tester, seconds: 1);
        expect(editedPost(), isEmpty);
        expect(find.text(_unavailable), findsOneWidget);
        expect(relay.lookupRequests, hasLength(1));
        await _unmount(tester);
      });
    }
  });
}
