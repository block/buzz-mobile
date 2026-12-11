import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../../shared/read_state/read_state_format.dart';
import '../../shared/read_state/read_state_provider.dart';
import 'channels_provider.dart';
import 'thread_replies_provider.dart';
import 'timeline_message.dart';
import 'unread_badge/observed_unread_event.dart';

typedef ThreadUnreadBoundary = ({String replyId, bool beforeNestedSummary});

/// Captures unread evidence on entry so reading replies cannot move the line.
(bool, ThreadUnreadBoundary?) useThreadUnreadDivider(
  WidgetRef ref,
  ({ThreadRepliesArgs scope, String headId}) thread,
  Map<String, List<TimelineMessage>>? confirmedChildren, {
  required Set<String> savedOnlyIds,
}) {
  final args = thread.scope;
  final readStateReady = ref.watch(
    readStateProvider.select((state) => state.isReady),
  );
  final unreadIds = useMemoized(() {
    if (!readStateReady) return null;
    final readState = ref.read(readStateProvider);
    final observed = ref
        .read(channelsProvider.notifier)
        .observedUnreadEventsByChannel[args.channelId];
    return {
      for (final event in observed?.values ?? const <ObservedUnreadEvent>[])
        if (event.rootId == args.rootId &&
            event.createdAt >
                (observedUnreadEventReadAt(
                      event,
                      args.channelId,
                      readState.effectiveTimestamp,
                    ) ??
                    0))
          event.id,
      for (final entry in readState.forcedUnreadContexts.entries)
        if (entry.value == args.channelId &&
            entry.key.startsWith(msgContextPrefix))
          entry.key.substring(msgContextPrefix.length),
    };
  }, [thread, readStateReady]);
  final repliesReady = confirmedChildren != null;
  // Freeze the boundary at the first confirmed tree for this entry.
  final boundary = useMemoized(() {
    if (confirmedChildren == null || unreadIds == null || unreadIds.isEmpty) {
      return null;
    }
    return _findBoundary(
      thread.headId,
      confirmedChildren,
      unreadIds,
      savedOnlyIds,
    );
  }, [thread, repliesReady, unreadIds]);
  return (readStateReady, boundary);
}

ThreadUnreadBoundary? _findBoundary(
  String headId,
  Map<String, List<TimelineMessage>> childrenByParent,
  Set<String> unreadIds,
  Set<String> savedOnlyIds,
) {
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
