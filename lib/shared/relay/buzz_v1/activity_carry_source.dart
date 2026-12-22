part of 'activity_provider.dart';

/// What the carryover reads of this device.
final buzzV1CarrySourceProvider = Provider<CarryoverSource>(
  _DeviceCarrySource.new,
);

/// Changes whenever what [buzzV1CarrySourceProvider] shows may have: the
/// mutes or the channel list. The unread history settling notifies
/// nothing; the carryover looks again on its own backoff.
final buzzV1CarryChangesProvider = Provider.autoDispose<Object?>(
  (ref) => (
    ref.watch(channelMutesProvider.select((mutes) => mutes.version)),
    ref.watch(channelsProvider),
  ),
);

/// NIP-RS, the channel list and the mutes, read when the carryover asks.
class _DeviceCarrySource implements CarryoverSource {
  _DeviceCarrySource(this._ref);

  final Ref _ref;

  final _history = CarryHistoryReader();

  ChannelsNotifier get _channels => _ref.read(channelsProvider.notifier);

  @override
  Set<String>? muted() {
    final mutes = _ref.read(channelMutesProvider);
    return mutes.isReady && mutes.relayLoaded ? mutedChannelIdsOf(mutes) : null;
  }

  @override
  bool get confirmed => _channels.carryRosterReady;

  @override
  bool get evidenceReady => _history.ready(_channels);

  /// From NIP-RS alone: no channel list or unread walk.
  @override
  bool get storesNothing =>
      _ref.read(readStateProvider).contexts.isEmpty &&
      _ref.read(readStateProvider.notifier).activeChannelOverrides.isEmpty;

  /// Member channels the list shows, as the channel list highlights them.
  @override
  CarryInputs inputs() {
    final notifier = _channels;
    final readState = _ref.read(readStateProvider);
    final hidden = notifier.hiddenDmIds;
    final channels = [
      for (final channel
          in _ref.read(channelsProvider).value ?? const <Channel>[])
        if (channel.isMember &&
            !channel.isArchived &&
            !hidden.contains(channel.id))
          channel,
    ];
    final highlights = computeChannelListHighlights(
      channels: channels,
      readState: readState,
      channelsNotifier: notifier,
    );
    for (final channel in channels) {
      final extra = recoveredHighlights(
        channel,
        readState,
        _history.events(channel.id),
      );
      if (extra.rowUnread) highlights.rowUnread.add(channel.id);
      if (extra.attention) highlights.attention.add(channel.id);
    }
    final forced = readState.locallyForcedChannelIds;
    return CarryInputs(
      contexts: readState.contexts,
      overridden: _ref.read(readStateProvider.notifier).activeChannelOverrides,
      channels: [
        for (final channel in channels)
          CarryChannel(
            id: channel.id,
            dm: channel.isDm,
            rowUnread: highlights.rowUnread.contains(channel.id),
            attention: highlights.attention.contains(channel.id),
            forced: forced.contains(channel.id),
          ),
      ],
    );
  }
}
