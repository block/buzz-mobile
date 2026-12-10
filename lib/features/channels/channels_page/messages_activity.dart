import 'package:flutter/foundation.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../../../shared/read_state/read_state_format.dart';
import '../../../shared/read_state/read_state_provider.dart';
import '../../../shared/relay/nostr_models.dart';
import '../../activity/activity_provider.dart';
import '../../../shared/activity/feed_item.dart';
import '../../activity/inbox_item.dart';
import '../../activity/inbox_local_state_provider.dart';
import '../../activity/inbox_read_state.dart';
import '../channel_mutes/channel_mutes_provider.dart';

/// The message and (when applicable) thread head that a promoted row opens.
typedef MessagesActivityTarget = ({
  int unreadCount,
  String messageId,
  String? threadHeadId,
  int at,
});

final messagesActivityItemsProvider = Provider.autoDispose((ref) {
  return ref.watch(activityProvider.select((feed) => feed.asData == null))
      ? ref.watch(observedInboxItemsProvider)
      : ref.watch(inboxItemsProvider);
});

final messagesActivityTargetsProvider =
    NotifierProvider.autoDispose<
      _MessagesActivityTargets,
      Map<String, MessagesActivityTarget>
    >(_MessagesActivityTargets.new);

class _MessagesActivityTargets
    extends Notifier<Map<String, MessagesActivityTarget>> {
  @override
  bool updateShouldNotify(
    Map<String, MessagesActivityTarget> previous,
    Map<String, MessagesActivityTarget> next,
  ) => !mapEquals(previous, next);

  @override
  Map<String, MessagesActivityTarget> build() {
    final groups = ref.watch(
      messagesUnreadGroupsProvider(MessagesUnreadView.row),
    );
    final mutes = ref.watch(channelMutesProvider.select((m) => m.store));
    final targets = <String, MessagesActivityTarget>{};
    for (final MapEntry(key: channelId, value: all) in groups.entries) {
      // A mention gets through a mute; replies in a muted chat's threads stay
      // in Activity, as the relay counts a muted conversation never unread.
      final shown = mutes.channels[channelId]?.muted == true
          ? [
              for (final group in all)
                if (group.where((e) => e.category == 'mention').toList()
                    case final mentions when mentions.isNotEmpty)
                  mentions,
            ]
          : all;
      if (shown.isEmpty) continue;
      final first = shown.first.first;
      targets[channelId] = (
        unreadCount: shown.length,
        messageId: first.id,
        threadHeadId: isThreadReply(first.tags) ? first.threadHeadId : null,
        at: first.createdAt,
      );
    }
    return targets;
  }
}

enum MessagesUnreadView { row, cards }

/// The Messages row can combine a DM containing a mention into one destination.
/// The open Unreads page always groups its cards by thread.
final messagesUnreadGroupsProvider = Provider.autoDispose
    .family<Map<String, List<List<FeedItem>>>, MessagesUnreadView>((ref, view) {
      final read = ref.watch(readStateProvider);
      if (!read.isReady) return const <String, List<List<FeedItem>>>{};
      final local = ref.watch(inboxLocalStateProvider);
      final items = ref.watch(messagesActivityItemsProvider);
      final groups = <String, Map<String, Map<String, FeedItem>>>{};
      for (final row in items) {
        late final rawReadAt = inboxItemReadAt(
          row,
          markerOf: (id) => read.contexts[id],
        );
        final unread = <FeedItem>[];
        // The inbox includes its representative event in groupItems.
        for (final event in row.groupItems) {
          final channelId = event.channelId;
          if (channelId == null ||
              (event.kind != EventKind.streamMessage &&
                  event.kind != EventKind.streamMessageV2)) {
            continue;
          }
          if (event.category != 'mention' &&
              !(event.category == 'activity' &&
                  (isThreadReply(event.tags) ||
                      isChannelSentReply(event.tags)))) {
            continue;
          }
          final baseline = local.unreadBaselines[event.id];
          if (!read.isForcedUnread(msgContextKey(event.id)) &&
              isInboxEventRead(event, markerOf: read.effectiveTimestamp) &&
              (baseline == null || rawReadAt > baseline)) {
            continue;
          }
          unread.add(event);
        }
        // Ordinary DM messages share a recipient mention. When only thread
        // activity remains, each thread needs its own destination in Unreads.
        final splitThreads =
            row.conversationId.startsWith('dm:') &&
            (view == MessagesUnreadView.cards ||
                !unread.any((event) => event.category == 'mention'));
        for (final event in unread) {
          final key = splitThreads
              ? inboxConversationId(event.tags, event.id)
              : row.conversationId;
          ((groups[event.channelId!] ??= {})[key] ??= {})[event.id] = event;
        }
      }
      int newest(FeedItem a, FeedItem b) {
        final time = b.createdAt.compareTo(a.createdAt);
        return time == 0 ? a.id.compareTo(b.id) : time;
      }

      int representative(FeedItem a, FeedItem b) {
        if (a.category != b.category) return a.category == 'mention' ? -1 : 1;
        return newest(a, b);
      }

      return <String, List<List<FeedItem>>>{
        for (final channel in groups.entries)
          channel.key: [
            for (final events in channel.value.values)
              events.values.toList()..sort(representative),
          ]..sort((a, b) => newest(a.first, b.first)),
      };
    });
