import 'dart:async';
import 'dart:collection';

import 'package:flutter/foundation.dart';

import 'activity_api.dart';
import 'activity_backoff.dart';
import 'activity_client.dart' show BuzzV1Exception;
import '../../hosted/builderlab_account.dart' show AccountFailure;
import '../../hosted/hosted_relay_auth.dart' show HostedRequestExpired;

/// One `POST /me/read-state` of at most [activityMaxIntents] intents.
typedef ActivityWrite =
    Future<IntentResponse> Function(List<ReadIntent> intents);

/// Resends after an unknown outcome that the relay answered, or a refusal,
/// before the intent is left unknown. A failure that may clear by itself
/// (the network, 408, 429, 5xx) is retried for as long as it takes, since
/// nothing later may overtake an intent whose outcome is not known. A carry
/// is never left unknown: the relay closes carryover at the first applied
/// mark, so it is resent until its outcome is known.
const _maxResends = 3;

/// Read-state intents from `send`, held until the relay may take them, then
/// sent one request at a time. Pending carries go first across all calls.
/// Ordinary marks retain their order. Callers must gate marks until all
/// carries are queued, since a dispatched mark cannot be recalled.
///
/// The relay starts a person's unread tracking at their first list read, so
/// nothing goes out while [isOpen] is false, checked before every request:
/// intents wait, in order, and a job stopped part way resumes where it was.
/// An intent waits while an earlier one touching its scope has no known
/// outcome, across requests and pauses, so a resend (same operands, after
/// the store's backoff) never lands after a later mark for that scope. A
/// refusal pauses the queue until [trigger]; a wait the
/// relay asked for, of a read or a write, holds every request.
class ActivityIntentQueue {
  ActivityIntentQueue({
    required ActivityWrite write,
    required bool Function() isOpen,
    required void Function(List<ActivityRow> rows) onRows,
    required void Function() onApplied,
    required void Function() onRefused,
    required Duration Function(int failures, Object? error) retryDelay,
    Duration Function()? relayWait,
  }) : _write = write,
       _relayWait = relayWait ?? (() => Duration.zero),
       _isOpen = isOpen,
       _onRows = onRows,
       _onApplied = onApplied,
       _onRefused = onRefused,
       _retryDelay = retryDelay;

  final ActivityWrite _write;
  final bool Function() _isOpen;
  final void Function(List<ActivityRow> rows) _onRows;
  final void Function() _onApplied;
  final void Function() _onRefused;
  final Duration Function(int failures, Object? error) _retryDelay;

  /// What is left of a wait the relay asked for, of a read or a write.
  final Duration Function() _relayWait;

  // A mixed call appears in both queues and shares one result.
  final _carries = Queue<_Job>();
  final _marks = Queue<_Job>();
  bool _sendingMarks = false;

  /// Rechecked after sign-in, before a waiting POST leaves the device.
  bool get canPost => !_sendingMarks || _carries.isEmpty;
  bool _running = false;
  bool _closed = false;

  /// The relay refused a write: nothing more goes until a trigger.
  bool _paused = false;

  /// Bumped by [drop], so a request begun before it is not acted on after.
  int _epoch = 0;
  Timer? _timer;
  Completer<void>? _sleeping;

  /// The wait being slept is one the relay asked for.
  bool _sleepAsked = false;

  /// An intent applied since [onApplied] last ran: it runs once nothing
  /// more can go out, rather than after every request.
  bool _owesRead = false;

  /// An intent is held, in flight, or owed a resend.
  bool get pending => _carries.isNotEmpty || _marks.isNotEmpty;

  /// Sends [intents], at most [activityMaxIntents] to a request, and returns
  /// each one's outcome in order, once all are known. An outcome that stays
  /// [IntentOutcome.unknown] (an answer that never names it after a few
  /// resends, or the queue closed first) is not sent again. A carry is
  /// resent until its outcome is known, or the queue drops it.
  Future<List<IntentOutcome>> send(List<ReadIntent> intents) {
    if (_closed || intents.isEmpty) return Future.value(_unknown(intents));
    final job = _Job(List.of(intents));
    if (job.carries.isNotEmpty) _carries.add(job);
    if (job.marks.isNotEmpty) _marks.add(job);
    unawaited(_pump());
    return job.done.future;
  }

  /// The gate may have opened: sends what it now lets out, leaving a
  /// refusal's pause in place until [trigger]. A gate that closes and opens
  /// again in the background is no reason to try a refused write again.
  void gateOpened() => unawaited(_pump());

  /// A start, resume, reconnect or join: the relay may take writes again.
  /// Sends now, cutting short a backoff that is only ours, but never a wait
  /// the relay asked for.
  void trigger() {
    if (!_sleepAsked) _wake();
    _paused = false;
    unawaited(_pump());
  }

  /// Forgets every intent not yet answered: they complete as unknown and
  /// nothing already asked for is sent or applied afterwards.
  void drop() {
    _epoch++;
    _paused = false;
    _owesRead = false;
    final jobs = {..._carries, ..._marks};
    _carries.clear();
    _marks.clear();
    _wake();
    for (final job in jobs) {
      job.finish();
    }
  }

  void close() {
    _closed = true;
    drop();
  }

  static List<IntentOutcome> _unknown(List<ReadIntent> intents) => [
    for (final _ in intents) IntentOutcome.unknown,
  ];

  bool _stale(int epoch) => _closed || epoch != _epoch;

  void _readOwed() {
    if (!_owesRead || _closed) return;
    _owesRead = false;
    _guard(_onApplied);
  }

  /// A callback of the store that fails must not strand the head job.
  void _guard(void Function() callback) {
    try {
      callback();
    } on Object catch (error) {
      debugPrint('buzz_v1 read-state callback failed: $error');
    }
  }

  Future<void> _pump() async {
    if (_running) return;
    _running = true;
    try {
      while (!_closed && !_paused && pending && _isOpen()) {
        final carrying = _carries.isNotEmpty;
        final queue = carrying ? _carries : _marks;
        final job = queue.first;
        final remaining = carrying ? job.carries : job.marks;
        final epoch = _epoch;
        await _run(job, remaining, epoch);
        if (!_stale(epoch) && remaining.isEmpty) {
          queue.removeFirst();
          if (job.marks.isEmpty && job.carries.isEmpty) job.finish();
        }
      }
      // Nothing more can go out now: one read for every mark applied.
      _readOwed();
    } finally {
      _running = false;
    }
  }

  /// The job's intents, a request at a time, until each is settled or given
  /// up on. Resends are counted per intent, so one that becomes sendable
  /// part way through starts at none. Progress (a response that settles any)
  /// starts the resend and backoff counts again, so a batch the relay
  /// commits a prefix of per request keeps going.
  Future<void> _run(_Job job, Set<int> remaining, int epoch) async {
    var failures = 0;
    final resends = job.resends;
    final marks = identical(remaining, job.marks);
    while (remaining.isNotEmpty && !_stale(epoch) && _isOpen()) {
      if (marks && _carries.isNotEmpty) return;
      final asked = _relayWait();
      if (asked > Duration.zero) {
        await _sleep(asked, asked: true);
        continue;
      }
      final owed = job.sendable(remaining);
      _sendingMarks = marks;
      final attempt = await _attempt([for (final at in owed) job.intents[at]]);
      _sendingMarks = false;
      if (_stale(epoch)) return;
      final failure = attempt.failure;
      // Dropped unsent at a pause: nothing went out, so nothing counts.
      if (failure is HostedRequestExpired) return;
      if (attempt.answer case final answer?
          when _settle(job, remaining, owed, answer)) {
        failures = 0;
        resends.clear();
      } else if (failure != null && _refusal(failure)) {
        // Access may be gone: ask the store, and wait for the next trigger.
        _paused = true;
        if (failure is BuzzV1Exception &&
            (failure.status == 404 || failure.status == 410)) {
          _guard(_onRefused);
        }
        return;
      }
      final left = [
        for (final at in owed)
          if (remaining.contains(at)) at,
      ];
      if (left.isEmpty) continue;
      failures++;
      final clears = failure != null && isTransientActivityFailure(failure);
      if (!clears && marks && _giveUp(remaining, left, resends)) {
        // The next intent to go out starts its own backoff.
        failures = 0;
        continue;
      }
      await _sleep(
        _retryDelay(failures, failure),
        asked: failure != null && activityRetryAsked(failure),
      );
    }
  }

  /// Counts a resend for each of [left], the intents just sent and still
  /// unsettled, and gives up on those past the limit, except a carry.
  /// Returns whether it gave up on all of them.
  static bool _giveUp(
    Set<int> remaining,
    List<int> left,
    Map<int, int> resends,
  ) {
    for (final at in left) {
      final count = resends[at] = (resends[at] ?? 0) + 1;
      if (count > _maxResends) remaining.remove(at);
    }
    return !left.any(remaining.contains);
  }

  /// A refusal that resending won't change: the relay's, or an account
  /// signed out or denied. A malformed answer is resent instead.
  static bool _refusal(Object failure) =>
      (failure is BuzzV1Exception || failure is AccountFailure) &&
      !isTransientActivityFailure(failure);

  Future<({IntentResponse? answer, Object? failure})> _attempt(
    List<ReadIntent> intents,
  ) async {
    try {
      return (answer: await _write(intents), failure: null);
    } on Object catch (error) {
      debugPrint('buzz_v1 read-state write failed: $error');
      return (answer: null, failure: error);
    }
  }

  /// Records the known outcomes of [owed] and applies the echoed rows.
  /// Returns whether any outcome became known.
  bool _settle(
    _Job job,
    Set<int> remaining,
    List<int> owed,
    IntentResponse answer,
  ) {
    _guard(() => _onRows(answer.rows));
    var applied = false;
    var settled = false;
    for (var i = 0; i < owed.length; i++) {
      final outcome = answer.outcomes[i];
      if (outcome == IntentOutcome.unknown) continue;
      job.outcomes[owed[i]] = outcome;
      remaining.remove(owed[i]);
      settled = true;
      applied |= outcome == IntentOutcome.applied;
    }
    _owesRead |= applied;
    return settled;
  }

  /// Before any wait, the read owed for marks applied so far runs, so a
  /// later mark's backoff never holds it back.
  Future<void> _sleep(Duration wait, {required bool asked}) {
    _readOwed();
    final sleeping = Completer<void>();
    _sleeping = sleeping;
    _sleepAsked = asked;
    _timer = Timer(wait, _wake);
    return sleeping.future;
  }

  void _wake() {
    _timer?.cancel();
    _timer = null;
    _sleepAsked = false;
    final sleeping = _sleeping;
    _sleeping = null;
    if (sleeping != null && !sleeping.isCompleted) sleeping.complete();
  }
}

class _Job {
  _Job(this.intents)
    : outcomes = [for (final _ in intents) IntentOutcome.unknown] {
    for (var i = 0; i < intents.length; i++) {
      final carry = intents[i].type == ReadIntentType.carryUnread;
      (carry ? carries : marks).add(i);
    }
  }

  final List<ReadIntent> intents;
  final List<IntentOutcome> outcomes;
  final done = Completer<List<IntentOutcome>>();

  // Insertion order keeps results indexed by the original call. Remove
  // settled positions so later batches never scan a completed prefix.
  final carries = <int>{};
  final marks = <int>{};
  final resends = <int, int>{};

  /// The positions to send next, at most [activityMaxIntents] and in
  /// order: each unsettled intent that no earlier unsettled one it doesn't
  /// commute with shares a scope with. A conversation-wide intent shares one
  /// with every thread in that conversation (a broadcast reply is in both),
  /// and a thread intent with its conversation's and its own thread's. Only
  /// reads commute: a read position moves forward only, and reading a
  /// message twice reads it once, so a resent read can't undo a later read;
  /// it can undo an unread, a carryover or a mute.
  List<int> sendable(Set<int> remaining) {
    final scopes = _HeldScopes();
    final next = <int>[];
    for (final at in remaining.take(activityMaxIntents)) {
      final intent = intents[at];
      if (!scopes.holds(intent)) {
        next.add(at);
      }
      scopes.add(intent);
    }
    return next;
  }

  void finish() {
    if (!done.isCompleted) done.complete(List.unmodifiable(outcomes));
  }
}

/// The scopes earlier unsettled intents touch, each as touched by any
/// intent and by one that isn't a read.
class _HeldScopes {
  final _channels = (any: <String>{}, other: <String>{});
  final _wholeChannels = (any: <String>{}, other: <String>{});
  final _threads = (any: <(String, String)>{}, other: <(String, String)>{});

  static bool _read(ReadIntent intent) =>
      intent.type == ReadIntentType.markThrough ||
      intent.type == ReadIntentType.markRead;

  /// Whether an earlier intent [intent] doesn't commute with shares its
  /// scope.
  bool holds(ReadIntent intent) {
    final read = _read(intent);
    final channel = intent.channelId;
    final channels = read ? _channels.other : _channels.any;
    final root = intent.rootId;
    if (root == null) return channels.contains(channel);
    final whole = read ? _wholeChannels.other : _wholeChannels.any;
    final threads = read ? _threads.other : _threads.any;
    return whole.contains(channel) || threads.contains((channel, root));
  }

  void add(ReadIntent intent) {
    final other = !_read(intent);
    final channel = intent.channelId;
    _channels.any.add(channel);
    if (other) _channels.other.add(channel);
    final root = intent.rootId;
    if (root == null) {
      _wholeChannels.any.add(channel);
      if (other) _wholeChannels.other.add(channel);
    } else {
      _threads.any.add((channel, root));
      if (other) _threads.other.add((channel, root));
    }
  }
}
