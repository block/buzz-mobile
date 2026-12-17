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
/// without its deletion.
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
  });
}
