part of '../channels_page_test.dart';

void registerNativeCreationTests(Widget Function(List<Override>) buildPage) {
  testWidgets(
    'DM picker searches, limits selection and preserves it on failure',
    (tester) async {
      final people = {for (var i = 0; i < 10; i++) _dmKey(i): 'Person $i'};
      final actions = _NativeDmActions();
      await tester.pumpWidget(
        buildPage([
          channelsProvider.overrideWith(() => _FakeNotifier([])),
          relaySessionProvider.overrideWith(
            () => RecipientDirectorySession(people),
          ),
          channelActionsProvider.overrideWithValue(actions),
        ]),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Create'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('New DM'));
      await tester.pumpAndSettle();
      expect(find.byType(BottomSheet), findsOneWidget);

      await _searchDm(tester, 'person 2');
      // People carry no key or handle line, as in the mention chooser.
      expect(find.byKey(Key('new-dm-person-${_dmKey(2)}')), findsOneWidget);
      expect(find.byKey(Key('new-dm-person-${_dmKey(3)}')), findsNothing);
      await tester.tap(find.byKey(Key('new-dm-person-${_dmKey(2)}')));
      await tester.pumpAndSettle();
      expect(find.byKey(Key('new-dm-selected-${_dmKey(2)}')), findsOneWidget);

      // A picked person is never listed again as a result.
      await _searchDm(tester, 'Person');
      expect(find.byKey(Key('new-dm-person-${_dmKey(2)}')), findsNothing);
      final listed = find.byWidgetPredicate((widget) {
        final key = widget.key;
        return key is ValueKey<String> &&
            key.value.startsWith('new-dm-person-');
      });
      for (var picked = 1; picked < 8; picked++) {
        // A pick clears the search, so each next person is searched for again.
        await _searchDm(tester, 'Person');
        await tester.tap(listed.first);
        await tester.pumpAndSettle();
      }
      // The ninth person never joins: a DM holds eight others plus you.
      expect(
        find.text('DMs support up to nine people, including you.'),
        findsOneWidget,
      );
      expect(find.byKey(const Key('new-dm-search')).hitTestable(), findsOne);

      await tester.tap(find.byKey(const Key('new-dm-submit')));
      await tester.pumpAndSettle();
      expect(find.textContaining('Try again'), findsWidgets);
      // The choices survive the failure so the person can retry.
      expect(actions.calls.single, hasLength(8));
      expect(find.byKey(Key('new-dm-selected-${_dmKey(2)}')), findsOneWidget);
      // The relay picks the DM of these people, and named agents join it.
      expect(actions.history, [true]);
      expect(find.byType(BottomSheet), findsOneWidget);
    },
  );
}

class _NativeDmActions implements ChannelActions {
  final calls = <List<String>>[];
  final history = <bool>[];
  @override
  Future<Channel> openDm({
    required List<String> pubkeys,
    bool waitForChannelList = true,
    bool includeHistory = false,
  }) async {
    calls.add(pubkeys);
    history.add(includeHistory);
    throw StateError('Try again');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
