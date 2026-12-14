import 'dart:async';
import 'dart:collection';

import 'package:flutter/foundation.dart';

/// Custom emoji images for the native reactions sheet, which downloads
/// nothing itself: a row carries an emoji's bytes once they are here, and
/// shows its placeholder until then. Loading here lets the shared loader
/// read the disk cache, wait out a variant the relay is still building and
/// fall back to the original, which the sheet's own loader can't.
class NativeSheetEmoji {
  NativeSheetEmoji({
    required this.lookup,
    required this.load,
    required this.onLoaded,
    this.batch = const Duration(milliseconds: 100),
  });

  /// Bytes another surface already loaded, or null.
  final Uint8List? Function(String url) lookup;

  /// Loads [url]'s bytes, giving up once `cancel` completes.
  final Future<Uint8List> Function(String url, Future<void> cancel) load;

  /// Resends the rows. Called once per [batch] of arrivals, since the sheet
  /// rebuilds every row on each resend.
  final VoidCallback onLoaded;
  final Duration batch;

  /// Emoji downloading at once, and the largest kept, both as the sheet's
  /// own loader allowed.
  static const maxLoads = 4;
  static const maxBytes = 8 * 1024 * 1024;

  // Kept for the life of the sheet, unlike the shared bytes cache, so an
  // emoji over that cache's size limit never falls back to its placeholder.
  final _bytes = <String, Uint8List>{};
  final _loading = <String>{};
  final _queued = Queue<String>();
  var _running = 0;
  final _closed = Completer<void>();
  Timer? _flush;

  /// [url]'s bytes, or null while they load.
  Uint8List? bytesFor(String url) {
    final bytes = _bytes[url] ?? lookup(url);
    if (bytes != null) return _bytes[url] = bytes;
    if (!_closed.isCompleted && _loading.add(url)) {
      _queued.add(url);
      _pump();
    }
    return null;
  }

  void _pump() {
    while (_running < maxLoads && _queued.isNotEmpty && !_closed.isCompleted) {
      _running++;
      unawaited(
        _load(_queued.removeFirst()).whenComplete(() {
          _running--;
          _pump();
        }),
      );
    }
  }

  Future<void> _load(String url) async {
    try {
      final bytes = await load(url, _closed.future);
      // Larger ones keep their placeholder.
      if (bytes.length > maxBytes) return;
      _bytes[url] = bytes;
    } on Object {
      // The row keeps its placeholder.
      return;
    }
    if (_closed.isCompleted) return;
    _flush ??= Timer(batch, () {
      _flush = null;
      onLoaded();
    });
  }

  void close() {
    _closed.complete();
    _flush?.cancel();
  }
}
