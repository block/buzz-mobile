part of '../channel_detail_page.dart';

/// One projection for the list and its modal route. The sheet follows an
/// actual member id even if older history changes the start of the run.
class _Marks {
  late _MessageList list;
  late FoldedTimeline folded;
  late Conversation conversation;
  final focus = <String, FocusNode>{};
  final held = ValueNotifier<String?>(null);
  final changes = ValueNotifier<int>(0);
  bool disposed = false;
  String? link;

  void dispose() {
    disposed = true;
    held.dispose();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      changes.value++;
      changes.dispose();
    });
  }

  List<MainTimelineEntry>? run(String? id) {
    final slot = folded.slotById[id];
    if (slot == null) return null;
    final group = folded.rows[slot];
    return folded.marks.contains(group.first.message.id) ? group : null;
  }

  bool unread(ReadStateState state, TimelineMessage message) {
    final me = list.currentPubkey;
    if (!state.isReady ||
        me == message.pubkey ||
        isQuietAgentMessage(message.tags)) {
      return false;
    }
    return isMessageUnread(
      state,
      channelId: list.channelId,
      messageId: message.id,
      createdAt: message.createdAt,
      channelCatchUp:
          me != null &&
          readByChannelCatchUp(
            isDm: list.isDm,
            isReply: false,
            highPriority: isHighPriorityEvent(message.tags, me),
          ),
    );
  }

  bool opensThread(MainTimelineEntry entry) =>
      entry.message.minimized!.relay == null &&
      (!conversation.solo || entry.summary != null);

  void thread(BuildContext context, TimelineMessage message) {
    unawaited(
      pushThreadPage(
        context,
        ThreadDetailPage(
          threadHead: message,
          allMessages: list.allMessages,
          channelId: list.channelId,
          currentPubkey: list.currentPubkey,
          isMember: list.isMember,
          isArchived: list.isArchived,
        ),
      ),
    );
  }

  void actions(BuildContext context, WidgetRef ref, TimelineMessage message) {
    unawaited(
      showMessageActions(
        context: context,
        ref: ref,
        message: message,
        channelId: list.channelId,
        canManageMessage: readCanManageMessage(
          ref,
          message.pubkey,
          list.currentPubkey,
        ),
        allMessages: list.allMessages,
        currentPubkey: list.currentPubkey,
        isMember: list.isMember,
        isArchived: list.isArchived,
        composerFocusNode: list.composerFocusNode,
        restoreComposerFocus: list.restoreComposerFocus,
      ),
    );
  }

  void focusMember(String? id) {
    if (disposed) return;
    final group = run(id);
    if (group != null) focus[group.first.message.id]?.requestFocus();
  }

  Future<void> open(
    BuildContext context,
    String id, {
    bool linked = false,
  }) async {
    if (disposed || held.value != null || run(id) == null) return;
    held.value = id;
    try {
      await showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        backgroundColor: Colors.transparent,
        sheetAnimationStyle: reduceMotionOf(context)
            ? AnimationStyle.noAnimation
            : null,
        builder: (context) => _MarkSheet(marks: this, id: id, linked: linked),
      );
    } finally {
      if (!disposed) {
        held.value = null;
        focusMember(id);
      }
    }
  }
}

_Marks _useMarks(BuildContext context, WidgetRef ref, _MessageList list) {
  final conversation = (channelId: list.channelId, solo: list.solo);
  final community = ref.watch(
    relayConfigProvider.select((config) => config.baseUrl),
  );
  final marks = useMemoized(_Marks.new, [
    conversation,
    list.currentPubkey,
    community,
  ]);
  useEffect(() => marks.dispose, [marks]);
  marks
    ..list = list
    ..conversation = conversation
    ..folded = useMemoized(() {
      if (list.folded case final folded?) return folded;
      // Archived huddle history shares the list but has no minimized mode.
      final rows = groupMembershipTimelineEntries(list.entries);
      return (
        rows: rows,
        marks: const <String>{},
        slotById: {
          for (final (i, group) in rows.indexed)
            for (final e in group) e.message.id: i,
        },
      );
    }, [list.folded, list.entries]);
  useEffect(() {
    if (marks.held.value != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!marks.disposed) marks.changes.value++;
      });
    }
    return null;
  }, [marks, list.folded]);
  final target = list.initialMessageId;
  final linked =
      list.initialThreadRootId == null &&
      target != null &&
      marks.run(target) != null;
  final current = ModalRoute.isCurrentOf(context) ?? true;
  useEffect(() {
    marks.link = null;
    return null;
  }, [marks, list.messageTarget, target]);
  useEffect(() {
    if (!linked || !current || target == marks.link) return null;
    var cancelled = false;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (cancelled ||
          !context.mounted ||
          marks.disposed ||
          marks.run(target) == null) {
        return;
      }
      marks.link = target;
      unawaited(marks.open(context, target, linked: true));
    });
    return () => cancelled = true;
  }, [marks, linked, current, list.messageTarget, target]);
  return marks;
}

FoldedTimeline _useFoldedTimeline(
  WidgetRef ref,
  List<MainTimelineEntry> entries,
  String? me,
  Conversation conversation,
) {
  final groups = useMemoized(() => groupMembershipTimelineEntries(entries), [
    entries,
  ]);
  final claims = useMemoized(
    () => <String>{
      for (final entry in entries)
        if (entry.message.minimized?.relay case final relay?) relay.agent,
    }.join(','),
    [entries],
  );
  final owners = claims.isEmpty
      ? const <String, String>{}
      : ref.watch(verifiedRelayOwnersProvider(claims));
  final connected =
      claims.isNotEmpty &&
      ref.watch(
        relaySessionProvider.select((s) => s.status == SessionStatus.connected),
      );
  useEffect(() {
    if (connected) {
      ref
          .read(userCacheProvider.notifier)
          .requestInBackground(claims.split(','));
    }
    return null;
  }, [connected, claims]);
  final mode = ref.watch(minimizedModeProvider(conversation));
  final mine = useMemoized(
    () => entries.any(
      (e) => e.message.pubkey == me && e.message.minimized != null,
    ),
    [entries, me],
  );
  final pending = mine
      ? ref.watch(pendingLocalMessagesProvider(conversation.channelId))
      : const <String, NostrEvent>{};
  return useMemoized(
    () => foldMinimizedRuns(
      groups,
      mode: mode,
      verifiedOwners: owners,
      unconfirmed: pending.keys.toSet(),
    ),
    [groups, mode, owners, pending],
  );
}

extension on FoldedTimeline {
  Key keyForIndex(int index) {
    final chron = rows.length - 1 - index;
    return chron < 0
        ? const ValueKey<int>(0)
        : ValueKey(rows[chron].first.message.id);
  }

  int? Function(Key) indexForKey(bool loader) => (key) {
    if (key == const ValueKey<int>(0)) return loader ? rows.length : null;
    if (key is! ValueKey<String>) return null;
    final chron = slotById[key.value];
    return chron == null || rows[chron].first.message.id != key.value
        ? null
        : rows.length - 1 - chron;
  };
}
