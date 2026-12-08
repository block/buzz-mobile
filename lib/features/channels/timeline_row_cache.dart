import 'package:flutter/widgets.dart';

import 'timeline_message.dart';

/// Built timeline rows, kept for reuse.
///
/// A rebuild of a message list (a new bottom inset as the composer grows or
/// the keyboard moves, a live event arriving on another row, or a page
/// dependency settling after a reconnect) builds new row widgets, and Flutter
/// rebuilds every built row for them. Returning the previous widget instead
/// skips that work. Anything a row reads from providers still rebuilds it
/// through its own watch.
class TimelineRowCache {
  static const _limit = 400;

  // Dart's default Map preserves insertion order, so remove+reinsert tracks
  // recency for O(1) LRU eviction.
  final Map<String, _BuiltRow> _rows = {};
  List<Object?> _shared = const [];

  /// Starts over when anything every row is built from has changed.
  void retainFor(List<Object?> shared) {
    if (_sameInputs(_shared, shared)) return;
    _rows.clear();
    _shared = shared;
  }

  /// The row built for [message] from the same [inputs], if any.
  Widget? reuse(TimelineMessage message, List<Object?> inputs) {
    final row = _rows[message.id];
    if (row == null || !identical(row.message, message)) return null;
    if (!_sameInputs(row.inputs, inputs)) return null;
    _rows.remove(message.id);
    _rows[message.id] = row;
    return row.widget;
  }

  /// Keeps [widget] as the row built for [message] from [inputs].
  Widget keep(TimelineMessage message, List<Object?> inputs, Widget widget) {
    _rows.remove(message.id);
    while (_rows.length >= _limit) {
      _rows.remove(_rows.keys.first);
    }
    _rows[message.id] = (message: message, inputs: inputs, widget: widget);
    return widget;
  }
}

typedef _BuiltRow = ({
  TimelineMessage message,
  List<Object?> inputs,
  Widget widget,
});

bool _sameInputs(List<Object?> a, List<Object?> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (!identical(a[i], b[i]) && a[i] != b[i]) return false;
  }
  return true;
}
