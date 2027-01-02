part of '../cross_community_send_test.dart';

void _pausedEditorJourneys() {
  _coveredEditorJourneys();
  for (final scenario in [
    'iOS recovery',
    'iOS lookup',
    'iOS lookup missing',
    'iOS lookup failed',
    'iOS lookup rename',
    'iOS lookup canvas',
    'iOS lookup canvas action',
    'iOS lookup return',
    'iOS lookup return rename',
    'phone',
    'tablet',
    'tablet canvas',
    'tablet rename',
    'tablet message',
    'removed',
  ]) {
    final native = scenario.startsWith('iOS');
    final lookup = scenario.contains('lookup');
    testWidgets(
      'paused editor returns through the sheet ($scenario)',
      (tester) async {
        final tablet = scenario.startsWith('tablet');
        final canvas = scenario.endsWith('canvas');
        final message = scenario == 'tablet message';
        final rename = scenario.endsWith('rename');
        final lookupError = switch (scenario) {
          'iOS lookup missing' => 'Conversation not found here',
          'iOS lookup failed' => 'Could not open the conversation',
          _ => null,
        };
        final storage = _LeaseStorage();
        final phone = await _Phone.start(
          tester,
          _Open.channel,
          owner: true,
          solo: rename,
          unlisted: lookup,
          storage: storage,
          listSize: native
              ? null
              : tablet
              ? const Size(1024, 768)
              : const Size(390, 844),
        );
        final app = phone.app;
        const name = 'Spring';
        const description = 'Line one\nLine two';
        const body = 'Revised notes';
        Finder field(String key) => find.byKey(ValueKey(key));
        String read(String key) =>
            tester.widget<TextField>(field(key)).controller!.text;
        Future<void> tap(Finder target) async {
          expect(target, findsOneWidget, reason: app.screen.toString());
          await tester.ensureVisible(target);
          await tester.tap(target);
          await app.settle();
        }

        final submission = Completer<Object?>();
        var presented = false;
        if (native) {
          const bridge = MethodChannel('buzz/profile_text_editor');
          final messenger = tester.binding.defaultBinaryMessenger;
          if (lookupError != null) {
            // Let iOS create the toast's composition layer.
            messenger.setMockMethodCallHandler(
              SystemChannels.platform_views,
              (_) async => null,
            );
          }
          messenger.setMockMethodCallHandler(bridge, (call) async {
            if (canvas && call.method == 'presentChannel') {
              return {
                'action': 'canvas',
                'name': name,
                'description': description,
              };
            }
            if (presented) return null;
            presented = true;
            return submission.future;
          });
          addTearDown(() => messenger.setMockMethodCallHandler(bridge, null));
        }
        if (message) {
          final bubble = find.text('The plan', findRichText: true).first;
          final pane = ConversationPaneScope.maybeOf(tester.element(bubble))!;
          await tester.longPress(bubble);
          await app.settle();
          await tap(find.text('Edit message'));
          await tester.enterText(field('message-edit-field'), body);
          // Home must still refuse to replace this chat under a changed edit.
          expect(pane.open(_otherChannel, (_) => const SizedBox()), isFalse);
        } else {
          if (native) {
            tester
                .widget<IosNavigationBar>(find.byType(IosNavigationBar).last)
                .onTitlePressed!();
            await app.settle();
          } else {
            await tap(find.byTooltip('Open conversation details'));
          }
          await tap(
            rename ? find.text('Rename') : field('channel-details-edit-action'),
          );
          if (native) {
            expect(presented, isTrue);
          } else if (rename) {
            await tester.enterText(field('text-editor-input'), name);
          } else {
            await tester.enterText(field('manage-channel-name'), name);
            await tester.enterText(
              field('manage-channel-description'),
              description,
            );
            if (canvas) {
              await tap(field('manage-channel-canvas'));
              await tester.enterText(field('text-editor-input'), body);
            }
          }
        }
        await app.settle();
        final query = lookup
            ? phone.other.holdQuery(
                matching: (f) => f['#d']?.contains(_otherChannel) == true,
              )
            : null;
        pendingPushNotificationLink.value = MessageDeepLink(
          communityId: phone.second.id,
          channelId: _otherChannel,
          messageId: phone.elsewhere.id,
        );
        await app.settle(const Duration(seconds: 1));
        expect(
          phone.container.read(activeCommunityProvider).value?.id,
          phone.second.id,
        );
        if (query != null) {
          app.expectSees(['Opening conversation']);
        } else {
          app.expectSees([phone.elsewhere.content]);
        }
        if (native) {
          submission.complete(
            rename
                ? name
                : canvas
                ? body
                : {
                    // Tapping Canvas also returns the pending details draft.
                    'action': scenario == 'iOS lookup canvas action'
                        ? 'canvas'
                        : 'save',
                    'name': name,
                    'description': description,
                  },
          );
          if (query != null) {
            await app.settle(const Duration(milliseconds: 400));
            app.expectSees(['Opening conversation']);
            if (scenario.contains('return')) {
              // Returning interrupts B's lookup. Save the submitted value in A.
              await phone.switchTo(phone.first);
              query.complete();
              await app.settle();
              expect(find.text('Switch to first'), findsNothing);
              final edit = app.relay.published.singleWhere(
                (event) => event.kind == EventKind.nip29EditMetadata,
              );
              expect(edit.getTagValue('name'), name);
              if (!rename) expect(edit.getTagValue('about'), description);
              expect(
                phone.other.published.where(
                  (event) => event.kind == EventKind.nip29EditMetadata,
                ),
                isEmpty,
              );
              await app.quit();
              return;
            }
            if (scenario == 'iOS lookup missing') {
              phone.other.stored.removeWhere((event) => event.kind == 39000);
            } else if (scenario == 'iOS lookup failed') {
              phone.other.failQuery(
                (f) => f['#d']?.contains(_otherChannel) == true,
              );
            }
            query.complete();
          }
          await app.settle();
        } else {
          await app.back();
        }
        if (lookup && lookupError == null) {
          // The notification destination is underneath the recovery sheet.
          expect(
            find.text(phone.elsewhere.content, findRichText: true),
            findsOneWidget,
          );
        }
        app.expectSees([_notice]);
        final button = find.text('Switch to first').hitTestable();
        expect(button, findsOneWidget, reason: app.screen.toString());
        if (lookupError != null) {
          app.expectSees([lookupError]);
          // The app overlay sits above the navigator and its recovery sheet.
          expect(
            Overlay.of(tester.element(find.text(lookupError))),
            same(Overlay.of(tester.element(button), rootOverlay: true)),
          );
        }
        if (scenario == 'removed') {
          // An invalid active ID would make startup pick the first remaining
          // membership. Ensure that would be a different account.
          await storage.saveAll([
            phone.first,
            Community.create(
              name: 'third',
              relayUrl: 'https://third.test',
              nsec: phone.first.nsec,
            ),
            phone.second,
          ]);
          phone.container.invalidate(communityListProvider);
          await app.settle();
          final gate = Completer<void>();
          final queue = phone.container.read(communityTransitionProvider);
          unawaited(queue.runExclusive(() => gate.future));
          var removed = false;
          unawaited(
            phone.container
                .read(communityListProvider.notifier)
                .removeCommunity(phone.first.id)
                .then((_) => removed = true),
          );
          await tester.pump();
          await tester.tap(button);
          await tester.pump();
          expect(
            tester
                .widget<FilledButton>(
                  find.widgetWithText(FilledButton, 'Switch to first'),
                )
                .onPressed,
            isNull,
          );
          gate.complete();
          await phone.waitForDisk(() => removed);
          await queue.runExclusive(() async {});
          await app.settle();
          expect(await storage.loadActiveId(), phone.second.id);
          expect(find.text('Switch to first'), findsNothing);
          expect(tester.takeException(), isNull);
        } else {
          if (scenario == 'phone') {
            storage.failRead = true;
            await tap(button);
            app.expectSees(['Couldn’t switch communities. Try again.']);
            storage.failRead = false;
          }
          await tap(button);
          expect(
            phone.container.read(activeCommunityProvider).value?.id,
            phone.first.id,
          );
          if (message) {
            expect(read('message-edit-field'), body);
            await tap(find.text('Save'));
            expect(
              app.relay.published
                  .singleWhere((e) => e.kind == EventKind.streamMessageEdit)
                  .content,
              body,
            );
          } else {
            if (rename) {
              expect(read('text-editor-input'), name);
              await tap(field('text-editor-save'));
            } else {
              if (canvas) {
                expect(read('text-editor-input'), body);
                await tap(field('text-editor-save'));
                expect(
                  app.relay.published
                      .singleWhere((e) => e.kind == 40100)
                      .content,
                  body,
                );
              }
              expect(read('manage-channel-name'), name);
              expect(read('manage-channel-description'), description);
              await tap(field('manage-channel-save-details'));
            }
            final edit = app.relay.published.singleWhere(
              (e) => e.kind == EventKind.nip29EditMetadata,
            );
            expect(edit.getTagValue('name'), name);
            if (!rename) expect(edit.getTagValue('about'), description);
          }
        }
        expect(
          phone.other.published.where(
            (event) => jsonEncode(event.tags).contains(_channel),
          ),
          isEmpty,
        );
        await app.quit();
      },
      variant: TargetPlatformVariant.only(
        native ? TargetPlatform.iOS : TargetPlatform.android,
      ),
    );
  }
}

void _coveredEditorJourneys() {
  for (final editor in ['details', 'rename', 'canvas', 'message']) {
    for (final lookup in [false, true]) {
      testWidgets('notification survives $editor save (lookup: $lookup)', (
        tester,
      ) async {
        final phone = await _Phone.start(
          tester,
          _Open.channel,
          owner: true,
          solo: editor == 'rename',
          listSize: const Size(1024, 768),
        );
        final app = phone.app;
        final relay = app.relay;
        Finder field(String key) => find.byKey(ValueKey(key));
        Future<void> tap(Finder button) async {
          await tester.ensureVisible(button);
          await tester.tap(button);
          await app.settle(const Duration(milliseconds: 500));
        }

        final message = editor == 'message';
        final canvas = editor == 'canvas';
        final details = editor == 'details';
        if (message) {
          await tester.longPress(
            find.text('The plan', findRichText: true).first,
          );
          await app.settle();
          await tap(find.text('Edit message'));
        } else {
          await tap(find.byTooltip('Open conversation details'));
          await tap(
            editor == 'rename'
                ? find.text('Rename')
                : field('channel-details-edit-action'),
          );
          if (canvas) await tap(field('manage-channel-canvas'));
        }
        final input = field(
          message
              ? 'message-edit-field'
              : details
              ? 'manage-channel-name'
              : 'text-editor-input',
        );
        final sheet = ModalRoute.of(tester.element(input))!;
        await tester.enterText(input, 'Updated');
        await tester.pump();
        final ok = relay.holdOk();
        final save = message
            ? find.text('Save')
            : field(
                details ? 'manage-channel-save-details' : 'text-editor-save',
              );
        // Message edits normally close on submit. Also exercise a Save
        // callback dispatched just as the lookup takes the foreground.
        final lateSave = message && lookup
            ? tester
                  .widget<FilledButton>(
                    find.widgetWithText(FilledButton, 'Save'),
                  )
                  .onPressed!
            : null;
        if (lateSave == null) await tap(save);
        final kind = message
            ? EventKind.streamMessageEdit
            : canvas
            ? 40100
            : EventKind.nip29EditMetadata;
        expect(sheet.isActive, !message || lateSave != null);
        final note = relay.sign(
          kind: EventKind.streamMessage,
          tags: [
            ['h', _otherChannel],
          ],
          content: 'Another conversation',
        );
        relay.seed([
          relay.sign(
            kind: 39000,
            tags: [
              ['d', _otherChannel],
              ['name', 'lobby'],
              ['t', 'stream'],
              ['public'],
            ],
          ),
          note,
        ]);
        final query = lookup
            ? relay.holdQuery(
                matching: (f) => f['#d']?.contains(_otherChannel) == true,
              )
            : null;
        pendingPushNotificationLink.value = MessageDeepLink(
          communityId: phone.first.id,
          channelId: _otherChannel,
          messageId: note.id,
        );
        await app.settle(const Duration(seconds: 1));
        app.expectSees([lookup ? 'Opening conversation' : note.content]);
        if (lateSave != null) {
          lateSave();
          await tester.pump();
          expect(sheet.isActive, isFalse);
        }
        expect(
          relay.published.where((event) => event.kind == kind),
          hasLength(1),
        );
        ok.complete();
        await app.settle(const Duration(seconds: 1));
        expect(sheet.isActive, isFalse);
        if (details) expect(await sheet.popped, isFalse);
        if (query != null) {
          app.expectSees(['Opening conversation']);
          query.complete();
          await app.settle();
        }
        app.expectSees([note.content]);
        await app.back();
        expect(input, findsNothing);
        if (canvas) expect(field('manage-channel-name'), findsOneWidget);
        await app.quit();
      }, variant: TargetPlatformVariant.only(TargetPlatform.android));
    }
  }
}
