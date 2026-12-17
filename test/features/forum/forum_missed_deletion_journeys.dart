part of 'forum_widgets_test.dart';

/// The relay's answer to the forum's lookup of deletions it may have missed:
/// one WebSocket request, sent when the channel's live updates resume after
/// a gap. The session reports a reconnect through its connection fence.
mixin _MissedDeletionLookups on RelaySessionNotifier {
  /// What a lookup answers: its events, or the error it fails with. Null
  /// leaves the request in [deletionReads] for the test to answer.
  Object? deletions = const <NostrEvent>[];

  /// The filter of every lookup, oldest first.
  final deletionRequests = <NostrFilter>[];
  final deletionReads = <_Read>[];
  var _connection = 0;

  /// The session has a new connection.
  void reconnected() => _connection++;

  @override
  void Function() captureConnectionFence() {
    final connection = _connection;
    return () {
      if (connection != _connection) throw StateError('Connection changed');
    };
  }

  bool asksForDeletions(NostrFilter filter) =>
      filter.tags.containsKey('#e') &&
      filter.kinds.every(
        (kind) =>
            kind == EventKind.deletion || kind == EventKind.nip29DeleteEvent,
      );

  Future<List<NostrEvent>> answerDeletionLookup(NostrFilter filter) {
    deletionRequests.add(filter);
    // A forum that asks again for every answer fails its test here, where
    // it would otherwise never settle.
    if (deletionRequests.length > 8) throw StateError('lookup asked 9 times');
    final read = _Read();
    deletionReads.add(read);
    switch (deletions) {
      case null:
        break;
      case final List<NostrEvent> events:
        read.complete(events);
      case final error:
        read.completeError(error);
    }
    return read.future;
  }
}

/// A lookup's answer that reaches the forum after what it asked about has
/// changed. The session ends a request of its own when the account changes,
/// so these journeys hold the answer back where the forum decides.
void _forumMissedDeletionJourneys() {
  group('a late answer to the lookup of missed deletions is discarded', () {
    const kept = 'Kept post';
    final window = [_desktopPost(1, kept, createdAt: 300), _windowEnd()];
    final deletion = _listEvent(
      9,
      '',
      kind: EventKind.deletion,
      createdAt: 310,
      names: 1,
    );

    /// Opens the forum and loses the connection once, which leaves the
    /// lookup that follows unanswered.
    Future<_ForumRelay> forumWithLookupOut(
      WidgetTester tester, {
      List<NostrEvent>? posts,
    }) async {
      final relay = _ForumRelay()
        ..window = posts ?? window
        ..deletions = null;
      await tester.pumpWidget(_buildForumList(relay));
      await _settle(tester);
      expect(relay.deletionRequests, isEmpty);
      relay.dropAndReturn();
      await _settle(tester);
      expect(relay.deletionReads.single.isCompleted, isFalse);
      return relay;
    }

    testWidgets('once it names the post, the card goes', (tester) async {
      final relay = await forumWithLookupOut(tester);
      expect(relay.deletionRequests.single.tags['#e'], [_id(1)]);
      expect(_shownPosts(tester), [kept]);

      relay.deletionReads.single.complete([deletion]);
      await _elapse(tester, seconds: 1);
      expect(_shownPosts(tester), isEmpty);
      await _unmount(tester);
    });

    testWidgets('after another account signs in', (tester) async {
      final relay = await forumWithLookupOut(tester);

      // The second account reads the same post.
      _switchAccount(tester);
      await _settle(tester);
      expect(_shownPosts(tester), [kept]);

      relay.deletionReads.single.complete([deletion]);
      await _elapse(tester, seconds: 1);
      expect(_shownPosts(tester), [kept]);
      expect(relay.deletionRequests, hasLength(1));
      await _unmount(tester);
    });

    testWidgets('after the relay refuses the channel and Retry reads it '
        'again', (tester) async {
      final relay = await forumWithLookupOut(tester);

      relay.window = _notAMember;
      relay.dropAndReturn();
      await _settle(tester);
      expect(find.text('Failed to load posts'), findsOneWidget);
      relay.window = window;
      await tester.tap(find.byKey(const ValueKey('load-error-retry')));
      await _settle(tester);
      expect(_shownPosts(tester), [kept]);

      relay.deletionReads.first.complete([deletion]);
      await _elapse(tester, seconds: 1);
      expect(_shownPosts(tester), [kept]);
      // Neither the refusal nor the read after it is a gap to look up.
      expect(relay.deletionRequests, hasLength(1));
      await _unmount(tester);
    });

    testWidgets('for a post that a newer one has since replaced', (
      tester,
    ) async {
      final relay = await forumWithLookupOut(
        tester,
        posts: [
          for (var n = 50; n >= 2; n--)
            _desktopPost(n, 'Post $n', createdAt: 300 + n),
          _desktopPost(1, 'Oldest post', createdAt: 300),
          _windowEnd(),
        ],
      );
      expect(relay.deletionRequests.single.tags['#e'], hasLength(50));
      List<String> listed() => [
        for (final post in ProviderScope.containerOf(
          tester.element(find.byType(ForumPostsView)),
        ).read(forumPostListProvider(_channelId)))
          post.content,
      ];
      expect(listed(), contains('Oldest post'));

      // A newer post takes the oldest one's place among the fifty kept.
      relay.emit(_desktopPost(60, 'Newer post', createdAt: 1000));
      await _elapse(tester, seconds: 1);
      expect(listed(), isNot(contains('Oldest post')));
      relay.deletionReads.single.complete([deletion]);
      await _elapse(tester, seconds: 1);

      // The answer is not kept for later. The channel still holds the
      // oldest post, so it shows again once there is room for it, as a
      // post the channel holds does.
      relay.emit(
        _listEvent(
          61,
          '',
          kind: EventKind.deletion,
          createdAt: 1010,
          names: 60,
        ),
      );
      await _elapse(tester, seconds: 1);
      expect(listed(), isNot(contains('Newer post')));
      expect(listed(), contains('Oldest post'));
      await _unmount(tester);
    });
  });
}
