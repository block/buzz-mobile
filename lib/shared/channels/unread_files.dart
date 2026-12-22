import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:file/file.dart';

// Two compact references per conversation. This initial budget keeps a
// burst under 64 Ki characters. It is a cache tradeoff, not a relay limit.
const maxHighlightChannels = 128;
const maxHighlightLength = 64 * 1024;

/// One cache file per account and relay. Keep frequent writes off Android's
/// shared preferences queue. All operations enter in call order, including
/// cleanup and a new reader after a community switch.
class UnreadFiles {
  UnreadFiles(this.directory);
  final Directory directory;
  late Future<void> _tail = Future.value();

  Future<T> _enqueue<T>(Future<T> Function() action) {
    final result = _tail.then((_) => action());
    _tail = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }

  String _name(String key) => sha256.convert(utf8.encode(key)).toString();

  Future<String?> read(String key) => _enqueue(() async {
    final file = directory.childFile(_name(key));
    if (!await file.exists() || await file.length() > 4 * maxHighlightLength) {
      return null;
    }
    return file.readAsString();
  });

  Future<void> write(String key, String raw) => _enqueue(() async {
    await directory.create(recursive: true);
    final name = _name(key);
    final pending = directory.childFile('$name.tmp');
    await pending.writeAsString(raw);
    await pending.rename(directory.childFile(name).path);
  });

  Future<void> remove(String key) => _enqueue(() async {
    final name = _name(key);
    for (final leaf in [name, '$name.tmp']) {
      final file = directory.childFile(leaf);
      if (await file.exists()) await file.delete();
    }
  });

  Future<void> removeOrphans(Set<String> keys) => _enqueue(() async {
    if (!await directory.exists()) return;
    final retained = keys.map(_name).toSet();
    await for (final file in directory.list(followLinks: false)) {
      if (file is File && !retained.contains(file.basename)) {
        await file.delete();
      }
    }
  });
}
