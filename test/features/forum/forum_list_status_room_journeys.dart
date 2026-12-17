part of 'forum_widgets_test.dart';

/// The largest text size iOS offers, as a scale of the default.
const _largestTextScale = 3.12;

/// The forum list's room for its status: the list ends with room for the
/// tallest banner the status can show, so at the end of the list the last
/// post is clear of the banner, and no post moves as the banner comes and
/// goes.
///
/// Each journey is on a forum 320 wide that its reader can post in, so the
/// New post button narrows the banner, with more posts than fit on screen.
void _forumListStatusRoomJourneys() {
  final banner = find.byKey(const ValueKey('forum-list-status'));
  final room = find.byKey(const ValueKey('forum-list-status-room'));
  final retry = find.widgetWithText(TextButton, 'Retry');
  final lastCard = find.widgetWithText(ForumPostCard, 'Post 1');
  const partlyFailed = 'Couldn’t load all posts';

  /// Opens the forum over a channel that answers [window], and scrolls to
  /// the end of its posts.
  Future<_ForumRelay> openAtEnd(
    WidgetTester tester, {
    required Object window,
    double textScale = 1,
  }) async {
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = textScale;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final relay = _ForumRelay()
      ..posts = [
        for (var n = 1; n <= 12; n++)
          _mobilePost(n, 'Post $n', createdAt: 100 + n),
      ]
      ..window = window;
    await tester.pumpWidget(_buildForumList(relay));
    await _settle(tester);
    expect(find.byTooltip('New post'), findsOneWidget);

    final position = _listPosition(tester);
    // The list measures its cards as it reaches them.
    for (var end = -1.0; end != position.maxScrollExtent;) {
      end = position.maxScrollExtent;
      position.jumpTo(end);
      await tester.pump();
    }
    expect(position.pixels, greaterThan(0));
    return relay;
  }

  /// What a screen reader reads on the screen, in its order.
  List<String> spoken(WidgetTester tester) => [
    for (final node in tester.semantics.simulatedAccessibilityTraversal())
      node.label,
  ];

  group('forum list scrolled to its end, narrow, with New post', () {
    testWidgets('a press on the last post that the failure clears in opens '
        'that post, which did not move', (tester) async {
      final relay = await openAtEnd(tester, window: _bridgeDown);
      expect(retry, findsOneWidget);
      final place = tester.getRect(lastCard);
      final end = _listPosition(tester).maxScrollExtent;
      expect(place.bottom, lessThanOrEqualTo(tester.getRect(banner).top));

      final press = await tester.startGesture(place.center);
      await tester.pump(const Duration(milliseconds: 20));
      // The channel's next read succeeds while the finger is down.
      relay.window = [_windowEnd()];
      relay.dropAndReturn();
      await _settle(tester);
      expect(banner, findsNothing);
      expect(tester.getRect(lastCard), place);
      expect(_listPosition(tester).maxScrollExtent, end);

      await press.up();
      await _settle(tester);
      expect(
        tester
            .widget<ForumThreadPage>(find.byType(ForumThreadPage))
            .postEventId,
        _id(1),
      );
      await _unmount(tester);
    });

    testWidgets('the room for the status gives a screen reader nothing and '
        'takes no tap, with a status and without', (tester) async {
      final semantics = tester.ensureSemantics();
      final relay = await openAtEnd(tester, window: [_windowEnd()]);
      expect(banner, findsNothing);
      final place = tester.getRect(lastCard);

      // The room lays out a Retry that is not on screen.
      final hiddenRetry = find.descendant(
        of: room,
        matching: find.byType(TextButton, skipOffstage: false),
        skipOffstage: false,
      );
      expect(hiddenRetry, findsOneWidget);
      expect(hiddenRetry.hitTestable(), findsNothing);
      // The loading indicator it lays out is still: no animation runs.
      expect(tester.binding.transientCallbackCount, 0);
      expect(spoken(tester), contains('Post 1'));
      for (final label in [
        'Retry',
        partlyFailed,
        'No connection',
        'Loading more posts',
      ]) {
        expect(spoken(tester), isNot(contains(label)));
      }

      // The channel's next read fails: the one Retry is the banner's.
      relay.window = _bridgeDown;
      relay.dropAndReturn();
      await _settle(tester);
      expect(tester.getRect(lastCard), place);
      expect(spoken(tester).where((label) => label == 'Retry'), hasLength(1));
      expect(
        spoken(tester).where((label) => label == partlyFailed),
        hasLength(1),
      );
      expect(hiddenRetry.hitTestable(), findsNothing);
      expect(
        find.descendant(of: banner, matching: retry).hitTestable(),
        findsOneWidget,
      );
      semantics.dispose();
      await _unmount(tester);
    });

    testWidgets('at the largest text size, the last post is clear of the '
        'failure, which wraps, and Retry reads again', (tester) async {
      // The app's font, for the widths its text has on a phone. It stays
      // loaded for the tests that run after this one.
      await tester.runAsync(
        () => (FontLoader(
          'Inter',
        )..addFont(rootBundle.load('assets/fonts/InterVariable.ttf'))).load(),
      );
      final relay = await openAtEnd(
        tester,
        window: _bridgeDown,
        textScale: _largestTextScale,
      );
      final message = find.descendant(
        of: banner,
        matching: find.text(partlyFailed),
      );
      final oneLine =
          tester.widget<Text>(message).style!.fontSize! * _largestTextScale;
      // The message takes more than two lines, and Retry is under it.
      expect(tester.getSize(message).height, greaterThan(2 * oneLine));
      expect(
        tester.getRect(retry).top,
        greaterThanOrEqualTo(tester.getRect(message).bottom),
      );

      final place = tester.getRect(lastCard);
      expect(place.bottom, lessThanOrEqualTo(tester.getRect(banner).top));
      expect(lastCard.hitTestable(), findsOneWidget);
      // The room is the banner's own: its width and its height.
      expect(
        tester.getRect(
          find.descendant(of: room, matching: find.byType(IndexedStack)),
        ),
        rectMoreOrLessEquals(tester.getRect(banner), epsilon: 0.01),
      );

      final reads = relay.windowReads.length;
      relay.window = [_windowEnd()];
      await tester.tap(retry);
      await _settle(tester);
      expect(relay.windowReads, hasLength(reads + 1));
      expect(banner, findsNothing);
      expect(tester.getRect(lastCard), place);
      await _unmount(tester);
    });
  });
}

ScrollPosition _listPosition(WidgetTester tester) =>
    tester.state<ScrollableState>(find.byType(Scrollable).first).position;
