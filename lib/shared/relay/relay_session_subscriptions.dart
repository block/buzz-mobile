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

extension _RelaySessionLiveSubscriptions on RelaySessionNotifier {
  Future<void Function()> _subscribe(
    NostrFilter filter,
    void Function(NostrEvent) onEvent, {
    void Function(String message)? onClosed,
    void Function(RelaySubscriptionStatus status)? onStatusChanged,
    void Function(void Function() cleanup)? onRegistered,
    bool resumeSince = true,
  }) async {
    if (_disposed) throw StateError('Relay session is disposed');
    final subId = _nextSubId('l');
    final readyCompleter = Completer<void>();

    final subscription = _LiveSubscription(
      filter: filter,
      onEvent: onEvent,
      onClosed: onClosed,
      onStatusChanged: onStatusChanged,
      resumeSince: resumeSince,
      readyCompleter: readyCompleter,
    );
    _liveSubscriptions[subId] = subscription;
    void cleanup() {
      // A rebuilt session has already forgotten it.
      if (_liveSubscriptions[subId] != subscription) return;
      _unsubscribe(subId);
      if (!readyCompleter.isCompleted) readyCompleter.complete();
    }

    try {
      onRegistered?.call(cleanup);
    } catch (_) {
      cleanup();
      rethrow;
    }
    // The callback may already have cancelled it.
    if (_liveSubscriptions[subId] != subscription) return cleanup;

    // Before AUTH the relay closes it as auth-required, which is terminal.
    // The replay on connect sends it instead.
    if (_socketConnected) _sendLiveReq(subId, subscription);

    try {
      await readyCompleter.future.timeout(
        const Duration(milliseconds: 500),
        onTimeout: () {},
      );
    } catch (_) {
      _liveSubscriptions.remove(subId);
      _recentDeliveryKeys.removeWhere((key) => key.startsWith('$subId:'));
      rethrow;
    }
    final liveSub = _liveSubscriptions[subId];
    if (liveSub != null && liveSub.readyCompleter == readyCompleter) {
      liveSub.readyCompleter = null;
    }

    return cleanup;
  }

  void _unsubscribe(String subId) {
    final subscription = _liveSubscriptions[subId];
    if (subscription == null) return;
    _removeLiveSubscription(subId, subscription);
    // Only a REQ sent on this authenticated socket has anything to close.
    if (_socketConnected &&
        subscription.reqGeneration == _connectionGeneration) {
      _sendClose(subId);
    }
  }

  void _removeLiveSubscription(String subId, _LiveSubscription subscription) {
    if (_liveSubscriptions[subId] != subscription) return;
    _liveSubscriptions.remove(subId);
    _pendingClosedRetries.remove(subId);
    subscription.closedRetryTimer?.cancel();
    subscription.closedRetryTimer = null;
    _recentDeliveryKeys.removeWhere((key) => key.startsWith('$subId:'));
  }
}
