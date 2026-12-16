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
    () =>
        channels.observedUnreadEventsByChannel[args.channelId]?.values
            .toList() ??
        const <ObservedUnreadEvent>[],
    [entry],
  );
  final entryUnreadIds = useMemoized(() {
    if (readState == null) return const <String>{};
    return {
      for (final event in observedAtEntry)
        if (_wasUnread(event, args, readState)) event.id,
      for (final entry in readState.forcedUnreadContexts.entries)
        if (entry.value == args.channelId &&
            entry.key.startsWith(msgContextPrefix))
          entry.key.substring(msgContextPrefix.length),
    };
  }, [entry, readState]);
  // The first relay history result can contain unread replies before the
  // directory records their evidence. A reply delivered live during that
  // scan can also appear in its result, so exclude those live arrivals.
  final liveAtEntry = useMemoized(() => replySources.live, [entry]);
  final history = replySources.relay.value;
  final historyIds = useMemoized(() {
    if (history == null) return null;
    final liveArrivalIds = {for (final event in replySources.live) event.id}
      ..removeAll(liveAtEntry.map((event) => event.id));
    return {
      for (final event in history)
        if (!liveArrivalIds.contains(event.id)) event.id,
    };
  }, [entry, history != null]);
  final unreadRevision =
      entry.boundary != null || readState == null || historyIds == null
      ? null
      : ref.watch(
          channelsProvider.select(
            (_) => channels.observedUnreadRevision(args.channelId),
          ),
        );
  final unreadIds = useMemoized(() {
    if (unreadRevision == null || readState == null || historyIds == null) {
      return entryUnreadIds;
    }
    final observed = channels.observedUnreadEventsByChannel[args.channelId];
    final unread = {...entryUnreadIds};
    for (final event in observed?.values ?? const <ObservedUnreadEvent>[]) {
      assert(() {
        debugThreadUnreadEvidenceChecks++;
        return true;
      }());
      if (historyIds.contains(event.id) && _wasUnread(event, args, readState)) {
        unread.add(event.id);
      }
    }
    // Revisions for other messages in this channel can leave this set intact.
    final previous = entry.unreadIds ?? entryUnreadIds;
    return entry.unreadIds = setEquals(previous, unread) ? previous : unread;
  }, [entry, entryUnreadIds, historyIds, unreadRevision, readState]);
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
