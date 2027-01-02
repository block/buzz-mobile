part of '../compose_bar_test.dart';

class _TrayPickerService extends _FakeVoiceNoteUploadService {
  int photoOpens = 0;
  @override
  Future<List<XFile>> pickGalleryImages() async {
    photoOpens++;
    return [];
  }
}

void iosControlsTests() {
  setUp(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('buzz/transcription'),
          (call) async => call.method == 'isAvailable' ? true : null,
        );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('buzz/native_attachment_popover'),
          (call) async => false,
        );
  });
  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('buzz/transcription'),
          null,
        );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('buzz/native_attachment_popover'),
          null,
        );
  });
  dictationControlsTests();

  testWidgets(
    'failed recovery removal survives restart without duplicate transcript',
    (tester) async {
      final identity = RelayConfig(
        baseUrl: 'http://localhost:3000',
        nsec: nostr.Keys.generate().nsec,
      );
      final speech = _ComposerSpeech();
      final files = _ComposerSpeechFiles();
      final prefs = _ComposerSpeechPrefs(_testPrefs)..rejectRemoval = true;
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
      speech.result.complete('Only once.');
      await tester.pumpAndSettle();
      final key = prefs.getKeys().singleWhere(
        (k) => k.startsWith('composer_transcription:'),
      );
      final audio = prefs.delegate.getString(key)!;
      expect(files.deleted, isNot(contains(audio)));
      expect(prefs.removalCalls, 1);
      // Retry must issue another durable remove even if a previous call cleared
      // its cache. Then cold-start from persisted draft and recovery state.
      await tester.tap(find.text('Retry'));
      await tester.pumpAndSettle();
      expect(prefs.removalCalls, 2);
      expect(files.deleted, isNot(contains(audio)));
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      await prefs.reload();
      speech.reset();
      prefs.rejectRemoval = false;
      await tester.pumpWidget(composer());
      await tester.pumpAndSettle();
      await tester.tap(find.text('Retry'));
      await tester.pumpAndSettle();
      expect(speech.started.isCompleted, isFalse);
      expect(
        ProviderScope.containerOf(
          tester.element(find.byType(ComposeBar)),
        ).read(composeDraftsProvider.notifier).textFor('channel-1'),
        'Only once.',
      );
      expect(files.deleted, contains(audio));
      await prefs.reload();
      expect(prefs.getString(key), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );

  testWidgets('stopped dictation survives route cover and editor disposal', (
    tester,
  ) async {
    final identity = RelayConfig(
      baseUrl: 'http://localhost:3000',
      nsec: nostr.Keys.generate().nsec,
    );
    final speech = _ComposerSpeech();
    final files = _ComposerSpeechFiles();
    final recorder = _DeferredStopDictationRecorder();
    final recorders = <VoiceNoteRecorder>[_FakeVoiceNoteRecorder(), recorder];
    final sent = <String>[];
    final visible = ValueNotifier(true);
    addTearDown(visible.dispose);
    Widget composer() => _buildComposeBar(
      wrapPage: (page) => ValueListenableBuilder<bool>(
        valueListenable: visible,
        builder: (_, show, _) => show ? page : const SizedBox.shrink(),
      ),
      relayConfig: () => _SwitchableRelayConfigNotifier(identity),
      uploadService: _FakeVoiceNoteUploadService(),
      onSend: (text, _, {mediaTags = const []}) async => sent.add(text),
      voiceNoteRecorderFactory: () => recorders.removeAt(0),
      overrides: [
        composerTranscriptionFilesProvider.overrideWithValue(files),
        deviceTranscriptionProvider.overrideWithValue(() => speech),
      ],
    );
    await tester.pumpWidget(composer());
    await tester.pumpAndSettle();
    // Discard during recognition gives the editor back before the cancelled
    // recognition replies.
    await _tapComposerControl(tester, 'Dictate');
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Stop recording'));
    await tester.pump();
    await tester.pump();
    expect(speech.started.isCompleted, isTrue);
    final stale = speech.result;
    final discard = find.byTooltip('Discard transcription');
    final status = find.text('Transcribing');
    expect(tester.getCenter(discard).dy, tester.getCenter(status).dy);
    expect(
      tester.getRect(discard).left,
      greaterThan(tester.getRect(status).right),
    );
    await tester.tap(discard);
    await tester.pumpAndSettle();
    expect(find.text('Saving recording…'), findsNothing);
    await tester.tap(find.text('Message'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Typed after discarding.');
    await tester.pumpAndSettle();
    await _tapComposerControl(tester, 'Send');
    await tester.pumpAndSettle();
    expect(sent, ['Typed after discarding.']);
    speech.reset();
    files.finishRetention = Completer<void>();
    await _tapComposerControl(tester, 'Dictate');
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Stop recording'));
    await tester.pump();
    final navigator = Navigator.of(tester.element(find.byType(ComposeBar)));
    unawaited(
      navigator.push(
        MaterialPageRoute<void>(
          builder: (_) => const Scaffold(body: Text('Covered')),
        ),
      ),
    );
    await tester.pumpAndSettle();
    visible.value = false;
    navigator.pop();
    await tester.pumpAndSettle();
    visible.value = true;
    await tester.pumpAndSettle();
    expect(find.text('Saving recording…'), findsOneWidget);
    expect(find.byTooltip('Dictate'), findsNothing);
    expect(find.byTooltip('Stop recording'), findsNothing);
    // The discarded recognition's late reply must not release this Stop.
    stale.complete('Stale reply');
    await tester.pumpAndSettle();
    expect(find.text('Saving recording…'), findsOneWidget);
    expect(find.byTooltip('Dictate'), findsNothing);
    expect(find.byTooltip('Stop recording'), findsNothing);
    recorder.finishStop.complete();
    await tester.pumpAndSettle();
    expect(find.text('Saving recording…'), findsOneWidget);
    files.finishRetention!.complete();
    await tester.pumpAndSettle();
    expect(files.retainCalls, 2);
    expect(speech.started.isCompleted, isFalse);
    expect(find.text('Retry'), findsOneWidget);
    await tester.tap(find.text('Retry'));
    await tester.pump();
    speech.result.complete('Saved after leaving.');
    await tester.pumpAndSettle();
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      'Saved after leaving.',
    );
    await tester.pumpWidget(const SizedBox.shrink());
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets(
    'failed audio deletion keeps the composer and cleans up on a later mount',
    (tester) async {
      final identity = RelayConfig(
        baseUrl: 'http://localhost:3000',
        nsec: nostr.Keys.generate().nsec,
      );
      final speech = _ComposerSpeech();
      final files = _ComposerSpeechFiles()..rejectDeletion = true;
      final prefs = _ComposerSpeechPrefs(_testPrefs);
      _testPrefs = prefs;
      final sent = <String>[];
      Widget composer() => _buildComposeBar(
        relayConfig: () => _SwitchableRelayConfigNotifier(identity),
        uploadService: _FakeVoiceNoteUploadService(),
        onSend: (text, _, {mediaTags = const []}) async => sent.add(text),
        voiceNoteRecorderFactory: _FakeVoiceNoteRecorder.new,
        overrides: [
          composerTranscriptionFilesProvider.overrideWithValue(files),
          deviceTranscriptionProvider.overrideWithValue(() => speech),
        ],
      );
      String editorText() =>
          tester.widget<TextField>(find.byType(TextField)).controller!.text;
      await tester.pumpWidget(composer());
      await tester.pumpAndSettle();
      await _tapComposerControl(tester, 'Dictate');
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Stop recording'));
      await tester.pump();
      speech.result.complete('Text is already saved.');
      await tester.pumpAndSettle();
      expect(editorText(), 'Text is already saved.');
      expect(find.text('Retry'), findsNothing);
      expect(find.byTooltip('Discard recording'), findsNothing);
      final cleanupKey = _testPrefs.getKeys().singleWhere(
        (key) => key.startsWith('composer_transcription_cleanup:'),
      );
      final audio =
          (jsonDecode(_testPrefs.getString(cleanupKey)!) as List).single
              as String;
      expect(files.deleted, isNot(contains(audio)));
      // Also cover migration of an older installation's single-path journal.
      await _testPrefs.setString(cleanupKey, audio);
      // Restart with deletion still failing: the journal stays, quietly.
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      await _testPrefs.reload();
      speech.reset();
      await tester.pumpWidget(composer());
      await tester.pumpAndSettle();
      expect(find.text('Retry'), findsNothing);
      expect(find.text('Text is already saved.'), findsOneWidget);
      expect(_testPrefs.getString(cleanupKey), audio);
      expect(speech.started.isCompleted, isFalse);
      // Send remains available, and a second failed deletion must not replace
      // the first recording's durable cleanup entry.
      await _tapComposerControl(tester, 'Send');
      await tester.pumpAndSettle();
      speech.reset();
      await _tapComposerControl(tester, 'Dictate');
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Stop recording'));
      await tester.pump();
      speech.result.complete('Second recording.');
      await tester.pumpAndSettle();
      await _testPrefs.reload();
      final queued = (jsonDecode(_testPrefs.getString(cleanupKey)!) as List)
          .cast<String>();
      expect(queued, hasLength(2));
      expect(queued, contains(audio));
      expect(editorText(), 'Second recording.');
      expect(find.text('Retry'), findsNothing);
      speech.reset();
      // Once deletion works, the next mount removes both files and the journal.
      files.rejectDeletion = false;
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      await _testPrefs.reload();
      await tester.pumpWidget(composer());
      await tester.pumpAndSettle();
      expect(files.deleted, containsAll(queued));
      await _testPrefs.reload();
      expect(_testPrefs.getString(cleanupKey), isNull);
      expect(speech.started.isCompleted, isFalse);
      expect(find.text('Second recording.'), findsOneWidget);
      await _tapComposerControl(tester, 'Send');
      await tester.pumpAndSettle();
      expect(sent, ['Text is already saved.', 'Second recording.']);
      // The file deletes but its journal removal fails: the transcript still
      // lands in the editor, and a later mount removes the journal.
      prefs.rejectCleanupRemoval = true;
      speech.reset();
      await _tapComposerControl(tester, 'Dictate');
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Stop recording'));
      await tester.pump();
      speech.result.complete('Journal removal failed.');
      await tester.pumpAndSettle();
      expect(editorText(), 'Journal removal failed.');
      expect(find.text('Retry'), findsNothing);
      expect(_testPrefs.getString(cleanupKey), isNotNull);
      prefs.rejectCleanupRemoval = false;
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      await _testPrefs.reload();
      await tester.pumpWidget(composer());
      await tester.pumpAndSettle();
      await _testPrefs.reload();
      expect(_testPrefs.getString(cleanupKey), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );

  testWidgets(
    'a ten-line editor can use more than half the space above the keyboard with Reduce Motion enabled',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(600, 500);
      addTearDown(tester.view.reset);
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(reduceMotion: true);
      addTearDown(
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
      );
      await tester.pumpWidget(
        _buildComposeBar(
          hintText: 'Message',
          uploadService: _TrayPickerService(),
          onSend: (_, _, {mediaTags = const []}) async {},
        ),
      );
      await tester.tap(find.text('Message'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byType(TextField),
        List.filled(12, 'Line').join('\n'),
      );
      await tester.pump();
      final controls = find.byKey(const ValueKey('composer-controls'));
      expect(
        find.descendant(of: controls, matching: find.byType(AnimatedSize)),
        findsNothing,
      );
      await tester.pumpAndSettle();
      final composer = find.byKey(const ValueKey('composer-surface'));
      tester.view.viewInsets = const FakeViewPadding(bottom: 120);
      await tester.pumpAndSettle();
      expect(tester.getSize(composer).height, greaterThan(190));
      expect(tester.widget<TextField>(find.byType(TextField)).maxLines, 10);

      tester.view.physicalSize = const Size(844, 390);
      tester.view.viewInsets = const FakeViewPadding(bottom: 210);
      await tester.pumpAndSettle();
      void expectSendReachable() {
        expect(tester.takeException(), isNull);
        expect(
          tester.getRect(find.byTooltip('Send')).bottom,
          lessThanOrEqualTo(180),
        );
        expect(find.byTooltip('Send').hitTestable(), findsOneWidget);
      }

      expectSendReachable();
      final field = find.byType(TextField);
      final editorState = tester.state<EditableTextState>(
        find.byType(EditableText),
      );
      tester.view.padding = const FakeViewPadding(left: 47, right: 47);
      final insert = tester
          .widget<TextField>(field)
          .contentInsertionConfiguration!
          .onContentInserted;
      insert(
        KeyboardInsertedContent(
          mimeType: 'image/png',
          uri: 'content://clipboard/image.png',
          data: _pngBytes,
        ),
      );
      await tester.pumpAndSettle();
      expect(
        tester.state<EditableTextState>(find.byType(EditableText)),
        same(editorState),
      );
      expect(tester.testTextInput.hasAnyClients, isTrue);
      await tester.tap(find.byTooltip('Remove attachment').hitTestable());
      await tester.pumpAndSettle();
      expect(tester.testTextInput.hasAnyClients, isTrue);
      expect(
        tester.state<EditableTextState>(find.byType(EditableText)),
        same(editorState),
      );
      for (var i = 0; i < 2; i++) {
        insert(
          KeyboardInsertedContent(
            mimeType: 'image/png',
            uri: 'content://clipboard/image$i.png',
            data: _pngBytes,
          ),
        );
        await tester.pumpAndSettle();
      }
      expect(find.byTooltip('Remove attachment'), findsNWidgets(2));
      final strip = find
          .ancestor(
            of: find.byTooltip('Remove attachment').first,
            matching: find.byType(ListView),
          )
          .first;
      final thumbnails = find.byWidgetPredicate(
        (widget) =>
            widget.key is ValueKey<String> &&
            (widget.key as ValueKey<String>).value.startsWith(
              'compose-attachment:',
            ),
      );
      expect(
        tester.getRect(thumbnails.last).left,
        lessThan(tester.getRect(strip).right),
      );
      await tester.tap(find.byTooltip('Remove attachment').first);
      await tester.pumpAndSettle();
      insert(
        const KeyboardInsertedContent(
          mimeType: 'image/png',
          uri: 'content://clipboard/missing.png',
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Unable to read pasted image'), findsOneWidget);
      expectSendReachable();
      tester.view.viewInsets = const FakeViewPadding(bottom: 273);
      await tester.pumpAndSettle();
      expect(find.byTooltip('Remove attachment').hitTestable(), findsOneWidget);
      expect(
        find.text('Unable to read pasted image').hitTestable(),
        findsOneWidget,
      );
      await tester.enterText(field, List.filled(14, 'Another line').join('\n'));
      await tester.pumpAndSettle();
      final editable = tester
          .state<EditableTextState>(find.byType(EditableText))
          .renderEditable;
      final value = tester.widget<TextField>(field).controller!.value;
      final caret = editable.getLocalRectForCaret(value.selection.extent);
      expect(caret.top, greaterThanOrEqualTo(-1));
      expect(caret.bottom, lessThanOrEqualTo(editable.size.height + 1));
      final limitedHeight = tester.getSize(field).height;
      tester.view.physicalSize = const Size(390, 844);
      await tester.pumpAndSettle();
      expect(tester.getSize(field).height, greaterThan(limitedHeight));
      tester.view.physicalSize = const Size(375, 667);
      tester.view.viewInsets = const FakeViewPadding(bottom: 260);
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await tester.pumpAndSettle();
      expect(tester.getRect(composer).top, greaterThan(124 + 32));
      expect(find.byTooltip('Remove attachment').hitTestable(), findsOneWidget);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );

  testWidgets('iOS resting hint keeps landscape width at large text sizes', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(844, 390);
    addTearDown(tester.view.reset);
    const hint = 'Reply in thread…';
    await tester.pumpWidget(
      _buildComposeBar(
        hintText: hint,
        // Accessibility XXL: 47 pt body text over the default 17 pt.
        textScaler: const TextScaler.linear(47 / 17),
        uploadService: _TrayPickerService(),
        onSend: (_, _, {mediaTags = const []}) async {},
      ),
    );
    await tester.pumpAndSettle();
    // Real fonts need 344 points for this hint at this size.
    expect(tester.getSize(find.text(hint)).width, greaterThanOrEqualTo(344));
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('iOS text composer keeps its corners while editing', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 700);
    addTearDown(tester.view.reset);
    const hint = 'Message #a-channel-with-a-very-long-name-that-must-not-wrap';
    final recorder = _FakeVoiceNoteRecorder();
    await tester.pumpWidget(
      _buildComposeBar(
        hintText: hint,
        voiceNoteRecorderFactory: () => recorder,
        uploadService: _TrayPickerService(),
        onSend: (_, _, {mediaTags = const []}) async {},
      ),
    );
    final surface = find.byKey(const ValueKey('composer-concentric-surface'));
    // Match the centered tab bar and New button, including on narrow phones.
    for (final (width, margin) in [
      (844.0, 36.0),
      (420.0, 36.0),
      (390.0, 22.0),
      (320.0, 20.0),
    ]) {
      tester.view.physicalSize = Size(width, 700);
      await tester.pumpAndSettle();
      final bounds = tester.getRect(surface);
      expect(bounds.left, margin);
      expect(bounds.right, width - margin);
    }
    final closedBounds = tester.getRect(surface);
    expect(
      tester.getRect(find.byTooltip('Emoji')).left -
          tester.getRect(find.byKey(const ValueKey('composer-plus'))).right,
      Grid.half,
    );
    expect(closedBounds.height, 44);
    expect(tester.widget<ConcentricSheetSurface>(surface).fixedRadius, isTrue);
    await _tapComposerControl(tester, 'Attachments');
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('attachment-menu-item-photos')),
      findsOneWidget,
    );
    expect(find.byType(TextField), findsNothing);
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Photos'), findsNothing);
    await tester.tap(find.text(hint));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    final openingHeight = tester.getSize(surface).height;
    await tester.pumpAndSettle();
    expect(
      openingHeight,
      inExclusiveRange(closedBounds.height, tester.getSize(surface).height),
    );
    expect(tester.widget<ConcentricSheetSurface>(surface).fixedRadius, isTrue);
    expect(tester.getSize(find.text(hint)).height, lessThan(30));
    final plus = find.byKey(const ValueKey('composer-plus'));
    final composer = find.byKey(const ValueKey('composer-surface'));
    expect(find.descendant(of: composer, matching: plus), findsOneWidget);
    for (final control in [
      plus,
      find.byTooltip('Emoji'),
      find.byTooltip('Dictate'),
    ]) {
      expect(tester.getSize(control), const Size.square(32));
    }
    final dictateCenter = tester.getCenter(find.byTooltip('Dictate'));
    expect(tester.getCenter(plus).dy, dictateCenter.dy);
    expect(tester.getCenter(find.byTooltip('Emoji')).dy, dictateCenter.dy);
    expect(
      tester.getRect(find.byType(EditableText)).bottom,
      lessThanOrEqualTo(tester.getRect(plus).top - 4),
    );
    expect(find.byTooltip('Send'), findsNothing);
    expect(find.byTooltip('Emoji'), findsOneWidget);
    expect(find.byTooltip('Dictate'), findsOneWidget);
    final emptyComposerSize = tester.getSize(composer);
    expect(tester.getRect(composer).left, 12);
    expect(tester.getRect(composer).right, 320 - 12);
    await tester.enterText(find.byType(TextField), 'Hi');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    final micMidway = tester.getCenter(find.byTooltip('Dictate')).dx;
    await tester.pumpAndSettle();
    expect(
      micMidway,
      inExclusiveRange(
        tester.getCenter(find.byTooltip('Dictate')).dx,
        dictateCenter.dx,
      ),
    );
    expect(tester.getSize(composer).width, emptyComposerSize.width);
    expect(tester.getCenter(find.byTooltip('Send')), dictateCenter);
    expect(
      tester.getRect(find.byTooltip('Emoji')).left,
      tester.getRect(plus).right + Grid.xxs,
    );
    expect(find.byIcon(BuzzIcons.smile), findsOneWidget);
    expect(
      tester.getRect(find.byTooltip('Send')).left -
          tester.getRect(find.byTooltip('Dictate')).right,
      Grid.xxs,
    );
    expect(find.byTooltip('Send').hitTestable(), findsOneWidget);
    expect(find.byTooltip('Dictate').hitTestable(), findsOneWidget);
    final editor = find.byType(EditableText);
    final send = find.byTooltip('Send');
    expect(tester.getSize(send), const Size.square(32));
    expect(tester.getRect(send).bottom, tester.getRect(plus).bottom);
    final inlineWidth = tester.getSize(editor).width;
    for (final draft in [
      'First line\nSecond line',
      'A long message that wraps across the entire composer at this screen width.',
    ]) {
      await tester.enterText(find.byType(TextField), 'Hi');
      await tester.pumpAndSettle();
      final inlineLeft = tester.getTopLeft(editor).dx;
      final inlineHeight = tester.getSize(composer).height;
      await tester.enterText(find.byType(TextField), draft);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      final midwayLeft = tester.getTopLeft(editor).dx;
      final midwayHeight = tester.getSize(composer).height;
      final midwayWidth = tester.getSize(editor).width;
      expect(midwayWidth, inlineWidth);
      await tester.pumpAndSettle();
      expect(
        tester.getRect(editor).bottom,
        lessThanOrEqualTo(tester.getRect(plus).top - 4),
      );
      expect(tester.getRect(send).bottom, tester.getRect(plus).bottom);
      expect(tester.getSize(send).height, 32);
      expect(midwayWidth, tester.getSize(editor).width);
      expect(midwayLeft, inlineLeft);
      expect(
        midwayHeight,
        inExclusiveRange(inlineHeight, tester.getSize(composer).height),
      );
      expect(tester.getSize(editor).width, inlineWidth);
      expect(tester.widget<ConcentricSheetSurface>(surface).minimumRadius, 22);
      expect(
        tester.widget<ConcentricSheetSurface>(surface).fixedRadius,
        isTrue,
      );
      expect(tester.testTextInput.isVisible, isTrue);
    }
    final fiveLines = List.filled(5, 'Line').join('\n');
    await tester.enterText(find.byType(TextField), fiveLines);
    await tester.pumpAndSettle();
    final fiveLineHeight = tester.getSize(editor).height;
    final longDraft = List.filled(10, 'Line').join('\n');
    await tester.enterText(find.byType(TextField), longDraft);
    await tester.pumpAndSettle();
    expect(tester.getSize(editor).height, greaterThan(fiveLineHeight));
    expect(tester.widget<TextField>(find.byType(TextField)).maxLines, 10);
    tester.testTextInput.updateEditingValue(
      TextEditingValue(
        text: longDraft,
        selection: TextSelection(baseOffset: 0, extentOffset: longDraft.length),
      ),
    );
    await tester.pump();
    final tallHeight = tester.getSize(composer).height;
    final toolbarY = tester.getCenter(plus).dy;
    tester.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: '',
        selection: TextSelection.collapsed(offset: 0),
      ),
    );
    await tester.pump();
    var previousHeight = tallHeight;
    for (var frame = 0; frame < 10; frame++) {
      await tester.pump(const Duration(milliseconds: 16));
      final height = tester.getSize(composer).height;
      expect(height, lessThanOrEqualTo(previousHeight));
      if (frame == 2) {
        expect(height, inExclusiveRange(emptyComposerSize.height, tallHeight));
      }
      expect(tester.getCenter(plus).dy, closeTo(toolbarY, 0.5));
      previousHeight = height;
    }
    await tester.pumpAndSettle();
    expect(tester.getSize(composer).height, emptyComposerSize.height);
    expect(find.byTooltip('Send'), findsNothing);
    expect(find.byTooltip('Emoji'), findsOneWidget);
    expect(find.byTooltip('Dictate'), findsOneWidget);
    await _tapComposerControl(tester, 'Dictate');
    await tester.pumpAndSettle();
    expect(recorder.started, isTrue);
    final recorderRow = find.byKey(const ValueKey('voice-note-recorder'));
    expect(recorderRow, findsOneWidget);
    final recordingBounds = tester.getRect(composer);
    expect(recordingBounds.size, closedBounds.size);
    await tester.tap(find.byKey(const ValueKey('voice-note-recorder-close')));
    await tester.pump();
    for (var frame = 0; frame < 10; frame++) {
      final rotation = tester.widget<RotationTransition>(
        find.descendant(of: plus, matching: find.byType(RotationTransition)),
      );
      if (frame == 0) expect(rotation.turns.value, -0.125);
      if (frame == 5) expect(rotation.turns.value, inExclusiveRange(-0.125, 0));
      expect(recorderRow, findsNothing);
      expect(find.byTooltip('Dictate'), findsOneWidget);
      expect(tester.getRect(composer), recordingBounds);
      await tester.pump(const Duration(milliseconds: 16));
    }
    await tester.pumpAndSettle();
    expect(recorder.cancelled, isTrue);
    expect(find.byKey(const ValueKey('composer-plus')), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('selected text opens native Format after edit menu dismissal', (
    tester,
  ) async {
    final menus = _captureNativeComposerMenus();
    await tester.pumpWidget(
      _buildComposeBar(
        uploadService: _TrayPickerService(),
        supportsShowingSystemContextMenu: true,
        onSend: (_, _, {mediaTags = const []}) async {},
      ),
    );
    await _expandComposer(tester);
    final editable = tester.state<EditableTextState>(find.byType(EditableText));
    final controller = tester
        .widget<TextField>(find.byType(TextField))
        .controller!;
    for (final style in [
      ('Bold', '**word**'),
      ('Italic', '_word_'),
      ('Strikethrough', '~~word~~'),
      ('Code', '`word`'),
      ('Code block', '```\nword\n```'),
    ]) {
      controller.value = const TextEditingValue(
        text: 'word',
        selection: TextSelection(baseOffset: 0, extentOffset: 4),
      );
      await tester.pump();
      editable.showToolbar();
      await tester.pumpAndSettle();
      expect(menus.last.first['title'], 'Format');
      final format = menus.last.singleWhere(
        (item) => item['title'] == 'Format',
      );
      await _nativeComposerMenuEvent('ContextMenu.onPerformCustomAction', [
        null,
        format['id'] as String,
      ]);
      await _nativeComposerMenuEvent('ContextMenu.onDismissSystemContextMenu');
      await tester.pumpAndSettle();
      expect(menus.last.map((item) => item['title']), [
        'Bold',
        'Italic',
        'Strikethrough',
        'Code',
        'Code block',
      ]);
      final action = menus.last.singleWhere(
        (item) => item['title'] == style.$1,
      );
      await _nativeComposerMenuEvent('ContextMenu.onPerformCustomAction', [
        null,
        action['id'] as String,
      ]);
      await tester.pumpAndSettle();
      expect(controller.text, style.$2);
      expect(
        tester.widget<TextField>(find.byType(TextField)).focusNode!.hasFocus,
        isTrue,
      );
    }
    controller.selection = TextSelection.collapsed(
      offset: controller.text.length,
    );
    editable.showToolbar();
    await tester.pumpAndSettle();
    expect(menus.last.where((item) => item['title'] == 'Format'), isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('attachment popover stays in its resized chat pane', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1200, 900);
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    addTearDown(tester.view.reset);
    final paneWidth = ValueNotifier(800.0);
    addTearDown(paneWidth.dispose);
    await tester.pumpWidget(
      _buildComposeBar(
        uploadService: _TrayPickerService(),
        onSend: (_, _, {mediaTags = const []}) async {},
        wrapPage: (page) => ValueListenableBuilder<double>(
          valueListenable: paneWidth,
          builder: (_, width, _) => Align(
            alignment: Alignment.centerRight,
            child: SizedBox(width: width, child: page),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Message'));
    await tester.pumpAndSettle();
    final plus = find.byKey(const ValueKey('composer-plus'));
    final glass = find.byWidgetPredicate(
      (widget) =>
          widget is UiKitView &&
          widget.viewType == 'buzz/composer_tool_strip_glass',
    );
    for (final width in [800.0, 500.0]) {
      paneWidth.value = width;
      await tester.pumpAndSettle();
      expect(
        tester.getRect(plus).left,
        greaterThanOrEqualTo(1200 - width + 12),
      );
      await _tapComposerControl(tester, 'Attachments');
      await tester.pumpAndSettle();
      expect(glass, findsOneWidget);
      expect(tester.getRect(plus).right, lessThanOrEqualTo(1188));
      await tester.tap(find.byType(TextField));
      await tester.pumpAndSettle();
    }
    await tester.pumpWidget(const SizedBox.shrink());
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets(
    'iOS attachments and empty composer actions work without a keyboard',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(800, 900);
      tester.view.viewPadding = const FakeViewPadding(bottom: 34);
      tester.view.padding = const FakeViewPadding(bottom: 34);
      addTearDown(tester.view.reset);
      final pickerService = _TrayPickerService();
      const emojiChannel = MethodChannel('buzz/native_emoji_picker');
      final nativeCalls = <String>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        emojiChannel,
        (call) async {
          nativeCalls.add(call.method);
          return true;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          emojiChannel,
          null,
        ),
      );
      await tester.pumpWidget(
        _buildComposeBar(
          uploadService: pickerService,
          customEmoji: const [
            CustomEmoji(
              shortcode: 'party',
              url: 'https://example.org/party.png',
            ),
          ],
          onSend: (content, mentions, {mediaTags = const []}) async {},
        ),
      );
      expect(find.byTooltip('Add attachment'), findsOneWidget);
      await tester.tap(find.text('Message'));
      await tester.pumpAndSettle();
      for (final label in ['Emoji', 'Dictate']) {
        expect(find.byTooltip(label), findsOneWidget);
      }
      expect(find.byTooltip('Add attachment'), findsOneWidget);
      await _tapComposerControl(tester, 'Attachments');
      await tester.pumpAndSettle();
      for (final label in ['camera', 'photos', 'voice note', 'files']) {
        expect(
          find.byKey(ValueKey('attachment-menu-item-$label')),
          findsOneWidget,
        );
      }
      expect(find.text('Dictate'), findsNothing);
      await tester.tap(
        find.byKey(const ValueKey('attachment-menu-item-camera')),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.byKey(const ValueKey('camera-preview')), findsOneWidget);
      await tester.tap(find.byType(TextField));
      await tester.pumpAndSettle();
      await _selectComposerAttachment(tester, 'Files');
      await _selectComposerAttachment(tester, 'Photos');
      expect(pickerService.photoOpens, 0);
      expect(find.byKey(const ValueKey('photo-gallery')), findsOneWidget);
      expect(find.byKey(const ValueKey('attachment-menu')), findsNothing);
      expect(
        find.byKey(const ValueKey('ios-inline-photo-picker')),
        findsOneWidget,
      );
      expect(find.byTooltip('Keyboard'), findsNothing);
      await tester.tapAt(const Offset(20, 100));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Emoji'));
      await tester.pumpAndSettle();
      expect(nativeCalls, contains('present'));
      expect(tester.testTextInput.isVisible, isFalse);
      for (var index = 0; index < 2; index++) {
        await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
          emojiChannel.name,
          emojiChannel.codec.encodeMethodCall(
            const MethodCall('selected', ':party:'),
          ),
          (_) {},
        );
        await tester.pumpAndSettle();
        expect(tester.testTextInput.isVisible, isFalse);
      }
      expect(
        tester.widget<TextField>(find.byType(TextField).first).controller!.text,
        ':party::party:',
      );
      expect(find.byType(EmojiPickerSheet), findsNothing);
      await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
        emojiChannel.name,
        emojiChannel.codec.encodeMethodCall(const MethodCall('dismissed')),
        (_) {},
      );
      await tester.pumpAndSettle();
      expect(tester.testTextInput.isVisible, isTrue);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );

  testWidgets(
    'tapping the draft with the attachment menu open goes back to typing',
    (tester) async {
      await tester.pumpWidget(
        _buildComposeBar(
          uploadService: _TrayPickerService(),
          onSend: (_, _, {mediaTags = const []}) async {},
        ),
      );
      await _tapComposerControl(tester, 'Attachments');
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('attachment-menu')), findsOneWidget);
      await tester.tap(find.text('Message'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('attachment-menu')), findsNothing);
      expect(find.byType(TextField), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );

  testWidgets('choosing photos without the native popover closes the tray', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(800, 900);
    addTearDown(tester.view.reset);
    final messenger = tester.binding.defaultBinaryMessenger;
    MethodChannel? pickerChannel;
    messenger.setMockMethodCallHandler(SystemChannels.platform_views, (
      call,
    ) async {
      final arguments = call.arguments;
      if (call.method == 'create' &&
          arguments is Map &&
          arguments['viewType'] == 'buzz/inline_photo_picker') {
        final channel = MethodChannel(
          'buzz/inline_photo_picker/${arguments['id']}',
        );
        pickerChannel = channel;
        messenger.setMockMethodCallHandler(
          channel,
          (call) async => call.method == 'claimSelection',
        );
        addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(
        SystemChannels.platform_views,
        null,
      ),
    );
    final photo = await tester.runAsync(() async {
      final directory = await Directory.systemTemp.createTemp('inline-photo');
      addTearDown(() => directory.delete(recursive: true));
      return File('${directory.path}/one.gif')..writeAsBytesSync(_gifBytes);
    });
    Future<void> sendToPicker(String method, Object? arguments) =>
        messenger.handlePlatformMessage(
          pickerChannel!.name,
          pickerChannel!.codec.encodeMethodCall(MethodCall(method, arguments)),
          (_) {},
        );
    final toolStrip = find.byWidgetPredicate(
      (w) => w.runtimeType.toString() == '_ComposerToolStripGlass',
    );

    await tester.pumpWidget(
      _buildComposeBar(
        uploadService: _testUploadService(nostr.Keys.generate().nsec),
        onSend: (content, mentions, {mediaTags = const []}) async {},
      ),
    );
    await _selectComposerAttachment(tester, 'Photos');
    expect(toolStrip, findsOneWidget);
    expect(pickerChannel, isNotNull);
    await sendToPicker('selectionCountChanged', 1);
    await sendToPicker('selectionDidChange', [photo!.path]);
    await tester.pump();
    await tester.tap(
      find.byKey(const ValueKey('ios-inline-photo-picker-select')),
    );
    await tester.pump();
    await tester.pump();
    expect(toolStrip, findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('typed mentions and channels preserve the draft and keyboard', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(800, 900);
    tester.view.viewPadding = const FakeViewPadding(bottom: 34);
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      _buildComposeBar(
        channels: [_makeCurrentChannel(), _makeSharedMemberChannel()],
        members: [
          ChannelMember(
            pubkey: 'a' * 64,
            displayName: 'Scout',
            role: 'member',
            joinedAt: DateTime(2025),
          ),
        ],
        uploadService: _testUploadService(nostr.Keys.generate().nsec),
        onSend: (content, mentions, {mediaTags = const []}) async {},
      ),
    );
    await tester.tap(find.text('Message'));
    await tester.pumpAndSettle();
    for (final action in [
      ('Mention', 'mention-suggestions-popover'),
      ('Channel', 'channel-suggestions-popover'),
    ]) {
      await tester.enterText(find.byType(TextField), '');
      await tester.pumpAndSettle();
      tester.testTextInput.log.clear();
      await tester.enterText(
        find.byType(TextField),
        action.$1 == 'Mention' ? '@' : '#',
      );
      await tester.pumpAndSettle();
      expect(tester.testTextInput.isVisible, isTrue);
      expect(
        tester.testTextInput.log.where(
          (call) => call.method == 'TextInput.hide',
        ),
        isEmpty,
      );
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        action.$1 == 'Mention' ? '@' : '#',
      );
      expect(find.byKey(ValueKey(action.$2)), findsOneWidget);
      expect(find.byKey(const ValueKey('composer-plus')), findsOneWidget);
      await tester.tapAt(const Offset(20, 100));
      await tester.pumpAndSettle();
      expect(find.byKey(ValueKey(action.$2)), findsNothing);
      expect(find.byKey(const ValueKey('composer-plus')), findsOneWidget);
      await tester.enterText(find.byType(TextField), '');
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byType(TextField),
        action.$1 == 'Mention' ? '@' : '#',
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text(action.$1 == 'Mention' ? 'Scout' : 'shared'));
      await tester.pumpAndSettle();
      expect(find.byKey(ValueKey(action.$2)), findsNothing);
      expect(find.byKey(const ValueKey('composer-plus')), findsOneWidget);
      expect(tester.testTextInput.isVisible, isTrue);
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        action.$1 == 'Mention' ? '@Scout ' : '#shared ',
      );
    }
    // A real tap on Emoji while autocomplete is open opens the picker
    // instead of only dismissing the suggestions.
    const emojiChannel = MethodChannel('buzz/native_emoji_picker');
    var emojiPresentations = 0;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      emojiChannel,
      (call) async {
        if (call.method == 'present') emojiPresentations++;
        return true;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        emojiChannel,
        null,
      ),
    );
    await tester.enterText(find.byType(TextField), '@');
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('mention-suggestions-popover')),
      findsOneWidget,
    );
    await tester.tap(find.byTooltip('Emoji'));
    await tester.pumpAndSettle();
    expect(emojiPresentations, 1);
    await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      emojiChannel.name,
      emojiChannel.codec.encodeMethodCall(const MethodCall('dismissed')),
      (_) {},
    );
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Keep this draft');
    await tester.pumpAndSettle();
    final originalDraftTop = tester.getTopLeft(find.byType(TextField)).dy;
    await _tapComposerControl(tester, 'Attachments');
    await tester.pumpAndSettle();
    // This fixture declines native presentation, so the inline fallback
    // replaces the keyboard while preserving the draft and its position.
    expect(tester.testTextInput.isVisible, isFalse);
    expect(tester.getTopLeft(find.byType(TextField)).dy, originalDraftTop);
    await tester.tapAt(const Offset(20, 100));
    await tester.pumpAndSettle();
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      'Keep this draft',
    );
    expect(find.byKey(const ValueKey('attachment-surface')), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('a Send tap is not taken as a tap outside the suggestions', (
    tester,
  ) async {
    await tester.pumpWidget(
      _buildComposeBar(
        channels: [_makeCurrentChannel(), _makeSharedMemberChannel()],
        members: [
          ChannelMember(
            pubkey: 'a' * 64,
            displayName: 'Scout',
            role: 'member',
            joinedAt: DateTime(2025),
          ),
        ],
        uploadService: _testUploadService(nostr.Keys.generate().nsec),
        onSend: (content, mentions, {mediaTags = const []}) async {},
      ),
    );
    await _expandComposer(tester);
    await tester.enterText(find.byType(TextField), 'hi @Sc');
    await tester.pumpAndSettle();
    final suggestions = find.byKey(
      const ValueKey('mention-suggestions-popover'),
    );
    expect(suggestions, findsOneWidget);
    // Send is a native view, so a widget test cannot press it. A tap the
    // tray consumes as "outside" dismisses the suggestions and never reaches
    // the native button; a tap that reaches it leaves them in place.
    await tester.tap(find.byTooltip('Send'));
    await tester.pumpAndSettle();
    expect(suggestions, findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));
}
