part of 'forum_widgets_test.dart';

/// The relay's answer to the forum's lookup of deletions it may have missed:
/// one WebSocket request, sent on the re-establishment of an interrupted
/// channel subscription. The session reports a reconnect through its
/// connection check, and the relay answers a subscription as it is made.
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
  bool Function() captureConnectionCheck() {
    final connection = _connection;
    return () => connection == _connection;
  }

  @override
  void whenLiveAnswered(NostrFilter filter, void Function() onAnswered) =>
      onAnswered();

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

/// What the forum does with a lookup's answer, and with one that reaches it
/// after what it asked about has changed. The session ends a request of its
/// own when the account changes, so these journeys hold the answer back
/// where the forum decides.
void _forumMissedDeletionJourneys() {
  group('an answer to the lookup of missed deletions', () {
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

    testWidgets('takes the card of a post it names', (tester) async {
      final relay = await forumWithLookupOut(tester);
      expect(relay.deletionRequests.single.tags['#e'], [_id(1)]);
      expect(_shownPosts(tester), [kept]);

      relay.deletionReads.single.complete([deletion]);
      await _elapse(tester, seconds: 1);
      expect(_shownPosts(tester), isEmpty);
      await _unmount(tester);
    });

    testWidgets('that ends at the filter\'s limit of 1,000 events is used '
        'as it stands, with no second request', (tester) async {
      const other = 'Not named';
      final relay = await forumWithLookupOut(
        tester,
        posts: [
          _desktopPost(2, other, createdAt: 310),
          _desktopPost(1, kept, createdAt: 300),
          _windowEnd(),
        ],
      );
      expect(relay.deletionRequests.single.limit, 1000);

      relay.deletionReads.single.complete([
        for (var n = 0; n < 999; n++)
          _listEvent(
            5000 + n,
            '',
            kind: EventKind.deletion,
            createdAt: 320,
            names: 9000 + n,
          ),
        deletion,
      ]);
      await _elapse(tester, seconds: 20);
      expect(_shownPosts(tester), [other]);
      expect(relay.deletionRequests, hasLength(1));
      await _unmount(tester);
    });

    testWidgets('that arrives late is discarded after another account signs '
        'in', (tester) async {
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

    testWidgets('that arrives late is discarded after the relay refuses '
        'the channel and Retry reads it again', (tester) async {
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
      // Neither the refusal nor the read after it re-establishes an
      // interrupted subscription, so neither sends a lookup.
      expect(relay.deletionRequests, hasLength(1));
      await _unmount(tester);
    });

    testWidgets('that arrives late is kept for a post that a newer one '
        'replaced meanwhile, and for more posts than the forum keeps', (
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
      NostrEvent deletionOf(int n) => _listEvent(
        1000 + n,
        '',
        kind: EventKind.deletion,
        createdAt: 2000,
        names: n,
      );
      expect(listed(), contains('Oldest post'));

      // A newer post takes the oldest one's place among the fifty kept,
      // and the answer then names all fifty posts asked about.
      relay.emit(_desktopPost(60, 'Newer post', createdAt: 1000));
      await _elapse(tester, seconds: 1);
      expect(listed(), isNot(contains('Oldest post')));
      relay.deletionReads.single.complete([
        for (var n = 1; n <= 50; n++) deletionOf(n),
      ]);
      await _elapse(tester, seconds: 1);
      expect(listed(), ['Newer post']);

      // The channel still holds the oldest post, and room opens for it.
      relay.emit(deletionOf(60));
      await _elapse(tester, seconds: 1);
      expect(listed(), isEmpty);
      expect(relay.deletionRequests, hasLength(1));

      // A second lookup finds one more: fifty-one, all still in the
      // channel's data, and none of them shows again.
      relay.emit(_desktopPost(70, 'Latest post', createdAt: 1100));
      await _elapse(tester, seconds: 1);
      expect(listed(), ['Latest post']);
      relay.dropAndReturn();
      await _settle(tester);
      expect(relay.deletionRequests.last.tags['#e'], [_id(70)]);
      relay.deletionReads.last.complete([deletionOf(70)]);
      await _elapse(tester, seconds: 1);
      expect(listed(), isEmpty);
      expect(relay.deletionRequests, hasLength(2));
      int remembered() =>
          ProviderScope.containerOf(tester.element(find.byType(ForumPostsView)))
              .read(forumChannelPostsProvider(_channelId).notifier)
              .debugDeletedByLookup;
      expect(remembered(), 51);

      // The relay's next read leaves the posts out, and the channel lets
      // go of them with the next live post. Their ids are then forgotten.
      relay.window = [_windowEnd()];
      relay.dropAndReturn();
      await _elapse(tester, seconds: 2);
      relay.emit(_desktopPost(80, 'Last post', createdAt: 1200));
      await _elapse(tester, seconds: 2);
      expect(listed(), ['Last post']);
      expect(remembered(), 0);
      expect(relay.deletionRequests, hasLength(2));
      await _unmount(tester);
    });
  });
}
