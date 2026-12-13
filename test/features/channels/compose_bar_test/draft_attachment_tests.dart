part of '../compose_bar_test.dart';

void draftAttachmentTests() {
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
            onSend: (content, recipients, {mediaTags = const []}) async =>
                sent.add(content),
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
      await open(text: 'Next message');
      await close();
    },
  );
}
