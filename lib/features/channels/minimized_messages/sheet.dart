part of '../channel_detail_page.dart';

class _MarkSheet extends HookConsumerWidget {
  const _MarkSheet({
    required this.marks,
    required this.id,
    required this.linked,
  });
  final _Marks marks;
  final String id;
  final bool linked;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    useListenable(marks.changes);
    final current = ModalRoute.isCurrentOf(context) ?? true;
    final group = marks.openGroup;
    if (group == null || marks.disposed) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (context.mounted && ModalRoute.isCurrentOf(context) == true) {
          Navigator.pop(context);
        }
      });
      return const SizedBox.shrink();
    }
    final single = group.length == 1 && !marks.opensThread(group.single);
    final state = ref.read(_markReadStateProvider);
    final divider = useRef<String?>(null);
    final firstNew = divider.value ??= group
        .where((e) => marks.unread(state, e.message))
        .firstOrNull
        ?.message
        .id;
    final target = useMemoized(
      () => linked ? id : firstNew ?? group.last.message.id,
    );
    final indices = useMemoized(
      () => {
        for (final (index, entry) in group.indexed) entry.message.id: index,
      },
      [group],
    );
    final previousIndices = usePrevious(indices);
    final expandedIds = useMemoized(() => <String>{if (single) id});
    final shrinkWrap = useState(true);
    final placed = useRef(false);
    final listener = useMemoized(ItemPositionsListener.create);
    final controller = useMemoized(ItemScrollController.new);
    // Lay out from the start. A shrink-wrapped list positions an initial
    // anchor against its height limit, even when the rows need much less.
    useEffect(() {
      if (!shrinkWrap.value) return null;
      void place() {
        if (!controller.isAttached || listener.itemPositions.value.isEmpty) {
          return;
        }
        // A fitting group can grow while open. Switch viewports when
        // needed, but only jump to the target on initial placement.
        final index = placed.value ? 0 : indices[target] ?? 0;
        placed.value = true;
        final fits = listener.itemPositions.value.any(
          (p) => p.index == group.length - 1 && p.itemTrailingEdge <= 1,
        );
        if (fits) return;
        // Only the full viewport can compensate for visible row movement.
        shrinkWrap.value = false;
        if (index > 0) controller.jumpTo(index: index, alignment: .24);
      }

      listener.itemPositions.addListener(place);
      return () => listener.itemPositions.removeListener(place);
    }, [listener, indices, shrinkWrap.value]);
    final readable =
        isAppInUse(useAppLifecycleState()) &&
        ref.watch(readStateProvider.select((s) => s.isReady));
    final active =
        readable && current && ConversationPaneScope.isActiveOf(context);
    // On iOS our own actions can cover the pane from the root navigator.
    // Preserve Mark unread across that menu without running the dwell.
    final clear = useClearsCoveredUnread(
      ref,
      active:
          active ||
          (readable && isMessageActionsSheetOpen(ModalRoute.of(context))),
    );
    useReadingDwell(
      positions: listener.itemPositions,
      active: active,
      keys: [group.length, group.first.message.id, group.last.message.id],
      onDwell: () {
        if (marks.disposed ||
            !ConversationPaneScope.isActiveOf(context) ||
            ModalRoute.isCurrentOf(context) == false ||
            marks.run(marks.held.value) != group) {
          return;
        }
        final shown = <TimelineMessage>[];
        for (final p in listener.itemPositions.value) {
          if (p.index >= group.length) continue;
          final message = group[p.index].message;
          if (isReadableRow(
            p,
            start: -0.01,
            end: 1.01,
            linked: linked && message.id == id,
          )) {
            shown.add(message);
          }
        }
        if (shown.isNotEmpty) marks.list._readReached(ref, shown, false, clear);
      },
    );
    final colors = context.colors;
    return SafeArea(
      top: false,
      minimum: const EdgeInsets.all(Grid.xxs),
      child: Material(
        color: colors.surface,
        borderRadius: BorderRadius.circular(Radii.extraLarge),
        clipBehavior: Clip.antiAlias,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: min(640.0, MediaQuery.sizeOf(context).height * .78),
          ),
          child: LayoutBuilder(
            builder: (context, size) => Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  margin: const EdgeInsets.symmetric(vertical: Grid.xxs),
                  width: 36,
                  height: 5,
                  decoration: BoxDecoration(
                    color: colors.outlineVariant,
                    borderRadius: BorderRadius.circular(Radii.full),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.only(
                    left: Grid.gutter,
                    right: Grid.xxs,
                    bottom: Grid.xxs,
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: ConstrainedBox(
                          constraints: BoxConstraints(
                            maxHeight: size.maxHeight * .36,
                          ),
                          child: SingleChildScrollView(
                            child: _MarkHeader(marks: marks, group: group),
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: 'Minimized messages',
                        icon: const Icon(BuzzIcons.ellipsis),
                        onPressed: () async {
                          if (await chooseMinimizedMode(
                                context,
                                ref,
                                marks.conversation,
                              ) &&
                              context.mounted &&
                              ModalRoute.isCurrentOf(context) == true) {
                            Navigator.pop(context);
                          }
                        },
                      ),
                      IconButton(
                        tooltip: 'Close',
                        onPressed: () => Navigator.pop(context),
                        icon: const Icon(BuzzIcons.x),
                      ),
                    ],
                  ),
                ),
                Flexible(
                  child: ScrollablePositionedList.builder(
                    key: const ValueKey('minimized-sheet-list'),
                    shrinkWrap: shrinkWrap.value,
                    // A fitting group always starts at zero. Compensate
                    // only for regrouping, not a thread preview resizing.
                    trackCenter: !shrinkWrap.value,
                    preserveVisibleItem:
                        !shrinkWrap.value &&
                        !mapEquals(previousIndices, indices),
                    itemCount: group.length,
                    itemScrollController: controller,
                    findItemIndex: (key) =>
                        key is ValueKey<String> ? indices[key.value] : null,
                    itemPositionsListener: listener,
                    itemKeyBuilder: (i) => ValueKey(group[i].message.id),
                    padding: const EdgeInsets.only(
                      bottom: Grid.sm,
                      left: Grid.xxs,
                      right: Grid.xxs,
                    ),
                    itemBuilder: (context, i) {
                      final entry = group[i];
                      final key = entry.message.id;
                      return Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (i > 0 && key == firstNew)
                            Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: Grid.twelve,
                                vertical: Grid.half,
                              ),
                              child: Row(
                                children: [
                                  Expanded(
                                    child: Divider(color: colors.primary),
                                  ),
                                  const SizedBox(width: Grid.xxs),
                                  Text(
                                    'New',
                                    style: context.textTheme.labelMedium
                                        ?.copyWith(color: colors.primary),
                                  ),
                                ],
                              ),
                            ),
                          _MarkItem(
                            marks: marks,
                            entry: entry,
                            single: single,
                            expandedIds: expandedIds,
                            highlight: linked && key == id,
                          ),
                        ],
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _MarkHeader extends ConsumerWidget {
  const _MarkHeader({required this.marks, required this.group});
  final _Marks marks;
  final List<MainTimelineEntry> group;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final first = group.first.message;
    final start = formatMessageTime(first.createdAt);
    final count = group.length;
    final single = count == 1;
    final unread = ref.watch(
      _markReadStateProvider.select(
        (state) => group.where((e) => marks.unread(state, e.message)).length,
      ),
    );
    final source = single ? _source(ref, first) : null;
    final name = single
        ? _sender(ref, marks, _author(first))
        : '$count minimized messages';
    final detail = single
        ? [
            if (source != null) 'From #${source.name}',
            if (first.minimized!.relay != null)
              '${source == null ? "Sent" : "sent"} through ${watchChannelIdentityLabel(ref, marks.list.channelId, first.pubkey)}',
            start,
          ]
        : [
            '$start – ${formatMessageTime(group.last.message.createdAt)}',
            if (unread > 0) '$unread new',
          ];
    return Row(
      children: [
        if (single) ...[
          _MarkAvatar(message: first, badge: false),
          const SizedBox(width: Grid.twelve),
        ],
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Semantics(
                headingLevel: 2,
                child: Text(
                  name,
                  style: context.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              Text(
                detail.join(' · '),
                style: context.textTheme.bodySmall?.copyWith(
                  fontSize: 13,
                  color: context.colors.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

Channel? _source(WidgetRef ref, TimelineMessage message) {
  final source = message.minimized!.relay?.source;
  if (source == null) return null;
  final channel = ref.watch(channelByIdProvider(source));
  if (channel == null ||
      channel.name.isEmpty ||
      (!channel.isMember && (channel.isPrivate || channel.isDm))) {
    return null;
  }
  return channel;
}

class _MarkAvatar extends ConsumerWidget {
  const _MarkAvatar({required this.message, required this.badge});
  final TimelineMessage message;
  final bool badge;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final author = _author(message);
    final profile = ref.watch(
      userCacheProvider.select((cache) => cache[author]),
    );
    final relay = message.minimized!.relay != null;
    final agent =
        relay ||
        profile?.isAgent == true ||
        ref.watch(
          knownAgentPubkeysProvider.select((agents) => agents.contains(author)),
        );
    return ExcludeSemantics(
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          _UserAvatar(profile: profile, pubkey: author, isAgent: agent),
          if (badge)
            Positioned(
              right: -Grid.half,
              bottom: -Grid.half,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: context.colors.surface,
                  shape: BoxShape.circle,
                ),
                child: Padding(
                  padding: const EdgeInsets.all(Grid.quarter),
                  child: Icon(
                    _markIcon(relay ? MarkKind.relay : MarkKind.title),
                    size: 15,
                    color: context.colors.onSurfaceVariant,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _MarkItem extends HookConsumerWidget {
  const _MarkItem({
    required this.marks,
    required this.entry,
    required this.single,
    required this.expandedIds,
    required this.highlight,
  });
  final _Marks marks;
  final MainTimelineEntry entry;
  final bool single;
  final Set<String> expandedIds;
  final bool highlight;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final message = entry.message;
    final content = message.minimized!;
    final id = message.id;
    final thread = marks.opensThread(entry);
    final expanded = useState(expandedIds.contains(id));
    final mentions = single || expanded.value
        ? _watchMessageMentions(ref, marks.list.channelId, message)
        : null;
    final source = _source(ref, message);
    final unread = ref.watch(
      _markReadStateProvider.select((state) => marks.unread(state, message)),
    );
    final name = _sender(ref, marks, _author(message));
    final replies = entry.summary?.replyCount ?? 0;
    final info = [
      source == null ? name : '$name from #${source.name}',
      formatMessageTime(message.createdAt),
      if (replies > 0 && !(entry.summary?.isCountPending ?? false))
        replies == 1 ? '1 reply' : '$replies replies',
    ].join(' · ');
    final colors = context.colors;
    void tap() {
      if (thread) {
        marks.thread(context, message);
      } else {
        if (expanded.value) {
          expandedIds.remove(id);
        } else {
          expandedIds.add(id);
        }
        expanded.value = !expanded.value;
      }
    }

    return Material(
      key: ValueKey('minimized-item-$id'),
      color: highlight
          ? colors.primary.withValues(alpha: 0.14)
          : Colors.transparent,
      borderRadius: BorderRadius.circular(Radii.row),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (!single)
            Semantics(
              button: true,
              expanded: thread ? null : expanded.value,
              child: InkWell(
                onTap: tap,
                onLongPress: () => marks.actions(context, ref, message),
                autofocus: highlight,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: Grid.twelve,
                    vertical: Grid.xxs,
                  ),
                  child: Row(
                    children: [
                      _MarkAvatar(message: message, badge: true),
                      const SizedBox(width: Grid.twelve),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              _markTitle(ref, marks, message),
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: context.textTheme.bodyLarge?.copyWith(
                                fontSize: 16,
                                height: 1.28,
                                fontWeight: unread
                                    ? FontWeight.w600
                                    : FontWeight.w400,
                              ),
                            ),
                            Text(
                              info,
                              style: context.textTheme.bodySmall?.copyWith(
                                fontSize: 13,
                                color: colors.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: Grid.xxs),
                      Icon(
                        thread
                            ? BuzzIcons.chevronRight
                            : expanded.value
                            ? BuzzIcons.chevronUp
                            : BuzzIcons.chevronDown,
                        color: colors.onSurfaceVariant,
                        size: 18,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          if (mentions != null)
            Padding(
              padding: EdgeInsets.only(
                left: single
                    ? Grid.twelve
                    : Grid.twelve + messageAvatarSize + Grid.twelve,
                right: Grid.twelve,
                bottom: Grid.xxs,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  IdentityLinkChannel(
                    channelId: marks.list.channelId,
                    child: MessageContent(
                      content: content.bodyWithFiles,
                      tags: content.tags,
                      edited: message.edited,
                      marksUnnotified: true,
                      mentionNames: mentions.names,
                      mentionLabels: mentions.labels,
                      agentMentionPubkeys: mentions.agents,
                      recipientTags: message.recipientTags,
                      onMentionTap: (key) => showUserProfileSheet(
                        context,
                        key,
                        names: channelIdentityNamesProvider(
                          marks.list.channelId,
                        ),
                      ),
                      channelNames: ref.watch(channelIdsByNameProvider),
                      onChannelTap: (channel) => openChannelLink(
                        context: context,
                        ref: ref,
                        channelId: channel,
                        currentChannelId: marks.list.channelId,
                      ),
                    ),
                  ),
                  if (message.reactions.isNotEmpty)
                    ReactionRow(
                      combined: true,
                      messageId: id,
                      channelId: marks.list.channelId,
                      reactions: message.reactions,
                      onToggle: (emoji) => toggleReaction(
                        context,
                        ref.container,
                        marks.list.channelId,
                        message,
                        emoji,
                      ),
                      showAddButton:
                          marks.list.isMember && !marks.list.isArchived,
                      onAddReaction: addReactionPickerFor(
                        context: context,
                        channelId: marks.list.channelId,
                        message: message,
                      ),
                    ),
                  if (source != null)
                    TextButton.icon(
                      icon: const Icon(BuzzIcons.externalLink, size: 17),
                      label: Text('Open #${source.name}'),
                      onPressed: () => openChannelLink(
                        context: context,
                        ref: ref,
                        channelId: source.id,
                        currentChannelId: marks.list.channelId,
                      ),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
