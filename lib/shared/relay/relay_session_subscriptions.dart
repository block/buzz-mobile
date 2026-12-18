part of 'relay_session.dart';

class _HistorySubscription {
  final List<NostrEvent> events = [];
  final Completer<List<NostrEvent>> completer;
  final Timer timeout;
  final DateTime startedAt;

  /// Where the call was made, before any wait. Errors completed later, from a
  /// timer or a socket callback, carry it, so an escaped error's stack reaches
  /// the caller.
  final StackTrace callSite;

  void fail(Object error) => completer.completeErrorAt(error, callSite);

  void timedOut(Duration timeout) => fail(
    RelayTimeoutException(
      RelayCall.history,
      'Relay history request timed out after $timeout',
      timeout,
    ),
  );

  /// The filter of a request held until the socket authenticates.
  NostrFilter? heldFilter;

  _HistorySubscription({
    required this.completer,
    required this.timeout,
    required this.startedAt,
    required this.callSite,
  });
}

// Kept beside the subscription state they read, since relay_session.dart is
// at its size limit.
final _liveRecoveryObserverLists =
    Expando<List<void Function(NostrFilter filter)>>();

/// Observation of live subscriptions that the relay closed and this session
/// re-established on the same connection.
extension RelaySessionLiveRecoveries on RelaySessionNotifier {
  /// Registers [observer] for same-connection recovery of a live
  /// subscription.
  ///
  /// The relay must have answered the subscription before closing it with a
  /// retryable or rate-limited `CLOSED`. The observer runs once for each
  /// recovery, on the first event or end-of-stored-events (`EOSE`) response
  /// to the retry. An empty replay counts when `EOSE` arrives. If the relay
  /// closes the retry before either response, the observer is still waiting
  /// for recovery.
  ///
  /// The observer does not run for a subscription that the relay closed
  /// before answering it, so never for a first request:
  /// [RelaySessionNotifier.whenLiveAnswered] reports that answer. It does
  /// not run for a terminal `CLOSED`, which ends the subscription, or for
  /// the replay of a subscription on a new connection.
  ///
  /// It receives the original filter object before any replay events are
  /// delivered. Handle the callback promptly. The session reports callback
  /// errors and continues delivery. Call the returned function to
  /// unregister the observer.
  void Function() addLiveRecoveryObserver(
    void Function(NostrFilter filter) observer,
  ) {
    final observers = _liveRecoveryObservers..add(observer);
    return () => observers.remove(observer);
  }

  /// Whether the subscription made with [filter] awaits the recovery that
  /// [addLiveRecoveryObserver] reports: the relay closed it after answering
  /// it, and has not answered a retry, which is sent or still to be sent.
  /// Pass the same [filter] object used in [RelaySessionNotifier.subscribe].
  ///
  /// False for a subscription this session does not hold, and once the
  /// connection is lost: the next one answers the subscription afresh.
  bool awaitsLiveRecovery(NostrFilter filter) => _liveSubscriptions.values.any(
    (subscription) =>
        identical(subscription.filter, filter) &&
        (subscription.answer == _LiveAnswer.interrupted ||
            subscription.answer == _LiveAnswer.retried),
  );

  List<void Function(NostrFilter filter)> get _liveRecoveryObservers =>
      _liveRecoveryObserverLists[this] ??= [];

  /// See [RelaySessionNotifier.whenLiveAnswered].
  void _whenLiveAnswered(NostrFilter filter, void Function() onAnswered) {
    for (final subscription in _liveSubscriptions.values) {
      if (!identical(subscription.filter, filter)) continue;
      if (subscription.answer == _LiveAnswer.none) {
        subscription.awaitingAnswer.add(onAnswered);
      } else {
        onAnswered();
      }
      return;
    }
  }

  /// Records that the relay sent an event or the end of stored events for
  /// [subscription]. Tells whoever awaits its first answer on a connection,
  /// and tells the observers when that answers the retry of an interrupted
  /// subscription.
  void _noteLiveAnswered(_LiveSubscription subscription) {
    final before = subscription.answer;
    // No request is out between a CLOSED and its retry, so a frame that
    // arrives then answers nothing.
    if (before == _LiveAnswer.interrupted) return;
    subscription.answer = _LiveAnswer.answered;
    if (before == _LiveAnswer.answered) return;
    final List<void Function()> tell;
    if (before == _LiveAnswer.none) {
      tell = List.of(subscription.awaitingAnswer);
      subscription.awaitingAnswer.clear();
    } else {
      tell = [
        for (final observer in _liveRecoveryObservers)
          () => observer(subscription.filter),
      ];
    }
    for (final call in tell) {
      try {
        call();
      } catch (error, stackTrace) {
        _diagnostics.reportError(
          error,
          stackTrace,
          operation: DiagnosticOperation.eventSubscriber,
        );
      }
    }
  }
}

/// What the relay has done with a live subscription's requests on the
/// current connection.
enum _LiveAnswer {
  /// No event or end of stored events has answered a request, whether or
  /// not a `CLOSED` has.
  none,

  /// An event or the end of stored events answered the latest request.
  answered,

  /// A retryable or rate-limited `CLOSED` followed an answer, and no retry
  /// is out: none is sent yet, or the relay closed the last one too.
  interrupted,

  /// The retry of an interrupted subscription is sent and not answered.
  retried,
}

class _LiveSubscription {
  final NostrFilter filter;
  final void Function(NostrEvent) onEvent;
  final void Function(String message)? onClosed;
  final void Function(RelaySubscriptionStatus status)? onStatusChanged;

  /// Whether a replay narrows [filter] with a `since` from what this
  /// subscription last saw.
  final bool resumeSince;

  /// Where the call was made. Errors completed later, from a timer or a
  /// socket callback, carry it, so an escaped error's stack reaches the caller.
  final StackTrace callSite = StackTrace.current;

  Completer<void>? readyCompleter;
  int? lastSeenCreatedAt;

  /// Whether EOSE arrived on the current connection and no CLOSED has
  /// interrupted the stream since.
  bool liveOnConnection = false;

  /// Client clock (seconds) when the last connection this subscription was
  /// live on closed. Kept across later connections that never reach EOSE.
  int? liveUntil;

  /// The connection generation of this subscription's latest REQ, and the
  /// one on which it sent a second REQ, leaving its EOSE ambiguous.
  int? reqGeneration;
  int? ambiguousGeneration;
  int closedRetryAttempt = 0;
  Timer? closedRetryTimer;

  /// Reset on each new connection: see [RelaySessionLiveRecoveries].
  _LiveAnswer answer = _LiveAnswer.none;

  /// Called and forgotten at the next answer: see
  /// [RelaySessionNotifier.whenLiveAnswered].
  final awaitingAnswer = <void Function()>[];

  /// The relay closed this subscription and the session will retry it.
  void noteClosedForRetry() {
    if (answer != _LiveAnswer.none) answer = _LiveAnswer.interrupted;
  }

  /// The session sent the retry after a `CLOSED`.
  void noteRetrySent() {
    if (answer == _LiveAnswer.interrupted) answer = _LiveAnswer.retried;
  }

  _LiveSubscription({
    required this.filter,
    required this.onEvent,
    this.onClosed,
    this.onStatusChanged,
    this.resumeSince = true,
    this.readyCompleter,
  });

  /// The REQ filter for a replay, resumed from what this subscription saw.
  NostrFilter get replayFilter => resumeSince
      ? filter.resumedFrom(
          lastSeenCreatedAt: lastSeenCreatedAt,
          liveUntil: liveUntil,
        )
      : filter;
}

class _ClosedRetry {
  final _LiveSubscription subscription;
  final int generation;
  _ClosedRetry({required this.subscription, required this.generation});
}

class _PendingEvent {
  final Completer<NostrEvent> completer;
  final Timer timeout;
  final DateTime startedAt;

  /// Where the call was made, before any wait. Errors completed later, from a
  /// timer or a socket callback, carry it, so an escaped error's stack reaches
  /// the caller.
  final StackTrace callSite;

  void fail(Object error) => completer.completeErrorAt(error, callSite);

  void timedOut(String eventId, Duration timeout) => fail(
    RelayAckTimeoutError(
      'Event $eventId not acknowledged within $timeout',
      timeout,
    ),
  );

  _PendingEvent({
    required this.completer,
    required this.timeout,
    required this.startedAt,
    required this.callSite,
  });
}

class _BufferedEvent {
  final String subId;
  final NostrEvent event;

  _BufferedEvent(this.subId, this.event);
}
