part of '../cross_community_send_test.dart';

void _pausedEditorJourneys() {
  for (final scenario in [
    'iOS recovery',
    'phone',
    'tablet',
    'tablet canvas',
    'tablet rename',
    'tablet message',
    'removed',
  ]) {
    final native = scenario == 'iOS recovery';
    testWidgets(
      'paused editor returns through the sheet ($scenario)',
      (tester) async {
        final tablet = scenario.startsWith('tablet');
        final canvas = scenario == 'tablet canvas';
        final message = scenario == 'tablet message';
        final rename = scenario == 'tablet rename';
        final storage = _LeaseStorage();
        final phone = await _Phone.start(
          tester,
          _Open.channel,
          owner: true,
          solo: rename,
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
          messenger.setMockMethodCallHandler(bridge, (call) async {
            if (call.method != 'presentChannel' || presented) return null;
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
        pendingPushNotificationLink.value = MessageDeepLink(
          communityId: phone.second.id,
          channelId: _otherChannel,
          messageId: phone.elsewhere.id,
        );
        await app.settle();
        expect(
          phone.container.read(activeCommunityProvider).value?.id,
          phone.second.id,
        );
        app.expectSees([phone.elsewhere.content]);
        if (native) {
          submission.complete({
            'action': 'save',
            'name': name,
            'description': description,
          });
          await app.settle();
        } else {
          await app.back();
        }
        app.expectSees([_notice]);
        final button = find.text('Switch to first').hitTestable();
        expect(button, findsOneWidget, reason: app.screen.toString());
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
