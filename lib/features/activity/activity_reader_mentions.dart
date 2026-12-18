// The notifier's own ref, used from its library-private extension.
// ignore_for_file: invalid_use_of_protected_member
part of 'activity_provider.dart';

/// The feed's mention kinds, which the relay's mentions filter is asked for
/// where it takes them (see [ReaderGroupMentionsFilter.filter]).
const _readerMentionKinds = [9, 40002, 1, 45001, 45003];

/// How far back Activity reads the mentions of the reader's groups. The relay
/// resolves `g` at read time over the window it is given, so the read always
/// carries one: thirty days, Activity's page of recent mentions.
const _readerMentionsLookBack = Duration(days: 30);

/// How often, in the foreground, the mentions filter's history is read again
/// for what live delivery may have dropped without a CLOSED (NIP-LM asks for
/// a periodic read and names no interval).
const _readerMentionsCheckEvery = Duration(minutes: 2);

/// Most live mentions Activity keeps until a history read returns them.
const _maxLiveReaderMentions = 50;

/// The mentions of the reader, its groups' included, where the relay
/// advertises `live_mentions.reader_groups`: one history read beside the
/// feed's own sources and one live subscription. Without the descriptor
/// nothing here runs, and Activity reads as main does.
extension _ActivityReaderMentions on ActivityNotifier {
  /// Reads the mentions of [myPk] with the relay's filter, in a request of
  /// its own: the filter must stand alone in a WebSocket fallback, and
  /// everything it returns is a mention, whatever its tags say. Keeps what it
  /// returns, less [dropped], in [readerMentionsProvider]. Reads nothing
  /// where the relay advertises no such filter.
  Future<({List<NostrEvent> events, bool failed})> _readReaderMentions(
    RelaySessionNotifier session,
    String myPk,
    int generation,
    bool Function(NostrEvent event) dropped,
  ) async {
    final reader = ref.read(readerGroupMentionsProvider);
    final now = clock.now();
    final filter = reader?.filter(
      myPk,
      kinds: _readerMentionKinds,
      limit: 50,
      since:
          now.subtract(_readerMentionsLookBack).millisecondsSinceEpoch ~/ 1000,
    );
    if (filter == null || filter.kinds.isEmpty) {
      return (events: const <NostrEvent>[], failed: false);
    }
    final read = await _queryWithWebSocketFallback(session, [
      filter,
    ], generation);
    // Pages past quiet agent messages, as for the feed's own sources.
    final refill = await _refillPastQuiet(session, [filter], read, generation);
    final events = [
      for (final event in [...read.events, ...refill.events])
        if (!dropped(event)) event,
    ];
    if (generation == _subscriptionGeneration) {
      ref.read(readerMentionsProvider.notifier).add(events);
      // What this read returned it owns from now on (a later deletion
      // drops it); a live mention it missed, read from a lagging replica,
      // stays.
      if (read.failed.isEmpty) {
        for (final event in read.events) {
          _liveReaderMentions.remove(event.id);
        }
      }
    }
    return (
      events: events,
      failed: read.failed.isNotEmpty || refill.failed.isNotEmpty,
    );
  }

  /// Follows the mentions of [myPk] live ([_subscribeReaderMentions]), and
  /// reads their history again every [_readerMentionsCheckEvery] while the app
  /// is in the foreground and connected ([_checkReaderMentions]): NIP-LM lets
  /// the relay drop a live mention without a CLOSED. The check stops in the
  /// background and with this generation.
  Future<void> _startReaderMentions(
    RelaySessionNotifier session,
    int generation,
    String myPk,
    int since,
  ) async {
    if (ref.read(readerGroupMentionsProvider) == null ||
        generation != _subscriptionGeneration) {
      return;
    }
    _readerMentionsCheckedAt = since;
    void arm() {
      _readerMentionsCheck?.cancel();
      _readerMentionsCheck = Timer.periodic(
        _readerMentionsCheckEvery,
        (_) => unawaited(_checkReaderMentions(session, generation, myPk)),
      );
    }

    if (ref.read(appForegroundProvider)) arm();
    ref.listen(appForegroundProvider, (_, foreground) {
      if (generation != _subscriptionGeneration) return;
      if (foreground) {
        arm();
      } else {
        _readerMentionsCheck?.cancel();
        _readerMentionsCheck = null;
      }
    });
    await _subscribeReaderMentions(session, generation, myPk, since);
  }

  /// One read of the mentions filter since the last check (a minute of
  /// overlap), at most 50 events. Those not yet known are taken as if live.
  Future<void> _checkReaderMentions(
    RelaySessionNotifier session,
    int generation,
    String myPk,
  ) async {
    final reader = ref.read(readerGroupMentionsProvider);
    if (reader == null ||
        generation != _subscriptionGeneration ||
        !ref.read(appForegroundProvider) ||
        ref.read(relaySessionProvider).status != SessionStatus.connected) {
      return;
    }
    final startedAt = clock.now().millisecondsSinceEpoch ~/ 1000;
    final filter = reader.filter(
      myPk,
      kinds: _readerMentionKinds,
      limit: 50,
      since: _readerMentionsCheckedAt - 60,
    );
    if (filter.kinds.isEmpty) return;
    try {
      final events = await session.queryRelay([filter]);
      if (generation != _subscriptionGeneration) return;
      _readerMentionsCheckedAt = startedAt;
      final known = ref.read(readerMentionsProvider);
      for (final event in events) {
        if (!known.contains(event.id)) _handleReaderMention(event, generation);
      }
    } catch (error) {
      debugPrint('[ActivityNotifier] mentions check failed: $error');
    }
  }

  /// Follows the mentions of [myPk] live with the relay's filter: events that
  /// `p`-tag the reader, or `g`-tag a group the reader is in, from every
  /// channel the reader may read. The marked filter is alone in its REQ, as
  /// NIP-LM requires. The session retries a CLOSED it may retry and replays
  /// from where it left off; a refusal, or a CLOSED it does not retry, opens
  /// it again after a backoff ([_reopenReaderMentions]). Each event is kept as
  /// a mention ([readerMentionsProvider]) and reads the feed again.
  Future<void> _subscribeReaderMentions(
    RelaySessionNotifier session,
    int generation,
    String myPk,
    int since,
  ) async {
    final reader = ref.read(readerGroupMentionsProvider);
    if (reader == null || generation != _subscriptionGeneration) return;
    try {
      final unsubscribe = await session.subscribe(
        reader.filter(
          myPk,
          kinds: _readerMentionKinds,
          since: since,
          limit: min(100, reader.maxHistoryLimit),
        ),
        (event) => _handleReaderMention(event, generation),
        onClosed: (message) {
          if (generation != _subscriptionGeneration) return;
          _unsubscribeReaderMentions = null;
          debugPrint(
            '[ActivityNotifier] mentions subscription closed: '
            '$message',
          );
          _reopenReaderMentions(session, generation, myPk);
        },
      );
      if (generation != _subscriptionGeneration) {
        unsubscribe();
        return;
      }
      _unsubscribeReaderMentions = unsubscribe;
    } catch (error) {
      if (generation != _subscriptionGeneration) return;
      debugPrint('[ActivityNotifier] mentions subscription failed: $error');
      _reopenReaderMentions(session, generation, myPk);
    }
  }

  /// Opens the live mentions again after a jittered, capped exponential
  /// backoff (5 s doubling to 5 min, reset on the next connection), as NIP-LM
  /// asks. The feed is read now and on each attempt, so the history read
  /// stands in for live delivery until it is back, mentions from channels the
  /// reader is not in included. A relay that stops advertising the filter
  /// stops the attempts.
  void _reopenReaderMentions(
    RelaySessionNotifier session,
    int generation,
    String myPk,
  ) {
    _scheduleLiveRefresh(generation);
    if (_readerMentionsRetry != null) return;
    final closedAt = clock.now().millisecondsSinceEpoch ~/ 1000;
    final delayMs = min(5000 << min(_readerMentionsAttempts, 6), 300000);
    _readerMentionsAttempts++;
    _readerMentionsRetry = Timer(
      Duration(
        milliseconds: (delayMs * (0.75 + Random().nextDouble() * 0.5)).round(),
      ),
      () {
        _readerMentionsRetry = null;
        if (generation != _subscriptionGeneration) return;
        _scheduleLiveRefresh(generation);
        unawaited(
          _subscribeReaderMentions(session, generation, myPk, closedAt - 5),
        );
      },
    );
  }

  /// Queues a live mention, kept and published once in the microtask after
  /// the relay session's flush delivers it, however many that flush holds.
  void _handleReaderMention(NostrEvent event, int generation) {
    if (generation != _subscriptionGeneration) return;
    _pendingReaderMentions.add(event);
    if (_readerMentionsFlushScheduled) return;
    _readerMentionsFlushScheduled = true;
    Future.microtask(() {
      _readerMentionsFlushScheduled = false;
      if (generation != _subscriptionGeneration ||
          _pendingReaderMentions.isEmpty) {
        return;
      }
      final events = List.of(_pendingReaderMentions);
      _pendingReaderMentions.clear();
      ref.read(readerMentionsProvider.notifier).add(events);
      // Kept for Activity until a history read returns them, so a stale or
      // failed read cannot hide one from a channel the reader is not in.
      for (final event in events) {
        _liveReaderMentions[event.id] = event;
      }
      while (_liveReaderMentions.length > _maxLiveReaderMentions) {
        _liveReaderMentions.remove(_liveReaderMentions.keys.first);
      }
      _scheduleLiveRefresh(generation);
    });
  }

  void _clearReaderMentions() {
    _unsubscribeReaderMentions?.call();
    _unsubscribeReaderMentions = null;
    _readerMentionsRetry?.cancel();
    _readerMentionsRetry = null;
    _readerMentionsAttempts = 0;
    _pendingReaderMentions.clear();
    _readerMentionsCheck?.cancel();
    _readerMentionsCheck = null;
  }
}

/// Notes that a source of [category] failed, having read up to [cursor]
/// (null: its first page failed). Where another source of the category
/// failed too, the category keeps more: none read past null, and otherwise
/// the cursor that reached less far.
void _noteFailed(
  Map<String, _Cursor?> failed,
  String category,
  _Cursor? cursor,
) {
  if (!failed.containsKey(category)) {
    failed[category] = cursor;
    return;
  }
  final kept = failed[category];
  if (kept == null || cursor == null) {
    failed[category] = null;
  } else if (cursor.createdAt > kept.createdAt ||
      (cursor.createdAt == kept.createdAt &&
          cursor.id.compareTo(kept.id) < 0)) {
    failed[category] = cursor;
  }
}
