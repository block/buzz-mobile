part of 'forum_widgets_test.dart';

/// An edit of post [names], signed by the post's author unless [pubkey]
/// says otherwise.
NostrEvent _edit(
  int n,
  String content, {
  required int names,
  required int createdAt,
  String pubkey = 'alice',
}) => _listEvent(
  n,
  content,
  kind: EventKind.streamMessageEdit,
  createdAt: createdAt,
  pubkey: pubkey,
  names: names,
);

/// How many events the forum keeps, and how many edits its last publish
/// judged.
({int keptEvents, int judgedEdits}) _editWork(WidgetTester tester) =>
    ProviderScope.containerOf(
      tester.element(find.byType(ForumPostsView)),
    ).read(forumChannelPostsProvider(_channelId).notifier).debugEditWork;

/// The channel reads its window again and gets [window], and a live post
/// then makes it publish what it holds now.
Future<void> _rereadWindow(
  WidgetTester tester,
  _ForumRelay relay,
  List<NostrEvent> window,
) async {
  relay.window = [...window, _windowEnd()];
  relay.dropAndReturn();
  await _settle(tester);
  relay.emit(_desktopPost(9000, 'Live post', createdAt: 9000));
  await _elapse(tester, seconds: 1);
}

/// A deletion event that names event [names].
NostrEvent _deletion(int n, {required int names, required int createdAt}) =>
    _listEvent(
      n,
      '',
      kind: EventKind.deletion,
      createdAt: createdAt,
      names: names,
    );

/// The card of post [n], which is the same element for as long as the post
/// keeps its place in the list.
Element _card(WidgetTester tester, int n) =>
    tester.element(find.byKey(ValueKey(_id(n))));

/// The edit the forum keeps for a post once the channel's own data has let
/// the post go.
void _forumStoredEditJourneys() {
  group('forum list stored edits', () {
    testWidgets('keeps one edit of a post however many it has had, and '
        'judges that one alone once the channel holds none', (tester) async {
      final relay = _ForumRelay()
        ..window = [
          _desktopPost(1, 'Original text', createdAt: 300),
          _windowEnd(),
        ];
      await tester.pumpWidget(_buildForumList(relay));
      await _settle(tester);

      for (var i = 0; i < 40; i++) {
        relay.emit(_edit(100 + i, 'Edit $i', names: 1, createdAt: 310 + i));
      }
      await _elapse(tester, seconds: 1);
      expect(_shownPosts(tester), ['Edit 39']);
      // The post and the edit that wins. The channel still holds all forty.
      expect(_editWork(tester), (keptEvents: 2, judgedEdits: 40));

      await _rereadWindow(tester, relay, const []);
      expect(_shownPosts(tester), ['Live post', 'Edit 39']);
      expect(_editWork(tester), (keptEvents: 3, judgedEdits: 1));
      await _unmount(tester);
    });

    testWidgets('an edit kept for a post the channel let go shows only '
        'while the relay key its authority rests on supports it', (
      tester,
    ) async {
      final relayKey = 'e' * 64;
      final author = 'a' * 64;
      final keyReads = <Completer<String?>>[];
      final relay = _ForumRelay()
        ..window = [
          // Signed by the relay for the author it names.
          NostrEvent(
            id: _id(1),
            pubkey: relayKey,
            createdAt: 300,
            kind: EventKind.streamMessage,
            tags: [
              ['h', _channelId],
              ['actor', author],
            ],
            content: 'Relay post',
            sig: '',
          ),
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

      // The named author's edit counts once the relay's key is known to be
      // the post's signer.
      relay.emit(
        _edit(2, 'Author edit', names: 1, createdAt: 310, pubkey: author),
      );
      await _elapse(tester, seconds: 1);
      expect(_shownPosts(tester), ['Relay post']);
      keyReads.single.complete(relayKey);
      await _settle(tester);
      expect(_shownPosts(tester), ['Author edit']);

      // Only the forum's kept copy holds the post and its edit now.
      await _rereadWindow(tester, relay, const []);
      expect(_shownPosts(tester), ['Live post', 'Author edit']);
      expect(_editWork(tester).judgedEdits, 1);

      // The relay's key is read again after a reconnect, and has changed.
      relay.disconnect();
      await _settle(tester);
      relay.connect();
      await _settle(tester);
      expect(keyReads, hasLength(2));
      keyReads.last.complete('f' * 64);
      await _settle(tester);
      expect(_shownPosts(tester), ['Live post', 'Relay post']);
      await _unmount(tester);
    });
  });

  group('forum list deleted edits', () {
    testWidgets('the text of a deleted edit does not return when the '
        'channel reads again, without the post or with the edit alone', (
      tester,
    ) async {
      final post = _desktopPost(1, 'Original text', createdAt: 300);
      final edit = _edit(2, 'Edited text', names: 1, createdAt: 310);
      final relay = _ForumRelay()..window = [post, _windowEnd()];
      await tester.pumpWidget(_buildForumList(relay));
      await _settle(tester);
      final card = _card(tester, 1);

      relay.emit(edit);
      await _elapse(tester, seconds: 1);
      expect(_shownPosts(tester), ['Edited text']);
      relay.emit(_deletion(3, names: 2, createdAt: 320));
      await _elapse(tester, seconds: 1);
      expect(_shownPosts(tester), ['Original text']);

      // The channel's window no longer returns the post.
      await _rereadWindow(tester, relay, const []);
      expect(_shownPosts(tester), ['Live post', 'Original text']);

      // A read returns the post and the edit, and not the deletion.
      await _rereadWindow(tester, relay, [post, edit]);
      expect(_shownPosts(tester), ['Live post', 'Original text']);
      expect(_card(tester, 1), same(card));
      // The post never had another edit, so the relay was not asked.
      expect(relay.lookupRequests, isEmpty);
      await _unmount(tester);
    });

    testWidgets('with the later of two edits deleted, the earlier one '
        'shows, and still does once the channel lets the post go', (
      tester,
    ) async {
      final post = _desktopPost(1, 'Original text', createdAt: 300);
      final later = _edit(3, 'Later edit', names: 1, createdAt: 320);
      final relay = _ForumRelay()..window = [post, _windowEnd()];
      await tester.pumpWidget(_buildForumList(relay));
      await _settle(tester);
      final card = _card(tester, 1);

      relay.emit(_edit(2, 'Earlier edit', names: 1, createdAt: 310));
      relay.emit(later);
      await _elapse(tester, seconds: 1);
      expect(_shownPosts(tester), ['Later edit']);
      relay.emit(_deletion(4, names: 3, createdAt: 330));
      await _elapse(tester, seconds: 1);
      expect(_shownPosts(tester), ['Earlier edit']);

      await _rereadWindow(tester, relay, const []);
      expect(_shownPosts(tester), ['Live post', 'Earlier edit']);
      await _rereadWindow(tester, relay, [post, later]);
      expect(_shownPosts(tester), ['Live post', 'Earlier edit']);
      expect(_card(tester, 1), same(card));
      // The channel held the earlier edit, so the relay was not asked.
      expect(relay.lookupRequests, isEmpty);
      await _unmount(tester);
    });
  });
}
