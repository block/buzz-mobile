part of 'push_wake_resolver.dart';

/// A message a wake may show.
typedef _Selected = ({
  NostrEvent event,
  PushWakeCategory category,
  Duration window,
});

/// One community's group mentions, looked for beside its other messages.
class _GroupStep {
  _GroupStep(this.communityId, this._found, this._show) {
    unawaited(
      _found.then((found) {
        pending = found?.isNotEmpty ?? false;
        failed = found == null;
      }),
    );
  }

  final String communityId;

  /// The group mentions the relay woke this phone for, or null when it could
  /// not be asked. Never throws.
  final Future<List<_Selected>?> _found;
  final Future<bool> Function(List<_Selected> found) _show;

  /// Whether it may still have a group mention to show.
  bool pending = true;

  /// Whether the relay could not be asked, or one it named not claimed.
  bool failed = false;

  Future<void> show() async {
    final found = await _found;
    if (found != null) failed = !await _show(found);
  }

  /// Shows them once found. A failure costs only them.
  Future<void> tryShow() async {
    try {
      await _found;
      pending = false;
      await show();
    } on Object {
      // Not claimed, so a later look finds them.
    }
  }
}

class _WakeRun {
  _WakeRun(this._clock) {
    _clock.start();
  }

  final notifications = <PushWakeNotification>[];
  final failed = <String>[];
  final done = <String>{};
  final claims = <Future<void>>[];
  final groups = <_GroupStep>[];

  /// The message each community is claiming now, until its claim answers.
  /// A community claims one message at a time.
  final claiming = <String, NostrEvent>{};

  /// What each community running now has claimed so far, which is returned if
  /// the wake ends before the community does.
  final claimed = <String, List<PushWakeNotification>>{};
  bool closed = false;
  bool relayBusy = false;
  int pendingReads = 0;
  bool claimFailed = false;
  PushWakeFailure? failure;

  // A pending group read in the first pass can still be answered in the
  // second. Only count reads that must finish in this pass toward timeouts.
  Future<T> lookup<T>(Future<T> read, {required bool requiredNow}) async {
    if (requiredNow) pendingReads++;
    try {
      return await read;
    } on Object catch (error) {
      noteFailure(error);
      rethrow;
    } finally {
      if (requiredNow) pendingReads--;
    }
  }

  void noteFailure(Object error) {
    final kind = switch (error) {
      TimeoutException() => PushWakeFailure.timeout,
      RelayException(statusCode: 401 || 403) => PushWakeFailure.authRefused,
      RelayException(statusCode: 503) when isRelayDeadlineError(error) =>
        PushWakeFailure.timeout,
      _ => PushWakeFailure.other,
    };
    // Same precedence as iOS, independent of the order relays answered.
    if (failure == null || kind.index < failure!.index) failure = kind;
  }

  /// Monotonic by default; fake-time tests pass one that follows their clock.
  final Stopwatch _clock;

  /// Whether the wake's budget is spent, by [PushWakeTimeouts.total] or
  /// because the wake already stopped waiting for its tasks.
  bool expired(PushWakeTimeouts timeouts) =>
      closed || _clock.elapsed >= timeouts.total;

  /// What is left of the budget, never negative.
  Duration remaining(PushWakeTimeouts timeouts) {
    final left = timeouts.total - _clock.elapsed;
    return left.isNegative ? Duration.zero : left;
  }

  /// How long the wake may wait for group mentions now: at most
  /// [pushWakeGroupWait], ending early enough for the grace and the answer to
  /// beat the advertised generic notification, which would sound for nothing.
  Duration groupWait(PushWakeTimeouts timeouts) {
    final generic = timeouts.untilGeneric;
    if (generic == null) return pushWakeGroupWait;
    final left = generic - _clock.elapsed - pushWakeAnswerMargin - _claimGrace;
    if (left.isNegative) return Duration.zero;
    return left < pushWakeGroupWait ? left : pushWakeGroupWait;
  }

  /// How long an avatar read may take now: at most
  /// [PushWakeTimeouts.avatars], ending [pushWakeAnswerMargin] before the
  /// advertised generic notification, and leaving the reserve and its margin.
  /// Zero or less skips the read, so from the margin before the advertised
  /// generic notification onward no pass reads avatars: the real timer may
  /// fire a little after it.
  Duration avatarTime(PushWakeTimeouts timeouts) {
    final elapsed = _clock.elapsed;
    var left = timeouts.avatars;
    Duration lower(Duration other) => other < left ? other : left;
    // No reserve (a single wake) needs no margin for one.
    left = lower(
      timeouts.reserve == Duration.zero
          ? timeouts.total - elapsed
          : timeouts.total - elapsed - timeouts.reserve - pushWakeAnswerMargin,
    );
    final generic = timeouts.untilGeneric;
    if (generic != null) {
      left = lower(generic - elapsed - pushWakeAnswerMargin);
    }
    return left;
  }
}
