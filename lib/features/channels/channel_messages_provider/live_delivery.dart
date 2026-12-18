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

  /// Whether a live subscription has been established for [_liveOwner].
  bool _liveEstablished = false;

  /// What the channel's history belonged to when its live subscription was
  /// last established: one object per account, community and relay.
  Object? _liveOwner;

  /// Whether the live subscription has been closed since it was last
  /// established: by the channel, or by the relay. A rebuild that Riverpod
  /// deferred clears `_liveDetached` before the next subscription, and
  /// leaves this as it is.
  bool _liveClosedSinceEstablished = false;

  /// Answers false once the session has left the connection that the live
  /// subscription was last established on.
  bool Function()? _liveConnectionUnchanged;

  /// How many times this channel's interrupted live subscription has been
  /// re-established, for the account, community and relay in use.
  ///
  /// The subscription is interrupted when the connection is lost, when the
  /// channel closes it after nothing has shown the channel for a while, or
  /// when the relay closes it. The channel receives no live updates from
  /// then on. The count goes up by one when the subscription that replaces
  /// the interrupted one is established, however many causes the
  /// interruption had.
  ///
  /// The relay session retries a subscription that the relay closed for a
  /// reason that may pass, on the same connection and without the channel
  /// subscribing again. The count then goes up by one when the relay answers
  /// a retry, with an event or the end of stored events: see
  /// [RelaySessionLiveRecoveries.addLiveRecoveryObserver]. A retry that is
  /// sent and not answered, or that the relay closes again, does not count.
  /// Neither does the retry of a subscription that the relay closed before
  /// it answered it: that close interrupted nothing.
  ///
  /// The first subscription of an account, community and relay does not
  /// count. Neither does one established while the relay refuses access to
  /// the channel: a refusal discards what the channel held.
  ///
  /// A subscription the channel makes notifies nobody of the count. A
  /// reader sees it with the channel's next publish, which is the result of
  /// the read that follows the subscription. No read follows a retry by the
  /// session, so the channel publishes when it counts one: its messages
  /// are unchanged.
  int get liveResumes => _liveResumes;
}

extension _ChannelLiveDelivery on ChannelMessagesNotifier {
  /// Records that a live subscription is established on [session], and
  /// counts it when it replaces one that was interrupted: see
  /// [_LiveResumes.liveResumes].
  void _noteLiveEstablished(RelaySessionNotifier session) {
    final owner = _previewSnapshot;
    final replaces = _liveEstablished && identical(owner, _liveOwner);
    if (replaces &&
        _accessDenial == null &&
        (_liveClosedSinceEstablished || !_liveConnectionUnchanged!())) {
      _liveResumes++;
    }
    _liveEstablished = true;
    _liveOwner = owner;
    _liveClosedSinceEstablished = false;
    _liveConnectionUnchanged = session.captureConnectionCheck();
  }

  /// Records that the session's retry of the live subscription, which the
  /// relay had closed, is answered on [session]. Counts it as a
  /// subscription that replaces an interrupted one, by the rules of
  /// [_noteLiveEstablished]. Returns whether it counted, which the caller
  /// then publishes: see [_LiveResumes.liveResumes].
  bool _noteLiveRecovered(RelaySessionNotifier session) {
    final resumes = _liveResumes;
    _liveClosedSinceEstablished = true;
    _noteLiveEstablished(session);
    return _liveResumes != resumes;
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
