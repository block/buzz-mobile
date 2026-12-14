import 'dart:async';
import 'dart:typed_data';

import 'package:buzz/features/channels/native_sheet_emoji.dart';
import 'package:flutter_test/flutter_test.dart';

Future<void> _wait(int milliseconds) =>
    Future<void>.delayed(Duration(milliseconds: milliseconds));

void main() {
  test(
    'loads each emoji once, keeps its bytes, and batches the resends',
    () async {
      final loads = <String>[];
      final pending = <String, Completer<Uint8List>>{};
      var resends = 0;
      final emoji = NativeSheetEmoji(
        // Like an emoji too large for the shared bytes cache.
        lookup: (_) => null,
        load: (url, _) {
          loads.add(url);
          return (pending[url] = Completer<Uint8List>()).future;
        },
        onLoaded: () => resends++,
        batch: const Duration(milliseconds: 40),
      );
      addTearDown(emoji.close);
      const a = 'https://relay.example/media/a.png';
      const b = 'https://relay.example/media/b.png';
      const broken = 'https://relay.example/media/broken.png';

      expect(emoji.bytesFor(a), isNull);
      expect(emoji.bytesFor(b), isNull);
      expect(emoji.bytesFor(broken), isNull);
      expect(emoji.bytesFor(a), isNull);
      expect(loads, [a, b, broken]);

      pending[a]!.complete(Uint8List.fromList([1]));
      await _wait(10);
      pending[b]!.complete(Uint8List.fromList([2]));
      pending[broken]!.completeError(Exception('404'));
      await _wait(80);
      expect(resends, 1);
      expect(emoji.bytesFor(a), [1]);
      expect(emoji.bytesFor(b), [2]);
      // A failed emoji keeps its placeholder without loading again.
      expect(emoji.bytesFor(broken), isNull);
      expect(loads, [a, b, broken]);
    },
  );

  test('downloads four at a time and keeps no oversized emoji', () async {
    final pending = <String, Completer<Uint8List>>{};
    final emoji = NativeSheetEmoji(
      lookup: (_) => null,
      load: (url, _) => (pending[url] = Completer<Uint8List>()).future,
      onLoaded: () {},
      batch: const Duration(milliseconds: 10),
    );
    addTearDown(emoji.close);
    final urls = [
      for (var i = 0; i < 6; i++) 'https://relay.example/media/$i.png',
    ];
    for (final url in urls) {
      expect(emoji.bytesFor(url), isNull);
    }
    expect(pending.keys, urls.take(4));

    pending[urls[0]]!.complete(Uint8List(NativeSheetEmoji.maxBytes + 1));
    await _wait(0);
    expect(pending.keys, urls.take(5));
    expect(emoji.bytesFor(urls[0]), isNull);
    expect(pending.keys, urls.take(5));
  });

  test('reuses bytes another surface loaded, and stops once closed', () async {
    const cached = 'https://relay.example/media/cached.png';
    const slow = 'https://relay.example/media/slow.png';
    final release = Completer<Uint8List>();
    var resends = 0;
    late Future<void> cancel;
    final emoji = NativeSheetEmoji(
      lookup: (url) => url == cached ? Uint8List.fromList([3]) : null,
      load: (_, cancelled) {
        cancel = cancelled;
        return release.future;
      },
      onLoaded: () => resends++,
      batch: const Duration(milliseconds: 10),
    );

    expect(emoji.bytesFor(cached), [3]);
    expect(emoji.bytesFor(slow), isNull);
    var wasCancelled = false;
    unawaited(cancel.then((_) => wasCancelled = true));
    emoji.close();
    await _wait(0);
    expect(wasCancelled, isTrue);
    release.complete(Uint8List.fromList([4]));
    await _wait(40);
    expect(resends, 0);
  });
}
