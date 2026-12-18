part of 'channels_provider.dart';

/// What the relay unread carryover reads of the channel list.
extension ChannelCarryReadiness on ChannelsNotifier {
  /// A complete membership read has committed for this relay and identity,
  /// so the list is the person's membership, not only a saved copy.
  bool get membershipsConfirmed => _hasAuthoritativeMemberships;

  bool get carryRosterReady => membershipsConfirmed && _visibilityConfirmed;

  int get carryRevision => _carryRevision;

  bool get unreadCatchUpSettled =>
      _settledUnreadGeneration == _subscriptionVersion;

  void _noteDiscarded(NostrEvent event, String id) {
    _discardedWhileMuted[id] = max(
      _discardedWhileMuted[id] ?? 0,
      event.createdAt,
    );
    // Live skips invalidate only this channel via _mutedSkips.
  }
}

/// A carry pass can recover discarded posts without publishing to Home.
/// The caller's backoff owns retries. Only one batch can be outstanding.
class CarryHistoryReader {
  int? _revision;
  ChannelsNotifier? _owner;
  bool _reading = false;
  VoidCallback? onRecovered;
  final _skips = <String, int?>{};
  final _recovered = <String, Map<String, ObservedUnreadEvent>>{};

  Map<String, ObservedUnreadEvent>? events(String id) => _recovered[id];

  bool ready(ChannelsNotifier home) {
    final ref = home._lifecycleRef;
    if (!home.unreadCatchUpSettled ||
        home._historyFollowRevision != home._followRevision ||
        ref.read(unreadHistoryIncompleteProvider) ||
        !ref.read(appForegroundProvider)) {
      return false;
    }
    if (_reading) return false;
    if (_owner != home || _revision != home.carryRevision) {
      _owner = home;
      _revision = home.carryRevision;
      _recovered.clear();
      _skips.clear();
    }
    final muted = home._mutedChannelIds();
    for (final entry in _recovered.entries) {
      entry.value.removeWhere(
        (id, _) => home.isUnreadDeleted(id, channelId: entry.key),
      );
    }
    _recovered.removeWhere(
      (id, _) => muted.contains(id) || _skips[id] != home._mutedSkips[id],
    );
    if (home._discardedWhileMuted.isEmpty) return true;
    final state = ref.read(readStateProvider);
    final overrides = ref
        .read(readStateProvider.notifier)
        .activeChannelOverrides;
    final missing = <String, Channel>{};
    final filters = <NostrFilter>[];
    for (final channel in home._listState.asData?.value ?? const <Channel>[]) {
      final id = channel.id;
      final through = home._discardedWhileMuted[id];
      if (through == null ||
          (!state.contexts.containsKey(id) && !overrides.contains(id)) ||
          muted.contains(id) ||
          _recovered.containsKey(id) ||
          !channel.isMember ||
          channel.isArchived ||
          home.hiddenDmIds.contains(id)) {
        continue;
      }
      final since = (state.effectiveTimestamp(id) ?? -1) + 1;
      if (since > through) continue;
      // Home can prove a positive unread even when the page filled.
      final seen = recoveredHighlights(
        channel,
        state,
        home.observedUnreadEventsByChannel[id],
      );
      if (seen.rowUnread || seen.attention) continue;
      missing[id] = channel;
      for (final kinds in [
        EventKind.channelMessageEventKinds,
        [EventKind.deletion, EventKind.nip29DeleteEvent],
      ]) {
        filters.add(
          NostrFilter(
            kinds: kinds,
            tags: {
              '#h': [id],
            },
            since: since,
            limit: _unreadCatchUpLimit,
          ),
        );
      }
    }
    if (missing.isEmpty) return true;
    _reading = true;
    unawaited(_recover(home, home.carryRevision, missing, filters));
    return false;
  }

  Future<void> _recover(
    ChannelsNotifier home,
    int revision,
    Map<String, Channel> missing,
    List<NostrFilter> filters,
  ) async {
    final ref = home._lifecycleRef;
    try {
      final viewer = ref.read(myPubkeyProvider);
      if (viewer == null) return;
      final skips = {for (final id in missing.keys) id: home._mutedSkips[id]};
      bool eligible() =>
          ref.mounted &&
          revision == home.carryRevision &&
          ref.read(appForegroundProvider) &&
          ref.read(relaySessionProvider).status == SessionStatus.connected;
      Future<List<NostrEvent>?> fetch(List<NostrFilter> page) =>
          home._fetchChannelHistoryBatch(
            ref.read(relaySessionProvider.notifier),
            page,
            operation: 'unread carryover',
            optional: true,
            eligible: () {
              if (!eligible() || !home.unreadCatchUpSettled) return false;
              final muted = home._mutedChannelIds();
              return page.every((filter) {
                final id = filter.tags['#h']!.single;
                return !muted.contains(id) && skips[id] == home._mutedSkips[id];
              });
            },
          );
      final first = await fetch(filters);
      if (first == null || !eligible() || !home.unreadCatchUpSettled) return;

      // Finish the deletion stream before deciding which messages survive.
      final deleted = <String>{};
      var page = first;
      var requests = filters
          .where((f) => f.kinds.contains(EventKind.deletion))
          .toList();
      while (true) {
        for (final event in page) {
          if (event.kind == EventKind.deletion ||
              event.kind == EventKind.nip29DeleteEvent) {
            deleted.addAll(home._deletionTargets(event));
          }
        }
        requests = _continuations(requests, page);
        if (requests.isEmpty) break;
        final next = await fetch(requests);
        if (next == null || !eligible() || !home.unreadCatchUpSettled) return;
        page = next;
      }

      final result = {
        for (final id in missing.keys) id: <String, ObservedUnreadEvent>{},
      };
      page = first;
      requests = filters
          .where((f) => !f.kinds.contains(EventKind.deletion))
          .toList();
      while (true) {
        final events = page;
        final muted = home._mutedChannelIds();
        final follows = ref.read(threadFollowsProvider);
        final quiet = home._quietAgents;
        final sizes = <String, int>{};
        final oldest = <String, NostrEvent>{};
        for (final event in events) {
          final channel = missing[event.channelId];
          if (channel == null ||
              muted.contains(channel.id) ||
              !EventKind.channelMessageEventKinds.contains(event.kind)) {
            continue;
          }
          sizes.update(channel.id, (n) => n + 1, ifAbsent: () => 1);
          if (event.pubkey.toLowerCase() == viewer.toLowerCase() ||
              deleted.contains(event.id) ||
              home.isUnreadDeleted(event.id, channelId: channel.id) ||
              !shouldNotifyForEvent(
                event,
                viewer,
                participatedRootIds: home._participatedRootIds,
                authoredRootIds: home._authoredRootIds,
                followedRootIds: follows.followedRootIds,
                mutedRootIds: home._unfollowedRootIdsIn(
                  channel.isDm,
                  false,
                  follows.unfollowedRootIds,
                ),
                channelId: channel.id,
              )) {
            continue;
          }
          if (home._isQuiet(event, channel, quiet)) {
            final prior = oldest[channel.id];
            if (prior == null || event.createdAt < prior.createdAt) {
              oldest[channel.id] = event;
            }
            continue;
          }
          result[channel.id]![event.id] = home._observedEvent(
            channel,
            event,
            viewer,
          );
        }
        // Match Home when a full page of quiet posts hides older unreads.
        for (final MapEntry(key: id, value: event) in oldest.entries) {
          if (result[id]!.isEmpty && sizes[id]! >= _unreadCatchUpLimit) {
            result[id]![event.id] = home._observedEvent(
              missing[id]!,
              event,
              viewer,
              countQuiet: true,
            );
          }
        }
        // A page of our own posts or unrelated replies proves nothing
        // about the unread messages behind it.
        requests = _continuations(requests, events)
          ..removeWhere((f) {
            final id = f.tags['#h']!.single;
            return result[id]!.isNotEmpty ||
                muted.contains(id) ||
                skips[id] != home._mutedSkips[id];
          });
        if (requests.isEmpty) break;
        final next = await fetch(requests);
        if (next == null || !eligible() || !home.unreadCatchUpSettled) return;
        page = next;
      }
      final muted = home._mutedChannelIds();
      result.removeWhere(
        (id, _) => muted.contains(id) || skips[id] != home._mutedSkips[id],
      );
      for (final id in result.keys) {
        _skips[id] = skips[id];
      }
      _recovered.addAll(result);
      if (result.isNotEmpty) Timer.run(() => onRecovered?.call());
    } catch (error) {
      debugPrint('[CarryHistoryReader] history unavailable: $error');
    } finally {
      _reading = false;
    }
  }

  // The relay orders equal timestamps by ascending event id. A relay that
  // ignores the cursor cannot establish completeness, even on a short page.
  List<NostrFilter> _continuations(
    List<NostrFilter> filters,
    List<NostrEvent> events,
  ) {
    final byId = {for (final f in filters) f.tags['#h']!.single: f};
    final counts = <String, int>{};
    final last = <String, NostrEvent>{};
    for (final event in events) {
      final id = event.channelId;
      final filter = byId[id];
      if (id == null || filter == null || !filter.kinds.contains(event.kind)) {
        continue;
      }
      final until = filter.until;
      if (until != null &&
          (event.createdAt > until ||
              (event.createdAt == until &&
                  event.id.compareTo(
                        filter.extensions['before_id'] as String,
                      ) <=
                      0))) {
        throw StateError('Unread recovery cursor did not advance');
      }
      counts.update(id, (n) => n + 1, ifAbsent: () => 1);
      final prior = last[id];
      if (prior == null ||
          event.createdAt < prior.createdAt ||
          (event.createdAt == prior.createdAt &&
              event.id.compareTo(prior.id) > 0)) {
        last[id] = event;
      }
    }
    return [
      for (final MapEntry(key: id, value: cursor) in last.entries)
        if (counts[id]! >= byId[id]!.limit)
          NostrFilter(
            kinds: byId[id]!.kinds,
            tags: byId[id]!.tags,
            since: byId[id]!.since,
            limit: byId[id]!.limit,
            until: cursor.createdAt,
            extensions: {'before_id': cursor.id},
          ),
    ];
  }
}
