part of '../channel_detail_page.dart';

/// Controls how a hydrated initial thread is presented.
enum InitialThreadRouteBehavior {
  /// Keep the channel route beneath the thread, so Back lands on the channel.
  /// For a reader who can't reply: the channel keeps its Join control.
  push,

  /// Show the thread as this page's own content. The channel is not left in
  /// the stack, so one Back returns to wherever the page was opened from. A
  /// page holding work, such as staged attachments, keeps its channel and
  /// pushes the thread instead.
  inPlace,
}

extension on _MessageList {
  void _useInitialThreadRoute(BuildContext context, WidgetRef ref) {
    final opened = useRef(false);
    useEffect(() {
      opened.value = false;
      return null;
    }, [messageTarget]);
    final rootId = initialThreadRootId;
    final channelHead = rootId == null
        ? null
        : allMessages.where((message) => message.id == rootId).firstOrNull;
    final preview = rootId == null || channelHead != null || opened.value
        ? null
        : ref.watch(
            savedThreadPreviewProvider((channelId: channelId, rootId: rootId)),
          );
    final saved = preview?.isLoading == false ? preview?.value : null;
    final live = saved == null
        ? null
        : ref.watch(channelMessagesProvider(channelId)).value;
    final events = useMemoized(
      () => channelHead != null || saved == null
          ? const <NostrEvent>[]
          : mergeThreadEvents(saved, live ?? const []),
      [channelHead == null, saved, live],
    );
    final editAuthority = useEditAuthority(ref, events);
    final head = useMemoized(
      () {
        if (channelHead != null || saved == null) return channelHead;
        return formatTimeline(
          events,
          currentPubkey: currentPubkey,
          agentOwners: editAuthority.owners,
          relayPubkey: editAuthority.relayKey,
        ).where((message) => message.id == rootId).firstOrNull;
      },
      [
        channelHead,
        events,
        currentPubkey,
        rootId,
        editAuthority.owners,
        editAuthority.relayKey,
      ],
    );
    final showInPlace = showThreadInPlace;
    final inPlace =
        showInPlace != null &&
        initialThreadRouteBehavior == InitialThreadRouteBehavior.inPlace;
    // A head that loads while another screen covers the chat waits until
    // the chat is shown again, so the thread never appears under, or over,
    // the covering screen.
    // Nor does it cover a recording, which ending the chat would lose.
    final shown =
        (ModalRoute.isCurrentOf(context) ?? true) &&
        ConversationPaneScope.isActiveOf(context) &&
        !coveringRouteLosesWork(ModalRoute.of(context));
    final target = (messageTarget, initialThreadRouteBehavior);
    useEffect(() {
      if (opened.value || head == null || !shown) return null;
      var cancelled = false;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (cancelled ||
            !context.mounted ||
            ModalRoute.of(context)?.isCurrent != true ||
            coveringRouteLosesWork(ModalRoute.of(context)) ||
            CenteredConversationRoute.ofFirstPage(context)?.isCurrent ==
                false) {
          return;
        }
        final error = ref.read(channelMessagesProvider(channelId)).error;
        if (error != null && isRelayChannelAccessDenied(error)) return;
        if (channelHead == null && rootId != null) {
          final current = ref.read(
            savedThreadPreviewProvider((channelId: channelId, rootId: rootId)),
          );
          if (current.isLoading || !identical(current.value, saved)) return;
        }
        opened.value = true;
        final thread = ThreadDetailPage(
          threadHead: head,
          headFromSavedPage: channelHead == null,
          allMessages: allMessages,
          channelId: channelId,
          currentPubkey: currentPubkey,
          isMember: isMember,
          isArchived: isArchived,
          initialMessageId: initialMessageId,
          focusComposer: focusComposer,
        );
        pendingTarget?.placed = true;
        // Taking over the page would drop what its composer holds, such as
        // staged attachments, so a page holding work keeps its channel and
        // the thread opens over it.
        final route = ModalRoute.of(context);
        if (inPlace && route != null && !routeHoldsWork(route)) {
          showInPlace(thread);
        } else {
          pushThreadPage(context, thread);
        }
      });
      return () => cancelled = true;
    }, [head, channelHead, allMessages, target, shown]);
  }
}
