// Activity's per-source paging past quiet messages ([ActivityNotifier]).
part of 'activity_provider.dart';

/// What a published feed was built from, for paging past quiet messages.
class _FeedPages {
  _FeedPages({
    required this.events,
    required this.windows,
    required this.myPk,
    required this.dmChannelIds,
  });

  /// The feed's events, quiet ones left out when they were read.
  final List<NostrEvent> events;
  final List<_SourceWindow> windows;
  final String myPk;
  final Set<String> dmChannelIds;

  /// Whether a source would read a page now.
  bool wantsPage(bool Function(NostrEvent event) quiet) =>
      windows.any((window) => window.wantsPage(quiet));
}

/// One source's relay window: the events read from its pages so far, quiet
/// ones included, in relay order. The last is the cursor its next page
/// starts from, so a source pages on without reading its window again.
class _SourceWindow {
  _SourceWindow(this.filter, Iterable<NostrEvent> batch) {
    final page = _window(batch);
    page.forEach(_consume);
    _exhausted = page.length < filter.limit;
  }

  static const _maxPages = 3;

  final NostrFilter filter;
  final _read = <NostrEvent>[];
  final _seen = <String>{};
  bool _exhausted = false;

  /// How many of [_read] were not quiet after the last pass, or null before
  /// the first.
  int? _shown;

  void _consume(NostrEvent event) {
    _read.add(event);
    _seen.add(event.id);
  }

  /// This source's matches in [events] not read yet, in relay order, up to
  /// its limit. The first batch holds every source's matches, so each
  /// source's window is rebuilt from it; matches past the limit came from
  /// overlapping sources and may still belong on a later page.
  List<NostrEvent> _window(Iterable<NostrEvent> events) {
    final ids = <String>{};
    return ActivityNotifier._relayOrder([
      for (final event in events)
        if (ActivityNotifier._matchesFilter(filter, event) &&
            !_seen.contains(event.id) &&
            ids.add(event.id))
          event,
    ]).take(filter.limit).toList();
  }

  /// Whether [event] belongs to this source but lies past the window read
  /// so far, where more pages may follow: relay order is newest first, ties
  /// by ascending id.
  bool unreached(NostrEvent event) {
    if (_exhausted || _read.isEmpty) return false;
    if (!ActivityNotifier._matchesFilter(filter, event)) return false;
    final cursor = _read.last;
    return event.createdAt < cursor.createdAt ||
        (event.createdAt == cursor.createdAt &&
            event.id.compareTo(cursor.id) > 0);
  }

  /// Whether [pageOn] would read a page now.
  bool wantsPage(bool Function(NostrEvent event) quiet) {
    if (_exhausted) return false;
    final shown = _read.where((event) => !quiet(event)).length;
    if (shown >= filter.limit) return false;
    return switch (_shown) {
      null => true,
      final before => shown < before,
    };
  }

  /// Pages on from the cursor while this source shows fewer than its limit
  /// and more pages may follow, a few pages at most, but only before the
  /// first pass or when it shows fewer items than after the last one: a
  /// source that lost nothing isn't read. Returns the events found that are
  /// not quiet, up to the limit, and whether every page read succeeded.
  Future<({List<NostrEvent> found, bool complete})> pageOn(
    bool Function(NostrEvent event) quiet,
    Future<({List<NostrEvent> events, bool complete})> Function(
      NostrFilter filter,
    )
    query,
  ) async {
    var shown = _read.where((event) => !quiet(event)).length;
    final found = <NostrEvent>[];
    var complete = true;
    final lost = switch (_shown) {
      null => true,
      final before => shown < before,
    };
    var pages = 0;
    while (lost && !_exhausted && shown < filter.limit && pages < _maxPages) {
      pages++;
      // The relay's composite cursor, so events sharing the boundary second
      // are not skipped.
      final last = _read.last;
      final next = await query(
        NostrFilter(
          kinds: filter.kinds,
          tags: filter.tags,
          limit: filter.limit,
          until: last.createdAt,
          extensions: {'before_id': last.id},
        ),
      );
      if (!next.complete) {
        complete = false;
        break;
      }
      final page = _window(next.events);
      var consumed = 0;
      for (final event in page) {
        if (shown >= filter.limit) break;
        _consume(event);
        consumed++;
        if (!quiet(event)) {
          found.add(event);
          shown++;
        }
      }
      if (consumed == page.length && page.length < filter.limit) {
        _exhausted = true;
      }
    }
    _shown = shown;
    return (found: found, complete: complete);
  }
}
