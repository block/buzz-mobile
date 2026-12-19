// The notifier's own ref, used from its library-private extension.
// ignore_for_file: invalid_use_of_protected_member
part of 'activity_provider.dart';

/// Whether [filter] is the relay's mentions filter
/// ([_ActivityReaderMentions._mentionsFilter]).
bool _isMarked(NostrFilter filter) =>
    filter.tags['#t']?.contains('buzz:mentions') ?? false;

/// Where the relay advertises `live_mentions.reader_groups`, Activity also
/// reads and follows the mentions of the reader with its filter, beside its
/// own `#p` read and subscription, which stay as they are: the filter also
/// returns events that `g`-tag a group the reader is in now, and a mention of
/// a group then takes the path a `p` mention takes. Without the descriptor
/// nothing here runs.
extension _ActivityReaderMentions on ActivityNotifier {
  /// The relay's filter for the mentions of [myPk] among [kinds] (those it
  /// takes), or null where it advertises none, or takes none of [kinds].
  NostrFilter? _mentionsFilter(
    String myPk, {
    required List<int> kinds,
    required int limit,
    int? since,
  }) {
    final reader = ref.read(readerGroupMentionsProvider);
    final filter = reader?.filter(
      myPk,
      kinds: kinds,
      since: since,
      limit: min(limit, reader.maxHistoryLimit),
    );
    return filter == null || filter.kinds.isEmpty ? null : filter;
  }

  /// Follows the relay's filter live, alone in its REQ as NIP-LM requires,
  /// with the `#p` subscription's handler: a mention reads Activity again
  /// through the same debounced refresh, so one that both deliver costs one
  /// read.
  Future<void> _subscribeReaderMentions(
    RelaySessionNotifier session,
    int generation,
    String myPk,
    int since,
  ) async {
    final filter = _mentionsFilter(
      myPk,
      kinds: ActivityNotifier._addressedKinds,
      limit: 100,
      since: since,
    );
    if (filter == null || generation != _subscriptionGeneration) return;
    try {
      final unsubscribe = await session.subscribe(
        filter,
        (event) => _handleAddressedLiveEvent(event, generation),
      );
      if (generation != _subscriptionGeneration) {
        unsubscribe();
        return;
      }
      _unsubscribeReaderMentions = unsubscribe;
    } catch (error) {
      if (generation == _subscriptionGeneration) {
        debugPrint('[ActivityNotifier] mentions subscription failed: $error');
      }
    }
  }

  /// Reads the relay's filter as history, in a request of its own (alone in
  /// a WebSocket fallback), over thirty days (the relay resolves groups over
  /// the window it is given), paged past quiet posts by the feed's refill.
  /// Its events go in [marked]: each mentions the reader, whatever its tags
  /// say. [cursor] says how far a read whose first page loaded got before a
  /// later page failed; null when the first page failed.
  Future<({List<NostrEvent> events, bool failed, _Cursor? cursor})>
  _readReaderMentions(
    RelaySessionNotifier session,
    String myPk,
    int generation,
    Set<String> marked,
  ) async {
    final filter = _mentionsFilter(
      myPk,
      kinds: const [9, 40002, 1, 45001, 45003],
      limit: 50,
      since:
          clock
              .now()
              .subtract(const Duration(days: 30))
              .millisecondsSinceEpoch ~/
          1000,
    );
    if (filter == null) {
      return (events: const <NostrEvent>[], failed: false, cursor: null);
    }
    final read = await _queryWithWebSocketFallback(session, [
      filter,
    ], generation);
    marked.addAll(read.events.map((event) => event.id));
    final refill = await _refillPastQuiet(
      session,
      [filter],
      read,
      generation,
      marked: marked,
    );
    return (
      events: [...read.events, ...refill.events],
      failed: read.failed.isNotEmpty || refill.failed.isNotEmpty,
      cursor: read.failed.isEmpty ? refill.failed.values.firstOrNull : null,
    );
  }

  /// Notes that the relay's mentions read failed, having got as far as
  /// [cursor]: the mention category, which it shares with the `#p` read,
  /// keeps what either would. None past a first page that failed, otherwise
  /// the cursor that reached less far.
  void _noteMentionsFailed(Map<String, _Cursor?> failed, _Cursor? cursor) {
    if (!failed.containsKey('mention')) {
      failed['mention'] = cursor;
      return;
    }
    final kept = failed['mention'];
    if (kept == null || cursor == null) {
      failed['mention'] = null;
    } else if (cursor.createdAt > kept.createdAt ||
        (cursor.createdAt == kept.createdAt &&
            cursor.id.compareTo(kept.id) < 0)) {
      failed['mention'] = cursor;
    }
  }
}
