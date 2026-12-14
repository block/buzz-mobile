part of '../compose_bar_test.dart';

class _ControlledDraftFiles extends DraftFiles {
  _ControlledDraftFiles(super.root);
  Completer<void>? copying;
  Completer<void>? opening;
  bool fail = false;
  int copies = 0;

  @override
  Future<XFile?> copy(String scope, XFile source) async {
    copies++;
    if (copying case final hold?) await hold.future;
    if (fail) throw const FileSystemException('copy refused');
    return super.copy(scope, source);
  }

  @override
  Future<XFile> open(String scope, DraftAttachment item) async {
    if (opening case final hold?) await hold.future;
    return super.open(scope, item);
  }
}

void draftAttachmentTests() {
  test('late upload cleanup retries in its original community only', () async {
    final prefs = _ComposerSpeechPrefs(_testPrefs);
    final config = RelayConfig(
      baseUrl: 'https://a.example',
      nsec: nostr.Keys.generate().nsec,
    );
    final container = ProviderContainer(
      overrides: [
        savedPrefsProvider.overrideWithValue(prefs),
        relayConfigProvider.overrideWith(
          () => _SwitchableRelayConfigNotifier(config),
        ),
      ],
    );
    addTearDown(container.dispose);
    final drafts = container.read(composeDraftsProvider.notifier);
    drafts.save(
      key: 'c',
      channelId: 'c',
      text: 'sent',
      attachments: [
        DraftAttachment(
          kind: DraftAttachmentKind.image,
          name: 'a.png',
          leaf: 'a' * 32,
        ),
      ],
    );
    final finish = drafts.beginUpload('c')!;
    expect(await drafts.pendingWrite, isTrue);
    final original = drafts.scope;
    container
        .read(relayConfigProvider.notifier)
        .update(baseUrl: 'https://b.example');
    expect(container.read(composeDraftsProvider), isEmpty);
    drafts.save(key: 'c', channelId: 'c', text: 'leave me');
    await drafts.pendingWrite;
    prefs.rejectNextDraftWrite = true;
    expect(await finish(true), isTrue);
    expect(prefs.rejectNextDraftWrite, isFalse);
    await prefs.reload();
    expect(jsonDecode(prefs.getString(original)!), isEmpty);
    expect(drafts.textFor('c'), 'leave me');
  });

  testWidgets(
    'starting a voice note prevents a failed upload from restoring its draft',
    (tester) async {
      final temp = Directory.systemTemp.createTempSync('voice-draft-');
      addTearDown(() => temp.deleteSync(recursive: true));
      final files = _ControlledDraftFiles(() async => temp);
      final prefs = _ComposerSpeechPrefs(_testPrefs);
      _testPrefs = prefs;
      final config = RelayConfig(
        baseUrl: 'https://relay.example',
        nsec: nostr.Keys.generate().nsec,
      );
      final uploadService = _FakeVoiceNoteUploadService()
        ..pendingVoiceNoteUpload = Completer<BlobDescriptor>()
        ..file = XFile('${temp.path}/extra.txt');
      final sources = [
        for (final n in [1, 2])
          File('${temp.path}/voice-$n.m4a')..writeAsBytesSync([n]),
      ];
      var index = 0;
      Future<void> open([String? thread]) async {
        await tester.pumpWidget(
          _buildComposeBar(
            composeBarKey: thread ?? 'channel',
            threadHeadId: thread,
            appLifecycle: _FakeAppLifecycleNotifier.new,
            overrides: [draftFilesProvider.overrideWithValue(files)],
            relayConfig: () => _SwitchableRelayConfigNotifier(config),
            uploadService: uploadService,
            voiceNoteRecorderFactory: () =>
                _FakeVoiceNoteRecorder(path: sources[index++].path),
            voiceNotePlayerFactory: _FakeVoiceNotePlayer.new,
            onSend: (_, _, {mediaTags = const <List<String>>[]}) async {},
          ),
        );
        await tester.pumpAndSettle();
      }

      ProviderContainer container() =>
          ProviderScope.containerOf(tester.element(find.byType(ComposeBar)));
      ComposeDraft? draft() => container()
          .read(composeDraftsProvider.notifier)
          .draftFor('channel-1');
      final stop = find.byKey(const ValueKey('voice-note-recorder-stop'));
      Future<void> record() async {
        await _openAttachmentMenu(tester);
        await tester.tap(find.text('Voice note'));
        await tester.pumpAndSettle();
      }

      await open();
      await record();
      await tester.tap(stop);
      await _pumpUntilUpload(tester, () => !sources.first.existsSync());
      await tester.pumpAndSettle();
      final first = draft()!.attachments.single;
      expect(first.waveform, hasLength(36));
      final sendButton = find
          .widgetWithIcon(IconButton, BuzzIcons.arrowUp)
          .hitTestable();
      await _pumpUntilUpload(
        tester,
        () => tester.widget<IconButton>(sendButton).onPressed != null,
      );
      await tester.tap(sendButton);
      await tester.pump();
      expect(uploadService.uploadedRecording!.file.path, endsWith(first.leaf!));
      await record();
      uploadService.pendingVoiceNoteUpload!.completeError(
        Exception('upload failed'),
      );
      await tester.pumpAndSettle();
      expect(stop, findsOneWidget);
      expect(draft(), isNull);
      expect(container().read(composeDraftsProvider).single.recovered, isTrue);

      files.copying = Completer<void>();
      await tester.tap(stop);
      await _pumpUntilUpload(tester, () => files.copies == 2);
      // Leave before the copy finishes, then refuse its first write.
      await open('different');
      prefs.rejectNextDraftWrite = true;
      files.copying!.complete();
      await _pumpUntilUpload(tester, () => !sources.last.existsSync());
      expect(prefs.rejectNextDraftWrite, isFalse);
      await tester.pumpWidget(const SizedBox.shrink());
      await prefs.reload();
      files.opening = Completer<void>();
      await open();
      final second = draft()!.attachments.single;
      expect(second.name, 'voice-2.m4a');
      expect(
        container()
            .read(composeDraftsProvider)
            .singleWhere((d) => d.recovered)
            .attachments
            .single
            .leaf,
        first.leaf,
      );
      await _openAttachmentMenu(tester);
      await tester.tap(find.text('Files'));
      await tester.pumpAndSettle();
      expect(
        find.text('A voice note must be the only attachment.'),
        findsOneWidget,
      );
      files.opening!.complete();
      final preview = find.byWidgetPredicate(
        (widget) => widget.key.toString().contains(second.leaf!),
      );
      await _pumpUntilUpload(tester, () => preview.evaluate().isNotEmpty);
      expect(draft()!.attachments.single.leaf, second.leaf);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'overlapping picks, draft switches and failed uploads retain every photo',
    (tester) async {
      final temp = Directory.systemTemp.createTempSync('overlap-');
      addTearDown(() => temp.deleteSync(recursive: true));
      final files = _ControlledDraftFiles(() async => temp);
      final source = File('${temp.path}/source.png')
        ..writeAsBytesSync(_pngBytes);
      var response = Completer<http.Response>();
      var requests = 0;
      final config = RelayConfig(
        baseUrl: 'https://relay.example',
        nsec: nostr.Keys.generate().nsec,
      );
      final service = MediaUploadService(
        baseUrl: 'https://relay.example',
        nsec: nostr.Keys.generate().nsec,
        pickGalleryImage: () async => XFile(source.path),
        pickGalleryVideo: () async => null,
        httpClient: http_testing.MockClient((request) async {
          requests++;
          return response.future;
        }),
      );
      Future<void> open() => tester.pumpWidget(
        _buildComposeBar(
          relayConfig: () => _SwitchableRelayConfigNotifier(config),
          overrides: [draftFilesProvider.overrideWithValue(files)],
          uploadService: service,
          onSend: (_, _, {mediaTags = const []}) async {},
        ),
      );
      await open();
      await _expandComposer(tester);
      final container = ProviderScope.containerOf(
        tester.element(find.byType(ComposeBar)),
      );
      final drafts = container.read(composeDraftsProvider.notifier);
      ComposeDraft? current() => drafts.draftFor('channel-1');
      ComposeDraft other() =>
          container.read(composeDraftsProvider).singleWhere((d) => d.recovered);
      final remove = find.byTooltip('Remove attachment');
      Future<void> photos(int n) async {
        await _pumpUntilUpload(tester, () => remove.evaluate().length == n);
        await tester.pumpAndSettle();
      }

      Future<void> send() async {
        response = Completer<http.Response>();
        final previous = requests;
        await tester.tap(find.byIcon(BuzzIcons.arrowUp).hitTestable());
        await _pumpUntilUpload(tester, () => requests > previous);
      }

      Future<void> reject() async {
        response.complete(http.Response('rejected', 400));
        await tester.pumpAndSettle();
      }

      await _openSystemPhotoPicker(tester);
      await photos(1);
      final a = current()!.attachments.single.leaf!;
      await send();
      files.copying = Completer<void>();
      await _openSystemPhotoPicker(tester);
      await _pumpUntilUpload(tester, () => files.copies == 2);
      await reject();
      expect(current(), isNull);
      expect(other().attachments.single.leaf, a);
      expect(drafts.openRecovered(other()), isFalse);
      files.copying!.complete();
      await photos(1);
      final b = current()!.attachments.single.leaf!;
      expect(b, isNot(a));

      // Open A during B's upload. Both captions are empty. B's failure must
      // leave A in the editor even after another keystroke.
      await send();
      final first = container
          .read(composeDraftsProvider)
          .singleWhere((d) => d.attachments.single.leaf == a);
      expect(drafts.openRecovered(first), isTrue);
      await photos(1);
      await reject();
      await _expandComposer(tester);
      await tester.enterText(find.byType(TextField), 'edited');
      expect(current()!.attachments.single.leaf, a);
      expect(other().attachments.single.leaf, b);
      expect(
        temp
            .listSync(recursive: true)
            .whereType<File>()
            .any((f) => f.path.endsWith(a)),
        isTrue,
      );

      // Reverse the order. This time the next photo is fully saved first.
      await send();
      await _openSystemPhotoPicker(tester);
      await photos(1);
      final c = current()!.attachments.single.leaf!;
      await reject();
      expect(current()!.attachments.single.leaf, c);
      final edited = container
          .read(composeDraftsProvider)
          .singleWhere((d) => d.text == 'edited');
      expect(edited.attachments.single.leaf, a);
      expect(drafts.openRecovered(edited), isTrue);
      await _pumpUntilUpload(
        tester,
        () =>
            tester
                .widget<IconButton>(
                  find.widgetWithIcon(IconButton, BuzzIcons.arrowUp),
                )
                .onPressed !=
            null,
      );
      await tester.pumpAndSettle();

      // An uncommitted second item prevents a switch. After an upload
      // failure the two photos are still one message beside the new edit.
      files.fail = true;
      await _openSystemPhotoPicker(tester);
      await photos(2);
      expect(
        drafts.openRecovered(
          container.read(composeDraftsProvider).firstWhere((d) => d.recovered),
        ),
        isFalse,
      );
      expect(current()!.attachments, hasLength(2));
      await send();
      await _expandComposer(tester);
      await tester.enterText(find.byType(TextField), 'next');
      await reject();
      expect(current()!.text, 'next');
      final failed = container
          .read(composeDraftsProvider)
          .singleWhere((d) => d.text == 'edited');
      expect(drafts.openRecovered(failed), isTrue);
      await photos(2);
      expect(current()!.attachments.last.temporary, isNotNull);
      expect(
        container.read(composeDraftsProvider).any((d) => d.text == 'next'),
        isTrue,
      );
      await tester.pumpWidget(const SizedBox.shrink());
      await _testPrefs.reload();
      await open();
      await photos(2);
      expect(find.textContaining('Attachment unavailable'), findsOneWidget);
      expect(
        tester
            .widget<IconButton>(
              find.widgetWithIcon(IconButton, BuzzIcons.arrowUp),
            )
            .onPressed,
        isNull,
      );
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'picked photos survive Back, restart and an app directory move, then discard and send release only their own copies',
    (tester) async {
      final temp = Directory.systemTemp.createTempSync('draft-photos-');
      addTearDown(() => temp.deleteSync(recursive: true));
      var root = Directory('${temp.path}/support');
      final source = File('${temp.path}/pick.png')..writeAsBytesSync(_pngBytes);
      final config = RelayConfig(
        baseUrl: 'https://relay.example',
        nsec: nostr.Keys.generate().nsec,
      );
      final prefs = _ComposerSpeechPrefs(_testPrefs);
      _testPrefs = prefs;
      final sent = <String>[];
      final interrupted = Completer<http.Response>();
      final failed = Completer<http.Response>();
      var attempts = 0;
      final remove = find.byTooltip('Remove attachment');
      final service = MediaUploadService(
        baseUrl: 'https://relay.example',
        nsec: nostr.Keys.generate().nsec,
        pickGalleryImage: () async => XFile(source.path),
        pickGalleryVideo: () async => null,
        httpClient: http_testing.MockClient((request) async {
          expect(request.bodyBytes, _pngBytes);
          if (++attempts == 1) return interrupted.future;
          if (attempts == 2) return failed.future;
          return http.Response(
            jsonEncode({
              'url': 'https://relay.example/media/pick.png',
              'sha256': 'a' * 64,
              'size': _pngBytes.length,
              'type': 'image/png',
              'uploaded': 1,
            }),
            200,
          );
        }),
      );
      List<File> copies() => root.existsSync()
          ? root.listSync(recursive: true).whereType<File>().toList()
          : [];
      Future<void> open({
        String? thread,
        String text = '',
        bool photo = false,
      }) async {
        await tester.pumpWidget(
          _buildComposeBar(
            composeBarKey: thread ?? 'channel',
            threadHeadId: thread,
            overrides: [
              textOutboxDirectoryProvider.overrideWith((_) async => root),
            ],
            relayConfig: () => _SwitchableRelayConfigNotifier(config),
            uploadService: service,
            onSend: (content, recipients, {mediaTags = const []}) async {
              sent.add(content);
              prefs.rejectNextDraftWrite = true;
            },
          ),
        );
        await tester.pumpAndSettle();
        await _expandComposer(tester);
        if (photo) {
          await _pumpUntilUpload(tester, () => remove.evaluate().isNotEmpty);
          await tester.pumpAndSettle();
        }
        expect(remove, photo ? findsOneWidget : findsNothing);
        expect(
          tester.widget<TextField>(find.byType(TextField)).controller!.text,
          text,
        );
      }

      Future<void> pick() async {
        await _openSystemPhotoPicker(tester);
        await tester.pumpAndSettle();
        await _pumpUntilUpload(tester, () => remove.evaluate().isNotEmpty);
        await tester.pumpAndSettle();
      }

      Future<void> close() async {
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
      }

      await open();
      await tester.enterText(find.byType(TextField), 'Apple');
      await pick();
      expect(copies().single.readAsBytesSync(), _pngBytes);
      expect(source.existsSync(), isTrue);
      await open(thread: 'reply');
      await pick();
      expect(copies(), hasLength(2));
      await open(text: 'Apple', photo: true);
      await close();
      source.deleteSync();
      await _testPrefs.reload();
      await open(thread: 'reply', photo: true);
      await close();
      root = root.renameSync('${temp.path}/updated-support');
      await open(thread: 'reply', photo: true);
      await tester.tap(remove);
      await _pumpUntilUpload(tester, () => copies().length == 1);
      await close();
      await open(thread: 'reply');
      await open(text: 'Apple', photo: true);
      // Leaving during upload must not surrender the only copy.
      await tester.tap(find.byIcon(BuzzIcons.arrowUp).hitTestable());
      await _pumpUntilUpload(tester, () => attempts == 1);
      // Same live process. The upload is already running and must not
      // reappear as an invitation to send the same photo again.
      await open(thread: 'reply');
      await open();
      await close();
      interrupted.complete(http.Response('rejected', 400));
      await tester.pump();
      await _testPrefs.reload();
      await open(text: 'Apple', photo: true);
      expect(sent, isEmpty);
      expect(copies().single.readAsBytesSync(), _pngBytes);
      await close();
      // An unavailable file never turns this into a text-only send.
      final saved = copies().single;
      saved.deleteSync();
      await open(text: 'Apple', photo: true);
      expect(find.textContaining('Attachment unavailable'), findsOneWidget);
      expect(
        tester
            .widget<IconButton>(
              find.widgetWithIcon(IconButton, BuzzIcons.arrowUp),
            )
            .onPressed,
        isNull,
      );
      await close();
      saved.writeAsBytesSync(_pngBytes);
      await open(text: 'Apple', photo: true);
      await tester.tap(find.byIcon(BuzzIcons.arrowUp).hitTestable());
      await _pumpUntilUpload(tester, () => attempts == 2);
      await tester.enterText(find.byType(TextField), 'Next message');
      failed.complete(http.Response('rejected', 400));
      await tester.pumpAndSettle();
      await close();
      await open(text: 'Next message');
      final container = ProviderScope.containerOf(
        tester.element(find.byType(ComposeBar)),
      );
      final drafts = container.read(composeDraftsProvider.notifier);
      final recovered = container
          .read(composeDraftsProvider)
          .singleWhere((d) => d.recovered);
      expect(recovered.text, 'Apple');
      drafts.openRecovered(recovered);
      await _pumpUntilUpload(tester, () => remove.evaluate().isNotEmpty);
      await tester.pumpAndSettle();
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        'Apple',
      );
      await tester.tap(find.byIcon(BuzzIcons.arrowUp).hitTestable());
      await _pumpUntilUpload(tester, () => sent.isNotEmpty && copies().isEmpty);
      expect(
        sent.single,
        'Apple\n![image](https://relay.example/media/pick.png)',
      );
      await close();
      await prefs.reload();
      await open(text: 'Next message');
      expect(prefs.rejectNextDraftWrite, isFalse);
      expect(
        ProviderScope.containerOf(
          tester.element(find.byType(ComposeBar)),
        ).read(composeDraftsProvider),
        hasLength(1),
      );
      await close();
    },
  );
}
