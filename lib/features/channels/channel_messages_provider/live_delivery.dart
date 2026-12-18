part of '../channel_messages_provider.dart';

typedef _QueuedLiveEvent = ({
  int initVersion,
  NostrEvent event,
  SavedMessageScope? cacheScope,
});

/// What [ChannelMessagesNotifier.liveResumes] counts from.
///
/// It only observes. Nothing here starts a request, changes when the channel
/// reads, subscribes or closes its live subscription, or changes the
/// messages the channel publishes.
mixin _LiveResumes {
  int _liveResumes = 0;

  /// Whether the channel has made a live subscription for [_liveOwner].
  bool _liveSubscribed = false;

  /// What the channel's history belonged to when it first made a live
  /// subscription for it: one object per account, community and relay.
  Object? _liveOwner;

  /// Tracks a detach by the channel (after it has been hidden for a while,
  /// or after the relay revokes the subscription) or a retryable relay
  /// closure, across subscription replacements. Before removing the old
  /// subscription, the channel checks
  /// whether the session is still waiting to send a retry or receive its
  /// answer. Replacing a healthy subscription leaves this flag clear.
  /// [_liveConnectionUnchanged] detects connection loss separately. A
  /// rebuild that Riverpod deferred clears `_liveDetached` before the next
  /// subscription, and leaves this as it is.
  bool _liveClosedSinceAnswered = false;

  /// Answers false once the session has left the connection on which the
  /// relay last answered the live subscription, or on which the first one
  /// was made.
  bool Function()? _liveConnectionUnchanged;

  /// How many times this channel's interrupted live subscription has been
  /// re-established, for the account, community and relay in use.
  ///
  /// The subscription is interrupted when the connection is lost, when the
  /// channel closes it after nothing has shown the channel for a while, or
  /// when the relay closes it for a reason that may pass. The channel
  /// receives no live updates from then on.
  ///
  /// Retrying a failed history read can replace the live subscription. If
  /// delivery was already interrupted, the replacement inherits that
  /// interruption. Further closures or disconnects still count as part of
  /// the same interruption. The first event or end-of-stored-events
  /// response on the current subscription counts one resume. Responses on
  /// replaced subscriptions are ignored. If
  /// the relay closed that subscription and accepts the session's retry on
  /// the same connection, that is the retry's response: see
  /// [RelaySessionLiveRecoveries.addLiveRecoveryObserver]. If the channel
  /// made that subscription during the interruption, it is the first
  /// response to it: see [RelaySessionNotifier.whenLiveAnswered]. The
  /// session can return the subscription before then, which counts nothing.
  ///
  /// Readers see the count with the next history publication when one is
  /// still to come, as it is from when the channel subscribes again until
  /// its history read publishes. After that the channel notifies readers
  /// with the same message list: a retry has no follow-up history read, and
  /// neither has a response that arrives after the read has published.
  ///
  /// The first subscription of an account, community and relay does not
  /// count, whenever the relay answers it. Neither does one that replaces
  /// a subscription nothing had interrupted, as a retry of a failed history
  /// read does while delivery is healthy. Neither does one made while the
  /// relay refuses access to the channel: a refusal discards what the
  /// channel held, and an open interruption with it.
  int get liveResumes => _liveResumes;
}

extension _ChannelLiveDelivery on ChannelMessagesNotifier {
  /// Counts the answers of the relay to the live subscription that the
  /// channel has just made with [filter] on [session]: see
  /// [_LiveResumes.liveResumes]. Calls [publish] for a count that no read
  /// of history is left to show. Returns the function to call before the
  /// channel closes that subscription.
  void Function() _countLiveAnswers(
    RelaySessionNotifier session,
    NostrFilter filter,
    int initVersion, {
    required void Function() publish,
  }) {
    void answered() {
      if (!_isCurrentInit(initVersion)) return;
      if (!_noteLiveAnswered(session)) return;
      // While the read of history is out, its result shows the count to a
      // reader. After it nothing else would. The messages are unchanged.
      if (!_initInFlight) publish();
    }

    _noteLiveSubscribed(session);
    // The relay may have answered before the session returned the
    // subscription. The session keeps that answer, and tells of it here.
    session.whenLiveAnswered(filter, answered);
    final stopObserving = session.addLiveRecoveryObserver((recovered) {
      if (!identical(recovered, filter)) return;
      // The session may call an observer it had already picked before the
      // channel removed it. A retired one must not mark an interruption.
      if (!_isCurrentInit(initVersion)) return;
      _liveClosedSinceAnswered = true;
      answered();
    });
    return () {
      // The relay closed this subscription and has not answered since. That
      // interruption stays open for the subscription that replaces this one.
      if (session.awaitsLiveRecovery(filter)) _liveClosedSinceAnswered = true;
      stopObserving();
    };
  }

  /// Records that the channel has made a live subscription on [session].
  /// One that replaces another keeps what is known of the interruption, for
  /// the relay's answer to count. The first one for an owner, and one made
  /// while access is refused, interrupted nothing.
  void _noteLiveSubscribed(RelaySessionNotifier session) {
    final owner = _previewSnapshot;
    if (_liveSubscribed &&
        identical(owner, _liveOwner) &&
        _accessDenial == null) {
      return;
    }
    _liveSubscribed = true;
    _liveOwner = owner;
    _liveClosedSinceAnswered = false;
    _liveConnectionUnchanged = session.captureConnectionCheck();
  }

  /// Records that the relay answered the live subscription on [session],
  /// which ends an open interruption, and counts the answer when there was
  /// one. Returns whether it counted: see [_LiveResumes.liveResumes].
  bool _noteLiveAnswered(RelaySessionNotifier session) {
    final resumed =
        _accessDenial == null &&
        (_liveClosedSinceAnswered || !_liveConnectionUnchanged!());
    if (resumed) _liveResumes++;
    _liveClosedSinceAnswered = false;
    _liveConnectionUnchanged = session.captureConnectionCheck();
    return resumed;
  }

  /// Enqueues a live relay event to be merged and published once in the
  /// microtask immediately following the relay session's 16 ms flush callback.
  void _enqueueLiveEvent(
    int initVersion,
    NostrEvent event,
    SavedMessageScope? cacheScope,
  ) {
    _pendingLiveEvents.add((
      initVersion: initVersion,
      event: event,
      cacheScope: cacheScope,
    ));
    if (_liveFlushScheduled) return;
    _liveFlushScheduled = true;
    Future.microtask(_flushPendingLiveEvents);
  }

  void _clearPendingLiveEvents() {
    _pendingLiveEvents.clear();
  }

  /// Drains any buffered live events synchronously. Called from the single
  /// store-mutation choke point so synchronous re-entry never inverts order.
  void _drainPendingLiveEvents() {
    if (_flushingLiveEvents || _pendingLiveEvents.isEmpty) return;
    _flushPendingLiveEvents();
  }

  void _flushPendingLiveEvents() {
    _liveFlushScheduled = false;
    if (!_summaryMounted || _pendingLiveEvents.isEmpty) return;

    final queued = List<_QueuedLiveEvent>.of(_pendingLiveEvents);
    _pendingLiveEvents.clear();

    final events = <NostrEvent>[];
    final pruneDeletedByScope = <SavedMessageScope, Set<String>>{};
    final pruneEditedByScope = <SavedMessageScope, Set<String>>{};

    for (final item in queued) {
      if (!_isCurrentInit(item.initVersion) || _accessDenial != null) continue;
      final event = item.event;
      final cacheScope = item.cacheScope;
      if (cacheScope != null &&
          (event.channelId == null || event.channelId == channelId) &&
          (event.kind == EventKind.deletion ||
              event.kind == EventKind.nip29DeleteEvent ||
              event.kind == EventKind.streamMessageEdit)) {
        final targetMap = event.kind == EventKind.streamMessageEdit
            ? pruneEditedByScope
            : pruneDeletedByScope;
        final targets = targetMap[cacheScope] ??= <String>{};
        for (final tag in event.tags) {
          if (tag.length > 1 && tag[0] == 'e') targets.add(tag[1]);
        }
      }
      events.add(event);
    }

    for (final entry in pruneDeletedByScope.entries) {
      _pruneSavedTargets(entry.key, entry.value, edited: false);
    }
    for (final entry in pruneEditedByScope.entries) {
      _pruneSavedTargets(entry.key, entry.value, edited: true);
    }

    if (events.isEmpty) return;
    _applyLiveEvents(events);
  }

  void _applyLiveEvents(
    List<NostrEvent> events, {
    bool authoritative = true,
    int? summaryVersion,
  }) {
    if (_accessDenial != null || events.isEmpty) return;
    _drainPendingLiveEvents();

    final previousFlushing = _flushingLiveEvents;
    final previousSuppressSummary = _suppressSummaryNotify;
    _flushingLiveEvents = true;
    _suppressSummaryNotify = true;

    var eventsChanged = false;
    var summariesChanged = false;
    var addedReplyToOverlay = false;
    final liveRepliesByThreadRoot = <String, List<NostrEvent>>{};
    final overflowCandidateRoots = <String>{};
    final confirmedEventIds = <String>[];
    final confirmedLocalRepliesByRoot = <String, Set<String>>{};
    final deletedTargetsForLocalConfirm = <String>{};

    final hasDeletions =
        authoritative &&
        events.any(
          (event) =>
              event.kind == EventKind.deletion ||
              event.kind == EventKind.nip29DeleteEvent,
        );
    final runningBefore = hasDeletions
        ? List<NostrEvent>.of(_lastKnownMessages ?? const <NostrEvent>[])
        : null;

    List<NostrEvent>? legacyEvents;
    Set<String>? legacyIds;
    var legacyChanged = false;

    try {
      for (final event in events) {
        if (_accessDenial != null) break;
        _replyOwnership.record([event]);

        if (EventKind.channelTimelineContentKinds.contains(event.kind)) {
          final thread = event.threadReference;
          if (thread.parentId != null) {
            if (thread.rootId case final rootId?) {
              (liveRepliesByThreadRoot[rootId] ??= <NostrEvent>[]).add(event);
            }
            if (thread.parentId case final parentId?) {
              if (parentId != thread.rootId) {
                (liveRepliesByThreadRoot[parentId] ??= <NostrEvent>[]).add(
                  event,
                );
              }
            }
          }
        }

        if (event.kind == EventKind.channelThreadSummary &&
            addedReplyToOverlay) {
          _trimReplyOverlay();
          addedReplyToOverlay = false;
        }

        // A live summary can race the initial channel-window query. Buffer it
        // in the window store even before that query installs its first page,
        // rather than treating metadata as an ordinary websocket event.
        if (event.kind == EventKind.channelThreadSummary &&
            !_usingChannelWindow) {
          final rootId = _initialWindowQueryInFlight
              ? event.getTagValue('e')
              : null;
          if (_mergeWindowEventIntoStore(
            event,
            summaryVersion: summaryVersion,
            deferTrimAndReconcile: true,
          )) {
            if (rootId != null) {
              _liveSummaryRootsDuringInitialWindowQuery.add(rootId);
            }
            if (!_initInFlight) {
              summariesChanged = true;
            }
            _reconcileLiveSummaryPayloads(event);
            if (event.getTagValue('e') case final root?) {
              overflowCandidateRoots.remove(root);
            }
          }
          continue;
        }

        if (_usingChannelWindow) {
          if (_mergeWindowEventIntoStore(
            event,
            summaryVersion: summaryVersion,
            deferTrimAndReconcile: true,
          )) {
            if (event.kind == EventKind.channelThreadSummary) {
              summariesChanged = true;
              _reconcileLiveSummaryPayloads(event);
              if (event.getTagValue('e') case final root?) {
                overflowCandidateRoots.remove(root);
              }
            } else {
              eventsChanged = true;
              if (EventKind.channelTimelineContentKinds.contains(event.kind) &&
                  event.threadReference.parentId != null) {
                addedReplyToOverlay = true;
              }
            }
          }
        } else {
          // The initial window query's snapshot can miss this event. Keep it
          // to merge once that page is installed, under the window's rules.
          // A local send is already in the store, and a rollback removes it
          // from there.
          if (_initialWindowQueryInFlight && authoritative) {
            _liveEventsDuringInitialWindowQuery.add(event);
          }
          if (legacyEvents == null) {
            legacyEvents = List<NostrEvent>.of(
              _historyState.value ?? _lastKnownMessages ?? const <NostrEvent>[],
            );
            legacyIds = {for (final existing in legacyEvents) existing.id};
          }
          if (legacyIds!.add(event.id)) {
            legacyEvents.add(event);
            // Summary and deletion reconciliation below read the cached
            // list, so let them see this batch's events as they arrive.
            _lastKnownMessages = legacyEvents;
            legacyChanged = true;
          }
        }

        final rootId = event.threadReference.rootId;
        if (event.threadReference.parentId != null && rootId != null) {
          overflowCandidateRoots.add(rootId);
        }

        if (authoritative) {
          if (event.kind == EventKind.deletion ||
              event.kind == EventKind.nip29DeleteEvent) {
            final targets = event.tags
                .where((tag) => tag.length > 1 && tag[0] == 'e')
                .map((tag) => tag[1])
                .toSet();
            if (targets.isNotEmpty) {
              _refreshDeletedSummaries(targets, runningBefore!);
              deletedTargetsForLocalConfirm.addAll(targets);
              summariesChanged = true;
            }
          }
          _localReplyRoots.remove(event.id);
          confirmedEventIds.add(event.id);
          final thread = event.threadReference;
          if (thread.parentId != null && thread.rootId != null) {
            (confirmedLocalRepliesByRoot[thread.rootId!] ??= <String>{}).add(
              event.id,
            );
          }
        }

        runningBefore?.add(event);
      }

      if (addedReplyToOverlay) {
        _trimReplyOverlay();
      }

      if (_usingChannelWindow) {
        if (eventsChanged) {
          final windowEvents = _windowEvents();
          final flattened = _deepLinkEvents.isEmpty
              ? windowEvents
              : _withDeepLinkEvents(windowEvents);
          _lastKnownMessages = flattened;
          _historyState = AsyncData(flattened);
        }
      } else if (legacyChanged) {
        legacyEvents!.sort(compareChannelTimelineEventsChronologically);
        final merged = _boundEventReplies(legacyEvents);
        _lastKnownMessages = merged;
        _historyState = AsyncData(merged);
      }

      for (final root in overflowCandidateRoots) {
        if (cachedThreadReplyIds(root).length >= _maxCachedRepliesPerRoot) {
          _queueOverflowSummary(root);
          summariesChanged = true;
        }
      }
    } finally {
      _flushingLiveEvents = previousFlushing;
      _suppressSummaryNotify = previousSuppressSummary;
    }

    if (summariesChanged) {
      _deferredSummaryNotify = true;
    }
    if (!_suppressSummaryNotify && _deferredSummaryNotify) {
      _deferredSummaryNotify = false;
      _notifySummaryListeners();
    }

    // Fold live replies into any open thread once per flush without
    // re-querying the relay. threadRepliesProvider still refetches on
    // reconnect, the error Retry, reopening the thread, a settled error on the
    // next live reply, and a recount that proves a removal.
    for (final entry in liveRepliesByThreadRoot.entries) {
      _foldLiveThreadReplies(entry.key, entry.value);
    }

    // Confirm local overlays after the reply has been stored so clearing its
    // overlay cannot disable its root.
    if (deletedTargetsForLocalConfirm.isNotEmpty) {
      _confirmIndexedLocalReplies(deletedTargetsForLocalConfirm);
    }
    if (confirmedEventIds.isNotEmpty) {
      _confirmLocalMessages(confirmedEventIds);
    }
    for (final entry in confirmedLocalRepliesByRoot.entries) {
      _confirmLocalThreadReplies(entry.key, entry.value);
    }
  }
}
