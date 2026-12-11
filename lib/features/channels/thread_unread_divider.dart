import 'package:clock/clock.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../../shared/read_state/read_state_format.dart';
import '../../shared/read_state/read_state_provider.dart';
import 'channels_provider.dart';
import 'thread_replies_provider.dart';
import 'timeline_message.dart';
import 'unread_badge/observed_unread_event.dart';

typedef ThreadUnreadBoundary = ({String replyId, bool beforeNestedSummary});

class _ThreadUnreadEntry {
  final openedAt = clock.now().millisecondsSinceEpoch ~/ 1000;
  ThreadUnreadBoundary? boundary;
}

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
  final entry = useMemoized(_ThreadUnreadEntry.new, [thread]);
  final readState = useMemoized(
    () => readStateReady ? ref.read(readStateProvider) : null,
    [thread, readStateReady],
  );
  final channels = ref.read(channelsProvider.notifier);
  final unreadRevision = entry.boundary != null || readState == null
      ? null
      : ref.watch(
          channelsProvider.select(
            (_) => channels.observedUnreadRevision(args.channelId),
          ),
        );
  final unreadIds = useMemoized(() {
    if (unreadRevision == null || readState == null) return const <String>{};
    final observed = channels.observedUnreadEventsByChannel[args.channelId];
    return {
      for (final event in observed?.values ?? const <ObservedUnreadEvent>[])
        if ((event.rootId == null || event.rootId == args.rootId) &&
            // Late history can fill in entry evidence, while new live replies
            // remain outside the entry snapshot.
            event.createdAt <= entry.openedAt &&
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
  }, [entry, readState, unreadRevision]);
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
