part of 'forum_widgets_test.dart';

/// What Retry does to the channel's history, for each outcome the channel
/// reports: a reload that started, one that started while the relay's
/// refusal stood, and none because a read was already running.
void _forumChannelRetryJourneys() {
  final retryStatus = find.widgetWithText(TextButton, 'Retry');
  final retryPage = find.byKey(const ValueKey('load-error-retry'));
  final statusLoading = _loading('Loading more posts');
  const refused = 'Failed to load posts';

  group('forum list Retry of the channel\'s history', () {
    testWidgets('after a failure, starts one read and shows it as loading', (
      tester,
    ) async {
      final relay = _ForumRelay()
        ..posts = [_mobilePost(1, 'Mobile post', createdAt: 200)]
        ..window = _bridgeDown;
      await tester.pumpWidget(_buildForumList(relay));
      await _settle(tester);
      final windowReads = relay.windowReads.length;

      relay.window = null;
      await tester.tap(retryStatus);
      await _settle(tester);
      expect(relay.windowReads, hasLength(windowReads + 1));
      expect(statusLoading, findsOneWidget);
      expect(retryStatus, findsNothing);
      await _unmount(tester);
    });

    testWidgets('while the channel is already reading, starts no read and '
        'keeps the failure', (tester) async {
      final relay = _ForumRelay()
        ..posts = [_mobilePost(1, 'Mobile post', createdAt: 200)]
        ..window = _bridgeDown;
      await tester.pumpWidget(_buildForumList(relay));
      await _settle(tester);

      // The channel reads again by itself, and the read is out.
      relay.window = null;
      relay.dropAndReturn();
      await _elapse(tester, seconds: 2);
      final windowReads = relay.windowReads.length;

      await tester.tap(retryStatus);
      await _settle(tester);
      expect(relay.windowReads, hasLength(windowReads));
      expect(retryStatus, findsOneWidget);
      expect(statusLoading, findsNothing);
      await _unmount(tester);
    });

    testWidgets('after a refusal, starts one read and keeps the refusal '
        'until that read succeeds', (tester) async {
      final relay = _ForumRelay()
        ..posts = [_mobilePost(1, 'Mobile post', createdAt: 200)]
        ..window = _notAMember;
      await tester.pumpWidget(_buildForumList(relay));
      await _settle(tester);
      expect(find.text(refused), findsOneWidget);
      final windowReads = relay.windowReads.length;

      // The forum-post read answers at once; the channel's read is out.
      relay.window = null;
      await tester.tap(retryPage);
      await _settle(tester);
      expect(relay.windowReads, hasLength(windowReads + 1));
      expect(find.byType(ForumPostCard), findsNothing);
      expect(find.text(refused), findsOneWidget);

      relay.windowReads.last.complete([
        _desktopPost(2, 'Desktop post', createdAt: 300),
        _windowEnd(),
      ]);
      await _settle(tester);
      expect(find.text(refused), findsNothing);
      expect(_shownPosts(tester), ['Desktop post', 'Mobile post']);
      await _unmount(tester);
    });
  });
}
