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
      edits._head.any((e) => e.type == ReadIntentType.setState) ||
      (flags != null && (flags.carried || flags.journal.containsKey('plan')));
  return edits;
});

class ActivityMuteEdits extends ChangeNotifier {
  ActivityMuteEdits(this._prefs, String scope)
    : _key = 'buzz-v1-mute-edits.v1:$scope' {
    try {
      // Page zero is the previous single preference. Append to the tail
      // only and retire pages from the front. Keys never need renumbering.
      for (final key in _prefs.getKeys()) {
        if (key == _key) _pages.add(0);
        if (key.startsWith('$_key/')) {
          _pages.add(int.parse(key.substring(_key.length + 1)));
        }
      }
      _pages.sort();
      if (_pages.isNotEmpty) {
        _head = _load(_pages.first);
        if (_head.isEmpty && _pages.length == 1) {
          _pages.clear();
          return;
        }
        _tail = _pages.length == 1 ? _head : _load(_pages.last);
      }
    } on Object {
      _readable = false;
    }
  }

  String _name(int page) => page == 0 ? _key : '$_key/$page';
  final _pages = <int>[];
  List<ReadIntent> _head = [];
  List<ReadIntent> _tail = [];
  final _dirty = <int, List<ReadIntent>>{};

  List<ReadIntent> _load(int page) {
    final result = <ReadIntent>[];
    for (final raw in _prefs.getStringList(_name(page))!) {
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
        result.add(switch (value['type']) {
          'mark_through' => ReadIntent.markThrough(id, message!, rootId: root),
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
      result.add(ReadIntent.setState(entry.key, muted: entry.value));
    }
    return result;
  }

  final SharedPreferences _prefs;
  final String _key;

  // Until the first plan save succeeds, persist the frozen IDs in the
  // same preference write as each later edit. The journal wins once saved.
  static const _cutoffKey = 'cutoff:';
  List<String>? cutoff;
  bool active = false;
  bool _readable = true;
  // Removing the final edit still leaves a write owed across community switches.
  int _revision = 0;
  int _saved = 0;
  bool get hasWork => !_readable || _pages.isNotEmpty || _saved != _revision;
  Future<bool> _writes = Future.value(true);

  void record(String id, bool muted) {
    if (!active || !_readable) return;
    _append([ReadIntent.setState(id, muted: muted)]);
  }

  // Decided: when the queue fills, new dwell/open reads stay local.
  // Explicit actions and already queued retries always keep their place.
  static const automaticLimit = 512;
  bool _reportedFull = false;
  int get _count => _pages.length < 2
      ? _head.length
      : _head.length + (_pages.length - 2) * activityMaxIntents + _tail.length;

  void recordAutomaticMarks(List<ReadIntent> marks) {
    if (marks.isEmpty) return;
    final room = automaticLimit - _count;
    if (room < marks.length && !_reportedFull) {
      _reportedFull = true;
      debugPrint(
        'Activity queue full. Additional automatic reads stay on this phone.',
      );
    }
    if (room > 0) {
      recordMarks(room >= marks.length ? marks : marks.take(room).toList());
    }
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

  // The durable backlog may span many batches. Each append or ACK rewrites
  // at most one relay page per affected batch. Never evict an unknown write.
  void _append(List<ReadIntent> actions) {
    for (final edit in actions) {
      if (_pages.isEmpty || _tail.length >= activityMaxIntents) {
        _pages.add((_pages.lastOrNull ?? -1) + 1);
        _tail = [];
        if (_pages.length == 1) _head = _tail;
      }
      _tail.add(edit);
      _dirty[_pages.last] = _tail;
    }
    unawaited(_save());
    notifyListeners();
  }

  Future<bool> _save() {
    ++_revision;
    return _writes = _writes.then((_) async {
      try {
        while (_dirty.isNotEmpty) {
          final page = _dirty.keys.first;
          final entries = _dirty[page]!;
          final revision = _revision;
          final snapshot = [
            if (entries.isNotEmpty && cutoff != null)
              _cutoffKey + jsonEncode(cutoff),
            for (final e in entries)
              if (e.type == ReadIntentType.setState)
                jsonEncode({e.channelId: e.muted})
              else
                'mark:${jsonEncode(e.toWire())}',
          ];
          final ok = snapshot.isEmpty
              ? await _prefs.remove(_name(page))
              : await _prefs.setStringList(_name(page), snapshot);
          if (!ok) return false;
          if (revision == _revision) _dirty.remove(page);
        }
        _saved = _revision;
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
    return _head.firstOrNull;
  }

  // An older binding may finish after a replacement has retried the head.
  // Even the same const intent can appear twice, so compare the batch itself.
  List<ReadIntent>? _submitted;

  Future<List<ReadIntent>> savedBatch() async {
    if (await firstSaved() == null) return const [];
    final batch = <ReadIntent>[];
    final channels = <String>{};
    for (final edit in _head) {
      // Thread marks can affect a broadcast in the parent timeline. A
      // second action for this channel waits for a known outcome.
      if (batch.length == activityMaxIntents || !channels.add(edit.channelId)) {
        break;
      }
      batch.add(edit);
    }
    _submitted = batch;
    return batch;
  }

  Future<bool> checkpointBatch(
    List<ReadIntent> batch,
    List<IntentOutcome> outcomes,
  ) {
    if (!identical(batch, _submitted) ||
        _pages.isEmpty ||
        batch.length != outcomes.length) {
      return Future.value(false);
    }
    _submitted = null;
    final page = _pages.first;
    for (var i = batch.length - 1; i >= 0; i--) {
      if (outcomes[i] != IntentOutcome.unknown &&
          i < _head.length &&
          identical(_head[i], batch[i])) {
        _head.removeAt(i);
      }
    }
    _dirty[page] = _head;
    if (_head.isEmpty) {
      _pages.removeAt(0);
      try {
        _head = _pages.length <= 1
            ? _tail
            : _dirty[_pages.first] ?? _load(_pages.first);
      } on Object {
        _readable = false;
      }
    }
    if (_count < automaticLimit) _reportedFull = false;
    return _save();
  }
}
