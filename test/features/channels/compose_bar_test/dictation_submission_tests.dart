part of '../compose_bar_test.dart';

class _InterruptedRecorder extends _PartialRecorder
    implements InterruptibleDictation {
  final failure = Completer<void>();
  @override
  Future<void> get interrupted => failure.future;
}

void dictationSubmissionTests() {
  final ios = TargetPlatformVariant.only(TargetPlatform.iOS);
  testWidgets('iOS draft and dictation controls share the capsule inset', (
    tester,
  ) async {
    final recorder = _FinalDictationRecorder();
    await tester.pumpWidget(
      _buildComposeBar(
        uploadService: _FakeVoiceNoteUploadService(),
        voiceNoteRecorderFactory: () => recorder,
        overrides: [
          deviceTranscriptionProvider.overrideWithValue(_ComposerSpeech.new),
        ],
        onSend: (_, _, {mediaTags = const []}) async {},
      ),
    );
    await tester.pumpAndSettle();
    await _expandComposer(tester);
    await tester.enterText(find.byType(TextField), 'See you tomorrow.');
    await tester.pumpAndSettle();
    final surface = find.byKey(const ValueKey('composer-surface'));
    final send = find.byWidgetPredicate(
      (w) =>
          w is IosGlassNavigationButton &&
          w.icon == IosGlassNavigationIcon.send,
    );
    void checkInsets({required bool recording}) {
      final bar = tester.getRect(surface);
      final button = tester.getRect(send);
      final inset = bar.bottom - button.bottom;
      expect(bar.right - button.right, closeTo(inset, 0.01));
      final adjacent = tester.getRect(
        find.byTooltip(recording ? 'Stop recording' : 'Dictate'),
      );
      expect(button.left - adjacent.right, closeTo(8, 0.01));
      if (recording) {
        final close = tester.getRect(
          find.byKey(const ValueKey('voice-note-recorder-close')),
        );
        expect(close.left - bar.left, closeTo(inset, 0.01));
        expect(close.top - bar.top, closeTo(inset, 0.01));
        expect(close.size, button.size);
        final stop = tester.widget<IconButton>(
          find.widgetWithIcon(IconButton, Icons.stop_rounded),
        );
        expect(stop.style!.side!.resolve({}), BorderSide.none);
        final discard = find.widgetWithIcon(IconButton, BuzzIcons.plus);
        final style = tester.widget<IconButton>(discard).style!;
        final context = tester.element(discard);
        expect(style.foregroundColor!.resolve({}), context.colors.onSurface);
        expect(
          style.backgroundColor!.resolve({}),
          context.buzz.affordanceSelected.withValues(alpha: 0.5),
        );
        final mask = tester.getRect(
          find
              .ancestor(
                of: find.byKey(const ValueKey('voice-note-waveform')),
                matching: find.byType(ShaderMask),
              )
              .first,
        );
        expect(mask.left - close.right, closeTo(8, 0.01));
        expect(adjacent.left - mask.right, closeTo(8, 0.01));
      }
    }

    checkInsets(recording: false);
    await _tapComposerControl(tester, 'Dictate');
    await tester.pumpAndSettle();
    checkInsets(recording: true);
    recorder.emit(0.85);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 35));
    checkInsets(recording: true);
    await _tapComposerControl(tester, 'Discard voice note');
    await tester.pumpAndSettle();
    checkInsets(recording: false);
  }, variant: ios);

  for (final cover in [false, true]) {
    testWidgets(
      'dictation interruption after ${cover ? "route cover" : "Discard"} cannot restore audio',
      (tester) async {
        final recorder = _InterruptedRecorder();
        final files = _ComposerSpeechFiles();
        await tester.pumpWidget(
          _buildComposeBar(
            uploadService: _FakeVoiceNoteUploadService(),
            voiceNoteRecorderFactory: () => recorder,
            overrides: [
              composerTranscriptionFilesProvider.overrideWithValue(files),
              deviceTranscriptionProvider.overrideWithValue(
                _ComposerSpeech.new,
              ),
            ],
            onSend: (_, _, {mediaTags = const []}) async =>
                fail('Cancelled recording sent'),
          ),
        );
        await tester.pumpAndSettle();
        await _tapComposerControl(tester, 'Dictate');
        await tester.pumpAndSettle();
        final discard = find.byTooltip('Discard voice note');
        final navigator = Navigator.of(tester.element(discard));
        if (cover) {
          unawaited(
            navigator.push<void>(
              MaterialPageRoute(builder: (_) => const Scaffold()),
            ),
          );
        } else {
          await tester.tap(discard);
        }
        // Deliver the interruption before the recorder unmounts.
        recorder.failure.complete();
        await tester.idle();
        await tester.pumpAndSettle();
        if (cover) {
          navigator.pop();
          await tester.pumpAndSettle();
        }
        expect(recorder.cancelled, isTrue);
        expect(files.retainCalls, 0);
        expect(find.text('Retry'), findsNothing);
      },
      variant: ios,
    );
  }

  testWidgets('dictation interruption opens recovery without Stop or Send', (
    tester,
  ) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    addTearDown(
      () => messenger.setMockMethodCallHandler(
        SystemChannels.platform_views,
        null,
      ),
    );
    messenger.setMockMethodCallHandler(
      SystemChannels.platform_views,
      (_) async => null,
    );
    final recorder = _InterruptedRecorder();
    final files = _ComposerSpeechFiles()..finishRetention = Completer<void>();
    final speech = _ComposerSpeech();
    await tester.pumpWidget(
      _buildComposeBar(
        disableAnimations: true,
        uploadService: _FakeVoiceNoteUploadService(),
        voiceNoteRecorderFactory: () => recorder,
        overrides: [
          composerTranscriptionFilesProvider.overrideWithValue(files),
          deviceTranscriptionProvider.overrideWithValue(() => speech),
        ],
        onSend: (_, _, {mediaTags = const []}) async =>
            fail('Interrupted audio must not send'),
      ),
    );
    await tester.pumpAndSettle();
    await _tapComposerControl(tester, 'Dictate');
    await tester.pumpAndSettle();
    recorder.failure.complete();
    // The iOS toast waits for its shader before drawing the warning.
    for (var frame = 0; frame < 20; frame++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(find.textContaining('Dictation interrupted'), findsOneWidget);
    files.finishRetention!.complete();
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    expect(files.retainCalls, 1);
    expect(find.textContaining('Recording incomplete'), findsOneWidget);
    expect(speech.started.isCompleted, isFalse);
    speech.result.complete('Saved part.');
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(find.text('Saved part.'), findsOneWidget);
  }, variant: ios);

  for (final change in ['destination', 'hidden draft']) {
    testWidgets('dictation requires confirmation for changed $change', (
      tester,
    ) async {
      var destination = 'Riley/work';
      final files = _ComposerSpeechFiles()..finishRetention = Completer<void>();
      final sent = <String>[];
      await tester.pumpWidget(
        _buildComposeBar(
          destination: () => destination,
          uploadService: _FakeVoiceNoteUploadService(),
          voiceNoteRecorderFactory: _FinalDictationRecorder.new,
          overrides: [
            composerTranscriptionFilesProvider.overrideWithValue(files),
            deviceTranscriptionProvider.overrideWithValue(_ComposerSpeech.new),
          ],
          onSend: (text, _, {mediaTags = const []}) async => sent.add(text),
        ),
      );
      await tester.pumpAndSettle();
      await _expandComposer(tester);
      final editor = tester
          .widget<TextField>(find.byType(TextField))
          .controller!;
      await _tapComposerControl(tester, 'Dictate');
      await tester.pumpAndSettle();
      if (change == 'hidden draft') {
        ProviderScope.containerOf(tester.element(find.byType(ComposeBar)))
            .read(composeDraftsProvider.notifier)
            .save(
              key: composeDraftKey('channel-1'),
              channelId: 'channel-1',
              text: 'Restored.',
            );
        await tester.pumpAndSettle();
      }
      await _tapComposerControl(tester, 'Send');
      await tester.pumpAndSettle();
      if (change == 'destination') destination = 'Riley/home';
      files.finishRetention!.complete();
      await tester.pumpAndSettle();
      expect(sent, isEmpty);
      expect(
        editor.text,
        change == 'destination' ? 'Final words.' : 'Restored. Final words.',
      );
      expect(find.byType(TextField), findsOneWidget);
    }, variant: ios);
  }
  testWidgets(
    'late bound agent prefill requires confirmation after dictation Send',
    (tester) async {
      final viewer = 'f' * 64;
      final agent = 'a' * 64;
      final files = _ComposerSpeechFiles()..finishRetention = Completer<void>();
      final sent = <String>[];
      final service = _FakeVoiceNoteUploadService();
      Widget build(List<TimelineMessage> scope) => _buildComposeBar(
        currentPubkey: viewer,
        channels: [_makeCurrentChannel()],
        members: [
          ChannelMember(
            pubkey: agent,
            displayName: 'Scout',
            role: 'bot',
            joinedAt: DateTime(2025),
          ),
        ],
        prefillScopeMessages: scope,
        uploadService: service,
        voiceNoteRecorderFactory: _FinalDictationRecorder.new,
        overrides: [
          composerTranscriptionFilesProvider.overrideWithValue(files),
          deviceTranscriptionProvider.overrideWithValue(_ComposerSpeech.new),
        ],
        onSend: (text, _, {mediaTags = const []}) async => sent.add(text),
      );
      await tester.pumpWidget(build([]));
      await tester.pumpAndSettle();
      await _tapComposerControl(tester, 'Dictate');
      await tester.pumpAndSettle();
      await _tapComposerControl(tester, 'Send');
      await tester.pumpAndSettle();
      await tester.pumpWidget(
        build([
          TimelineMessage(
            id: 'latest',
            pubkey: viewer,
            createdAt: 10,
            content: '',
            tags: [
              ['h', 'channel-1'],
              ['p', agent],
            ],
          ),
        ]),
      );
      await tester.pumpAndSettle();
      files.finishRetention!.complete();
      await tester.pumpAndSettle();
      expect(sent, isEmpty);
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        '@Scout Final words.',
      );
    },
    variant: ios,
  );

  testWidgets(
    'restored Quick Send draft accepts typing before acknowledgement',
    (tester) async {
      final lookup = Completer<void>();
      final ack = Completer<void>();
      final sent = <String>[];
      await tester.pumpWidget(
        _buildComposeBar(
          uploadService: _FakeVoiceNoteUploadService(),
          voiceNoteRecorderFactory: _FinalDictationRecorder.new,
          overrides: [
            composerTranscriptionFilesProvider.overrideWithValue(
              _ComposerSpeechFiles(),
            ),
            deviceTranscriptionProvider.overrideWithValue(_ComposerSpeech.new),
          ],
          onSend: (text, _, {mediaTags = const []}) async {
            sent.add(text);
            await lookup.future;
            ComposerSendOrigin.didInsertLocalMessage();
            await ack.future;
          },
        ),
      );
      await tester.pumpAndSettle();
      await _tapComposerControl(tester, 'Dictate');
      await tester.pumpAndSettle();
      await _tapComposerControl(tester, 'Send');
      await tester.pumpAndSettle();
      expect(sent, ['Final words.']);
      final drafts = ProviderScope.containerOf(
        tester.element(find.byType(ComposeBar)),
      ).read(composeDraftsProvider.notifier);
      final key = composeDraftKey('channel-1');
      drafts.save(key: key, channelId: 'channel-1', text: 'Restored.');
      await tester.pumpAndSettle();
      lookup.complete();
      await tester.pumpAndSettle();
      expect(find.byType(VoiceNoteComposerRecorder), findsNothing);
      await _expandComposer(tester);
      final field = find.byType(TextField);
      expect(tester.widget<TextField>(field).controller!.text, 'Restored.');
      await tester.enterText(field, 'Restored. New edit.');
      await tester.pumpAndSettle();
      expect(drafts.draftFor(key)?.text, 'Restored. New edit.');
      ack.complete();
      await tester.pumpAndSettle();
      expect(
        tester.widget<TextField>(field).controller!.text,
        'Restored. New edit.',
      );
      expect(drafts.draftFor(key)?.text, 'Restored. New edit.');
      expect(sent, hasLength(1));
    },
    variant: ios,
  );

  for (final live in [true, false]) {
    testWidgets('second dictation can stop before acknowledgement live=$live', (
      tester,
    ) async {
      final insert = Completer<void>();
      final ack = Completer<void>();
      final speech = _ComposerSpeech();
      var recordings = 0;
      final sent = <String>[];
      await tester.pumpWidget(
        _buildComposeBar(
          uploadService: _FakeVoiceNoteUploadService(),
          voiceNoteRecorderFactory: () => ++recordings == 1 && !live
              ? _FakeVoiceNoteRecorder()
              : _FinalDictationRecorder(),
          overrides: [
            composerTranscriptionFilesProvider.overrideWithValue(
              _ComposerSpeechFiles(),
            ),
            deviceTranscriptionProvider.overrideWithValue(() => speech),
          ],
          onSend: (text, _, {mediaTags = const []}) async {
            sent.add(text);
            await insert.future;
            ComposerSendOrigin.didInsertLocalMessage();
            await ack.future;
          },
        ),
      );
      await tester.pumpAndSettle();
      await _tapComposerControl(tester, 'Dictate');
      await tester.pumpAndSettle();
      await _tapComposerControl(tester, 'Send');
      speech.result.complete('File words.');
      await tester.pumpAndSettle();
      expect(sent, [live ? 'Final words.' : 'File words.']);
      final navigator = Navigator.of(tester.element(find.byType(ComposeBar)));
      unawaited(
        navigator.push(
          MaterialPageRoute<void>(builder: (_) => const Scaffold()),
        ),
      );
      await tester.pumpAndSettle();
      navigator.pop();
      await tester.pumpAndSettle();
      expect(
        find.byType(VoiceNoteComposerRecorder),
        live ? findsOneWidget : findsNothing,
      );
      expect(recordings, 1);
      insert.complete();
      await tester.pumpAndSettle();
      await _tapComposerControl(tester, 'Dictate');
      await tester.pumpAndSettle();
      expect(recordings, 2);
      expect(
        tester
            .widget<IosGlassNavigationButton>(
              find.byWidgetPredicate(
                (w) =>
                    w is IosGlassNavigationButton &&
                    w.icon == IosGlassNavigationIcon.send,
              ),
            )
            .onPressed,
        isNull,
      );
      await _tapComposerControl(tester, 'Stop recording');
      await tester.pumpAndSettle();
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        'Final words.',
      );
      ack.complete();
      await tester.pumpAndSettle();
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        'Final words.',
      );
      expect(sent, hasLength(1));
    }, variant: ios);
  }
}
