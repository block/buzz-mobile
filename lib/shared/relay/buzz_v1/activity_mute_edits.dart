import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../theme/theme_provider.dart' show savedPrefsProvider;
import 'activity_flags.dart';

/// The controls and the explicit reader share one writer per account and relay.
/// Its lifetime includes switches away from a community during a save.
final activityMuteEditsProvider = Provider.family<ActivityMuteEdits, String>((
  ref,
  key,
) {
  final prefs = ref.read(savedPrefsProvider);
  final flags = PrefsActivityFlagStorage(prefs, key).load();
  return ActivityMuteEdits(prefs, key)
    ..active =
        flags != null && (flags.carried || flags.journal.containsKey('plan'));
});

class ActivityMuteEdits extends ChangeNotifier {
  ActivityMuteEdits(this._prefs, String scope)
    : _key = 'buzz-v1-mute-edits.v1:$scope' {
    try {
      for (final raw in _prefs.getStringList(_key) ?? const <String>[]) {
        final entry = Map<String, bool>.from(
          jsonDecode(raw) as Map,
        ).entries.single;
        _pending.add(entry);
      }
    } on Object {
      _readable = false;
    }
  }

  final SharedPreferences _prefs;
  final String _key;
  final _pending = <MapEntry<String, bool>>[];
  bool active = false;
  bool _readable = true;
  bool get hasWork => !_readable || _pending.isNotEmpty;
  Future<bool> _writes = Future.value(true);

  void record(String id, bool muted) {
    if (!active || !_readable) return;
    _pending.add(MapEntry(id, muted));
    unawaited(_save());
    notifyListeners();
  }

  Future<bool> _save() {
    final snapshot = [
      for (final e in _pending) jsonEncode({e.key: e.value}),
    ];
    return _writes = _writes.then((_) async {
      try {
        return await _prefs.setStringList(_key, snapshot);
      } on Object {
        return false;
      }
    });
  }

  Future<MapEntry<String, bool>?> firstSaved() async {
    if (!_readable || _pending.isEmpty) return null;
    final first = _pending.first;
    if (!await _writes && !await _save()) return null;
    return first;
  }

  Future<bool> acknowledge(MapEntry<String, bool> edit) async {
    // Repeated callbacks retry the save, never remove the following edit.
    if (_pending.isNotEmpty && identical(_pending.first, edit)) {
      _pending.removeAt(0);
    }
    return _save();
  }
}
