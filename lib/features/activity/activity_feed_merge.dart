part of 'activity_provider.dart';

/// How a feed read that left sources out keeps what was shown of them.
extension _ActivityFeedMerge on ActivityNotifier {
  /// [next], with [shown]'s rows for each source that failed to load in
  /// [next]. Each source owns its own window: one that loaded replaces its
  /// rows, even when it is empty now; one that failed keeps the rows [next]
  /// loaded for it, then [shown]'s rows of its own past what its query read
  /// (older than its last page that loaded, or all of them when even its
  /// first page failed), and no more rows than the larger of its two reads
  /// showed, so failing again and again never grows it. No source is trimmed
  /// by another's rows: the mention category's two sources, the `#p` read
  /// and the relay's mentions filter, are kept apart (see [_mentionSources])
  /// and their rows joined. The result reports the read incomplete.
  HomeFeedResponse _keepFailed(HomeFeedResponse shown, HomeFeedResponse next) {
    final failed = _failedCategories[next];
    if (next.complete || failed == null) return next;
    final loadedIds = {for (final item in next.all) item.id};
    List<FeedItem> rows(
      HomeFeedResponse feed,
      String category, [
      Set<String>? only,
    ]) => [
      for (final item in feed.all)
        if (item.category == category && (only?.contains(item.id) ?? true))
          item,
    ]..sort(ActivityNotifier._feedOrder);
    List<FeedItem> keep(
      String source,
      List<FeedItem> loaded,
      List<FeedItem> before,
    ) {
      if (!failed.containsKey(source)) return loaded;
      final read = failed[source];
      return [
        ...loaded,
        for (final item in before)
          if (!loadedIds.contains(item.id) &&
              (read == null || read.precedes(item)))
            item,
      ].take(max(before.length, loaded.length)).toList();
    }

    List<FeedItem> of(String category) =>
        keep(category, rows(next, category), rows(shown, category))
          ..sort(ActivityNotifier._feedOrder);
    final nextSources = _mentionSources[next];
    final shownSources = _mentionSources[shown];
    final direct = keep(
      'mention',
      rows(next, 'mention', nextSources?.direct),
      rows(shown, 'mention', shownSources?.direct),
    );
    final reader = keep(
      _readerSource,
      rows(next, 'mention', nextSources?.reader ?? const {}),
      rows(shown, 'mention', shownSources?.reader ?? const {}),
    );
    final kept = HomeFeedResponse(
      mentions: {
        for (final item in [...direct, ...reader]) item.id: item,
      }.values.toList()..sort(ActivityNotifier._feedOrder),
      needsAction: of('needs_action'),
      activity: of('activity'),
      agentActivity: of('agent_activity'),
      complete: false,
    );
    _failedCategories[kept] = failed;
    _mentionSources[kept] = (
      direct: {for (final item in direct) item.id},
      reader: {for (final item in reader) item.id},
    );
    return kept;
  }
}
