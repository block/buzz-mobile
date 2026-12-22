import 'dart:async';

import 'package:flutter/foundation.dart';

import 'activity_api.dart';
import 'activity_store.dart';

/// One binding, one POST at a time. A shared signal has different content
/// from every individual write, so it always survives an exact match.
class ActivitySignals {
  ActivitySignals({
    required this.delay,
    required this.reads,
    required this.refresh,
  });

  final Duration Function() delay;
  final int Function() reads;
  final VoidCallback refresh;
  Timer? _timer;
  bool _writing = false;
  final _covered = <String>{};
  String? _candidate;
  int? _atRead;
  bool _unmatched = false;

  void beginWrite() => _writing = true;

  void receive(String content) {
    if (_covered.contains(content)) return;
    final started = reads();
    if (_atRead != started) {
      _candidate = null;
      _unmatched = false;
      _atRead = started;
    }
    // One outstanding write can cover at most one distinct signal.
    // A second distinct signal guarantees this burst needs a read.
    if (!_writing ||
        content.isEmpty ||
        content.length > 256 ||
        (_candidate != null && _candidate != content)) {
      _unmatched = true;
    } else {
      _candidate = content;
    }
    _timer ??= Timer(delay(), _flush);
  }

  Future<void> cover(
    IntentResponse result,
    List<ReadIntent> intents,
    ActivityStore store,
    int started,
  ) async {
    final signal = result.signal;
    if (signal == null ||
        !result.outcomes.contains(IntentOutcome.applied) ||
        result.outcomes.contains(IntentOutcome.unknown)) {
      return;
    }
    final targets = {
      for (final row in result.rows) (row.channelId, row.rootId),
    };
    for (final (i, intent) in intents.indexed) {
      if (result.outcomes[i] == IntentOutcome.applied &&
          !targets.contains((intent.channelId, intent.rootId))) {
        return;
      }
    }
    try {
      if (!await store.applyWriteRows(result.rows, started)) return;
    } on Object catch (error) {
      // A cache failure must never turn committed writes into retries.
      debugPrint('Activity write rows failed: ${error.runtimeType}');
      return;
    }
    if (_candidate == signal) _candidate = null;
    _covered.add(signal);
    if (_covered.length > 32) _covered.remove(_covered.first);
  }

  void endWrite() {
    _writing = false;
    if (_timer != null && !_timer!.isActive) _flush();
    if (_candidate != null) _unmatched = true;
    _candidate = null;
  }

  void _flush() {
    if (_writing && !_unmatched && _candidate != null) return;
    final needed = _atRead == reads() && (_unmatched || _candidate != null);
    clear();
    if (needed) refresh();
  }

  void clear() {
    _timer?.cancel();
    _timer = null;
    _candidate = null;
    _atRead = null;
    _unmatched = false;
  }
}
