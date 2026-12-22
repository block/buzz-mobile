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
      final highlights = storage!.readHighlights(pubkey, relay);
      for (final channel in channels) {
        authorities.acceptChannel(channel);
        final id = channel.id;
        if (channel.isArchived) continue;
        if (highlights[id] case List hints) {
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

  // Encode only changed rows. Bound both the pending work and the saved
  // value, even in a community too large to cache its channel list.
  void Function(List<Channel>, Set<String>) _trackHighlights(
    ChannelListSnapshotStorage storage,
    ChannelListSnapshotToken token,
  ) {
    // Each row holds at most two event references. Keep the whole value
    // under 64 Ki characters including the separators.
    final rows = <String, String>{};
    final dirty = <String>{};
    Set<String>? active;
    Timer? pending;
    void flush() {
      pending = null;
      final observed = observedUnreadEventsByChannel;
      for (final id in dirty) {
        final cached =
            _cachedHighlights[id]?.values ?? const <ObservedUnreadEvent>[];
        final hints = _highlightHints(
          cached.followedBy(observed[id]?.values ?? const []),
        );
        rows.remove(id);
        if (hints.isEmpty || id.length > 128) continue;
        final row = '${jsonEncode(id)}:${jsonEncode(hints)}';
        if (row.length > 500) continue;
        if (rows.length >= maxHighlightChannels) rows.remove(rows.keys.first);
        rows[id] = row;
      }
      dirty.clear();
      final raw = '{${rows.values.join(',')}}';
      unawaited(
        storage.writeHighlights(token, raw).catchError((Object error) {
          debugPrint('[ChannelsNotifier] highlight save failed: $error');
          return false;
        }),
      );
    }

    void changed(String id) {
      if (active != null && !active!.contains(id)) return;
      dirty.remove(id);
      if (dirty.length >= maxHighlightChannels) {
        rows.remove(dirty.first);
        dirty.remove(dirty.first);
      }
      dirty.add(id);
      pending ??= Timer(const Duration(seconds: 1), flush);
    }

    _observedUnreadRevisions.onTouch = changed;
    _lifecycleRef.onDispose(() {
      pending?.cancel();
      _observedUnreadRevisions.onTouch = null;
    });
    for (final id in _cachedHighlights.keys) {
      rows[id] =
          '${jsonEncode(id)}:${jsonEncode(_highlightHints(_cachedHighlights[id]!.values))}';
    }
    return (channels, hidden) {
      final members = {
        for (final c in channels)
          if (c.isMember && !c.isArchived && !hidden.contains(c.id)) c.id,
      };
      active = members;
      dirty.retainAll(members);
      _cachedHighlights.removeWhere((id, _) => !members.contains(id));
      final before = rows.length;
      rows.removeWhere((id, _) => !members.contains(id));
      if (before != rows.length) {
        pending ??= Timer(const Duration(seconds: 1), flush);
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
    final prune = _trackHighlights(storage, token);
    return (channels, hiddenDmIds) {
      prune(channels, hiddenDmIds);
      final snapshot = ChannelListSnapshot(
        channels: [
          for (final channel in channels)
            if (channel.isMember) channel.toJson(),
        ],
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
