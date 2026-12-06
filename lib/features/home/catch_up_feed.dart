import 'dart:async';
import 'package:flutter/foundation.dart';

import '../channels/dm_channel_labels.dart';
import '../../shared/identity_names/identity_names_provider.dart';
import '../channels/channel_messages_provider.dart';
import '../channels/timeline_message.dart';
import '../../shared/relay/channel_window.dart';
import '../../shared/channels/thread_events.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../../shared/me/me_sync.dart';
import '../../shared/theme/community_theme_preference.dart';
import '../../shared/theme/theme_provider.dart';
import '../../shared/read_state/read_state_format.dart';
import '../../shared/read_state/read_state_provider.dart';
import '../../shared/relay/relay.dart';
import '../activity/activity_provider.dart';
import '../../shared/activity/feed_item.dart';
import '../activity/inbox_item.dart';
import '../activity/inbox_local_state_provider.dart';
import '../activity/inbox_read_state.dart';
import '../channels/channel.dart';
import '../../shared/relay/thread_reference.dart';
import '../channels/channels_provider.dart';
import '../channels/unread_badge/observed_unread_event.dart';

/// One recap and the message read markers it covers.
typedef CatchUpEntry = ({
  String id,
  Channel channel,
  String messageId,
  int messageKind,
  String? threadId,
  String replyHeadId,
  String replyRootId,
  String section,
  String source,
  String title,
  List<NostrEvent> channelMessages,
  List<String> overflowAuthors,
  String message,
  List<List<String>> tags,
  String author,
  String kind,
  int at,
  Map<String, int> marks,
});

/// A message whose reactions can appear in a Home recap.
typedef CatchUpReactionTarget = ({String channelId, String messageId});

// Cards built in one frame share a relay read. Providers for individual IDs
// retain their results while mounted when another card gains a message.
class _HomeHistoryBatch {
  _HomeHistoryBatch(this.fetch);
  final Future<List<NostrEvent>> Function(List<String>) fetch;
  final _pending = <String, Completer<List<NostrEvent>>>{};

  Future<List<NostrEvent>> read(String id) {
    if (_pending.isEmpty) scheduleMicrotask(_flush);
    return _pending.putIfAbsent(id, Completer<List<NostrEvent>>.new).future;
  }

  Future<void> _flush() async {
    final pending = Map.of(_pending);
    _pending.clear();
    final ids = pending.keys.toList();
    for (var i = 0; i < ids.length; i += 32) {
      final batch = ids.skip(i).take(32).toList();
      try {
        final events = await fetch(batch);
        for (final id in batch) {
          pending[id]!.complete(events);
        }
      } catch (error, stack) {
        for (final id in batch) {
          pending[id]!.completeError(error, stack);
        }
      }
    }
  }
}

final homeThreadSummaryProvider = FutureProvider.autoDispose
    .family<
      ThreadSummary?,
      ({String channelId, String messageId, int createdAt, String newestReply})
    >((ref, target) async {
      // Keep the lookup, in flight or settled, while Home is covered. A newer
      // reply is a new key, so the count refreshes when the card changes.
      final retain = ref.keepAlive();
      final expiry = Timer(_homeThreadSummaryRetention, retain.close);
      ref.onDispose(expiry.cancel);
      // Only an unconnected lookup follows the connection; a settled count
      // survives reconnects.
      if (ref.read(relaySessionProvider).status != SessionStatus.connected) {
        ref.watch(
          relaySessionProvider.select(
            (session) => session.status == SessionStatus.connected,
          ),
        );
        return null;
      }
      // Summary events are generated with a window page and are not stored as
      // ordinary events. Rows run newest first, then by ascending id, so a
      // cursor just before the opener makes it the only row of the page.
      final before = _precedingEventId(target.messageId);
      if (before == null) return null;
      final cursor = ChannelPageCursor(
        createdAt: target.createdAt,
        eventId: before,
      );
      final events = await ref.read(relaySessionProvider.notifier).queryRelay([
        NostrFilter(
          kinds: EventKind.channelWindowPageKinds,
          tags: {
            '#h': [target.channelId],
          },
          limit: 1,
          until: cursor.createdAt,
          extensions: {
            'top_level': true,
            'include_summaries': true,
            'before_id': cursor.eventId,
          },
        ),
      ]);
      final ChannelWindowPage page;
      try {
        page = parseChannelWindowResponse(events, target.channelId, cursor);
      } catch (_) {
        // An unserved or malformed window settles on View thread, unretried.
        return null;
      }
      final opener = page.rows
          .where((row) => row.event.id == target.messageId)
          .firstOrNull;
      return threadSummaryFromRelay(target.messageId, opener?.thread);
      // The count is optional, so a failed lookup settles on View thread
      // instead of retrying against the relay budget that sends share.
    }, retry: (_, _) => null);

const _homeThreadSummaryRetention = Duration(minutes: 5);

/// The event id one below [id], or null for the lowest id.
String? _precedingEventId(String id) {
  final value = BigInt.tryParse(id, radix: 16);
  if (id.length != 64 || value == null || value == BigInt.zero) return null;
  return (value - BigInt.one).toRadixString(16).padLeft(64, '0');
}

final _auxBatchProvider = Provider.autoDispose
    .family<_HomeHistoryBatch, String>((ref, channelId) {
      final session = ref.watch(relaySessionProvider.notifier);
      return _HomeHistoryBatch(
        (ids) =>
            readChannelMessageAux(session, channelId, ids, includeEdits: true),
      );
    });

final catchUpReactionHistoryProvider = FutureProvider.autoDispose
    .family<List<NostrEvent>, CatchUpReactionTarget>((ref, target) async {
      ref.watch(relayConfigProvider);
      ref.watch(myPubkeyProvider);
      if (ref.read(relaySessionProvider).status != SessionStatus.connected) {
        ref.watch(
          relaySessionProvider.select(
            (s) => s.status == SessionStatus.connected,
          ),
        );
        return const [];
      }
      final index = ref.watch(_homeAuxIndexProvider);
      final keep = ref.keepAlive();
      index.reading++;
      try {
        final batch = await ref
            .watch(_auxBatchProvider(target.channelId))
            .read(target.messageId);
        final targeted = {
          for (final event in batch)
            if ((event.kind == EventKind.reaction ||
                    event.kind == EventKind.streamMessageEdit) &&
                event.tags.any(
                  (t) =>
                      t.length >= 2 &&
                      t.first == 'e' &&
                      t[1] == target.messageId,
                ))
              event.id: event,
        };
        for (final id in targeted.keys) {
          index.auxTargets[id] = target;
        }
        return [
          ...targeted.values,
          for (final event in [...batch, ...index.pendingDeletes.values])
            if ((event.kind == EventKind.deletion ||
                    event.kind == EventKind.nip29DeleteEvent) &&
                (event.channelId == null ||
                    event.channelId == target.channelId) &&
                event.tags.any(
                  (t) =>
                      t.length >= 2 &&
                      t.first == 'e' &&
                      targeted.containsKey(t[1]),
                ))
              event,
        ];
      } catch (_) {
        keep.close();
        rethrow;
      } finally {
        if (--index.reading == 0) index.pendingDeletes.clear();
      }
    });

typedef HomeAuxObserver = void Function() Function(void Function(NostrEvent));
final homeAuxObserverProvider = Provider<HomeAuxObserver>(
  (ref) => ref.watch(relaySessionProvider.notifier).addLiveEventObserver,
);

/// One observer routes live changes only to messages requested in this session.
class _HomeAuxIndex {
  final messages = <String, CatchUpReactionTarget>{};
  final auxTargets = <String, CatchUpReactionTarget>{};
  final updates = <CatchUpReactionTarget, void Function(NostrEvent)>{};

  // A delete can arrive after a history request starts but before its
  // reaction IDs are indexed. Keep these only until the reads complete.
  final pendingDeletes = <String, NostrEvent>{};
  int reading = 0;

  void observe(NostrEvent event) {
    final deletion =
        event.kind == EventKind.deletion ||
        event.kind == EventKind.nip29DeleteEvent;
    if (!deletion &&
        event.kind != EventKind.reaction &&
        event.kind != EventKind.streamMessageEdit) {
      return;
    }
    if (deletion && reading > 0) pendingDeletes[event.id] = event;
    final targets = <CatchUpReactionTarget>{};
    for (final tag in event.tags) {
      if (tag.length < 2 || tag.first != 'e') continue;
      final target = messages[tag[1]] ?? auxTargets[tag[1]];
      if (target == null ||
          (event.channelId != null && target.channelId != event.channelId)) {
        continue;
      }
      targets.add(target);
      if (!deletion) auxTargets[event.id] = target;
    }
    for (final target in targets) {
      updates[target]?.call(event);
    }
  }
}

final _homeAuxIndexProvider = Provider((ref) {
  ref.watch(relayConfigProvider);
  ref.watch(myPubkeyProvider);
  final index = _HomeAuxIndex();
  ref.onDispose(ref.watch(homeAuxObserverProvider)(index.observe));
  return index;
});

class _MessageLiveAux extends Notifier<Map<String, NostrEvent>> {
  _MessageLiveAux(this.target);
  final CatchUpReactionTarget target;

  @override
  Map<String, NostrEvent> build() {
    final index = ref.watch(_homeAuxIndexProvider);
    index.messages[target.messageId] = target;
    index.updates[target] = (event) {
      if (!state.containsKey(event.id)) state = {...state, event.id: event};
    };
    ref.onDispose(() => index.updates.remove(target));
    return const {};
  }
}

final _messageLiveAuxProvider =
    NotifierProvider.family<
      _MessageLiveAux,
      Map<String, NostrEvent>,
      CatchUpReactionTarget
    >(_MessageLiveAux.new);

final catchUpMessageAuxProvider = Provider.autoDispose
    .family<List<NostrEvent>, CatchUpReactionTarget>((ref, target) {
      final history =
          ref.watch(catchUpReactionHistoryProvider(target)).value ??
          const <NostrEvent>[];
      final live = ref.watch(_messageLiveAuxProvider(target)).values;
      return mergeThreadEvents(history, live);
    });

// The Messages drill-down previews the activity already on this device. Only
// Home initiates the additional history requests used by its richer recaps.
final channelThreadPreviewSnapshotProvider = Provider.autoDispose.family((
  ref,
  String channelId,
) {
  final snapshot = ref.watch(channelTimelineSnapshotProvider(channelId));
  // Timeline publication can run inside a Riverpod lifecycle callback.
  // Coalesce publications and invalidate after that callback has returned.
  var pending = false;
  void changed() {
    if (pending) return;
    pending = true;
    scheduleMicrotask(() {
      if (ref.mounted) ref.invalidateSelf();
    });
  }

  snapshot.addListener(changed);
  ref.onDispose(() => snapshot.removeListener(changed));
  final events = snapshot.value ?? const <NostrEvent>[];
  final byId = {for (final event in events) event.id: event};
  final aux = <String, List<NostrEvent>>{};
  final deletions = <NostrEvent>[];
  final deleted = <String>{};
  for (final event in events) {
    if (event.kind == EventKind.deletion ||
        event.kind == EventKind.nip29DeleteEvent) {
      deletions.add(event);
      deleted.addAll(
        event.tags
            .where((tag) => tag.length > 1 && tag.first == 'e')
            .map((tag) => tag[1]),
      );
    } else if (event.kind == EventKind.reaction ||
        event.kind == EventKind.streamMessageEdit) {
      for (final tag in event.tags) {
        if (tag.length > 1 && tag.first == 'e') {
          (aux[tag[1].toLowerCase()] ??= []).add(event);
        }
      }
    }
  }
  return (
    events: byId,
    aux: aux,
    deletions: deletions,
    deleted: deleted,
    denied: snapshot.value == null,
  );
});

final channelThreadPreviewAuxProvider = Provider.autoDispose
    .family<List<NostrEvent>, CatchUpReactionTarget>((ref, target) {
      final snapshot = ref.watch(
        channelThreadPreviewSnapshotProvider(target.channelId),
      );
      final history = catchUpReactionHistoryProvider(target);
      final cached = ref.exists(history) ? ref.watch(history).value : null;
      return mergeThreadEvents([
        ?snapshot.events[target.messageId],
        ...?snapshot.aux[target.messageId],
        ...snapshot.deletions,
        ...?cached,
      ], ref.watch(_messageLiveAuxProvider(target)).values);
    });

final channelThreadPreviewParentProvider = Provider.autoDispose
    .family<NostrEvent?, CatchUpReactionTarget>((ref, target) {
      final snapshot = ref.watch(
        channelThreadPreviewSnapshotProvider(target.channelId),
      );
      final channels = ref.watch(channelsProvider.notifier);
      final deleted = ref.watch(
        channelsProvider.select(
          (_) => channels.isUnreadDeleted(
            target.messageId,
            channelId: target.channelId,
          ),
        ),
      );
      if (deleted ||
          snapshot.denied ||
          snapshot.deleted.contains(target.messageId)) {
        return null;
      }
      final retained = snapshot.events[target.messageId];
      if (retained != null) return retained;
      final parent = catchUpParentProvider(target);
      return ref.exists(parent) ? ref.read(parent).value : null;
    });

final catchUpReactionsProvider = Provider.autoDispose
    .family<List<TimelineReaction>, CatchUpReactionTarget>((ref, target) {
      final events = ref.watch(catchUpMessageAuxProvider(target));
      return catchUpMessageReactions(
        events,
        target.messageId,
        ref.watch(myPubkeyProvider),
      );
    });

List<TimelineReaction> catchUpMessageReactions(
  List<NostrEvent> events,
  String messageId,
  String? viewer,
) {
  final deleted = {
    for (final e in events)
      if (e.kind == EventKind.deletion || e.kind == EventKind.nip29DeleteEvent)
        for (final tag in e.tags)
          if (tag.length >= 2 && tag.first == 'e') tag[1],
  };
  return timelineReactionsByMessage(events, deleted, viewer)[messageId] ??
      const [];
}

final _parentBatchProvider = Provider.autoDispose((ref) {
  final session = ref.watch(relaySessionProvider.notifier);
  return _HomeHistoryBatch(
    (ids) => session.fetchHistory(
      NostrFilter(
        ids: ids,
        kinds: EventKind.channelMessageEventKinds,
        limit: ids.length,
      ),
    ),
  );
});

final catchUpParentProvider = FutureProvider.autoDispose
    .family<NostrEvent?, ({String channelId, String messageId})>((
      ref,
      target,
    ) async {
      ref.watch(relayConfigProvider);
      ref.watch(myPubkeyProvider);
      if (ref.read(relaySessionProvider).status != SessionStatus.connected) {
        ref.watch(
          relaySessionProvider.select(
            (s) => s.status == SessionStatus.connected,
          ),
        );
        return null;
      }
      final events = await ref
          .watch(_parentBatchProvider)
          .read(target.messageId);
      final parent = events
          .where(
            (event) =>
                event.id == target.messageId &&
                event.channelId == target.channelId,
          )
          .firstOrNull;
      if (parent != null && ref.mounted) ref.keepAlive();
      return parent;
    });

final _unreadHistoryReadyProvider = FutureProvider<bool>((ref) async {
  ref.watch(myPubkeyProvider);
  ref.watch(relayConfigProvider);
  final connected = ref.watch(
    relaySessionProvider.select(
      (session) => session.status == SessionStatus.connected,
    ),
  );
  final listed = ref.watch(
    channelsProvider.select(
      (channels) => !channels.isLoading && channels.asData != null,
    ),
  );
  if (!connected || !listed) return false;
  await ref.watch(channelsProvider.notifier).waitForUnreadCatchUp();
  return true;
});

final catchUpIncompleteProvider = Provider<bool>((ref) {
  final activity = ref.watch(activityProvider);
  return ref.watch(unreadHistoryIncompleteProvider) ||
      ref.watch(channelsProvider).hasError ||
      activity.hasError ||
      (!activity.isLoading && activity.value?.complete == false);
});

final catchUpCountReadyProvider = Provider<bool>((ref) {
  final history = ref.watch(_unreadHistoryReadyProvider);
  final activity = ref.watch(activityProvider);
  return !ref.watch(catchUpIncompleteProvider) &&
      !history.isLoading &&
      history.asData?.value == true &&
      !activity.isLoading &&
      activity.asData?.value.complete == true &&
      ref.watch(readStateProvider).isReady;
});

final catchUpCountProvider = Provider<int?>((ref) {
  final pubkey = ref.watch(myPubkeyProvider);
  if (pubkey == null) return null;
  final relay = normalizeCommunityRelayUrl(
    ref.watch(relayConfigProvider).baseUrl,
  );
  final key =
      'home_update_count:${pubkey.toLowerCase()}:${Uri.encodeComponent(relay)}';
  final prefs = ref.watch(savedPrefsProvider);
  final cached = prefs.getInt(key);
  final ready = ref.watch(catchUpCountReadyProvider);
  final count = ref.watch(
    catchUpFeedProvider.select((entries) => entries.length),
  );
  if (!ready) return count > 0 ? count : cached;
  if (count != cached) unawaited(prefs.setInt(key, count));
  return count;
});

final _homeInboxProvider = Provider(
  (ref) => ref.watch(activityProvider).asData == null
      ? ref.watch(observedInboxItemsProvider)
      : ref.watch(inboxItemsProvider),
);

// A live message changes one channel's revision. Keep the sorted unread
// window and its read markers for the other channels in this account.
typedef _UnreadWindow = ({
  List<NostrEvent> events,
  Map<String, int> marks,
  List<String> overflowAuthors,
});

/// Messages a channel card shows before folding the rest into a summary.
const _channelPreviewCount = 3;
final _unreadWindowsProvider = Provider((ref) {
  ref.watch(channelsProvider.notifier);
  ref.watch(relayConfigProvider);
  ref.watch(myPubkeyProvider);
  ref.watch(readStateProvider);
  return <String, ({int revision, _UnreadWindow window})>{};
});

/// Joined-channel recaps and addressed activity for the active identity.
final catchUpFeedProvider = Provider<List<CatchUpEntry>>((ref) {
  final channels = ref.watch(channelsProvider).asData?.value ?? [];
  final reads = ref.watch(readStateProvider);
  final legacy = ref.watch(meGroupsProvider).asData?.value.channels ?? [];
  if (!reads.isReady) return [];
  final result = <CatchUpEntry>[];
  final observed = ref
      .read(channelsProvider.notifier)
      .observedUnreadEventsByChannel;
  final joined = {
    for (final c in channels)
      if (c.isMember && !c.isArchived) c.id: c,
  };
  final dmInbox = <String, Map<String, NostrEvent>>{};
  final local = ref.watch(inboxLocalStateProvider);
  final viewer = ref.watch(myPubkeyProvider);
  for (final row in ref.watch(_homeInboxProvider)) {
    final channel = joined[row.item.channelId];
    if (channel == null ||
        !channel.isDm ||
        isInboxItemDone(
          row,
          markerOf: reads.effectiveTimestamp,
          rawMarkerOf: (id) => reads.contexts[id],
          localUnreadOverrides: local.unreadBaselines,
          localDoneSet: local.doneIds,
        )) {
      continue;
    }
    for (final e in [row.item, ...row.groupItems]) {
      if (!EventKind.channelMessageEventKinds.contains(e.kind) ||
          e.pubkey == viewer ||
          e.displayContent.trim().isEmpty ||
          (isInboxEventRead(e, markerOf: reads.effectiveTimestamp) &&
              !local.unreadBaselines.containsKey(e.id))) {
        continue;
      }
      (dmInbox[channel.id] ??= {})[e.id] = NostrEvent(
        id: e.id,
        kind: e.kind,
        pubkey: e.pubkey,
        createdAt: e.createdAt,
        content: e.displayContent,
        tags: e.tags,
        sig: '',
      );
    }
  }
  final windows = ref.watch(_unreadWindowsProvider);
  windows.removeWhere((id, _) => !joined.containsKey(id));
  _UnreadWindow windowFor(Channel c) {
    final revision = observed is ObservedUnreadSnapshot
        ? observed.revisionOf(c.id)
        : null;
    final cached = windows[c.id];
    if (revision != null && cached?.revision == revision) return cached!.window;
    final events = <NostrEvent>[];
    for (final record
        in observed[c.id]?.values ?? const <ObservedUnreadEvent>[]) {
      // Addressed messages have their own mention or thread card.
      if (!c.isDm && record.activityEvent != null) continue;
      final event = record.recapEvent;
      if (event != null &&
          event.content.trim().isNotEmpty &&
          event.createdAt >
              (observedUnreadEventReadAt(
                    record,
                    c.id,
                    reads.effectiveTimestamp,
                  ) ??
                  0)) {
        events.add(event);
      }
    }
    events.sort((a, b) => b.createdAt.compareTo(a.createdAt));
    // Up to four distinct authors of the messages a channel card folds.
    final overflowAuthors = <String>{};
    for (final e in events.skip(_channelPreviewCount)) {
      if (overflowAuthors.add(e.pubkey) && overflowAuthors.length == 4) break;
    }
    final window = (
      events: events,
      marks: {for (final e in events) e.id: e.createdAt},
      overflowAuthors: overflowAuthors.toList(),
    );
    if (revision != null) windows[c.id] = (revision: revision, window: window);
    return window;
  }

  for (final c in joined.values) {
    final window = windowFor(c);
    final events = window.events;
    if (c.isDm) {
      final messages = {...?dmInbox[c.id], for (final e in events) e.id: e};
      final groups = <String?, List<NostrEvent>>{};
      for (final e in messages.values) {
        (groups[threadReferenceOf(e.tags).parentId] ??= []).add(e);
      }
      for (final group in groups.entries) {
        final sorted = group.value
          ..sort((a, b) => a.createdAt.compareTo(b.createdAt));
        final latest = sorted.last;
        final peer = resolveDmChannelDisplayLabel(
          c,
          currentPubkey: viewer,
          names: ref.watch(identityNameSourcesProvider),
        );
        final source =
            'DM with ${isGenericDmChannelName(peer) ? ref.watch(identityNameSourcesProvider).scope([latest.pubkey]).labelFor(latest.pubkey) : peer}';
        result.add((
          id: group.key == null
              ? 'source:${c.id}'
              : 'dm-thread:${c.id}:${group.key}',
          channel: c,
          messageId: latest.id,
          messageKind: latest.kind,
          replyHeadId: group.key ?? latest.id,
          replyRootId: threadReferenceOf(latest.tags).rootId ?? latest.id,
          threadId: group.key,
          section: 'DMs',
          source: source,
          title: source,
          overflowAuthors: const <String>[],
          channelMessages: group.key == null
              ? sorted.skip(sorted.length > 3 ? sorted.length - 3 : 0).toList()
              : const <NostrEvent>[],
          message: latest.content,
          tags: latest.tags,
          author: latest.pubkey,
          kind: 'Source',
          at: latest.createdAt,
          marks: {for (final e in sorted) e.id: e.createdAt},
        ));
      }
      continue;
    }
    if (events.isEmpty) continue;
    final latest = events.first;
    final solo = c.isSoloChat(legacy);
    final previewCount = solo ? 1 : _channelPreviewCount;
    result.add((
      id: 'source:${c.id}',
      channel: c,
      messageId: latest.id,
      messageKind: latest.kind,
      replyHeadId: threadReferenceOf(latest.tags).parentId ?? latest.id,
      replyRootId: threadReferenceOf(latest.tags).rootId ?? latest.id,
      threadId: isBroadcastReply(latest.tags)
          ? null
          : threadReferenceOf(latest.tags).parentId,
      section: solo ? 'Solo' : 'Channels',
      source: solo ? c.name : '#${c.name}',
      title: solo
          ? c.name
          : '${events.length} unread ${events.length == 1 ? 'message' : 'messages'}',
      overflowAuthors: solo ? const <String>[] : window.overflowAuthors,
      channelMessages: events.take(previewCount).toList().reversed.toList(),
      message: latest.content,
      tags: latest.tags,
      author: latest.pubkey,
      kind: 'Source',
      at: latest.createdAt,
      marks: solo ? {latest.id: latest.createdAt} : window.marks,
    ));
  }
  result.addAll(
    ref
        .watch(_unreadConversationActivityProvider)
        .where((item) => !item.channel.isDm),
  );
  result.sort(
    (a, b) => a.section == b.section
        ? b.at.compareTo(a.at)
        : a.section.compareTo(b.section),
  );
  return result;
});

/// One Home-style card per unread thread conversation, newest first.
final channelThreadCardsProvider = NotifierProvider.autoDispose
    .family<_ChannelThreadCards, List<CatchUpEntry>, String>(
      _ChannelThreadCards.new,
    );

class _ChannelThreadCards extends Notifier<List<CatchUpEntry>> {
  _ChannelThreadCards(this.channelId);
  final String channelId;

  @override
  List<CatchUpEntry> build() =>
      ref
          .watch(_unreadConversationActivityProvider)
          .where(
            (entry) =>
                entry.channel.id == channelId &&
                entry.section == 'Thread replies',
          )
          .toList()
        ..sort((a, b) => b.at.compareTo(a.at));

  @override
  bool updateShouldNotify(
    List<CatchUpEntry> previous,
    List<CatchUpEntry> next,
  ) {
    if (previous.length != next.length) return true;
    for (var i = 0; i < next.length; i++) {
      final a = previous[i], b = next[i];
      // The signed message ID identifies immutable author, tags and timestamp.
      // Group membership, channel metadata and display content may still change.
      if (a.messageId != b.messageId ||
          a.channel != b.channel ||
          a.threadId != b.threadId ||
          a.source != b.source ||
          a.message != b.message ||
          !mapEquals(a.marks, b.marks)) {
        return true;
      }
    }
    return false;
  }
}

/// Unread mentions and thread replies addressed to this account.
final _unreadConversationActivityProvider = Provider<List<CatchUpEntry>>((ref) {
  final channels = ref.watch(channelsProvider).asData?.value ?? [];
  final reads = ref.watch(readStateProvider);
  final local = ref.watch(inboxLocalStateProvider);
  final legacy = ref.watch(meGroupsProvider).asData?.value.channels ?? [];
  final inbox = ref.watch(_homeInboxProvider);
  if (!reads.isReady) return [];
  final joined = {
    for (final c in channels)
      if (c.isMember && !c.isArchived) c.id: c,
  };
  final result = <CatchUpEntry>[];
  for (final row in inbox) {
    final e = row.item;
    final c = joined[e.channelId];
    if (c == null) continue;
    final events = {
      for (final event in [e, ...row.groupItems]) event.id: event,
    };
    late final rawReadAt = inboxItemReadAt(
      row,
      markerOf: (id) => reads.contexts[id],
    );
    final unread = events.values.where((event) {
      final baseline = local.unreadBaselines[event.id];
      return reads.isForcedUnread(msgContextKey(event.id)) ||
          !isInboxEventRead(event, markerOf: reads.effectiveTimestamp) ||
          (baseline != null && rawReadAt <= baseline);
    });
    // The inbox groups a whole DM into one row. Split its replies back
    // into conversations before choosing representatives and read marks.
    final groups = <String, List<FeedItem>>{};
    final conversations = <List<FeedItem>>[];
    for (final event in unread) {
      if (event.category == 'mention') {
        conversations.add([event]);
      } else if (isThreadReply(event.tags) || isChannelSentReply(event.tags)) {
        final key = inboxConversationId(event.tags, event.id);
        (groups[key] ??= []).add(event);
      }
    }
    conversations.addAll(groups.values);
    for (final events in conversations) {
      events.sort((a, b) => b.createdAt.compareTo(a.createdAt));
      final event = events.first;
      final mention = event.category == 'mention';
      result.add((
        id: mention
            ? event.id
            : 'thread:${inboxConversationId(event.tags, event.id)}',
        channel: c,
        messageId: event.id,
        messageKind: event.kind,
        replyHeadId: threadReferenceOf(event.tags).parentId ?? event.id,
        replyRootId: threadReferenceOf(event.tags).rootId ?? event.id,
        threadId: isBroadcastReply(event.tags) && row.threadRootId == null
            ? null
            : threadReferenceOf(event.tags).parentId,
        section: mention ? 'Mentions' : 'Thread replies',
        source: c.isSoloChat(legacy) || c.isDm ? c.name : '#${c.name}',
        title: event.displayContent,
        overflowAuthors: const <String>[],
        channelMessages: const <NostrEvent>[],
        message: event.displayContent,
        tags: event.tags,
        author: event.pubkey,
        kind: mention ? 'Mentions' : 'Threads',
        at: event.createdAt,
        marks: {for (final item in events) item.id: item.createdAt},
      ));
    }
  }
  return result;
});
