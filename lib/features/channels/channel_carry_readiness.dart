part of 'channels_provider.dart';

/// What the relay unread carryover reads of the channel list.
extension ChannelCarryReadiness on ChannelsNotifier {
  /// A complete membership read has committed for this relay and identity,
  /// so the list is the person's membership, not only a saved copy.
  bool get membershipsConfirmed => _hasAuthoritativeMemberships;

  bool get carryRosterReady => membershipsConfirmed && _visibilityConfirmed;

  // Catch-up can discard muted posts. Re-read after an unmute before
  // recording a permanent decision about which channels were unread.
  int get carryRevision => _followRevision;

  bool get carryHistoryReady {
    if (_historyFollowRevision != _followRevision) return false;
    if (!unreadCatchUpSettled) return false;
    final previous = _catchUpMutes;
    if (previous == null) return false;
    final current = _mutedChannelIds();
    final missing = previous.difference(current);
    if (missing.isEmpty) return true;
    final fence = _carryFence;
    if (fence == null ||
        !fence.isCurrent ||
        _lifecycleRef.read(unreadHistoryIncompleteProvider)) {
      return false;
    }
    final channels = _listState.asData?.value;
    if (channels == null) return false;
    if (!channels.any(
      (c) => c.isMember && !c.isArchived && missing.contains(c.id),
    )) {
      return true;
    }
    _unreadCatchUp = _catchUpUnreadEvents(
      channels,
      fence,
      _subscriptionVersion,
      only: missing,
    );
    _notifyUnreadReadinessChanged();
    unawaited(_unreadCatchUp);
    return false;
  }

  /// The unread catch-up for the current live subscriptions has finished.
  /// It may have hit a gap: see [unreadHistoryIncompleteProvider].
  bool get unreadCatchUpSettled =>
      _settledUnreadGeneration == _subscriptionVersion;
}
