import 'dart:async';

import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../../../features/activity/activity_provider.dart';
import '../../../features/activity/inbox_item.dart';
import '../../../features/activity/inbox_local_state_provider.dart';
import '../../../features/activity/inbox_read_state.dart';
import '../../../features/channels/unread_badge/observed_unread_event.dart';
import '../../read_state/read_state_format.dart';
import '../../read_state/read_state_provider.dart';

bool hasInboxOverrides(Ref ref) =>
    ref.read(inboxLocalStateProvider).unreadBaselines.isNotEmpty;

// A saved override can predate the first Activity load. Wait for the full
// group before deciding whether a newer read ended it.
bool carryInboxReady(Ref ref) {
  if (!hasInboxOverrides(ref) && !ref.exists(activityProvider)) return true;
  final feed = ref.read(activityProvider);
  if (feed.isLoading) return false;
  if (feed.asData?.value.complete == true) return true;
  unawaited(ref.read(activityProvider.notifier).refresh());
  return false;
}

/// One pass over the listed Activity rows, then each channel's admitted
/// replies. Both sources can show the same thread.
class ThreadCarry {
  ThreadCarry(Ref ref, this.read) {
    if (!hasInboxOverrides(ref) && !ref.exists(activityProvider)) return;
    final local = ref.read(inboxLocalStateProvider);
    for (final item in ref.read(inboxItemsProvider)) {
      final channel = item.item.channelId;
      if (channel == null) continue;
      late final raw = inboxItemReadAt(
        item,
        markerOf: (key) => read.contexts[key],
      );
      late final legacyRoot = item.conversationId.startsWith('dm:')
          ? null
          : item.threadRootId;
      for (final id in groupedInboxItemIds(item)) {
        final baseline = local.unreadBaselines[id];
        if (baseline == null || raw > baseline) continue;
        final scope = local.unreadScopes[id];
        final root = scope == null
            ? legacyRoot
            : scope.startsWith(threadContextPrefix)
            ? scope.substring(threadContextPrefix.length)
            : null;
        if (root != null) {
          _add(channel, root);
        } else if (scope == null || scope == channel) {
          reopened.add(channel);
        }
      }
      for (final event in item.groupItems) {
        if (event.channelId != channel || !isThreadReply(event.tags)) continue;
        final root = threadReferenceOf(event.tags).rootId;
        if (root != null &&
            _stored(channel, root) &&
            !isInboxEventRead(event, markerOf: read.effectiveTimestamp)) {
          _add(channel, root);
        }
      }
    }
  }

  final ReadStateState read;
  final reopened = <String>{};
  final roots = <String, Set<String>>{};

  void _add(String channel, String root) => (roots[channel] ??= {}).add(root);

  bool _stored(String channel, String root) =>
      read.contexts.containsKey(channel) ||
      read.contexts.containsKey(threadContextKey(root)) ||
      read.contexts.containsKey(threadActivityContextKey(root));

  void observe(String channel, Map<String, ObservedUnreadEvent>? events) {
    if (events == null) return;
    for (final event in events.values) {
      final root = event.rootId;
      if (root == null || !_stored(channel, root)) continue;
      final at = observedUnreadEventReadAt(
        event,
        channel,
        read.effectiveTimestamp,
      );
      if (at == null || at < event.createdAt) _add(channel, root);
    }
  }
}
