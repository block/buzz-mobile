import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import 'activity_api.dart';
import 'activity_backoff.dart';
import 'activity_client.dart';

typedef TransferCheckpoint = Future<bool> Function(List<IntentOutcome>);

/// One batch for a member on a relay. Only the migration submits writes.
class ActivityTransfers {
  ActivityTransfers({
    required this.random,
    required this.client,
    required this.ready,
    required this.refused,
    required this.refresh,
  });
  final math.Random random;
  final BuzzV1Client? Function() client;
  final bool Function() ready;
  final VoidCallback refused;
  final VoidCallback refresh;
  bool _closed = false;
  _Transfer? _pending;
  bool _posting = false;
  Timer? _retry;

  void dispose() {
    _closed = true;
    _retry?.cancel();
    _pending?.finish();
  }

  // A durable plan reopens from its last saved response on rediscovery.
  void detachPlan() {
    if (_pending?.checkpoint == null) return;
    _retry?.cancel();
    _retry = null;
    _pending?.finish();
    _pending = null;
  }

  Future<List<IntentOutcome>> transfer(
    List<ReadIntent> intents, {
    TransferCheckpoint? checkpoint,
  }) {
    if (_pending != null) {
      throw StateError('An unread transfer is already pending');
    }
    if (_closed || intents.isEmpty) {
      return Future.value(List.filled(intents.length, IntentOutcome.unknown));
    }
    final batch = _pending = _Transfer(intents, checkpoint);
    pump();
    return batch.done.future;
  }

  void pump() {
    final batch = _pending;
    final client = this.client();
    if (batch == null ||
        client == null ||
        _posting ||
        _retry != null ||
        !ready()) {
      return;
    }
    _posting = true;
    unawaited(_send(client, batch));
  }

  Future<void> _send(BuzzV1Client client, _Transfer batch) async {
    final positions = [
      for (var i = 0; i < batch.answers.length; i++)
        if (batch.answers[i] == IntentOutcome.unknown) i,
    ].take(activityMaxIntents).toList();
    Object? failure;
    try {
      if (!batch.saving) {
        final result = await client.readState([
          for (final i in positions) batch.intents[i],
        ]);
        if (batch != _pending || _closed) return;
        for (final (index, position) in positions.indexed) {
          batch.answers[position] = result.outcomes[index];
        }
        batch.saving = batch.checkpoint != null;
      }
      if (batch.saving) {
        batch.saving = !await batch.checkpoint!(List.of(batch.answers));
      }
    } on Object catch (error) {
      failure = error;
      debugPrint('buzz_v1 unread transfer failed: $error');
    } finally {
      _posting = false;
      if (!_closed && batch != _pending) pump();
    }
    if (_closed || batch != _pending) return;
    if (!batch.saving &&
        positions.every((i) => batch.answers[i] != IntentOutcome.unknown)) {
      batch.failures = 0;
      if (batch.answers.contains(IntentOutcome.unknown)) {
        pump();
        return;
      }
    }
    if (!batch.saving && !batch.answers.contains(IntentOutcome.unknown)) {
      _pending = null;
      batch.finish();
      if (batch.answers.contains(IntentOutcome.applied)) refresh();
      return;
    }
    if (!batch.saving &&
        failure != null &&
        !isTransientActivityFailure(failure)) {
      if (identical(client, this.client())) {
        refused();
      } else {
        pump();
      }
      return;
    }
    // A relay may explicitly return retryable unknown in a 200. There is
    // no retry limit: only unresolved operands are sent again.
    _retry = Timer(activityRetryDelay(++batch.failures, random, failure), () {
      _retry = null;
      pump();
    });
  }
}

class _Transfer {
  final TransferCheckpoint? checkpoint;
  bool saving = false;
  _Transfer(List<ReadIntent> batch, this.checkpoint)
    : intents = List.of(batch),
      answers = List.filled(batch.length, IntentOutcome.unknown);
  final List<ReadIntent> intents;
  final List<IntentOutcome> answers;
  final done = Completer<List<IntentOutcome>>();
  int failures = 0;

  void finish() => done.complete(List.of(answers));
}
