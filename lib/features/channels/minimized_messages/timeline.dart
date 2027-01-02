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
  // Keep the keyed sliver after the last relay gets its first reply.
  bool trackCenter = false;
  bool disposed = false;
  String? pendingLink;
  String? jumpTarget;

  // Closing a sheet at the same live edge isn't another catch-up. A
  // fresh bottom or leaving and returning to it ends this protection.
  ({int ms, String id})? protectedBottom;
  final markedInSheet = <String>{};
  bool atLatest = false;

  void updateBottom(
    bool latest, {
    required bool following,
    required bool scrolled,
  }) {
    // A layout shift behind the modal or during automatic realignment
    // isn't the reader leaving the bottom.
    if (held.value != null) return;
    // Jumping to a group near the tail can itself land at the bottom.
    // Only a subsequent drag back or following Latest ends the jump.
    if (latest && !atLatest && (scrolled || following)) jumpTarget = null;
    atLatest = latest;
    if (!latest && !following) {
      protectedBottom = null;
      markedInSheet.clear();
    }
  }

  bool canCatchUp(ReadStateState state) {
    markedInSheet.removeWhere((id) => !state.isForcedUnread(msgContextKey(id)));
    final bottom = protectedBottom;
    if (bottom == null || markedInSheet.isEmpty) return true;
    // Match channel render order (descending id on a millisecond tie).
    // Deleting the newest row moves the bottom backwards, not forwards.
    final latest = list.entries.last.message;
    return latest.createdAtMs > bottom.ms ||
        (latest.createdAtMs == bottom.ms && latest.id.compareTo(bottom.id) < 0);
  }

  final highlight = ValueNotifier<String?>(null);
  List<MainTimelineEntry>? openGroup;

  void releaseLink() {
    pendingLink = null;
    highlight.value = null;
  }

  void refreshSheet() {
    if (disposed || openGroup == null) return;
    if (run(held.value) == null) {
      held.value = openGroup!
          .map((e) => e.message.id)
          .where((id) => run(id) != null)
          .firstOrNull;
    }
    openGroup = run(held.value);
    changes.value++;
  }

  void dispose() {
    disposed = true;
    held.dispose();
    highlight.dispose();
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

  bool unread(_MarkReadState state, TimelineMessage message) =>
      _unread(state, message, list.channelId, list.currentPubkey, list.isDm);

  bool opensThread(MainTimelineEntry entry) =>
      entry.message.minimized!.relay == null &&
      (!conversation.solo || entry.summary != null);

  void thread(BuildContext context, TimelineMessage message) {
    if (highlight.value == message.id) releaseLink();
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
    final container = ProviderScope.containerOf(context, listen: false);
    final inSheet = openGroup != null;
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
      ).then((_) {
        if (disposed || !inSheet || !atLatest || list.entries.isEmpty) return;
        if (container
            .read(readStateProvider)
            .isForcedUnread(msgContextKey(message.id))) {
          markedInSheet.add(message.id);
        }
      }),
    );
  }

  void focusMember(String? id) {
    if (disposed || list.composerFocusNode?.hasFocus == true) return;
    final group = run(id);
    if (group != null) focus[group.first.message.id]?.requestFocus();
  }

  Future<void> open(
    BuildContext context,
    String id, {
    bool linked = false,
  }) async {
    if (disposed || held.value != null || run(id) == null) return;
    // An owner lookup can fold a highlighted title into a different
    // mark. Keep its destination until this group is actually opened.
    final highlighted = highlight.value;
    if (!linked && highlighted != null && run(highlighted) == run(id)) {
      id = highlighted;
      linked = true;
      releaseLink();
    }
    final jump = jumpTarget;
    if (jump != null && run(jump) == run(id)) {
      jumpTarget = null;
      if (!linked) {
        id = jump;
        linked = true;
      }
    }
    final restoreComposer = list.composerFocusNode?.hasFocus == true;
    openGroup = run(id);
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
        // Arrivals behind the sheet are already part of the bottom the
        // reader returns to. Only a subsequent live arrival is catch-up.
        if (markedInSheet.isNotEmpty && atLatest && list.entries.isNotEmpty) {
          final latest = list.entries.last.message;
          protectedBottom = (ms: latest.createdAtMs, id: latest.id);
        }
        final restore = held.value;
        openGroup = null;
        held.value = null;
        if (restoreComposer) {
          list.restoreComposerFocus?.call();
        } else {
          focusMember(restore);
        }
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
        hasRuns: false,
        slotById: {
          for (final (i, group) in rows.indexed)
            for (final e in group) e.message.id: i,
        },
      );
    }, [list.folded, list.entries]);
  useEffect(() {
    if (marks.held.value != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        marks.refreshSheet();
      });
    }
    return null;
  }, [marks, list.folded]);
  final target = list.initialMessageId;
  final linked =
      list.initialThreadRootId == null &&
      target != null &&
      marks.run(target) != null;
  final current =
      (ModalRoute.isCurrentOf(context) ?? true) &&
      ConversationPaneScope.isActiveOf(context);
  useEffect(() {
    marks.pendingLink = target;
    if (marks.highlight.value != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!marks.disposed) marks.highlight.value = null;
      });
    }
    return null;
  }, [marks, list.messageTarget, target]);
  useEffect(() {
    if (!linked || !current || target != marks.pendingLink) return null;
    var cancelled = false;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (cancelled ||
          !context.mounted ||
          marks.disposed ||
          ModalRoute.isCurrentOf(context) == false ||
          !ConversationPaneScope.isActiveOf(context) ||
          target != marks.pendingLink) {
        return;
      }
      final run = marks.run(target);
      if (run == null) return;
      marks.pendingLink = null;
      if (run.length == 1 && marks.opensThread(run.single)) {
        marks.highlight.value = target;
        return;
      }
      unawaited(marks.open(context, target, linked: true));
    });
    return () => cancelled = true;
  }, [marks, linked, current, list.messageTarget, target]);
  return marks;
}

// Composer focus cancels only the pending sheet. Keep the scroll anchor
// so an ordinary linked message comes into view when history arrives.
void _useReleaseOnComposerFocus(_Marks marks, VoidCallback release) {
  final list = marks.list;
  final node = list.composerFocusNode;
  useEffect(
    () {
      if (node == null ||
          list.initialMessageId == null ||
          list.initialThreadRootId != null) {
        return null;
      }
      void onFocus() {
        if (node.hasFocus) release();
      }

      node.addListener(onFocus);
      return () => node.removeListener(onFocus);
    },
    [
      marks,
      node,
      list.messageTarget,
      list.initialMessageId,
      list.initialThreadRootId,
    ],
  );
}

// Compare only the pending IDs that can change a mark. Confirming an
// ordinary send leaves the fold and its subscribers untouched.
class _PendingMarks {
  const _PendingMarks(this.ids);
  final Set<String> ids;

  @override
  bool operator ==(Object other) =>
      other is _PendingMarks && setEquals(ids, other.ids);

  @override
  int get hashCode => Object.hashAllUnordered(ids);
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
  final agents = useMemoized(() => foldableAgentKeys(entries), [entries]);
  final owners = agents.isEmpty
      ? const <String, String>{}
      : ref.watch(verifiedRelayOwnersProvider(agents));
  final mode = ref.watch(minimizedModeProvider(conversation));
  final viewer = me?.toLowerCase();
  final ownMinimizedIds = useMemoized(
    () => {
      for (final entry in entries)
        if (entry.message.minimized != null &&
            entry.message.pubkey.toLowerCase() == viewer)
          entry.message.id,
    },
    [entries, viewer],
  );
  final pending = ownMinimizedIds.isEmpty
      ? const _PendingMarks({})
      : ref.watch(
          pendingLocalMessagesProvider(conversation.channelId).select(
            (messages) => _PendingMarks(
              messages.keys.where(ownMinimizedIds.contains).toSet(),
            ),
          ),
        );
  return useMemoized(
    () => foldMinimizedRuns(
      groups,
      mode: mode,
      verifiedOwners: owners,
      unconfirmed: pending.ids,
    ),
    [groups, mode, owners, pending],
  );
}

extension on FoldedTimeline {
  List<List<MainTimelineEntry>> get typingEntries =>
      marks.contains(rows.lastOrNull?.first.message.id) ? const [] : rows;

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

typedef _MarkReadState = ({ReadStateState reads, QuietAgentMessages quiet});

// Project the two sources together so rows only rebuild on a change to
// their own unread count, including a newly verified agent or quiet scope.
final _markReadStateProvider = Provider.autoDispose<_MarkReadState>(
  (ref) => (
    reads: ref.watch(readStateProvider),
    quiet: ref.watch(quietAgentMessagesProvider),
  ),
);

bool _unread(
  _MarkReadState state,
  TimelineMessage message,
  String channelId,
  String? me,
  bool isDm,
) {
  if (!state.reads.isReady ||
      me?.toLowerCase() == message.pubkey.toLowerCase() ||
      state.quiet.isQuiet(
        message.minimized!.original,
        channelType: isDm ? 'dm' : 'stream',
        channelId: channelId,
      )) {
    return false;
  }
  return isMessageUnread(
    state.reads,
    channelId: channelId,
    messageId: message.id,
    createdAt: message.createdAt,
    channelCatchUp:
        me != null &&
        readByChannelCatchUp(
          isDm: isDm,
          isReply: false,
          highPriority: isHighPriorityEvent(message.tags, me),
        ),
  );
}

/// An open DM or personal chat usually reads through even a newer reply.
/// Defer that only for unread messages that could be hidden, including
/// during the asynchronous check of an adjacent relay's owner.
bool _useDeferOpenRead(
  WidgetRef ref,
  List<MainTimelineEntry> entries,
  Conversation conversation,
  String? me, {
  required bool isDm,
  required bool personal,
  required bool historyReady,
}) {
  final gutter =
      (isDm || personal) &&
      ref.watch(minimizedModeProvider(conversation)) == MinimizedMode.gutter;
  final candidates = useMemoized(() {
    final messages = <TimelineMessage>{};
    if (!gutter) return messages;
    TimelineMessage? previous;
    for (final entry in entries) {
      final message = entry.message;
      final content = message.minimized;
      if (content == null ||
          (content.relay == null && !content.hasTitle) ||
          (content.relay != null && (entry.summary?.replyCount ?? 0) > 0)) {
        previous = null;
        continue;
      }
      if (previous != null &&
          isSameDay(previous.createdAt, message.createdAt)) {
        messages
          ..add(previous)
          ..add(message);
      }
      previous = message;
    }
    return messages;
  }, [entries, gutter]);
  // Before the initial history window arrives, the directory timestamp
  // or a live post can be newer than an entire missing run.
  if (gutter && !historyReady) return true;
  return candidates.isNotEmpty &&
      ref.watch(
        _markReadStateProvider.select(
          (state) => candidates.any(
            (message) =>
                _unread(state, message, conversation.channelId, me, isDm),
          ),
        ),
      );
}
