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

  testWidgets(
    'native DM picker searches, limits selection and preserves it on failure',
    (tester) async {
      const bridge = MethodChannel('buzz/add_members_sheet');
      final states = <Map<Object?, Object?>>[];
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(bridge, (call) async {
        if (call.method != 'dismiss') {
          states.add(Map<Object?, Object?>.from(call.arguments as Map));
        }
        return null;
      });
      addTearDown(() {
        messenger.setMockMethodCallHandler(bridge, null);
        debugDefaultTargetPlatformOverride = null;
      });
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
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      await tester.tap(find.text('New DM'));
      await tester.pumpAndSettle();
      expect(find.byType(BottomSheet), findsNothing);
      expect(states.last['title'], 'New DM');
      expect(states.last['confirmWithCheckmark'], true);
      expect(states.last['clearQueryOnPick'], true);
      final session = states.last['session'];
      Future<void> event(
        String method, [
        Map<String, Object?> data = const {},
      ]) async {
        await messenger.handlePlatformMessage(
          bridge.name,
          const StandardMethodCodec().encodeMethodCall(
            MethodCall(method, {'session': session, ...data}),
          ),
          (_) {},
        );
        await tester.pump();
        if (method == 'query') {
          await tester.pump(const Duration(milliseconds: 250));
        }
        await tester.pumpAndSettle();
      }

      await event('query', {'value': 'person 2'});
      final found = (states.last['users'] as List).single as Map;
      expect(found['pubkey'], _dmKey(2));
      // People carry no key or handle line, as in the mention chooser.
      expect(found['detail'], isNull);
      await event('toggle', {'pubkey': _dmKey(2)});
      await event('query', {'value': 'Person'});
      // Two taps before Flutter rebuilds still never list a person twice.
      for (var tap = 0; tap < 2; tap++) {
        await messenger.handlePlatformMessage(
          bridge.name,
          const StandardMethodCodec().encodeMethodCall(
            MethodCall('toggle', {'session': session, 'pubkey': _dmKey(3)}),
          ),
          (_) {},
        );
      }
      await tester.pumpAndSettle();
      final picked = [
        for (final user in states.last['selected'] as List)
          (user as Map)['pubkey'],
      ];
      expect(picked.toSet(), hasLength(picked.length));
      for (final key in people.keys) {
        await event('toggle', {'pubkey': key});
      }
      expect(states.last['selected'] as List, hasLength(8));
      await event('submit');
      expect(states.last['error'], contains('Try again'));
      expect(states.last['selected'] as List, hasLength(8));
      expect(actions.calls.single, hasLength(8));
      // The relay picks the DM of these people, and named agents join it.
      expect(actions.history, [true]);
      await event('closed');
      expect(
        Navigator.of(tester.element(find.byType(ChannelsPage))).canPop(),
        isFalse,
      );
      await tester.pumpWidget(const SizedBox.shrink());
      debugDefaultTargetPlatformOverride = null;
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
