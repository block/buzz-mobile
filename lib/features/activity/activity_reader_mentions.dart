// The notifier's own ref, used from its library-private extension.
// ignore_for_file: invalid_use_of_protected_member
part of 'activity_provider.dart';

/// Whether [filter] is the relay's mentions filter
/// ([_ActivityReaderMentions._mentionsFilter]).
bool _isMarked(NostrFilter filter) =>
    filter.tags['#t']?.contains('buzz:mentions') ?? false;

/// Where the relay advertises `live_mentions.reader_groups`, Activity reads
/// and follows the mentions of the reader with its filter in place of `#p`
/// alone, through the same history read and live subscription, so a mention
/// of a group the reader is in is handled as a `p` mention is.
extension _ActivityReaderMentions on ActivityNotifier {
  /// Where the relay advertises `live_mentions.reader_groups`, the filter for
  /// the mentions of [myPk] among [kinds] (those it takes), in place of `#p`
  /// alone: it also returns the events that `g`-tag a group the reader is in
  /// now. Null where it advertises none, or takes none of [kinds].
  NostrFilter? _mentionsFilter(
    String myPk, {
    required List<int> kinds,
    required int limit,
    required int since,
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

  /// [filters] read as [_queryWithWebSocketFallback] reads them, the first,
  /// the relay's mentions filter, in a request of its own; its events' ids go
  /// in [marked].
  Future<({List<NostrEvent> events, Set<int> failed})> _queryMentionsApart(
    RelaySessionNotifier session,
    List<NostrFilter> filters,
    int generation,
    Set<String> marked,
  ) async {
    final (mentions, rest) = await (
      _queryWithWebSocketFallback(session, [filters.first], generation),
      _queryWithWebSocketFallback(session, filters.sublist(1), generation),
    ).wait;
    marked.addAll(mentions.events.map((event) => event.id));
    return (
      events: [...mentions.events, ...rest.events],
      failed: {...mentions.failed, for (final index in rest.failed) index + 1},
    );
  }
}
