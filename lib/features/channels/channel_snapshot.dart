part of 'channels_provider.dart';

extension _ChannelSnapshots on ChannelsNotifier {
  Future<List<Channel>> _loadInitialChannels(
    Future<void>? connection,
    int buildGeneration,
  ) async {
    if (connection != null) await connection;
    if (!_lifecycleRef.mounted || buildGeneration != _buildGeneration) {
      throw const StaleChannelRefresh();
    }
    final channels = await _fetch(subscribeLive: true);
    if (_lifecycleRef.mounted) _listenThreadFollows();
    // As on resume, retry a failed part of the cold read, such as hidden DMs.
    if (_lifecycleRef.mounted &&
        buildGeneration == _buildGeneration &&
        _channelListChangesRead < _channelListChanges) {
      _listReadRetry.schedule(_readListIfChanged);
    }
    return channels;
  }

  ChannelListSnapshotStorage? _snapshotStorage() =>
      _lifecycleRef.read(channelListSnapshotStorageProvider);

  List<Channel>? _restoreSnapshot(String? pubkey, String relay) {
    if (pubkey == null) return null;
    final storage = _snapshotStorage();
    final snapshot = storage?.read(pubkey, relay);
    if (snapshot == null) return null;
    try {
      _verifiedHuddleIds.addAll(snapshot.verifiedHuddleIds);
      final authorities = _lifecycleRef.read(membershipAuthorityStoreProvider);
      final channels = snapshot.channels
          .map(
            (json) => Channel.fromJson(json, authorityScope: authorities.scope),
          )
          .where(
            (channel) =>
                channel.isMember &&
                !_verifiedHuddleIds.contains(channel.id) &&
                !snapshot.hiddenDmIds.contains(channel.id) &&
                !isGeneratedHuddleChannel(
                  id: channel.id,
                  name: channel.name,
                  channelType: channel.channelType,
                  visibility: channel.visibility,
                  ttlSeconds: channel.ttlSeconds,
                ),
          )
          .toList();
      for (final channel in channels) {
        authorities.acceptChannel(channel);
        final id = channel.id;
        if (snapshot.highlights[id] case List hints) {
          for (final hint in hints.take(2)) {
            if (hint case [
              String key,
              int at,
              String? root,
              bool dot,
              bool catchUp,
            ]) {
              (_cachedHighlights[id] ??= {})[key] = ObservedUnreadEvent(
                id: key,
                createdAt: at,
                rootId: root,
                highPriority: false,
                countsTowardBadge: dot,
                channelCatchUp: catchUp,
              );
            }
          }
        }
      }

      _hiddenDmIds = Set.unmodifiable(snapshot.hiddenDmIds);
      _hasLoaded = true;
      _hasCachedSnapshot = true;
      _needsSnapshotRevalidation = true;
      return channels;
    } catch (_) {
      unawaited(
        storage!.remove(pubkey, relay).catchError((Object error) {
          debugPrint(
            '[ChannelsNotifier] invalid snapshot removal failed: $error',
          );
        }),
      );
      return null;
    }
  }

  void Function() _queueSnapshotWriter() {
    var savedRevision = _observedUnreadRevisions.version;
    Timer? pending;
    _lifecycleRef.onDispose(() {
      pending?.cancel();
      _cachedHighlights.clear();
    });
    return () {
      // Live posts and deletions can arrive long after the list fetch.
      // Coalesce a burst and skip unrelated list updates such as typing.
      if (_saveSnapshot != null &&
          savedRevision != _observedUnreadRevisions.version) {
        pending ??= Timer(const Duration(seconds: 1), () {
          pending = null;
          savedRevision = _observedUnreadRevisions.version;
          final current = _listState.value;
          if (current != null) _saveSnapshot?.call(current, _hiddenDmIds);
        });
      }
    };
  }

  void Function(List<Channel>, Set<String>)? _captureSnapshotWriter(
    String pubkey,
    String relay,
  ) {
    final storage = _snapshotStorage();
    if (storage == null) return null;
    // Capture removal ownership before network I/O. Community removal retires
    // this token even while the active provider is still being torn down.
    final token = storage.capture(pubkey, relay);
    // Reuse unchanged channels across live bursts. A single new message
    // must not walk up to a thousand events in every other channel.
    final saved = <String, (int, List<List<Object?>>)>{};
    return (channels, hiddenDmIds) {
      final observed = observedUnreadEventsByChannel;
      final highlights = <String, List<List<Object?>>>{};
      for (final channel in channels) {
        if (!channel.isMember) continue;
        final id = channel.id;
        final events = observed[id] ?? _cachedHighlights[id];
        if (events == null || events.isEmpty) continue;
        final revision = _observedUnreadRevisions.of(id);
        final previous = saved[id];
        if (previous != null && previous.$1 == revision) {
          highlights[id] = previous.$2;
          continue;
        }
        final hints = _highlightHints(events.values);
        saved[id] = (revision, hints);
        highlights[id] = hints;
      }
      saved.removeWhere((id, _) => !highlights.containsKey(id));
      final snapshot = ChannelListSnapshot(
        channels: [
          for (final channel in channels)
            if (channel.isMember) channel.toJson(),
        ],
        highlights: highlights,
        hiddenDmIds: hiddenDmIds,
        verifiedHuddleIds: Set.of(_verifiedHuddleIds),
      );
      unawaited(
        storage
            .write(token, snapshot)
            .then(
              (saved) {
                if (!saved) {
                  debugPrint('[ChannelsNotifier] snapshot was not saved');
                }
              },
              onError: (Object error, StackTrace stack) {
                debugPrint('[ChannelsNotifier] snapshot write failed: $error');
              },
            ),
      );
    };
  }
}

// Keep one ordinary post and one attention event per chat. The existing
// read marks still decide whether each is unread. No message bodies.
List<List<Object?>> _highlightHints(Iterable<ObservedUnreadEvent> events) {
  final newest = <bool, ObservedUnreadEvent>{};
  for (final event in events) {
    if (event.createdAt > (newest[event.attention]?.createdAt ?? -1)) {
      newest[event.attention] = event;
    }
  }
  return [
    for (final e in newest.values)
      [e.id, e.createdAt, e.rootId, e.attention, e.channelCatchUp],
  ];
}
