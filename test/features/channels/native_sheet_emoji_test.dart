import 'dart:async';
import 'dart:typed_data';

import 'package:buzz/features/channels/native_sheet_emoji.dart';
import 'package:flutter_test/flutter_test.dart';

Future<void> _wait(int milliseconds) =>
    Future<void>.delayed(Duration(milliseconds: milliseconds));

void main() {
  test('sends each emoji once, and a failed one as null', () async {
    final loads = <String>[];
    final pending = <String, Completer<Uint8List>>{};
    final sent = <String>[];
    final emoji = NativeSheetEmoji(
      lookup: (_) => null,
      load: (url, _) {
        loads.add(url);
        return (pending[url] = Completer<Uint8List>()).future;
      },
      send: (url, bytes) => sent.add('$url ${bytes?.join(',')}'),
    );
    addTearDown(emoji.close);
    const a = 'https://relay.example/media/a.png';
    const broken = 'https://relay.example/media/broken.png';

    emoji
      ..request(a)
      ..request(broken)
      ..request(a);
    expect(loads, [a, broken]);
    pending[a]!.complete(Uint8List.fromList([1]));
    pending[broken]!.completeError(Exception('404'));
    await _wait(0);
    // Asking again, as each resend of the rows does, sends nothing more.
    emoji
      ..request(a)
      ..request(broken);
    await _wait(0);
    expect(sent, ['$a 1', '$broken null']);
    expect(loads, [a, broken]);
  });

  test('downloads four at a time', () async {
    final pending = <String, Completer<Uint8List>>{};
    final emoji = NativeSheetEmoji(
      lookup: (_) => null,
      load: (url, _) => (pending[url] = Completer<Uint8List>()).future,
      send: (_, _) {},
    );
    addTearDown(emoji.close);
    final urls = [
      for (var i = 0; i < 6; i++) 'https://relay.example/media/$i.png',
    ];
    urls.forEach(emoji.request);
    expect(pending.keys, urls.take(4));

    pending[urls[0]]!.complete(Uint8List(1));
    await _wait(0);
    expect(pending.keys, urls.take(5));
  });

  test('a finished load lets go of its cancel handle', () async {
    final pending = <String, Completer<Uint8List>>{};
    final cancelled = <String>[];
    final emoji = NativeSheetEmoji(
      lookup: (_) => null,
      load: (url, cancel) {
        // The loader keeps the download, and its bytes, attached to this
        // handle until it completes.
        unawaited(cancel.then((_) => cancelled.add(url)));
        return (pending[url] = Completer<Uint8List>()).future;
      },
      send: (_, _) {},
    );
    const done = 'https://relay.example/media/done.png';
    const slow = 'https://relay.example/media/slow.png';
    emoji
      ..request(done)
      ..request(slow);
    pending[done]!.complete(Uint8List(1));
    await _wait(0);
    emoji.close();
    await _wait(0);
    expect(cancelled, [slow]);
  });

  test('sends bytes another surface loaded without a download, and nothing '
      'once closed', () async {
    const cached = 'https://relay.example/media/cached.png';
    const slow = 'https://relay.example/media/slow.png';
    final release = Completer<Uint8List>();
    final sent = <String>[];
    late Future<void> cancel;
    final emoji = NativeSheetEmoji(
      lookup: (url) => url == cached ? Uint8List.fromList([3]) : null,
      load: (_, cancelled) {
        cancel = cancelled;
        return release.future;
      },
      send: (url, bytes) => sent.add('$url ${bytes?.join(',')}'),
    );

    emoji
      ..request(cached)
      ..request(slow);
    // Sent after the caller's own message, not during the request.
    expect(sent, isEmpty);
    await _wait(0);
    expect(sent, ['$cached 3']);
    var wasCancelled = false;
    unawaited(cancel.then((_) => wasCancelled = true));
    emoji.close();
    await _wait(0);
    expect(wasCancelled, isTrue);
    release.complete(Uint8List.fromList([4]));
    await _wait(0);
    expect(sent, hasLength(1));
  });
}
