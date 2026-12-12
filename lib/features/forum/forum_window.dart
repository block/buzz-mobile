import '../../shared/relay/relay.dart';
import '../../shared/relay/channel_window.dart';
import 'forum_auxiliary.dart';

/// Maximum retained history, including rows merged by periodic head refreshes.
const forumPageLimit = 200;
const _maxRows = forumPageLimit * 50;
const _maxAux = forumPageLimit * 2000;

/// Forum-only completeness and effect scopes for a fetched page.
class ForumWindowPage extends ChannelWindowPage {
  /// Rows whose page had unconfirmed history or auxiliary authority/closure.
  final Set<String> incompletePostIds;

  /// Deletion effects checked against these targets without relay authority.
  /// Missing entries represent relay-authorized served-window events.
  final Map<String, Set<String>> auxiliaryTargets;

  /// Unconfirmed root/page effects without a retained row to mark.
  final bool hasUnconfirmedRootEffects;

  /// Where the newest-page read that connects to this history stopped. A
  /// refresh that reaches this cursor or goes farther back connects to the
  /// loaded history, even if either read returned no posts.
  final ChannelPageCursor? headPageEndCursor;

  /// This page's edits were admitted only when signed by their target's
  /// signer, so for the rows it read they are the complete admitted set.
  /// Merging it drops edits of those rows kept from earlier reads.
  final bool replacesEdits;

  const ForumWindowPage({
    required super.startCursor,
    required super.rows,
    required super.aux,
    required super.nextCursor,
    required super.hasMore,
    this.incompletePostIds = const {},
    this.auxiliaryTargets = const {},
    this.hasUnconfirmedRootEffects = false,
    this.headPageEndCursor,
    this.replacesEdits = false,
  });
}

/// Merges a head refresh or continuation by event ID without refetching history.
///
/// A head refresh removes absent rows only inside the range it actually read.
/// If a burst opens a gap above the retained history, its cursor exposes that
/// gap for manual continuation while the older loaded rows remain visible.
ChannelWindowStore mergeForumWindow(
  ChannelWindowStore current,
  ChannelWindowPage page, {
  bool refresh = false,
}) {
  // Validate ordering and cursor intervals with the shared channel machinery.
  if (page.startCursor == null) {
    replaceNewestChannelWindow(const ChannelWindowStore.empty(), page);
  } else {
    appendOlderChannelWindow(
      ChannelWindowStore(
        pages: [
          ChannelWindowPage(
            startCursor: null,
            rows: const [],
            aux: const [],
            nextCursor: page.startCursor,
            hasMore: true,
          ),
        ],
        liveOverlay: const [],
        liveAux: const [],
        liveThreadSummaries: const {},
      ),
      page,
    );
  }
  if (page.nextCursor case final next?) {
    if (page.startCursor case final start?) {
      if (!isChannelCursorOlder(next, start)) {
        throw const FormatException('Forum window cursor did not advance');
      }
    }
  }

  final previous = {
    for (final p in current.pages)
      for (final row in p.rows) row.event.id: row,
  };
  final incoming = {for (final row in page.rows) row.event.id: row};
  final oldNewest = previous.values.isEmpty
      ? null
      : (previous.values.toList()..sort((a, b) => _order(a.event, b.event)))
            .first
            .event;
  final next = page.nextCursor;
  final headPageEndCursor = current.pages
      .whereType<ForumWindowPage>()
      .firstOrNull
      ?.headPageEndCursor;
  // Visible posts may give no evidence of overlap. If the refresh reaches the
  // previous newest-page cursor or goes farther back, the fetched ranges
  // still touch. Keep the current cursor for loading older history.
  final connected =
      next == null ||
      (oldNewest != null && !isOlderThanChannelCursor(oldNewest, next)) ||
      (headPageEndCursor != null &&
          !isChannelCursorOlder(headPageEndCursor, next));
  if (refresh) {
    previous.removeWhere(
      (id, row) =>
          !incoming.containsKey(id) &&
          (next == null || !isOlderThanChannelCursor(row.event, next)),
    );
  }
  final rows = {...previous, ...incoming}.values.toList()
    ..sort((a, b) => _order(a.event, b.event));
  final rowIds = rows.map((row) => row.event.id).toSet();
  // A same-signer page decides the edits of the rows it read: an edit kept
  // from a served window must not outlive a reread that left it out. Edits
  // of rows this page did not read stay, as do deletions and reactions.
  final replacesEdits = page is ForumWindowPage && page.replacesEdits;
  final aux = {
    for (final p in current.pages)
      for (final event in p.aux)
        if (!(replacesEdits &&
            event.kind == EventKind.streamMessageEdit &&
            incoming.containsKey(forumEditTarget(event))))
          event.id: event,
    for (final event in page.aux) event.id: event,
  }.values.toList();
  final incompletePostIds = {
    for (final previous in current.pages)
      if (previous is ForumWindowPage) ...previous.incompletePostIds,
  }..removeAll(incoming.keys);
  incompletePostIds.retainAll(rowIds);
  if (page is ForumWindowPage) {
    incompletePostIds.addAll(page.incompletePostIds);
  }
  final hasUnconfirmedRootEffects =
      page is ForumWindowPage && page.hasUnconfirmedRootEffects;
  final auxiliaryTargets = <String, Set<String>>{};
  for (final source in [...current.pages, page]) {
    if (source is! ForumWindowPage) continue;
    for (final entry in source.auxiliaryTargets.entries) {
      // One deletion may have targets authorized on different loaded pages.
      auxiliaryTargets.putIfAbsent(entry.key, () => {}).addAll(entry.value);
    }
  }
  if (rows.length > _maxRows || aux.length > _maxAux) {
    throw StateError('Forum history limit reached; more history remains');
  }
  final cursor = refresh && connected && current.pages.isNotEmpty
      ? channelWindowNextCursor(current)
      : next;
  return ChannelWindowStore(
    pages: [
      ForumWindowPage(
        startCursor: null,
        rows: rows,
        aux: aux,
        nextCursor: next == null && refresh ? null : cursor,
        hasMore: (next == null && refresh ? null : cursor) != null,
        incompletePostIds: incompletePostIds,
        auxiliaryTargets: auxiliaryTargets,
        // A continuation or a connected refresh keeps the higher stopping
        // point; a first read or a gap starts from this page's.
        headPageEndCursor: next == null && refresh
            ? null
            : page.startCursor != null || (refresh && connected)
            ? headPageEndCursor ?? next
            : next,
        hasUnconfirmedRootEffects:
            hasUnconfirmedRootEffects ||
            (!refresh &&
                current.pages.whereType<ForumWindowPage>().any(
                  (p) => p.hasUnconfirmedRootEffects,
                )),
      ),
    ],
    liveOverlay: const [],
    liveAux: const [],
    liveThreadSummaries: const {},
  );
}

int _order(NostrEvent a, NostrEvent b) {
  final time = b.createdAt.compareTo(a.createdAt);
  return time == 0 ? a.id.compareTo(b.id) : time;
}
