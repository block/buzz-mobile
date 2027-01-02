part of '../compose_bar_test.dart';

class _DeferredStartDictationRecorder extends _FakeVoiceNoteRecorder {
  final ready = Completer<void>();
  @override
  Future<void> start() async {
    await ready.future;
    await super.start();
  }
}

class _ComposerSpeechFiles extends ComposerTranscriptionFiles {
  int nextId = 0;
  bool rejectRetention = false;
  bool rejectDeletion = false;
  bool rejectSourceDeletion = false;
  int retainCalls = 0;
  Completer<void>? finishRetention;
  final deleted = <String>[];
  @override
  Future<String> retain(
    String source,
    Future<void> Function(String) reserve,
  ) async {
    retainCalls++;
    await finishRetention?.future;
    if (rejectRetention) throw StateError('Storage unavailable');
    final copy = '$source.${nextId++}.saved';
    await reserve(copy);
    return copy;
  }

  @override
  Future<void> delete(String path) async {
    if ((rejectDeletion && path.endsWith('.saved')) ||
        (rejectSourceDeletion && !path.endsWith('.saved'))) {
      throw StateError('Delete failed');
    }
    deleted.add(path);
  }
}

class _FinalDictationRecorder extends _FakeVoiceNoteRecorder {
  @override
  Future<VoiceNoteRecording> stop() async {
    final source = await super.stop();
    return VoiceNoteRecording(
      file: source.file,
      duration: source.duration,
      waveform: source.waveform,
      finalTranscript: 'Final words.',
    );
  }
}

class _DeferredStopDictationRecorder extends _FakeVoiceNoteRecorder {
  final finishStop = Completer<void>();
  @override
  Future<VoiceNoteRecording> stop() async {
    await finishStop.future;
    return super.stop();
  }
}

class _ComposerSpeechPrefs extends Fake implements SharedPreferences {
  _ComposerSpeechPrefs(this.delegate);

  final SharedPreferences delegate;
  Completer<void>? holdNextDraftWrite;
  bool rejectDraftWrites = false;
  bool rejectNextDraftWrite = false;
  bool rejectRecoveryWrites = false;
  bool rejectRetainedWrites = false;
  bool rejectRemoval = false;
  bool rejectCleanupRemoval = false;
  final hiddenKeys = <String>{};
  final cachedWrites = <String, String>{};
  int removalCalls = 0;
  int draftWrites = 0;

  @override
  Future<void> reload() async {
    hiddenKeys.clear();
    cachedWrites.clear();
    await delegate.reload();
  }

  @override
  String? getString(String key) => hiddenKeys.contains(key)
      ? null
      : cachedWrites[key] ?? delegate.getString(key);
  @override
  bool? getBool(String key) => delegate.getBool(key);
  @override
  List<String>? getStringList(String key) => delegate.getStringList(key);
  @override
  Set<String> getKeys() => delegate.getKeys();
  @override
  Future<bool> remove(String key) async {
    if (rejectCleanupRemoval &&
        key.startsWith('composer_transcription_cleanup:')) {
      hiddenKeys.add(key);
      return false;
    }
    if (key.startsWith('composer_transcription:')) {
      removalCalls++;
      if (rejectRemoval) {
        hiddenKeys.add(
          key,
        ); // Model SharedPreferences cache-before-platform behavior.
        return false;
      }
    }
    return delegate.remove(key);
  }

  @override
  Future<bool> setString(String key, String value) async {
    if (key.startsWith('compose_drafts_v1:')) draftWrites++;
    if (key.startsWith('compose_drafts_v1:') && holdNextDraftWrite != null) {
      final hold = holdNextDraftWrite!;
      holdNextDraftWrite = null;
      await hold.future;
    }
    if (rejectNextDraftWrite && key.startsWith('compose_drafts_v1:')) {
      rejectNextDraftWrite = false;
      cachedWrites[key] = value;
      return false;
    }
    if ((rejectDraftWrites && key.startsWith('compose_drafts_v1:')) ||
        (rejectRecoveryWrites && key.startsWith('composer_transcription:')) ||
        (rejectRetainedWrites &&
            key.startsWith('composer_transcription:') &&
            !value.startsWith('pending-source:'))) {
      cachedWrites[key] = value;
      return false;
    }
    cachedWrites.remove(key);
    return delegate.setString(key, value);
  }
}

class _ComposerSpeech implements DeviceTranscription {
  Completer<String> result = Completer<String>();
  Completer<void> started = Completer<void>();
  Completer<void> cancelled = Completer<void>();
  Completer<void>? finishCancelling;
  bool available = true;
  @override
  Future<bool> isAvailable() async => available;
  @override
  Future<void> prepare() async {}
  @override
  Future<String> transcribe(String path) {
    started.complete();
    return result.future;
  }

  @override
  Future<void> cancel() async {
    if (!cancelled.isCompleted) cancelled.complete();
    await finishCancelling?.future;
  }

  void reset() {
    result = Completer<String>();
    started = Completer<void>();
    cancelled = Completer<void>();
    finishCancelling = null;
  }
}

class _PartialRecorder extends _FakeVoiceNoteRecorder {
  @override
  Future<VoiceNoteRecording> stop() async {
    final source = await super.stop();
    return VoiceNoteRecording(
      file: source.file,
      duration: source.duration,
      waveform: source.waveform,
      partialRecording: true,
    );
  }
}

void dictationControlsTests() {
  dictationSubmissionTests();
  testWidgets(
    'Send requires fresh confirmation when text changes during recognition',
    (tester) async {
      final speech = _ComposerSpeech();
      final sent = <String>[];
      await tester.pumpWidget(
        _buildComposeBar(
          uploadService: _FakeVoiceNoteUploadService(),
          voiceNoteRecorderFactory: _FakeVoiceNoteRecorder.new,
          overrides: [
            composerTranscriptionFilesProvider.overrideWithValue(
              _ComposerSpeechFiles(),
            ),
            deviceTranscriptionProvider.overrideWithValue(() => speech),
          ],
          onSend: (text, _, {mediaTags = const []}) async => sent.add(text),
        ),
      );
      await tester.pumpAndSettle();
      await _expandComposer(tester);
      final controller = tester
          .widget<TextField>(find.byType(TextField))
          .controller!;
      await _tapComposerControl(tester, 'Dictate');
      await tester.pumpAndSettle();
      await _tapComposerControl(tester, 'Send');
      await tester.pump();
      await tester.pump();
      expect(speech.started.isCompleted, isTrue);
      controller.text = 'Later edit.';
      speech.result.complete('Dictated.');
      await tester.pumpAndSettle();
      expect(sent, isEmpty);
      expect(controller.text, 'Later edit. Dictated.');
      await _tapComposerControl(tester, 'Send');
      await tester.pumpAndSettle();
      expect(sent, ['Later edit. Dictated.']);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );

  for (final action in ['Stop recording', 'Send']) {
    testWidgets(
      'write failure on $action keeps partial audio for manual recovery',
      (tester) async {
        final files = _ComposerSpeechFiles();
        final speech = _ComposerSpeech();
        final sent = <String>[];
        await tester.pumpWidget(
          _buildComposeBar(
            uploadService: _FakeVoiceNoteUploadService(),
            voiceNoteRecorderFactory: () => _PartialRecorder(),
            overrides: [
              composerTranscriptionFilesProvider.overrideWithValue(files),
              deviceTranscriptionProvider.overrideWithValue(() => speech),
            ],
            onSend: (text, _, {mediaTags = const []}) async => sent.add(text),
          ),
        );
        await tester.pumpAndSettle();
        await _tapComposerControl(tester, 'Dictate');
        await tester.pumpAndSettle();
        await _tapComposerControl(tester, action);
        await tester.pumpAndSettle();
        expect(files.retainCalls, 1);
        expect(find.textContaining('Recording incomplete'), findsOneWidget);
        expect(speech.started.isCompleted, isFalse);
        expect(sent, isEmpty);
        speech.result.complete('Recovered words.');
        await tester.tap(find.text('Retry'));
        await tester.pumpAndSettle();
        expect(find.text('Recovered words.'), findsOneWidget);
        expect(sent, isEmpty);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    );
  }

  testWidgets('collapsed empty composer keeps Send bright during mic startup', (
    tester,
  ) async {
    final recorder = _DeferredStartDictationRecorder();
    final speech = _ComposerSpeech();
    await tester.pumpWidget(
      _buildComposeBar(
        onSend: (_, _, {mediaTags = const []}) async => fail('Unexpected send'),
        uploadService: _FakeVoiceNoteUploadService(),
        voiceNoteRecorderFactory: () => recorder,
        overrides: [
          composerTranscriptionFilesProvider.overrideWithValue(
            _ComposerSpeechFiles(),
          ),
          deviceTranscriptionProvider.overrideWithValue(() => speech),
        ],
      ),
    );
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('collapsed-composer-input')),
      findsOneWidget,
    );
    expect(find.byTooltip('Send'), findsNothing);
    await _tapComposerControl(tester, 'Dictate');
    await tester.pump();
    final send = find.byWidgetPredicate(
      (w) =>
          w is IosGlassNavigationButton &&
          w.icon == IosGlassNavigationIcon.send,
    );
    final element = tester.element(send);
    for (var i = 1; i <= 5; i++) {
      await tester.pump(const Duration(milliseconds: 40));
      expect(
        tester.widget<IosGlassNavigationButton>(send).onPressed,
        isNotNull,
      );
      expect(find.byTooltip('Send').hitTestable(), findsNothing);
      final expected = Curves.easeOutCubic.transform((i / 4).clamp(0.0, 1.0));
      for (final label in ['Stop recording', 'Send']) {
        final target = find.byTooltip(label);
        final fade = find
            .ancestor(of: target, matching: find.byType(FadeTransition))
            .first;
        final scale = find
            .ancestor(of: target, matching: find.byType(ScaleTransition))
            .first;
        expect(
          tester.widget<FadeTransition>(fade).opacity.value,
          closeTo(expected, 0.001),
        );
        expect(
          tester.widget<ScaleTransition>(scale).scale.value,
          closeTo(expected, 0.001),
        );
      }
    }
    recorder.ready.complete();
    await tester.pumpAndSettle();
    expect(tester.element(send), same(element));
    expect(find.byTooltip('Send').hitTestable(), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));
  testWidgets(
    'Stop and Send reuse finalized live text without file recognition',
    (tester) async {
      final speech = _ComposerSpeech();
      final files = _ComposerSpeechFiles()..finishRetention = Completer<void>();
      final sent = <String>[];
      await tester.pumpWidget(
        _buildComposeBar(
          uploadService: _FakeVoiceNoteUploadService(),
          voiceNoteRecorderFactory: () => _FinalDictationRecorder(),
          overrides: [
            composerTranscriptionFilesProvider.overrideWithValue(files),
            deviceTranscriptionProvider.overrideWithValue(() => speech),
          ],
          onSend: (text, _, {mediaTags = const []}) async => sent.add(text),
        ),
      );
      await tester.pumpAndSettle();
      await _expandComposer(tester);
      await tester.pumpAndSettle();
      (double, double) motion(String label) {
        final target = find.byTooltip(label);
        final fade = find
            .ancestor(of: target, matching: find.byType(FadeTransition))
            .first;
        final scale = find
            .ancestor(of: target, matching: find.byType(ScaleTransition))
            .first;
        return (
          tester.widget<FadeTransition>(fade).opacity.value,
          tester.widget<ScaleTransition>(scale).scale.value,
        );
      }

      double micOffset() =>
          tester.getCenter(find.byTooltip('Send')).dx -
          tester.getCenter(find.byIcon(BuzzIcons.mic)).dx;
      final reference = <((double, double), double)>[];
      await tester.enterText(find.byType(TextField), 'a');
      await tester.pump();
      for (var i = 0; i < 3; i++) {
        await tester.pump(const Duration(milliseconds: 40));
        reference.add((motion('Send'), micOffset()));
      }
      expect(reference.first.$1.$1, inExclusiveRange(0, 1));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), '');
      await tester.pumpAndSettle();
      await _tapComposerControl(tester, 'Dictate');
      await tester.pump();
      for (final (appearance, offset) in reference) {
        await tester.pump(const Duration(milliseconds: 40));
        expect(motion('Send'), appearance);
        expect(motion('Stop recording'), appearance);
        expect(offset, greaterThan(0));
        if (appearance == reference.first.$1) {
          expect(micOffset(), closeTo(0, 0.01));
        } else {
          expect(find.byIcon(BuzzIcons.mic), findsNothing);
        }
      }
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('voice-note-recorder')));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Stop recording'));
      await tester.pumpAndSettle();
      expect(find.text('Final words.'), findsOneWidget);
      expect(find.text('Transcribing'), findsNothing);
      files.finishRetention!.complete();
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      final exit = find.byKey(const ValueKey('voice-note-recorder-stop'));
      final fade = find
          .ancestor(of: exit, matching: find.byType(FadeTransition))
          .first;
      expect(
        tester.widget<FadeTransition>(fade).opacity.value,
        closeTo(0.5, 0.001),
      );
      await tester.pumpAndSettle();
      expect(exit, findsNothing);
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        'Final words.',
      );
      expect(sent, isEmpty);
      await _tapComposerControl(tester, 'Dictate');
      await tester.pumpAndSettle();
      await _tapComposerControl(tester, 'Send');
      await tester.pumpAndSettle();
      expect(sent, ['Final words. Final words.']);
      expect(speech.started.isCompleted, isFalse);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );

  testWidgets('live dictation expands and sends the final draft once', (
    tester,
  ) async {
    final speech = _ComposerSpeech();
    final sent = <String>[];
    final delivery = Completer<void>();
    await tester.pumpWidget(
      _buildComposeBar(
        uploadService: _FakeVoiceNoteUploadService(),
        voiceNoteRecorderFactory: () => _FakeVoiceNoteRecorder(),
        overrides: [
          composerTranscriptionFilesProvider.overrideWithValue(
            _ComposerSpeechFiles(),
          ),
          deviceTranscriptionProvider.overrideWithValue(() => speech),
        ],
        onSend: (text, _, {mediaTags = const []}) async {
          sent.add(text);
          await delivery.future;
        },
      ),
    );
    await tester.pumpAndSettle();
    await _expandComposer(tester);
    await tester.enterText(find.byType(TextField), 'Already typed.');
    await tester.pumpAndSettle();
    await _tapComposerControl(tester, 'Dictate');
    await tester.pumpAndSettle();
    final stop = find.byTooltip('Stop recording');
    final send = find.byWidgetPredicate(
      (w) =>
          w is IosGlassNavigationButton &&
          w.icon == IosGlassNavigationIcon.send &&
          w.semanticLabel == 'Send',
    );
    expect(tester.getTopLeft(send).dx - tester.getTopRight(stop).dx, 8);
    expect(tester.getSize(stop), const Size.square(32));
    expect(tester.getSize(send), tester.getSize(stop));
    final row = find.byKey(const ValueKey('voice-note-recorder'));
    double height() => tester
        .getSize(find.ancestor(of: row, matching: find.byType(Column)).first)
        .height;
    final collapsed = height();
    await tester.tap(row);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 16));
    await tester.pump(const Duration(milliseconds: 84));
    final opening = height();
    await tester.pumpAndSettle();
    expect(opening, greaterThan(collapsed));
    expect(opening, lessThan(height()));
    final expanded = height();
    await tester.tap(find.text('Listening…'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 16));
    await tester.pump(const Duration(milliseconds: 84));
    expect(height(), greaterThan(collapsed));
    expect(height(), lessThan(expanded));
    await tester.pumpAndSettle();
    expect(height(), collapsed);
    expect(find.text('Listening…'), findsNothing);
    await _tapComposerControl(tester, 'Send');
    await tester.pumpAndSettle();
    expect(sent, isEmpty);
    expect(find.text('Sending…'), findsNothing);
    expect(find.text('Transcribing'), findsOneWidget);
    expect(find.byTooltip('Discard transcription'), findsOneWidget);
    final navigator = Navigator.of(tester.element(find.byType(ComposeBar)));
    unawaited(
      navigator.push(MaterialPageRoute<void>(builder: (_) => const Scaffold())),
    );
    await tester.pumpAndSettle();
    navigator.pop();
    await tester.pumpAndSettle();
    expect(find.text('Transcribing'), findsOneWidget);
    expect(find.byTooltip('Dictate'), findsNothing);
    expect(find.byType(TextField), findsNothing);
    speech.result.complete('Last words.');
    await tester.pumpAndSettle();
    expect(find.text('Sending…'), findsNothing);
    expect(find.text('Message'), findsOneWidget);
    expect(find.textContaining('Last words.'), findsNothing);
    delivery.complete();
    await tester.pumpAndSettle();
    expect(sent, ['Already typed. Last words.']);

    speech.reset();
    await _tapComposerControl(tester, 'Dictate');
    await tester.pumpAndSettle();
    await _tapComposerControl(tester, 'Send');
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Discard transcription'));
    await tester.pumpAndSettle();
    expect(speech.cancelled.isCompleted, isTrue);
    speech.result.complete('Discarded.');
    await tester.pumpAndSettle();
    expect(sent, ['Already typed. Last words.']);
    expect(find.byTooltip('Dictate'), findsOneWidget);

    // An unsuccessful Send must not re-arm itself when the user retries.
    speech.reset();
    await _tapComposerControl(tester, 'Dictate');
    await tester.pumpAndSettle();
    await _tapComposerControl(tester, 'Send');
    await tester.pumpAndSettle();
    speech.result.complete('');
    await tester.pumpAndSettle();
    expect(find.text('Retry'), findsOneWidget);
    speech.reset();
    await tester.tap(find.text('Retry'));
    await tester.pump();
    speech.result.complete('Review this.');
    await tester.pumpAndSettle();
    expect(sent, ['Already typed. Last words.']);
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      'Review this.',
    );
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets(
    'microphone keeps recording controls and inserts a retryable transcript',
    (tester) async {
      final speech = _ComposerSpeech()..available = false;
      final files = _ComposerSpeechFiles();
      final prefs = _ComposerSpeechPrefs(_testPrefs);
      _testPrefs = prefs;
      final upload = _FakeVoiceNoteUploadService();
      final deferred = _DeferredStartDictationRecorder();
      var captures = 0;
      var sends = 0;
      Widget composer({String? thread}) => _buildComposeBar(
        uploadService: upload,
        threadHeadId: thread,
        voiceNoteRecorderFactory: () {
          captures++;
          if (captures == 1) return deferred;
          return _FakeVoiceNoteRecorder();
        },
        overrides: [
          composerTranscriptionFilesProvider.overrideWithValue(files),
          deviceTranscriptionProvider.overrideWithValue(() => speech),
        ],
        onSend: (_, _, {mediaTags = const []}) async {
          sends++;
        },
      );
      await tester.pumpWidget(composer());
      await tester.pumpAndSettle();
      final surface = find.byKey(const ValueKey('composer-concentric-surface'));
      final restingWidth = tester.getSize(surface).width;
      await _tapComposerControl(tester, 'Dictate');
      await tester.pumpAndSettle();
      expect(captures, 0);
      expect(
        find.text('Dictation isn’t available on this device or language.'),
        findsOneWidget,
      );
      speech.available = true;
      await _expandComposer(tester);
      await tester.enterText(find.byType(TextField), 'Already typed.');
      tester.widget<TextField>(find.byType(TextField)).controller!.selection =
          const TextSelection.collapsed(offset: 2);
      await tester.pumpAndSettle();
      tester.view.viewInsets = const FakeViewPadding(bottom: 280);
      addTearDown(tester.view.resetViewInsets);
      await tester.pumpAndSettle();
      final editorStyle = tester
          .widget<TextField>(find.byType(TextField))
          .style;
      final draftWidth = tester.getSize(surface).width;
      final micX = tester.getCenter(find.byTooltip('Dictate')).dx;
      final nativeSend = find.byWidgetPredicate(
        (w) =>
            w is IosGlassNavigationButton &&
            w.icon == IosGlassNavigationIcon.send &&
            w.semanticLabel == 'Send',
      );
      final original = tester.element(nativeSend);
      final sendElement = tester.element(find.byTooltip('Send'));
      final initialHeight = tester.getSize(surface).height;
      final heights = <double>[];
      await _tapComposerControl(tester, 'Dictate');
      await tester.pump();
      for (final inset in [280.0, 180.0, 80.0, 0.0]) {
        tester.view.viewInsets = FakeViewPadding(bottom: inset);
        await tester.pump(const Duration(milliseconds: 50));
        expect(find.byTooltip('Dictate').hitTestable(), findsNothing);
        expect(tester.getCenter(find.byTooltip('Stop recording')).dx, micX);
        expect(tester.getSize(surface).width, draftWidth);
        expect(tester.element(find.byTooltip('Send')), same(sendElement));
        expect(tester.element(nativeSend), same(original));
        expect(
          tester.widget<IosGlassNavigationButton>(nativeSend).onPressed,
          isNotNull,
        );
        expect(find.byTooltip('Send').hitTestable(), findsNothing);
        heights.add(tester.getSize(surface).height);
        final stop = find.byTooltip('Stop recording');
        final fade = find
            .ancestor(of: stop, matching: find.byType(FadeTransition))
            .first;
        final scale = find
            .ancestor(of: stop, matching: find.byType(ScaleTransition))
            .first;
        final elapsed = heights.length * 50;
        final expected = Curves.easeOutCubic.transform(
          (elapsed / 160).clamp(0.0, 1.0),
        );
        expect(
          tester.widget<FadeTransition>(fade).opacity.value,
          closeTo(expected, 0.001),
        );
        expect(
          tester.widget<ScaleTransition>(scale).scale.value,
          closeTo(expected, 0.001),
        );
      }
      expect(sends, 0);
      deferred.ready.complete();
      await tester.pumpAndSettle();
      expect(find.byTooltip('Send').hitTestable(), findsOneWidget);
      expect(find.byIcon(BuzzIcons.mic), findsNothing);
      expect(heights.first, lessThan(initialHeight));
      expect(heights[1], inExclusiveRange(heights.last, heights.first));
      await tester.tap(find.byKey(const ValueKey('voice-note-recorder')));
      await tester.pumpAndSettle();
      expect(tester.widget<Text>(find.text('Listening…')).style, editorStyle);
      await tester.tap(find.byTooltip('Stop recording'));
      await tester.pump();
      expect(speech.started.isCompleted, isTrue);
      await tester.pump();
      await tester.pumpAndSettle();
      final status = find.text('Transcribing');
      expect(status, findsOneWidget);
      expect(find.byTooltip('Discard recording'), findsNothing);
      expect(
        tester
            .getSize(find.byKey(const ValueKey('composer-concentric-surface')))
            .width,
        restingWidth,
      );
      speech.result.completeError(StateError('Speech service unavailable.'));
      await tester.pump();
      await tester.pumpAndSettle();
      expect(find.text('Retry'), findsOneWidget);
      expect(
        _testPrefs.getKeys().where(
          (key) => key.startsWith('composer_transcription:'),
        ),
        hasLength(1),
      );
      speech.reset();
      await tester.tap(find.text('Retry'));
      await tester.pump();
      expect(speech.started.isCompleted, isTrue);
      prefs.rejectDraftWrites = true;
      speech.result.complete('Meet me at ten.');
      await tester.pumpAndSettle();
      expect(
        find.text('Could not save the draft. Your recording is saved.'),
        findsOneWidget,
      );
      expect(files.deleted.where((path) => path.endsWith('.saved')), isEmpty);
      // Reenter with the same in-memory draft after its write failed.
      await tester.pumpWidget(composer(thread: 'other-thread'));
      await tester.pumpAndSettle();
      await tester.pumpWidget(composer());
      await tester.pumpAndSettle();
      prefs.rejectDraftWrites = false;
      speech.reset();
      await tester.tap(find.text('Retry'));
      await tester.pump();
      await tester.pumpAndSettle();
      expect(speech.started.isCompleted, isFalse);
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        'Already typed. Meet me at ten.',
      );
      expect(find.byTooltip('Remove attachment'), findsNothing);
      expect(sends, 0);
      expect(
        _testPrefs.getKeys().where(
          (key) => key.startsWith('composer_transcription:'),
        ),
        isEmpty,
      );

      // A late recognition belongs to its original conversation, never the new one.
      await tester.enterText(find.byType(TextField), '');
      await tester.pumpAndSettle();
      speech.reset();
      await _tapComposerControl(tester, 'Dictate');
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Stop recording'));
      await tester.pump();
      expect(speech.started.isCompleted, isTrue);
      await tester.pumpWidget(composer(thread: 'another-thread'));
      await tester.pump();
      speech.result.complete('Belongs to the previous draft.');
      await tester.pump();
      await tester.pumpAndSettle();
      await tester.tap(find.text('Message'));
      await tester.pumpAndSettle();
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        isEmpty,
      );
      await tester.pumpWidget(composer());
      await tester.pumpAndSettle();
      expect(find.text('Retry'), findsOneWidget);
      final originalKey = prefs.getKeys().singleWhere(
        (key) => key.startsWith('composer_transcription:'),
      );
      final originalPath = prefs.getString(originalKey)!;
      final threadKey = '$originalKey:another-thread';
      const threadPath = '/tmp/thread-recording.saved';
      await prefs.setString(threadKey, threadPath);

      speech.reset();
      await tester.tap(find.text('Retry'));
      await tester.pump();
      expect(speech.started.isCompleted, isTrue);
      final finishCancelling = speech.finishCancelling = Completer<void>();
      tester
          .widget<ComposerTranscribingLabel>(
            find.byType(ComposerTranscribingLabel),
          )
          .onDismiss!();
      await tester.pump();
      expect(speech.cancelled.isCompleted, isTrue);
      await tester.pumpWidget(composer(thread: 'another-thread'));
      await tester.pump();
      finishCancelling.complete();
      speech.result.complete('Discarded recording.');
      await tester.pumpAndSettle();
      expect(prefs.getString(originalKey), isNull);
      expect(files.deleted, contains(originalPath));
      expect(prefs.getString(threadKey), threadPath);
      expect(files.deleted, isNot(contains(threadPath)));
      expect(find.text('Retry'), findsOneWidget);
      // A Discard that fails at pointer removal leaves the recording to
      // transcribe: Retry recognizes it before any deletion.
      prefs.rejectRemoval = true;
      await tester.tap(find.byTooltip('Discard recording'));
      await tester.pumpAndSettle();
      expect(
        find.text('Could not discard the recording. Try again.'),
        findsOneWidget,
      );
      prefs.rejectRemoval = false;
      speech.reset();
      await tester.tap(find.text('Retry'));
      await tester.pump();
      expect(speech.started.isCompleted, isTrue);
      expect(files.deleted, isNot(contains(threadPath)));
      speech.result.complete('Kept after a failed discard.');
      await tester.pumpAndSettle();
      expect(find.text('Retry'), findsNothing);
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        'Kept after a failed discard.',
      );
      expect(files.deleted, contains(threadPath));
      expect(sends, 0);
      await tester.pumpWidget(const SizedBox.shrink());

      // A reopened conversation shows its agent prefill again, behind the
      // saved recording. Retry appends to it and keeps its exact recipient.
      final viewer = 'f' * 64;
      final agent = 'a' * 64;
      final namesake = 'b' * 64;
      final agentIdentity = RelayConfig(
        baseUrl: 'http://localhost:3000',
        nsec: nostr.Keys.generate().nsec,
      );
      var renamed = false;
      List<String>? recipients;
      Widget agentComposer() => _buildComposeBar(
        currentPubkey: viewer,
        channels: [_makeCurrentChannel()],
        relayConfig: () => _SwitchableRelayConfigNotifier(agentIdentity),
        uploadService: upload,
        voiceNoteRecorderFactory: _FakeVoiceNoteRecorder.new,
        loadMembers: () async => [
          ChannelMember(
            pubkey: agent,
            displayName: renamed ? 'Ranger' : 'Scout',
            role: 'bot',
            joinedAt: DateTime(2025),
          ),
          ChannelMember(
            pubkey: namesake,
            displayName: renamed ? 'Scout' : 'Pat',
            role: 'member',
            joinedAt: DateTime(2025),
          ),
        ],
        prefillScopeMessages: [
          TimelineMessage(
            id: 'own-message-to-agent',
            pubkey: viewer,
            createdAt: 10,
            content: '',
            tags: [
              const ['h', 'channel-1'],
              ['p', agent],
            ],
          ),
        ],
        overrides: [
          composerTranscriptionFilesProvider.overrideWithValue(files),
          deviceTranscriptionProvider.overrideWithValue(() => speech),
        ],
        onSend: (_, mentions, {mediaTags = const []}) async {
          recipients = mentions;
        },
      );
      ComposeDraft? agentDraft() => ProviderScope.containerOf(
        tester.element(find.byType(ComposeBar)),
      ).read(composeDraftsProvider.notifier).draftFor('channel-1');
      speech.reset();
      await tester.pumpWidget(agentComposer());
      await tester.pumpAndSettle();
      // Exercise recovery when the initial prefill was cleared.
      await tester.tap(_collapsedInput);
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), '');
      await tester.pumpAndSettle();
      await _tapComposerControl(tester, 'Dictate');
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Stop recording'));
      await tester.pump();
      speech.result.completeError(StateError('Speech service unavailable.'));
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpWidget(agentComposer());
      await tester.pumpAndSettle();
      expect(agentDraft(), isNull);
      speech.reset();
      await tester.tap(find.text('Retry'));
      await tester.pump();
      await tester.pumpAndSettle();
      final glass = find.byKey(const ValueKey('composer-concentric-surface'));
      final pillElement = tester.element(glass);

      speech.result.complete('Keep the exact recipient.');
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 130));

      expect(find.text('Transcribing'), findsOneWidget);
      await tester.pumpAndSettle();
      expect(tester.element(glass), same(pillElement));

      expect(find.text('Transcribing'), findsNothing);
      expect(agentDraft()?.text, '@Scout Keep the exact recipient.');
      expect(agentDraft()?.mentions.map((m) => (m.start, m.end, m.pubkey)), [
        (0, 6, agent),
      ]);
      expect(agentDraft()?.transcriptionId, endsWith('.saved'));
      // The agent is renamed and another member takes its old name.
      renamed = true;
      ProviderScope.containerOf(
        tester.element(find.byType(ComposeBar)),
      ).invalidate(channelMembersProvider('channel-1'));
      await tester.pumpAndSettle();
      await _tapComposerControl(tester, 'Send');
      await tester.pumpAndSettle();
      expect(recipients, [agent]);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );

  for (final failure in ['copy', 'source-pointer', 'retained-pointer']) {
    testWidgets(
      'retention $failure failure retries before recognition after remount',
      (tester) async {
        final identity = RelayConfig(
          baseUrl: 'http://localhost:3000',
          nsec: nostr.Keys.generate().nsec,
        );
        final speech = _ComposerSpeech();
        final files = _ComposerSpeechFiles()
          ..rejectRetention = failure == 'copy'
          ..rejectDeletion = failure == 'retained-pointer';
        final prefs = _ComposerSpeechPrefs(_testPrefs)
          ..rejectRecoveryWrites = failure == 'source-pointer'
          ..rejectRetainedWrites = failure == 'retained-pointer';
        _testPrefs = prefs;
        Widget composer({String? thread}) => _buildComposeBar(
          threadHeadId: thread,
          relayConfig: () => _SwitchableRelayConfigNotifier(identity),
          uploadService: _FakeVoiceNoteUploadService(),
          onSend: (_, _, {mediaTags = const []}) async {},
          voiceNoteRecorderFactory: _FakeVoiceNoteRecorder.new,
          overrides: [
            composerTranscriptionFilesProvider.overrideWithValue(files),
            deviceTranscriptionProvider.overrideWithValue(() => speech),
          ],
        );
        await tester.pumpWidget(composer());
        await tester.pumpAndSettle();
        await _tapComposerControl(tester, 'Dictate');
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('Stop recording'));
        await tester.pumpAndSettle();
        expect(speech.started.isCompleted, isFalse);
        expect(
          find.text(
            'Recording not safely saved. Retry before closing the app.',
          ),
          findsOneWidget,
        );
        if (failure == 'retained-pointer') {
          expect(files.deleted.where((p) => p.endsWith('.saved')), isEmpty);
          files.rejectDeletion = false;
        }
        expect(files.deleted, isNot(contains('/tmp/voice-note-test.m4a')));
        // A failed copy/replacement pointer has a persisted source journal;
        // recreate the provider container to model restart. A completely failed
        // preferences write can only survive navigation within this session.
        if (failure != 'source-pointer') {
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pumpAndSettle();
          await prefs.reload();
        } else {
          await tester.pumpWidget(composer(thread: 'other-thread'));
          await tester.pumpAndSettle();
        }
        await tester.pumpWidget(composer());
        await tester.pumpAndSettle();
        expect(find.text('Retry'), findsOneWidget);
        if (failure == 'retained-pointer') {
          expect(files.deleted, contains('/tmp/voice-note-test.m4a.0.saved'));
        }
        if (failure == 'copy') {
          // A Discard that fails at pointer removal journals the source while
          // the pending-source pointer still owns it: a restart keeps it.
          prefs.rejectRemoval = true;
          await tester.tap(find.byTooltip('Discard recording'));
          await tester.pumpAndSettle();
          prefs.rejectRemoval = false;
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pumpAndSettle();
          await prefs.reload();
          await tester.pumpWidget(composer());
          await tester.pumpAndSettle();
          expect(files.deleted, isNot(contains('/tmp/voice-note-test.m4a')));
          expect(find.text('Retry'), findsOneWidget);
        }
        files.rejectRetention = false;
        prefs.rejectRecoveryWrites = false;
        prefs.rejectRetainedWrites = false;
        files.rejectSourceDeletion = true;
        final priorCopies = files.retainCalls;
        await tester.tap(find.text('Retry'));
        await tester.pump();
        expect(files.retainCalls, priorCopies + 1);
        expect(speech.started.isCompleted, isTrue);
        final key = prefs.getKeys().singleWhere(
          (k) => k.startsWith('composer_transcription:'),
        );
        expect(prefs.getString(key), endsWith('.saved'));
        speech.result.complete('Recovered once.');
        await tester.pumpAndSettle();
        expect(
          tester.widget<TextField>(find.byType(TextField)).controller!.text,
          'Recovered once.',
        );
        expect(prefs.getString(key), isNull);
        const original = '/tmp/voice-note-test.m4a';
        expect(files.deleted, isNot(contains(original)));
        await tester.pumpWidget(const SizedBox.shrink());
        await prefs.reload();
        files.rejectSourceDeletion = false;
        await tester.pumpWidget(composer());
        await tester.pumpAndSettle();
        expect(files.deleted, contains(original));
        expect(find.text('Retry'), findsNothing);
        await tester.pumpWidget(const SizedBox.shrink());
      },
      variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    );
  }

  testWidgets(
    'rebuilding draft provider does not treat failed cached write as durable',
    (tester) async {
      final identity = RelayConfig(
        baseUrl: 'http://localhost:3000',
        nsec: nostr.Keys.generate().nsec,
      );
      final speech = _ComposerSpeech();
      final files = _ComposerSpeechFiles();
      final prefs = _ComposerSpeechPrefs(_testPrefs)..rejectDraftWrites = true;
      _testPrefs = prefs;
      Widget composer() => _buildComposeBar(
        relayConfig: () => _SwitchableRelayConfigNotifier(identity),
        uploadService: _FakeVoiceNoteUploadService(),
        onSend: (_, _, {mediaTags = const []}) async {},
        voiceNoteRecorderFactory: _FakeVoiceNoteRecorder.new,
        overrides: [
          composerTranscriptionFilesProvider.overrideWithValue(files),
          deviceTranscriptionProvider.overrideWithValue(() => speech),
        ],
      );
      await tester.pumpWidget(composer());
      await tester.pumpAndSettle();
      await _tapComposerControl(tester, 'Dictate');
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Stop recording'));
      await tester.pump();
      speech.result.complete('Keep this draft.');
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      // Keep the preferences cache, as when switching accounts and back.
      await tester.pumpWidget(composer());
      await tester.pumpAndSettle();
      speech.reset();
      await tester.tap(find.text('Retry'));
      await tester.pumpAndSettle();
      expect(speech.started.isCompleted, isFalse);
      expect(
        find.text('Could not save the draft. Your recording is saved.'),
        findsOneWidget,
      );
      expect(files.deleted.where((p) => p.endsWith('.saved')), isEmpty);
      prefs.rejectDraftWrites = false;
      await tester.tap(find.text('Retry'));
      await tester.pumpAndSettle();
      await prefs.reload();
      final key = prefs.getKeys().singleWhere(
        (k) => k.startsWith('compose_drafts_v1:'),
      );
      expect(prefs.getString(key), contains('Keep this draft.'));
      expect(files.deleted.where((p) => p.endsWith('.saved')), hasLength(1));
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );

  testWidgets(
    'a retired draft save preserves the next recording after restart',
    (tester) async {
      final speech = _ComposerSpeech();
      final files = _ComposerSpeechFiles();
      final prefs = _ComposerSpeechPrefs(_testPrefs);
      _testPrefs = prefs;
      final identity = RelayConfig(
        baseUrl: 'http://localhost:3000',
        nsec: nostr.Keys.generate().nsec,
      );
      Widget composer(String mount) => _buildComposeBar(
        composeBarKey: mount,
        relayConfig: () => _SwitchableRelayConfigNotifier(identity),
        uploadService: _FakeVoiceNoteUploadService(),
        onSend: (_, _, {mediaTags = const []}) async {},
        voiceNoteRecorderFactory: _FakeVoiceNoteRecorder.new,
        overrides: [
          composerTranscriptionFilesProvider.overrideWithValue(files),
          deviceTranscriptionProvider.overrideWithValue(() => speech),
        ],
      );
      Future<void> dictate() async {
        await _tapComposerControl(tester, 'Dictate');
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('Stop recording'));
        await tester.pump();
      }

      await tester.pumpWidget(composer('first'));
      await tester.pumpAndSettle();
      await dictate();
      final hold = Completer<void>();
      prefs.holdNextDraftWrite = hold;
      speech.result.complete('First');
      await tester.pump();
      expect(prefs.holdNextDraftWrite, isNull);
      await tester.pumpWidget(composer('second'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Discard recording'));
      await tester.pumpAndSettle();
      if (find.byType(TextField).evaluate().isEmpty) {
        await tester.tap(find.text('First'));
        await tester.pumpAndSettle();
      }
      await _tapComposerControl(tester, 'Send');
      await tester.pumpAndSettle();
      speech.reset();
      await dictate();
      final key = prefs.getKeys().singleWhere(
        (key) => key.startsWith('composer_transcription:'),
      );
      final second = prefs.getString(key)!;
      hold.complete();
      speech.result.completeError(StateError('Recognition failed'));
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox.shrink());
      await prefs.reload();
      expect(prefs.getString(key), second);
      expect(files.deleted, isNot(contains(second)));
      await tester.pumpWidget(composer('restart'));
      await tester.pumpAndSettle();
      expect(find.text('Retry'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );
  for (final discard in [false, true]) {
    testWidgets('reopening during retention shares copy, discard: $discard', (
      tester,
    ) async {
      final speech = _ComposerSpeech();
      final finish = Completer<void>();
      final files = _ComposerSpeechFiles()..finishRetention = finish;
      Widget composer({String? thread}) => _buildComposeBar(
        threadHeadId: thread,
        uploadService: _FakeVoiceNoteUploadService(),
        onSend: (_, _, {mediaTags = const []}) async {},
        voiceNoteRecorderFactory: _FakeVoiceNoteRecorder.new,
        overrides: [
          composerTranscriptionFilesProvider.overrideWithValue(files),
          deviceTranscriptionProvider.overrideWithValue(() => speech),
        ],
      );
      await tester.pumpWidget(composer());
      await tester.pumpAndSettle();
      await _tapComposerControl(tester, 'Dictate');
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Stop recording'));
      await tester.pump();
      expect(files.retainCalls, 1);
      await tester.pumpWidget(composer(thread: 'other-thread'));
      await tester.pumpAndSettle();
      await tester.pumpWidget(composer());
      await tester.pumpAndSettle();
      await tester.tap(
        discard ? find.byTooltip('Discard recording') : find.text('Retry'),
      );
      await tester.pump();
      expect(files.retainCalls, 1);
      finish.complete();
      await tester.pump();
      if (!discard) {
        expect(speech.started.isCompleted, isTrue);
        speech.result.complete('Shared recording.');
      }
      await tester.pumpAndSettle();
      expect(files.retainCalls, 1);
      expect(files.deleted.where((p) => p.endsWith('.saved')), hasLength(1));
      expect(find.text('Retry'), findsNothing);
      expect(
        ProviderScope.containerOf(
          tester.element(find.byType(ComposeBar)),
        ).read(composeDraftsProvider.notifier).textFor('channel-1'),
        discard ? null : 'Shared recording.',
      );
      await tester.pumpWidget(const SizedBox.shrink());
    }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));
  }
}
