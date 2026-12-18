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
      final events = await home._fetchChannelHistoryBatch(
        ref.read(relaySessionProvider.notifier),
        filters,
        operation: 'unread carryover',
        optional: true,
        eligible: eligible,
      );
      if (events == null || !eligible() || !home.unreadCatchUpSettled) {
        return;
      }
      final muted = home._mutedChannelIds();
      final follows = ref.read(threadFollowsProvider);
      final deleted = {
        for (final event in events)
          if (event.kind == EventKind.deletion ||
              event.kind == EventKind.nip29DeleteEvent)
            ...home._deletionTargets(event),
      };
      final result = {
        for (final id in missing.keys) id: <String, ObservedUnreadEvent>{},
      };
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
}
