part of 'saved_message_store.dart';

/// What a reconnect catch-up read for one channel.
///
/// [events] are the channel messages the relay stores with a `created_at` of
/// [coveredFrom] or later, all of them: the caller omits a channel whose read
/// was cut off by its limit, failed, or does not follow an earlier read. The
/// caller has also left out messages that deletions removed.
typedef SavedCatchUpWindow = ({int coveredFrom, List<NostrEvent> events});

/// Extends saved channel pages from what a reconnect catch-up already read.
extension SavedMessageCatchUp on SavedMessageStore {
  /// Merges each channel's [windows] entry into its saved page.
  ///
  /// Only a page that already exists is written, and only when the window
  /// connects to it: the window starts no later than the second after the
  /// page's newest message. Otherwise the page stays as it is. A merge keeps
  /// the page's other events, adds the window's top-level messages and keeps
  /// the newest events within [SavedMessageStore.maxPageEvents]. It never
  /// writes while a purge is pending, and a channel or identity retired after
  /// this call is left alone, as in [save].
  Future<void> mergeCatchUp(
    SavedMessageScope scope,
    Map<String, SavedCatchUpWindow> windows,
  ) async {
    if (windows.isEmpty) return;
    final key = _scopeKey(scope);
    // Taken before any await, so a removal queued from now on retires them.
    final tickets = {
      for (final channelId in windows.keys)
        channelId: capture(scope, (channelId: channelId, rootId: '')),
    };
    Map<String, SavedCatchUpWindow> current() => {
      for (final entry in windows.entries)
        if (isCurrent(tickets[entry.key]!)) entry.key: entry.value,
    };

    // The newest message of each saved page is read first, so that no window
    // of a channel without a connecting page is copied to the worker.
    final newest = await _enqueueWithoutPurge((directory) async {
      final channels = current();
      if (channels.isEmpty) return null;
      final result = await _runCatchUpOnWorker(
        _CatchUpRequest(path: _path(directory, key), windows: channels),
      );
      if (result.reset) _reportReset();
      return result.newest;
    });
    if (newest == null || newest.isEmpty) return;
    final connecting = {
      for (final entry in windows.entries)
        if (newest[entry.key] case final at?
            when entry.value.coveredFrom <= at + 1)
          entry.key: entry.value,
    };
    if (connecting.isEmpty) return;

    await _enqueueWithoutPurge((directory) async {
      final channels = {
        for (final entry in connecting.entries)
          if (isCurrent(tickets[entry.key]!)) entry.key: entry.value,
      };
      if (channels.isEmpty) return null;
      final result = await _runCatchUpOnWorker(
        _CatchUpRequest(
          path: _path(directory, key),
          windows: channels,
          merge: true,
          payloadBudget: payloadBudget,
          databasePageLimit: databasePageLimit,
        ),
      );
      if (result.reset) _reportReset();
      return result.newest;
    });
  }

  /// Runs [operation] on the serial queue unless a purge is pending, which
  /// must finish, by a later save, before anything is read or written.
  Future<T?> _enqueueWithoutPurge<T>(
    Future<T?> Function(String directory) operation,
  ) => _enqueue<T?>((directory) async {
    final marker = (await _purgeMarker(directory))!;
    final needsReset = await _withPurgeMarker(
      () async => _needsReset ??= await _purgePending(marker),
    );
    return needsReset ? null : await operation(directory);
  });
}

final class _CatchUpRequest {
  const _CatchUpRequest({
    required this.path,
    required this.windows,
    this.merge = false,
    this.payloadBudget = 0,
    this.databasePageLimit = 0,
  });

  final String path;
  final Map<String, SavedCatchUpWindow> windows;

  /// Whether to write the windows, rather than read each page's newest row.
  final bool merge;
  final int payloadBudget;
  final int databasePageLimit;
}

final class _CatchUpResult {
  const _CatchUpResult({this.newest = const {}, this.reset = false});

  /// The `created_at` of the newest top-level message of each saved page.
  final Map<String, int> newest;
  final bool reset;
}

final class _SavedPage {
  const _SavedPage({
    required this.wires,
    required this.events,
    required this.openedAt,
  });

  final Map<String, String> wires;
  final List<NostrEvent> events;
  final int openedAt;
}

// Not a closure in the store, which would carry the store to the worker.
Future<_CatchUpResult> _runCatchUpOnWorker(_CatchUpRequest request) =>
    Isolate.run(() => _runCatchUp(request));

_CatchUpResult _runCatchUp(_CatchUpRequest request) {
  Database? db;
  try {
    if (!File(request.path).existsSync()) return const _CatchUpResult();
    // Recover any hot rollback journal before reading.
    db = sqlite3.open(request.path, mode: OpenMode.readWrite);
    _checkSchema(db);
    if (!request.merge) {
      return _CatchUpResult(newest: _newestRows(db, request.windows.keys));
    }
    final author =
        db.select('SELECT pubkey FROM relay_author').firstOrNull?['pubkey']
            as String?;
    final pages = {
      for (final channelId in request.windows.keys)
        channelId: ?_loadPage(db, channelId),
    };
    db.close();
    db = null;

    // Signature verification runs with no SQLite connection open.
    final merges = <String, (_DiskRequest, Map<String, String>, int, int)>{};
    for (final MapEntry(key: channelId, value: page) in pages.entries) {
      final merge = _mergePage(
        request,
        channelId,
        page,
        request.windows[channelId]!.events,
        author,
      );
      if (merge != null) merges[channelId] = merge;
    }
    if (merges.isEmpty) return const _CatchUpResult();
    db = _openWritable(request.path, request.databasePageLimit);
    for (final (diskRequest, wires, byteSize, openedAt) in merges.values) {
      _saveWithEviction(db, diskRequest, wires, byteSize, openedAt: openedAt);
    }
    return const _CatchUpResult();
  } on SqliteException catch (error) {
    if (!_isInvalidDatabase(error)) rethrow;
    db?.close();
    db = null;
    _deleteDatabase(request.path);
    return const _CatchUpResult(reset: true);
  } on FormatException {
    db?.close();
    db = null;
    _deleteDatabase(request.path);
    return const _CatchUpResult(reset: true);
  } finally {
    db?.close();
  }
}

Map<String, int> _newestRows(Database db, Iterable<String> channelIds) => {
  for (final row in db.select(
    r'''
    SELECT page_events.channel_id AS channel_id,
           MAX(json_extract(events.wire, '$.created_at')) AS newest
    FROM page_events JOIN events ON events.id = page_events.event_id
    WHERE page_events.root_id = ''
      AND page_events.channel_id IN (SELECT value FROM json_each(?))
      AND json_extract(events.wire, '$.kind') IN (SELECT value FROM json_each(?))
    GROUP BY page_events.channel_id
  ''',
    [
      jsonEncode(channelIds.toList()),
      jsonEncode(EventKind.channelTimelineContentKinds),
    ],
  ))
    row['channel_id'] as String: row['newest'] as int,
};

_SavedPage? _loadPage(Database db, String channelId) {
  final meta = db.select(
    "SELECT opened_at FROM pages WHERE channel_id = ? AND root_id = ''",
    [channelId],
  );
  if (meta.isEmpty) return null;
  final wires = <String, String>{};
  final events = <NostrEvent>[];
  try {
    for (final row in db.select(
      '''
      SELECT events.id AS id, wire
      FROM page_events JOIN events ON events.id = page_events.event_id
      WHERE channel_id = ? AND root_id = '' ORDER BY position
    ''',
      [channelId],
    )) {
      final wire = row['wire'] as String;
      wires[row['id'] as String] = wire;
      events.add(NostrEvent.fromJson(jsonDecode(wire) as Map<String, dynamic>));
    }
  } on TypeError {
    throw const FormatException('cached event shape');
  }
  return _SavedPage(
    wires: wires,
    events: events,
    openedAt: meta.single['opened_at'] as int,
  );
}

/// The write that merges [window] into [page], or null to leave the page as
/// it is: nothing in the window is new, or the result cannot be saved.
///
/// The merged events go through the same candidate and verification rules as
/// a page saved from the timeline, so edits, deletions and summaries are
/// kept only with their target and only when verified, and a page whose
/// payload is over its limit is not written at all.
(_DiskRequest, Map<String, String>, int, int)? _mergePage(
  _CatchUpRequest request,
  String channelId,
  _SavedPage page,
  List<NostrEvent> window,
  String? relayAuthor,
) {
  final address = (channelId: channelId, rootId: '');
  final added = [
    for (final event in _cacheCandidates(window, address))
      if (!page.wires.containsKey(event.id) && _surfacesAtTopLevel(event))
        event,
  ];
  if (added.isEmpty) return null;
  final merged = _newestPageEvents([...page.events, ...added]);
  final diskRequest = _DiskRequest(
    path: request.path,
    action: _DiskAction.save,
    page: address,
    databasePageLimit: request.databasePageLimit,
    events: merged,
    relayAuthor: relayAuthor,
    payloadBudget: request.payloadBudget,
  );
  final verified = _verifiedWires(
    diskRequest,
    _cacheCandidates(merged, address),
    page.wires,
    const {},
  );
  if (verified == null) return null;
  final (wires, byteSize) = verified;
  // An empty result is the oversize rule omitting the page as a whole. Keep
  // the page already saved rather than delete it.
  if (wires.isEmpty ||
      wires.length > SavedMessageStore.maxPageEvents ||
      byteSize > request.payloadBudget ||
      (wires.length == page.wires.length &&
          wires.keys.every(page.wires.containsKey))) {
    return null;
  }
  return (diskRequest, wires, byteSize, page.openedAt);
}

/// Whether the channel timeline shows [event] itself: the relay's top-level
/// window omits a thread reply unless it is also sent to the channel.
bool _surfacesAtTopLevel(NostrEvent event) =>
    !EventKind.channelTimelineContentKinds.contains(event.kind) ||
    event.threadReference.parentId == null ||
    isBroadcastReply(event.tags);

/// [events] without their oldest messages, and the summaries and aux events
/// that only referred to those, until at most
/// [SavedMessageStore.maxPageEvents] remain.
List<NostrEvent> _newestPageEvents(List<NostrEvent> events) {
  if (events.length <= SavedMessageStore.maxPageEvents) return events;
  bool isRow(NostrEvent event) =>
      EventKind.channelTimelineContentKinds.contains(event.kind);
  final rows = events.where(isRow).toList()
    ..sort(compareChannelTimelineEventsChronologically);
  final rowIds = {for (final row in rows) row.id};
  final attached = <String, int>{};
  for (final event in events) {
    if (isRow(event)) continue;
    for (final tag in event.tags) {
      if (tag.length > 1 && tag[0] == 'e' && rowIds.contains(tag[1])) {
        attached.update(tag[1], (count) => count + 1, ifAbsent: () => 1);
        break;
      }
    }
  }
  var remaining = events.length;
  final dropped = <String>{};
  for (final row in rows) {
    if (remaining <= SavedMessageStore.maxPageEvents) break;
    dropped.add(row.id);
    remaining -= 1 + (attached[row.id] ?? 0);
  }
  return [
    for (final event in events)
      if (!dropped.contains(event.id)) event,
  ];
}
