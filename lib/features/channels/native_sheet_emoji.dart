import 'dart:async';
import 'dart:collection';

import 'package:flutter/foundation.dart';

/// Custom emoji images for the native reactions sheet, which downloads
/// nothing itself. Each emoji's bytes go to the sheet once, which decodes
/// them once and shows them on just the glyphs waiting for them. Loading here
/// lets the shared loader read the disk cache, wait out a variant the relay
/// is still building and fall back to the original.
class NativeSheetEmoji {
  NativeSheetEmoji({
    required this.lookup,
    required this.load,
    required this.send,
  });

  /// Bytes another surface already loaded, or null.
  final Uint8List? Function(String url) lookup;

  /// Loads [url]'s bytes, giving up once `cancel` completes.
  final Future<Uint8List> Function(String url, Future<void> cancel) load;

  /// Sends [url]'s bytes to the sheet, or null when they can't be loaded.
  final void Function(String url, Uint8List? bytes) send;

  /// Emoji downloading at once, as the sheet's own loader allowed.
  static const maxLoads = 4;

  final _requested = <String>{};
  final _queued = Queue<String>();
  final _closed = Completer<void>();
  // One per running load, dropped when it ends: a finished load stays
  // attached to its handle, and through it to the downloaded bytes.
  final _cancels = <Completer<void>>{};
  var _running = 0;

  /// Sends [url]'s bytes to the sheet once: right away when another surface
  /// already loaded them, otherwise after a queued download.
  void request(String url) {
    if (_closed.isCompleted || !_requested.add(url)) return;
    final cached = lookup(url);
    if (cached != null) {
      // After the message the caller is building, which presents or updates
      // the sheet.
      scheduleMicrotask(() => _send(url, cached));
      return;
    }
    _queued.add(url);
    _pump();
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
    final cancel = Completer<void>();
    _cancels.add(cancel);
    Uint8List? bytes;
    try {
      bytes = await load(url, cancel.future);
    } on Object {
      // The sheet shows its fallback.
    } finally {
      _cancels.remove(cancel);
    }
    _send(url, bytes);
  }

  void _send(String url, Uint8List? bytes) {
    if (!_closed.isCompleted) send(url, bytes);
  }

  void close() {
    _closed.complete();
    for (final cancel in _cancels) {
      cancel.complete();
    }
    _cancels.clear();
  }
}
