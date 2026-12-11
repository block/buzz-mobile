import 'dart:async';
import 'dart:collection';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import 'activity_api.dart';
import 'activity_backoff.dart';

/// One `POST /me/read-state` of at most [activityMaxIntents] intents.
typedef ActivityWrite =
    Future<IntentResponse> Function(List<ReadIntent> intents);

/// Resends after an unknown outcome that the relay answered, or a refusal,
/// before the intent is left unknown. A failure that may clear by itself
/// (the network, 408, 429, 5xx) is retried for as long as it takes, since
/// nothing later may overtake an intent whose outcome is not known.
const _maxResends = 3;

/// Read-state intents from `send`, held until the relay may take them, then
/// sent one request at a time in the order asked.
///
/// The relay starts a person's unread tracking at their first list read, so
/// nothing goes out before [isOpen]: until then intents wait, in order. An
/// intent whose outcome is unknown is sent again with the same operands
/// before any later one goes out, after the store's backoff.
class ActivityIntentQueue {
  ActivityIntentQueue({
    required ActivityWrite write,
    required bool Function() isOpen,
    required void Function(List<ActivityRow> rows) onRows,
    required void Function() onApplied,
    required Duration Function(int failures, Object? error) retryDelay,
  }) : _write = write,
       _isOpen = isOpen,
       _onRows = onRows,
       _onApplied = onApplied,
       _retryDelay = retryDelay;

  final ActivityWrite _write;
  final bool Function() _isOpen;
  final void Function(List<ActivityRow> rows) _onRows;
  final void Function() _onApplied;
  final Duration Function(int failures, Object? error) _retryDelay;

  /// The job being sent is first, until it is done.
  final _jobs = Queue<_Job>();
  bool _running = false;
  bool _closed = false;

  /// Bumped by [drop], so a request begun before it is not acted on after.
  int _epoch = 0;
  Timer? _timer;
  Completer<void>? _sleeping;

  /// An intent is held, in flight, or owed a resend.
  bool get pending => _jobs.isNotEmpty;

  /// Sends [intents], at most [activityMaxIntents] to a request, and returns
  /// each one's outcome in order, once all are known. An outcome that stays
  /// [IntentOutcome.unknown] (a refusal or an answer that never names it
  /// after a few resends, or the queue closed first) is not sent again.
  Future<List<IntentOutcome>> send(List<ReadIntent> intents) {
    if (_closed || intents.isEmpty) return Future.value(_unknown(intents));
    final job = _Job(List.of(intents));
    _jobs.add(job);
    unawaited(_pump());
    return job.done.future;
  }

  /// The gate may have opened.
  void gateChanged() => unawaited(_pump());

  /// Forgets every intent not yet answered: they complete as unknown and
  /// nothing already asked for is sent or applied afterwards.
  void drop() {
    _epoch++;
    final jobs = _jobs.toList();
    _jobs.clear();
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

  Future<void> _pump() async {
    if (_running) return;
    _running = true;
    try {
      while (!_closed && _jobs.isNotEmpty && _isOpen()) {
        final job = _jobs.first;
        final epoch = _epoch;
        await _run(job, epoch);
        if (_stale(epoch)) continue;
        _jobs.removeFirst();
        job.finish();
      }
    } finally {
      _running = false;
    }
  }

  Future<void> _run(_Job job, int epoch) async {
    final count = job.intents.length;
    for (var start = 0; start < count; start += activityMaxIntents) {
      final end = math.min(start + activityMaxIntents, count);
      if (!await _runChunk(job, [for (var i = start; i < end; i++) i], epoch)) {
        return;
      }
    }
  }

  /// One request's intents, by position in [job], until each is known or
  /// given up on. False when [drop] came first.
  Future<bool> _runChunk(_Job job, List<int> positions, int epoch) async {
    var owed = positions;
    var failures = 0;
    var resends = 0;
    while (owed.isNotEmpty) {
      if (_stale(epoch)) return false;
      final attempt = await _attempt([for (final at in owed) job.intents[at]]);
      if (_stale(epoch)) return false;
      final answer = attempt.answer;
      if (answer != null) owed = _settle(job, owed, answer);
      if (owed.isEmpty) break;
      failures++;
      final failure = attempt.failure;
      final clears = failure != null && isTransientActivityFailure(failure);
      if (!clears && ++resends > _maxResends) break;
      await _sleep(_retryDelay(failures, failure));
    }
    return !_stale(epoch);
  }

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

  /// Records the known outcomes of [owed], applies the echoed rows, and
  /// returns the positions still unknown.
  List<int> _settle(_Job job, List<int> owed, IntentResponse answer) {
    _onRows(answer.rows);
    final still = <int>[];
    var applied = false;
    for (var i = 0; i < owed.length; i++) {
      final outcome = answer.outcomes[i];
      if (outcome == IntentOutcome.unknown) {
        still.add(owed[i]);
        continue;
      }
      job.outcomes[owed[i]] = outcome;
      applied |= outcome == IntentOutcome.applied;
    }
    if (applied) _onApplied();
    return still;
  }

  Future<void> _sleep(Duration wait) {
    final sleeping = Completer<void>();
    _sleeping = sleeping;
    _timer = Timer(wait, _wake);
    return sleeping.future;
  }

  void _wake() {
    _timer?.cancel();
    _timer = null;
    final sleeping = _sleeping;
    _sleeping = null;
    if (sleeping != null && !sleeping.isCompleted) sleeping.complete();
  }
}

class _Job {
  _Job(this.intents)
    : outcomes = [for (final _ in intents) IntentOutcome.unknown];

  final List<ReadIntent> intents;
  final List<IntentOutcome> outcomes;
  final done = Completer<List<IntentOutcome>>();

  void finish() {
    if (!done.isCompleted) done.complete(List.unmodifiable(outcomes));
  }
}
