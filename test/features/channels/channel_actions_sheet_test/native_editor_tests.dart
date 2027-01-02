part of '../channel_actions_sheet_test.dart';

void _nativeEditorTests() {
  for (final editor in ['Rename', 'Canvas', 'Edit conversation']) {
    for (final outcome in [
      'pause',
      'retired pane',
      'return before Save',
      'failed Save after return',
      'cancel',
      if (editor == 'Canvas') 'cancel with pending details',
      'pause during native retry',
      if (editor == 'Edit conversation') ...['canvas', 'removeCanvas'],
    ]) {
      testWidgets('native $editor after a community switch: $outcome', (
        tester,
      ) async {
        final rename = editor == 'Rename';
        final canvas = editor == 'Canvas';
        final cancel = outcome == 'cancel';
        final cancelCanvas = outcome == 'cancel with pending details';
        final nativeRetry = outcome == 'pause during native retry';
        final retry = outcome == 'failed Save after return';
        final returnFirst = outcome == 'return before Save' || retry;
        final result = Completer<Object?>();
        final titles = <String>[];
        final expectedTitles = [
          if (canvas) 'Edit conversation',
          editor,
          if (nativeRetry) editor,
        ];
        Map<Object?, Object?>? retryArguments;
        const fields = {
          'name': 'Spring',
          'description': 'First line\nSecond line',
        };
        const bridge = MethodChannel('buzz/profile_text_editor');
        final messenger = tester.binding.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(bridge, (call) async {
          titles.add((call.arguments as Map)['title'] as String);
          if (canvas && titles.length == 1) {
            return {'action': 'canvas', if (!cancel) ...fields};
          }
          if (titles.length > expectedTitles.length) return null;
          if (nativeRetry) {
            if (titles.length < expectedTitles.length) {
              return call.method == 'presentChannel'
                  ? {'action': 'save', 'name': 'First attempt'}
                  : 'First attempt';
            }
            retryArguments = call.arguments as Map<Object?, Object?>;
          }
          return result.future;
        });
        addTearDown(() => messenger.setMockMethodCallHandler(bridge, null));

        // Duplicate memberships have the same relay and signing identity.
        var active = 'A';
        final saves = <(String, String?, String?)>[];
        var failOnce = retry || nativeRetry;
        Future<void> write(String? value, String? description) async {
          if (failOnce) {
            failOnce = false;
            if (nativeRetry) throw Exception('Offline');
            throw ActiveCommunityChangedError('Interrupted');
          }
          saves.add((active, value, description));
        }

        await tester.pumpWidget(
          _modalApp(
            channel: _channel(),
            canvasContent: 'Original content',
            fromConversation: true,
            soloDetails: rename,
            sectionOverrides: [
              activeCommunityProvider.overrideWith(
                (_) => Community(
                  id: active,
                  name: active,
                  relayUrl: 'https://relay.example.org',
                  addedAt: DateTime(2025),
                ),
              ),
              channelSectionsProvider.overrideWith(
                () => _FakeChannelSectionsNotifier(const ChannelSectionStore()),
              ),
            ],
            loadMembers: () async => [
              ChannelMember(
                pubkey: _currentPubkey,
                role: 'owner',
                joinedAt: DateTime(2025),
              ),
            ],
            createChannelActions: (ref) => _FakeChannelActions(
              ref,
              onUpdateChannel: (_, name, description) =>
                  write(name, description),
              onSetCanvas: (value) => write(value, null),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final context = tester.element(find.text('Open actions'));
        final container = ProviderScope.containerOf(context, listen: false);
        final navigator = Navigator.of(context);
        Future<void> switchTo(String id) async {
          active = id;
          container.invalidate(activeCommunityProvider);
          await tester.pumpAndSettle();
        }

        if (outcome == 'retired pane') {
          // Home replaces the pane navigator when the membership changes.
          unawaited(
            navigator.push(
              MaterialPageRoute<void>(
                builder: (_) => ConversationGuard(
                  transient: true,
                  child: Navigator(
                    onGenerateRoute: (_) => MaterialPageRoute<void>(
                      builder: (_) => ChannelDetailsPage(
                        channel: _channel(),
                        currentPubkey: _currentPubkey,
                        personalChat: rename,
                        onMemberTap: (_, _) {},
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          final action = find.text(rename ? 'Rename' : 'Edit');
          await tester.ensureVisible(action);
          await tester.tap(action);
          await tester.pumpAndSettle();
        } else {
          await selectNativeManageChannel(
            tester,
            action: rename ? 'Rename' : 'Manage conversation',
          );
        }
        expect(titles, expectedTitles);
        if (nativeRetry) {
          expect(retryArguments?['initialValue'], 'First attempt');
          expect(retryArguments?['allowUnchangedSubmission'], isTrue);
        }
        await switchTo('B');
        expect(navigator.canPop(), isFalse);
        if (returnFirst) await switchTo('A');
        final submission = switch (editor) {
          'Rename' => fields['name'],
          'Canvas' => 'Canvas\nnotes',
          _ => {
            'action': switch (outcome) {
              'canvas' || 'removeCanvas' => outcome,
              _ => 'save',
            },
            ...fields,
          },
        };
        result.complete(cancel || cancelCanvas ? null : submission);
        await tester.pumpAndSettle();
        expect(titles, expectedTitles);
        if (cancel) {
          expect(navigator.canPop(), isFalse);
          expect(saves, isEmpty);
          return;
        }

        Finder keyed(String name) => find.byKey(ValueKey(name));
        Future<void> tap(String key) async {
          await tester.ensureVisible(keyed(key));
          await tester.tap(keyed(key));
          await tester.pumpAndSettle();
        }

        String read(String key) =>
            tester.widget<TextField>(keyed(key)).controller!.text;
        if (!returnFirst) {
          expect(saves, isEmpty);
          expect(navigator.canPop(), isTrue);
          expect(
            find.text('Switch back to A to continue this conversation.'),
            findsNWidgets(2),
          );
          expect(find.byType(TextField), findsNothing);
          await switchTo('A');
        }
        final recovered = !returnFirst || retry;
        if (recovered && (rename || canvas) && !cancelCanvas) {
          expect(
            read('text-editor-input'),
            rename ? 'Spring' : 'Canvas\nnotes',
          );
          await tap('text-editor-save');
        }
        if (canvas || (!rename && recovered)) {
          expect(keyed('text-editor-input'), findsNothing);
          expect(read('manage-channel-name'), fields['name']);
          expect(read('manage-channel-description'), fields['description']);
          if (outcome == 'removeCanvas' || outcome == 'canvas') {
            // A second switch can land just before the recovery sheet
            // rebuilds, while Save or a removal confirmation is tappable.
            final remove = outcome == 'removeCanvas';
            if (remove) await tap('manage-channel-remove-canvas');
            final button = remove
                ? find.text('Remove')
                : keyed('manage-channel-save-details');
            await tester.ensureVisible(button);
            active = 'B';
            container.invalidate(activeCommunityProvider);
            await tester.tap(button);
            await tester.pumpAndSettle();
            expect(saves, isEmpty);
            await switchTo('A');
          }
          await tap('manage-channel-save-details');
        }
        expect(saves, [
          if (canvas && !cancelCanvas) ('A', 'Canvas\nnotes', null),
          ('A', 'Spring', rename ? null : fields['description']),
        ]);
        expect(navigator.canPop(), isFalse);
      }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));
    }
  }
}
