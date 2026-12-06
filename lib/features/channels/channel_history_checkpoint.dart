part of 'channels_provider.dart';

/// A cursor is usable only alongside the events from the window it covers.
/// Replay the old prefix through the normal unread/deletion/follow logic;
/// events inside the overlap come from the new authoritative query.
class _ChannelHistoryCheckpoint {
  _ChannelHistoryCheckpoint(
    this.storage,
    this.token,
    this.requestedAt,
    this.channels,
  );
  final ChannelListSnapshotStorage storage;
  final ChannelListSnapshotToken token;
  final int requestedAt;
  final Map<String, Channel> channels;
  final _prefix = <String, List<NostrEvent>>{};
  final _starts = <String, int>{};

  List<NostrFilter> resume(List<NostrFilter> filters) {
    bool messages(NostrFilter f) =>
        EventKind.channelMessageEventKinds.contains(f.kinds.first);
    for (final filter in filters.where(messages)) {
      _starts[filter.tags['#h']!.single] = filter.since!;
    }
    try {
      final raw = storage.readHomeRecord(token, HomeCacheRecord.history);
      if (raw == null || raw.length > maxChannelListSnapshotBytes) {
        return filters;
      }
      final saved = jsonDecode(raw) as Map<String, dynamic>;
      final at = saved['at'] as int;
      if (at > requestedAt) return filters;
      final since = at - relayCrossDeviceSkewSeconds;
      final records = saved['channels'] as Map<String, dynamic>;
      final queries = <NostrFilter>[];
      for (final filter in filters) {
        final id = filter.tags['#h']!.single;
        final row = records[id];
        final start = filter.since!;
        // Deletions can omit their channel tag. Let the relay apply its
        // target-based authorization and return the complete deletion window.
        if (!messages(filter) ||
            channels[id]!.isEphemeral ||
            row == null ||
            start < (row['from'] as int) ||
            start >= since) {
          queries.add(filter);
          continue;
        }
        final prefix = _prefix[id] = [];
        for (final json in row['events'] as List) {
          final time = json['created_at'] as int;
          if (time >= start && time < since) {
            final event = NostrEvent.fromJson(json);
            if (event.channelId != id || !filter.kinds.contains(event.kind)) {
              throw const FormatException('unexpected cached event');
            }
            prefix.add(event);
          }
        }
        queries.add(filter.copyWithSince(since));
      }
      return queries;
    } catch (_) {
      _prefix.clear();
      return filters;
    }
  }

  List<NostrEvent> mergeAndSave(List<NostrEvent> fetched, Set<String> failed) {
    final byChannel = <String, List<NostrEvent>>{};
    final deleted = <String?, Set<String>>{};
    for (final e in fetched) {
      if (e.kind == EventKind.deletion ||
          e.kind == EventKind.nip29DeleteEvent) {
        (deleted[e.channelId] ??= {}).addAll(_deletionTargets(e));
      } else if (e.channelId case final id?) {
        (byChannel[id] ??= []).add(e);
      }
    }
    final retained = <NostrEvent>[];
    final records = <String, dynamic>{};
    var bytes = 0;
    // Prefer small and empty windows. Never store a cursor without its data.
    int count(String id) =>
        (byChannel[id]?.length ?? 0) + (_prefix[id]?.length ?? 0);
    final ids = channels.keys.toList()
      ..sort((a, b) => count(a).compareTo(count(b)));
    for (final id in ids) {
      if (failed.contains(id) || channels[id]!.isEphemeral) continue;
      final recent = byChannel[id] ?? const [];
      if (recent.length >= _unreadCatchUpLimit) continue;
      final older = _prefix[id] ?? const [];
      retained.addAll(older);
      if (bytes >= maxChannelListSnapshotBytes) continue;
      final events = [
        for (final e in [...older, ...recent])
          if (deleted[id]?.contains(e.id) != true &&
              deleted[null]?.contains(e.id) != true)
            e,
      ];
      if (events.length >= _unreadCatchUpLimit ||
          events.any((e) => e.getTagValue('expiration') != null)) {
        continue;
      }
      final row = {
        'from': _starts[id],
        'events': [for (final event in events) event.toJson()],
      };
      final size = utf8.encode(jsonEncode({id: row})).length;
      if (bytes + size + 128 >= maxChannelListSnapshotBytes) continue;
      records[id] = row;
      bytes += size;
    }
    storage
        .writeHomeRecord(
          token,
          HomeCacheRecord.history,
          jsonEncode({'at': requestedAt, 'channels': records}),
        )
        .ignore();
    return [...retained, ...fetched];
  }
}
