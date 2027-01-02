import 'package:flutter/foundation.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../../shared/read_state/message_read_state.dart';
import '../../shared/read_state/observed_unread_event.dart';
import '../../shared/read_state/read_state_format.dart';
import '../../shared/read_state/read_state_provider.dart';
import 'channels_provider.dart';
import 'thread_replies_provider.dart';
import 'timeline_message.dart';

typedef ThreadUnreadBoundary = ({String replyId, bool beforeNestedSummary});

@visibleForTesting
int debugThreadUnreadEvidenceChecks = 0;

@visibleForTesting
int debugThreadUnreadBoundaryScans = 0;

class _ThreadUnreadEntry {
  ThreadUnreadBoundary? boundary;
  Set<String>? unreadIds;
}

/// Captures unread evidence on entry so reading replies cannot move the line.
(bool, ThreadUnreadBoundary?) useThreadUnreadDivider(
  WidgetRef ref,
  ({ThreadRepliesArgs scope, String headId}) thread,
  Map<String, List<TimelineMessage>>? confirmedChildren, {
  required ThreadReplySources replySources,
  required Set<String> savedOnlyIds,
}) {
  final args = thread.scope;
  final readStateReady = ref.watch(
    readStateProvider.select((state) => state.isReady),
  );
  final entry = useMemoized(_ThreadUnreadEntry.new, [thread]);
  final readState = useMemoized(
    () => readStateReady ? ref.read(readStateProvider) : null,
    [thread, readStateReady],
  );
  final channels = ref.read(channelsProvider.notifier);
  final observedAtEntry = useMemoized(
    () => Map<String, ObservedUnreadEvent>.of(
      channels.observedUnreadEventsByChannel[args.channelId] ?? const {},
    ),
    [entry],
  );
  // A reply delivered live while the opening history is fetched can also
  // appear in that response. It did not belong to the entry boundary.
  final liveAtEntry = useMemoized(() => replySources.live, [entry]);
  final history = replySources.relay.value;
  final historyIds = useMemoized(() {
    if (history == null || confirmedChildren == null) return null;
    final liveArrivalIds = {for (final event in replySources.live) event.id}
      ..removeAll(liveAtEntry.map((event) => event.id));
    final relayIds = {for (final event in history) event.id}
      ..removeAll(liveArrivalIds);
    return _historyIdsInBranch(
      thread.headId,
      confirmedChildren,
      relayIds,
      savedOnlyIds,
    );
  }, [entry, history != null, confirmedChildren != null]);
  final entryUnreadIds = useMemoized(() {
    if (readState == null || historyIds == null) return const <String>{};
    return {
      for (final id in historyIds)
        if (readState.forcedUnreadContexts[msgContextKey(id)] == args.channelId)
          id
        else if (observedAtEntry[id] case final event?)
          if (_wasUnread(event, args, readState)) id,
    };
  }, [entry, historyIds, readState]);

  final changes = useMemoized(
    () => historyIds == null || historyIds.isEmpty
        ? null
        : ObservedUnreadChanges(historyIds),
    [channels, historyIds],
  );
  final watching =
      changes != null && readState != null && entry.boundary == null;
  useEffect(
    () => watching
        ? channels.watchThreadUnreadEvidence(args.channelId, changes)
        : null,
    [channels, args.channelId, changes, watching],
  );
  final unreadRevision = watching
      ? ref.watch(channelsProvider.select((_) => changes.revision))
      : null;
  final lateUnreadIds = useMemoized(() => <String>{}, [changes, readState]);
  final unreadIds = useMemoized(() {
    if (!watching) return entryUnreadIds;
    final changedIds = changes.takeChangedIds();
    if (changedIds.isEmpty) return entry.unreadIds ?? entryUnreadIds;
    final observed = channels.threadUnreadEvidence(args.channelId, changedIds);
    for (final id in changedIds) {
      assert(() {
        debugThreadUnreadEvidenceChecks++;
        return true;
      }());
      final event = observed[id];
      if (event != null && _wasUnread(event, args, readState)) {
        lateUnreadIds.add(id);
      } else {
        lateUnreadIds.remove(id);
      }
    }
    final unread = {...entryUnreadIds, ...lateUnreadIds};
    final previous = entry.unreadIds ?? entryUnreadIds;
    return entry.unreadIds = setEquals(previous, unread) ? previous : unread;
  }, [entry, changes, readState, entryUnreadIds, unreadRevision]);
  // Wait for the first confirmed match, then keep it through read updates.
  final boundary = useMemoized(() {
    if (entry.boundary case final matched?) return matched;
    if (confirmedChildren == null || unreadIds.isEmpty) {
      return null;
    }
    return entry.boundary = _findBoundary(
      thread.headId,
      confirmedChildren,
      unreadIds,
      savedOnlyIds,
    );
  }, [entry, confirmedChildren, unreadIds, savedOnlyIds]);
  return (readStateReady, boundary);
}

Set<String> _historyIdsInBranch(
  String headId,
  Map<String, List<TimelineMessage>> childrenByParent,
  Set<String> relayIds,
  Set<String> savedOnlyIds,
) {
  final visited = {headId};
  final pending = [...?childrenByParent[headId]];
  final ids = <String>{};
  while (pending.isNotEmpty) {
    final reply = pending.removeLast();
    if (savedOnlyIds.contains(reply.id) || !visited.add(reply.id)) continue;
    if (relayIds.contains(reply.id)) ids.add(reply.id);
    pending.addAll(childrenByParent[reply.id] ?? const []);
  }
  return ids;
}

bool _wasUnread(
  ObservedUnreadEvent event,
  ThreadRepliesArgs args,
  ReadStateState readState,
) =>
    (event.rootId == null || event.rootId == args.rootId) &&
    event.createdAt >
        (effectiveMessageReadAt(
              readState,
              channelId: args.channelId,
              messageId: event.id,
              threadRootId: args.rootId,
              channelCatchUp: event.channelCatchUp,
            ) ??
            0);

ThreadUnreadBoundary? _findBoundary(
  String headId,
  Map<String, List<TimelineMessage>> childrenByParent,
  Set<String> unreadIds,
  Set<String> savedOnlyIds,
) {
  assert(() {
    debugThreadUnreadBoundaryScans++;
    return true;
  }());
  final visited = <String>{headId};
  final pending = <TimelineMessage>[];
  for (final reply in childrenByParent[headId] ?? const <TimelineMessage>[]) {
    if (unreadIds.contains(reply.id)) {
      return (replyId: reply.id, beforeNestedSummary: false);
    }
    if (savedOnlyIds.contains(reply.id)) continue;
    visited.add(reply.id);
    pending.addAll(childrenByParent[reply.id] ?? const []);
    // A nested branch appears after its parent reply as a single summary.
    // Traverse its loaded descendants once, even if references form a cycle.
    while (pending.isNotEmpty) {
      final child = pending.removeLast();
      if (savedOnlyIds.contains(child.id) || !visited.add(child.id)) continue;
      if (unreadIds.contains(child.id)) {
        return (replyId: reply.id, beforeNestedSummary: true);
      }
      pending.addAll(childrenByParent[child.id] ?? const []);
    }
  }
  return null;
}
