import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import 'activity_api.dart';
import 'activity_backoff.dart';
import 'activity_store.dart';

/// How a member channel the list shows looks under NIP-RS now.
@immutable
class CarryChannel {
  const CarryChannel({
    required this.id,
    required this.dm,
    this.rowUnread = false,
    this.attention = false,
    this.forced = false,
  });

  final String id;
  final bool dm;

  /// The row shows unread messages (bold), as the channel list does: a
  /// hand-made unread bolds it too.
  final bool rowUnread;

  /// An unread mention, DM message or followed thread reply (the dot).
  final bool attention;

  /// Marked unread by hand: the channel, or a message in it.
  final bool forced;
}

/// What NIP-RS holds and shows, read when the carryover asks.
@immutable
class CarryInputs {
  const CarryInputs({
    required this.contexts,
    required this.overridden,
    required this.channels,
  });

  /// NIP-RS read positions as loaded, keyed `<channel>` or `thread:<root>`.
  final Map<String, int> contexts;

  /// Channels with a synced unread in force.
  final Set<String> overridden;

  final List<CarryChannel> channels;
}

/// What the carryover reads of this device.
abstract interface class CarryoverSource {
  /// Changes synchronously when wider follow choices require fresh history.
  int get revision;

  /// Muted conversations, or null until the mute preferences are known.
  Set<String>? muted();

  /// A complete channel list read has confirmed membership this session,
  /// so [inputs] lists the channels the person is in, not a saved copy.
  bool get confirmed;

  /// The unread history read since connecting covers every member channel,
  /// so a channel that shows no unread has none.
  bool get evidenceReady;

  /// NIP-RS stores no read position or unread at all, so nothing can be
  /// carried, whatever the evidence shows. Read from NIP-RS alone, as it is
  /// asked on every pass while the unread history is incomplete: never by
  /// walking the channel list's unread events, as [inputs] does.
  bool get storesNothing;

  /// What NIP-RS holds and shows. Walks every member channel's unread
  /// events, so the carryover reads it once per store, to build the carries.
  CarryInputs inputs();
}

const _conversationKinds = [
  ActivityRowKind.channel,
  ActivityRowKind.dm,
  ActivityRowKind.solo,
];

bool _listed(Map<String, ActivityRow> rows, String channelId) =>
    _conversationKinds.any(
      (kind) => rows.containsKey(activityRowKey(kind, channelId)),
    );

/// A channel with no stored state shows unread under NIP-RS, and must never
/// be carried.
bool _channelStored(CarryInputs inputs, String channelId) =>
    inputs.contexts.containsKey(channelId) ||
    inputs.overridden.contains(channelId);

/// Whether the row shows unread under NIP-RS. A muted channel's plain
/// unread hides; its mentions and a DM's messages don't.
bool _rowUnread(CarryChannel channel, bool muted) =>
    channel.forced ||
    ((channel.rowUnread || channel.attention) &&
        (channel.dm || !muted || channel.attention));

/// One `carry_unread` per channel or DM the relay lists that NIP-RS shows
/// unread with stored state. Threads are not carried yet: their rule waits
/// for a follow-up.
List<ReadIntent> carryIntents(
  CarryInputs inputs,
  Set<String> muted,
  Map<String, ActivityRow> rows,
) => [
  for (final channel in inputs.channels)
    if (_listed(rows, channel.id) &&
        _channelStored(inputs, channel.id) &&
        _rowUnread(channel, muted.contains(channel.id)))
      ReadIntent.carryUnread(channel.id),
];

/// `set_state muted` for each conversation muted here that the relay lists
/// and doesn't show muted yet.
List<ReadIntent> muteIntents(
  Set<String> muted,
  Map<String, ActivityRow> rows,
) => [
  for (final row in rows.values)
    if (row.kind != ActivityRowKind.thread &&
        muted.contains(row.channelId) &&
        !row.muted)
      ReadIntent.setState(row.channelId, muted: true),
];

/// Why an attempt stopped short of settling the carryover.
enum _Stop {
  /// Waiting for a trigger: the list, NIP-RS, the mutes or the roster.
  waiting,

  /// An outcome stayed unknown, or a flag failed to save: back off and try
  /// again.
  unknown,

  /// The unread history isn't complete yet: back off and look again.
  evidence,
}

/// The one-time move from NIP-RS to the relay's read state, per block/buzz
/// `docs/buzz-v1-activity.md` "Moving over from NIP-RS": mutes first (one
/// `set_state` each), then one `carry_unread` per channel or DM NIP-RS
/// shows unread.
/// Every other mark waits in the store until both have a known outcome for
/// every intent and the flag saying so is saved.
///
/// A pass after a backoff resends only the intents whose outcome is still
/// unknown, with the same operands, as the relay doc asks: the carries are
/// listed once and kept, and the mutes are listed afresh (they can change
/// here meanwhile) less those already known. A pass whose flag failed to
/// save sends nothing and saves again.
///
/// It runs once the list has answered this start, NIP-RS has settled, the
/// mutes are known and the roster is confirmed, and once the unread history
/// is complete. Safe to call [run] on every trigger: one run at a time, none
/// once carried, and a run that stopped short waits out a backoff.
class ActivityCarryover {
  ActivityCarryover({
    required ActivityStore store,
    required CarryoverSource source,
    this.onCompleted,
    required ValueListenable<bool> settled,
    math.Random? random,
  }) : _store = store,
       _source = source,
       _settled = settled,
       _random = random ?? math.Random();

  final ActivityStore _store;
  final VoidCallback? onCompleted;
  final CarryoverSource _source;

  /// Both migration and ordinary marks wait while NIP-RS reloads.
  final ValueListenable<bool> _settled;
  final math.Random _random;
  Future<void>? _running;
  Timer? _waiting;
  int _failures = 0;
  int _unready = 0;
  bool _closed = false;

  late final _journal = _store.migrationJournal;
  late final _owned = Set<String>.from(_journal['owned'] ?? []);
  late final _done = Set<String>.from(_journal['done'] ?? []);
  late final _pending = Map<String, bool>.from(_journal['pending'] ?? {});
  final _known = <String, bool>{};
  int? _lastRevision;
  Set<String>? _lastMutes;

  Future<bool> _checkpoint() => _store.checkpoint(
    jsonEncode({
      'owned': _owned.toList(),
      'done': _done.toList(),
      'pending': _pending,
    }),
  );

  /// The mutes, once the carryover can run; null until then, and for good
  /// while the store's flags can't be read: they may say it has run.
  Set<String>? get _readyMutes {
    if (_closed || _store.paused || !_store.flagsKnown || _store.carried) {
      return null;
    }
    if (!_store.listLoaded) return null;
    if (!_settled.value) return null;
    return _source.muted();
  }

  Future<void> run() {
    if (_closed || _waiting != null) return Future.value();
    return _running ??= _attempt().whenComplete(() => _running = null);
  }

  Future<void> _attempt() async {
    _Stop? stop;
    try {
      stop = await _move();
    } on Object catch (error) {
      // As an unknown outcome. Only the type is logged.
      debugPrint('buzz_v1 carryover failed: ${error.runtimeType}');
      stop = _Stop.unknown;
    }
    switch (stop) {
      case null || _Stop.waiting:
        return;
      case _Stop.unknown:
        _later(oneTimeBackoff(_failures++, _random));
      case _Stop.evidence:
        _later(oneTimeBackoff(_unready - 1, _random));
    }
  }

  /// One pass. Null when the carryover settled.
  Future<_Stop?> _move() async {
    while (true) {
      final current = _readyMutes;
      if (current == null) return _Stop.waiting;
      final muted = Set.of(current);
      // Replay unresolved writes before reversing them. An already-muted
      // relay row alone never gives this installation ownership.
      if (_pending.isEmpty) {
        for (final intent in muteIntents(muted, _store.state.rows)) {
          final id = intent.channelId;
          if (!_owned.contains(id) && _known[id] != true) _pending[id] = true;
        }
        for (final id in muted) {
          if (_known[id] == false) _pending[id] = true;
        }
        for (final id in _owned.difference(muted)) {
          if (_known[id] != false) _pending[id] = false;
        }
      }
      if (_pending.isNotEmpty) {
        if (!await _checkpoint()) return _Stop.unknown;
        if (_readyMutes == null) return _Stop.waiting;
        final writes = [
          for (final e in _pending.entries)
            ReadIntent.setState(e.key, muted: e.value),
        ];
        final outcomes = await _store.carry(writes);
        if (_closed) return _Stop.waiting;
        for (var i = 0; i < writes.length; i++) {
          if (outcomes[i] == IntentOutcome.unknown) continue;
          final id = writes[i].channelId;
          final target = _pending.remove(id)!;
          _known[id] = target;
          if (outcomes[i] != IntentOutcome.applied) continue;
          if (target) {
            _owned.add(id);
          } else {
            _owned.remove(id);
          }
        }
        if (!await _checkpoint()) return _Stop.unknown;
        if (_pending.isNotEmpty) return _Stop.waiting;
        if (setEquals(muted, _source.muted()) &&
            !_store.mutesMoved &&
            !await _store.settleMutes()) {
          return _Stop.unknown;
        }
        continue;
      }
      if (!_store.mutesMoved) {
        if (!await _store.settleMutes()) return _Stop.unknown;
        continue;
      }
      if (!_source.confirmed) return _Stop.waiting;
      final revision = _source.revision;
      if (_lastRevision != revision || !setEquals(_lastMutes, muted)) {
        if (!_evidenceReady()) return _Stop.evidence;
        final carries = carryIntents(
          _source.inputs(),
          muted,
          _store.state.rows,
        ).where((intent) => !_done.contains(intent.channelId)).toList();
        if (carries.isNotEmpty) {
          final outcomes = await _store.carry(carries);
          if (_closed) return _Stop.waiting;
          for (var i = 0; i < carries.length; i++) {
            if (outcomes[i] != IntentOutcome.unknown) {
              _done.add(carries[i].channelId);
            }
          }
          if (outcomes.contains(IntentOutcome.unknown)) return _Stop.waiting;
          if (!await _checkpoint()) return _Stop.unknown;
        }
        _lastMutes = muted;
        _lastRevision = revision;
      }
      bool currentPass() =>
          revision == _source.revision &&
          setEquals(muted, _readyMutes) &&
          _source.confirmed;
      if (!currentPass()) continue;
      if (!await _store.settleCarryover(current: currentPass)) {
        if (!currentPass()) continue;
        return _Stop.unknown;
      }
      onCompleted?.call();
      return null;
    }
  }

  /// Never commit a partial history as a completed migration.
  bool _evidenceReady() {
    final ready = _source.storesNothing || _source.evidenceReady;
    _unready = ready ? 0 : _unready + 1;
    return ready;
  }

  void _later(Duration wait) {
    if (_closed) return;
    _waiting = Timer(wait, () {
      _waiting = null;
      unawaited(run());
    });
  }

  void dispose() {
    _closed = true;
    _waiting?.cancel();
    _waiting = null;
  }
}
