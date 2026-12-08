import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../relay/relay_provider.dart' show RelayConfig;
import '../theme/community_theme_preference.dart';

const _version = 1;
const maxHomeFeedSnapshotCards = 500;
const maxHomeFeedSnapshotBytes = 512 * 1024;

final homeFeedSnapshotStorageProvider = Provider<HomeFeedSnapshotStorage?>(
  (ref) => null,
);

typedef HomeFeedSnapshotToken = ({String key, int epoch});

/// The last settled feed, under the app's private, non-backed-up cache root.
class HomeFeedSnapshotStorage {
  HomeFeedSnapshotStorage(Directory root)
    : _directory = Directory('${root.path}/home-feed');

  final Directory _directory;
  final _epochs = <String, int>{};
  final _saved = <String, String>{};
  final _latest = <String, String?>{};
  Future<void> _tail = Future.value();

  static String key(String pubkey, String relayUrl) {
    final relay = normalizeCommunityRelayUrl(
      RelayConfig(baseUrl: normalizeCommunityRelayUrl(relayUrl)).baseUrl,
    );
    final scope = '${pubkey.toLowerCase()}\n$relay';
    final digest = sha256.convert(utf8.encode(scope));
    return 'v$_version-$digest';
  }

  HomeFeedSnapshotToken capture(String pubkey, String relayUrl) {
    final scope = key(pubkey, relayUrl);
    return (key: scope, epoch: _epochs.putIfAbsent(scope, () => 0));
  }

  List<T>? read<T>(HomeFeedSnapshotToken token, T Function(Object?) decode) {
    if (_epochs[token.key] != token.epoch) return null;
    try {
      final file = _file(token.key);
      final String? raw;
      if (_latest.containsKey(token.key)) {
        raw = _latest[token.key];
      } else if (_saved[token.key] case final saved?) {
        raw = saved;
      } else {
        if (!file.existsSync()) return null;
        if (file.lengthSync() > maxHomeFeedSnapshotBytes) {
          throw const FormatException('size');
        }
        raw = file.readAsStringSync();
      }
      if (raw == null) return null;
      final json = jsonDecode(raw) as Map<String, dynamic>;
      final cards = json['cards'] as List;
      if (json['version'] != _version ||
          json['count'] != cards.length ||
          cards.length > maxHomeFeedSnapshotCards) {
        throw const FormatException('Home snapshot envelope');
      }
      final result = cards.map(decode).toList();
      if (!_latest.containsKey(token.key)) _saved[token.key] = raw;
      return result;
    } catch (_) {
      // A bad read discards the file without retiring a future refresh.
      _discard(token.key).ignore();
      return null;
    }
  }

  Future<void> write(HomeFeedSnapshotToken token, List<Object> cards) {
    if (_epochs[token.key] != token.epoch) return Future.value();
    if (cards.length > maxHomeFeedSnapshotCards) return _discard(token.key);
    final raw = jsonEncode({
      'version': _version,
      'count': cards.length,
      'cards': cards,
    });
    if (_saved[token.key] == raw && _latest[token.key] == raw) {
      return Future.value();
    }
    final bytes = utf8.encode(raw);
    if (bytes.length > maxHomeFeedSnapshotBytes) return _discard(token.key);
    _latest[token.key] = raw;
    return _enqueue(() async {
      if (_epochs[token.key] != token.epoch ||
          _latest[token.key] != raw ||
          _saved[token.key] == raw) {
        return;
      }
      await _directory.create(recursive: true);
      final temp = await File(
        '${_directory.path}/${token.key}.tmp',
      ).writeAsBytes(bytes, flush: true);
      await temp.rename(_file(token.key).path);
      _saved[token.key] = raw;
    });
  }

  Future<void> remove(String pubkey, String relayUrl) =>
      _removeKey(key(pubkey, relayUrl));

  Future<void> removeOrphans(Set<String> retained) async {
    try {
      final keys = {
        ..._epochs.keys,
        if (_directory.existsSync())
          for (final file in _directory.listSync(followLinks: false))
            file.uri.pathSegments.last.split('.').first,
      };
      await Future.wait([
        for (final key in keys.difference(retained)) _removeKey(key),
      ]);
    } catch (error) {
      debugPrint('[HomeFeedSnapshotStorage] orphan cleanup failed: $error');
    }
  }

  Future<void> _removeKey(String key) {
    _epochs[key] = (_epochs[key] ?? 0) + 1;
    return _discard(key);
  }

  Future<void> _discard(String key) {
    _latest[key] = null;
    return _enqueue(() async {
      _saved.remove(key);
      for (final file in [_file(key), File('${_directory.path}/$key.tmp')]) {
        if (await file.exists()) await file.delete();
      }
    });
  }

  File _file(String key) => File('${_directory.path}/$key.json');

  Future<void> _enqueue(Future<void> Function() operation) {
    final pending = _tail.then((_) => operation());
    _tail = pending.then((_) {}, onError: (Object error) {});
    return pending;
  }
}
