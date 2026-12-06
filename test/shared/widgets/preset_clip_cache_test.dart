import 'dart:io';
import 'dart:typed_data';

import 'package:buzz/shared/relay/media_disk_cache.dart';
import 'package:buzz/shared/widgets/preset_clip_cache.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  final clipUrl = Uri.parse(
    'https://dwwgwmfqqjotj.cloudfront.net/avatars/20260925T154625166Z/hevc/gloopies/gloopies-13.mp4',
  );
  final clip = Uint8List.fromList(List.filled(1024, 7));
  late Directory directory;
  late MediaDiskCache disk;
  late List<Uri> requests;

  PresetClipCache clips({String type = 'video/mp4', int status = 200}) =>
      PresetClipCache(
        disk,
        MockClient((request) async {
          requests.add(request.url);
          return http.Response.bytes(
            clip,
            status,
            headers: {'content-type': type},
          );
        }),
      );

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('preset_clip_cache');
    disk = MediaDiskCache.open(directory);
    requests = [];
  });

  tearDown(() async {
    await disk.dispose();
    await directory.delete(recursive: true);
  });

  test('a second open reads the saved file without a request', () async {
    // The first open streams the clip; the download saves it meanwhile.
    expect(await clips().fileOrFill(clipUrl), isNull);
    await clips().fill(clipUrl);
    expect(requests, [clipUrl]);

    // A later open, even from a new cache object, reads the file.
    final saved = await clips().fileOrFill(clipUrl);
    expect(await saved!.readAsBytes(), clip);
    expect(saved.path, endsWith('.mp4'));
    expect(requests, [clipUrl]);
  });

  test('saves only a successful video response', () async {
    await clips(status: 403, type: 'application/xml').fill(clipUrl);
    await clips(type: 'text/html').fill(clipUrl);
    expect(await disk.contains(clipUrl.toString()), isFalse);
  });
}
