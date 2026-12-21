import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../theme/theme_provider.dart' show savedPrefsProvider;
import 'activity_api.dart';
import 'activity_flags.dart';

/// The controls and the explicit reader share one writer per account and relay.
/// Its lifetime includes switches away from a community during a save.
final activityMuteEditsProvider = Provider.family<ActivityMuteEdits, String>((
  ref,
  key,
) {
  final prefs = ref.read(savedPrefsProvider);
  final flags = PrefsActivityFlagStorage(prefs, key).load();
  final edits = ActivityMuteEdits(prefs, key);
  // An edit can reach disk before the first plan save. Keep recording
  // opposite taps even before the reader reconnects to rebuild that plan.
  edits.active =
      edits.cutoff != null ||
      edits._pending.any((e) => e.type == ReadIntentType.setState) ||
      (flags != null && (flags.carried || flags.journal.containsKey('plan')));
  return edits;
});

class ActivityMuteEdits extends ChangeNotifier {
  ActivityMuteEdits(this._prefs, String scope)
    : _key = 'buzz-v1-mute-edits.v1:$scope' {
    try {
      for (final raw in _prefs.getStringList(_key) ?? const <String>[]) {
        if (raw.startsWith(_cutoffKey)) {
          cutoff = List<String>.from(
            jsonDecode(raw.substring(_cutoffKey.length)) as List,
          );
          continue;
        }
        if (raw.startsWith('mark:')) {
          final value = jsonDecode(raw.substring(5)) as Map;
          final target = value['target'] as Map;
          final id = target['channel_id'] as String;
          final root = target['root_id'] as String?;
          final message = value['message_id'] as String?;
          _pending.add(switch (value['type']) {
            'mark_through' => ReadIntent.markThrough(
              id,
              message!,
              rootId: root,
            ),
            'mark_read' => ReadIntent.markRead(id, message!, rootId: root),
            'mark_unread' => ReadIntent.markUnread(
              id,
              rootId: root,
              messageId: message,
            ),
            _ => throw const FormatException('Invalid saved read action'),
          });
          continue;
        }
        final entry = Map<String, bool>.from(
          jsonDecode(raw) as Map,
        ).entries.single;
        _pending.add(ReadIntent.setState(entry.key, muted: entry.value));
      }
    } on Object {
      _readable = false;
    }
  }

  final SharedPreferences _prefs;
  final String _key;
  final _pending = <ReadIntent>[];
  // Until the first plan save succeeds, persist the frozen IDs in the
  // same preference write as each later edit. The journal wins once saved.
  static const _cutoffKey = 'cutoff:';
  List<String>? cutoff;
  bool active = false;
  bool _readable = true;
  // Removing the final edit still leaves a write owed across community switches.
  int _revision = 0;
  int _saved = 0;
  bool get hasWork => !_readable || _pending.isNotEmpty || _saved != _revision;
  Future<bool> _writes = Future.value(true);

  void record(String id, bool muted) {
    if (!active || !_readable) return;
    _append([ReadIntent.setState(id, muted: muted)]);
  }

  // Unlike mutes, reads must survive even before the first plan exists.
  void recordMarks(List<ReadIntent> marks) {
    if (!_readable || marks.isEmpty) return;
    for (final mark in marks) {
      if (mark.type == ReadIntentType.setState ||
          mark.type == ReadIntentType.carryUnread) {
        throw ArgumentError('Expected only read marks');
      }
    }
    _append(marks);
  }

  void _append(List<ReadIntent> actions) {
    _pending.addAll(actions);
    unawaited(_save());
    notifyListeners();
  }

  Future<bool> _save() {
    final revision = ++_revision;
    final snapshot = [
      if (cutoff != null) _cutoffKey + jsonEncode(cutoff),
      for (final e in _pending)
        if (e.type == ReadIntentType.setState)
          jsonEncode({e.channelId: e.muted})
        else
          'mark:${jsonEncode(e.toWire())}',
    ];
    return _writes = _writes.then((_) async {
      try {
        if (!await _prefs.setStringList(_key, snapshot)) return false;
        _saved = revision;
        return true;
      } on Object {
        return false;
      }
    });
  }

  Future<ReadIntent?> firstSaved() async {
    if (!_readable) return null;
    while (_saved != _revision) {
      if (!await _writes && !await _save()) return null;
    }
    return _pending.firstOrNull;
  }

  Future<bool> acknowledge(ReadIntent edit) async {
    // Repeated callbacks retry the save, never remove the following edit.
    if (_pending.isNotEmpty && identical(_pending.first, edit)) {
      _pending.removeAt(0);
    }
    return _save();
  }
}
