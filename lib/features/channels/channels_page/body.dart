part of '../channels_page.dart';

// Top level, so a cached tile's tap holds only the handler ref and its
// channel, not the build that created it.
VoidCallback _tapVia(
  ObjectRef<void Function(Channel)?> handler,
  Channel channel,
) =>
    () => handler.value?.call(channel);

class _ChannelsBody extends StatelessWidget {
  final GlobalKey? optionsKey;
  final Widget? soloSliver;
  final VoidCallback? onInbox;
  final VoidCallback? onSearch;
  final List<Channel>? channels;
  final AsyncValue<List<Channel>> channelsAsync;
  final bool showError;
  final SessionStatus sessionStatus;
  final ValueChanged<bool> onReadyChanged;
  final String? currentPubkey;
  final double topSectionHeight;
  final bool duoPins;
  final bool usesPinnedGradient;
  final ScrollController scrollController;
  final Future<void> Function() onRefresh;
  final Future<void> Function(Channel channel) onSelectChannel;
  final ChannelUnreadsPageBuilder unreadsPageBuilder;
  final ConversationStepperSlot? stepper;

  const _ChannelsBody({
    this.soloSliver,
    this.optionsKey,
    required this.onInbox,
    required this.onSearch,
    required this.channels,
    required this.channelsAsync,
    required this.showError,
    required this.sessionStatus,
    required this.onReadyChanged,
    required this.currentPubkey,
    required this.topSectionHeight,
    required this.duoPins,
    required this.usesPinnedGradient,
    required this.scrollController,
    required this.onRefresh,
    required this.onSelectChannel,
    required this.unreadsPageBuilder,
    this.stepper,
  });

  @override
  Widget build(BuildContext context) {
    final inbox = Semantics(
      label: 'Activity',
      button: true,
      onTap: onInbox,
      excludeSemantics: true,
      child: InkWell(
        borderRadius: BorderRadius.circular(Radii.md),
        onTap: onInbox,
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: _kChannelSectionInset,
            vertical: _kChannelRowVerticalPadding,
          ),
          child: Row(
            children: [
              SizedBox(
                width: _kChannelLeadingWidth,
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Icon(
                    BuzzIcons.bell,
                    size: _kChannelIconSize,
                    color: navigationPrimaryForeground(context),
                  ),
                ),
              ),
              const SizedBox(width: _kChannelLabelGap),
              Expanded(
                child: Text(
                  'Activity',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: navigationSectionTextStyle.copyWith(
                    fontSize: 17,
                    height: 22 / 17,
                    color: navigationPrimaryForeground(context),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    final barHeight = topSectionHeight;
    final loadedChannels = channels;
    final loading = loadedChannels == null && !showError;
    final content = showError && channelsAsync.hasError
        ? Padding(
            padding: EdgeInsets.only(top: barHeight),
            child: _ErrorView(error: channelsAsync.error!, onRetry: onRefresh),
          )
        : loadedChannels == null
        ? const SizedBox.shrink()
        : BeeRefreshIndicator(
            edgeOffset: barHeight,
            onRefresh: onRefresh,
            child: CustomScrollView(
              controller: scrollController,
              // Transparent list gaps must remain hit-testable so a new drag
              // can interrupt ballistic scrolling. The app bar is painted
              // later and retains its community and profile controls.
              hitTestBehavior: HitTestBehavior.translucent,
              slivers: [
                _SliverChannelsList(
                  duoPins: duoPins,
                  optionsKey: optionsKey,
                  headerHeight: barHeight,
                  inbox: onInbox == null ? null : inbox,
                  onSearch: onSearch,
                  usesPinnedGradient: usesPinnedGradient,
                  channels: loadedChannels,
                  currentPubkey: currentPubkey,
                  onSelectChannel: onSelectChannel,
                  unreadsPageBuilder: unreadsPageBuilder,
                  soloSliver: soloSliver,
                  stepper: stepper,
                ),
                SliverToBoxAdapter(
                  child: SizedBox(height: MediaQuery.paddingOf(context).bottom),
                ),
              ],
            ),
          );

    final reveal = SkeletonReveal(
      onReadyChanged: onReadyChanged,
      loading: loading,
      loadingSemanticsKey: const Key('channels-connection-skeleton'),
      loadingLabel: switch (sessionStatus) {
        SessionStatus.connecting => 'Connecting',
        SessionStatus.reconnecting => 'Reconnecting',
        _ => 'Loading',
      },
      shimmerEnabled: sessionStatus != SessionStatus.disconnected,
      skeleton: _ChannelsSkeleton(
        channels: loadedChannels,
        topInset:
            barHeight + (onInbox != null && loadedChannels == null ? 56 : 0),
      ),
      content: content,
    );
    return Stack(
      children: [
        reveal,
        if (onInbox != null &&
            (loadedChannels == null || (showError && channelsAsync.hasError)))
          Positioned(top: barHeight, left: 0, right: 0, child: inbox),
      ],
    );
  }
}

class _SliverChannelsList extends HookConsumerWidget {
  final List<Channel> channels;
  final String? currentPubkey;
  final Future<void> Function(Channel channel) onSelectChannel;
  final ChannelUnreadsPageBuilder unreadsPageBuilder;

  /// Home's Solo chats, rendered at the Solo section's place in the order.
  /// Without it, Solo chats stay out of this list.
  final GlobalKey? optionsKey;
  final Widget? soloSliver;
  final ConversationStepperSlot? stepper;

  final bool duoPins;
  final bool usesPinnedGradient;
  final double headerHeight;
  final Widget? inbox;
  final VoidCallback? onSearch;

  const _SliverChannelsList({
    required this.duoPins,
    required this.usesPinnedGradient,
    required this.headerHeight,
    this.inbox,
    this.onSearch,
    required this.channels,
    required this.currentPubkey,
    required this.onSelectChannel,
    required this.unreadsPageBuilder,
    this.soloSliver,
    this.optionsKey,
    this.stepper,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final readState = ref.watch(readStateProvider);
    final sectionsState = ref.watch(channelSectionsProvider);
    final layout = ref.watch(sidebarLayoutProvider);
    final legacySoloIds = ref.watch(
      meGroupsProvider.select((g) => g.value?.channels ?? const <String>[]),
    );
    final mutesState = ref.watch(channelMutesProvider);
    final mutedChannelIds = {
      for (final entry in mutesState.store.channels.entries)
        if (entry.value.muted) entry.key,
    };
    final starsState = ref.watch(channelStarsProvider);
    final starredChannelIds = {
      for (final entry in starsState.store.channels.entries)
        if (entry.value.starred) entry.key,
    };
    bool isSoloRow(Channel channel) => channel.isSoloChat(legacySoloIds);
    // Team conversations own this list's read-state seeding and highlights;
    // Solo rows keep Solo's own unread tracking.
    final visibleChannels = channels
        .where(
          (channel) =>
              channel.isMember && !channel.isArchived && !isSoloRow(channel),
        )
        .toList();
    final soloChannels = soloSliver == null
        ? const <Channel>[]
        : channels
              .where((c) => c.isMember && !c.isArchived && isSoloRow(c))
              .toList();
    final display = optionsKey == null
        ? const MessagesDisplay(messages: false)
        : ref.watch(messagesDisplayProvider);
    // A quick filter narrows the list in place; rows stay in their sections.
    final quick = useState(_QuickFilter.all);
    final project = useState<String?>(null);
    // A project chip whose project is gone resets to All, so it doesn't
    // return on its own if the project comes back.
    final projectGone =
        quick.value == _QuickFilter.project &&
        !layout.sectionKeys.contains(project.value);
    useEffect(() {
      if (projectGone) {
        quick.value = _QuickFilter.all;
        project.value = null;
      }
      return null;
    }, [projectGone]);
    final quickFilter = !display.messages || projectGone
        ? _QuickFilter.all
        : quick.value;
    final filtered = quickFilter != _QuickFilter.all;
    final pinned = soloSliver == null
        ? null
        : ref.watch(channelPinsProvider).store.channels;
    final pins = [...soloChannels, ...visibleChannels]
        .where(
          (c) =>
              pinned?[c.id]?.enabled == true &&
              (!display.messages || !mutedChannelIds.contains(c.id)),
        )
        .toList();
    final pinnedIds = {for (final channel in pins) channel.id};
    // Place each row once, as desktop's sidebar does: Starred, then its
    // workspace, then its home section. Mobile doesn't show forums.
    final sectionKeyOf = <String, String>{};
    final buckets = <String, List<Channel>>{};
    for (final channel in [...visibleChannels, ...soloChannels]) {
      if (!channel.isStream && !channel.isDm) continue;
      final solo = isSoloRow(channel);
      final key = layout.sectionKeyFor(
        channel.id,
        starred: starredChannelIds.contains(channel.id),
        home: solo
            ? 'solo'
            : channel.isDm
            ? 'dms'
            : 'channels',
      );
      sectionKeyOf[channel.id] = key;
      // Solo's own section lists its chats itself.
      if (key != 'solo') (buckets[key] ??= []).add(channel);
    }
    final unsortedDms = buckets['dms'] ?? const <Channel>[];
    // Rebuild only when the DM order changes, not for every profile fetch.
    final dmOrder = ref.watch(
      identityNameSourcesProvider.select(
        (names) => [
          for (final channel in sortDmChannelsByDisplayLabel(
            unsortedDms,
            currentPubkey: currentPubkey,
            names: names,
          ))
            channel.id,
        ].join('\u0000'),
      ),
    );
    final dmRank = {
      for (final (index, id) in dmOrder.split('\u0000').indexed) id: index,
    };
    final dmChannels = unsortedDms.toList()
      ..sort((a, b) => dmRank[a.id]!.compareTo(dmRank[b.id]!));

    final sortState = ref.watch(channelSortProvider);
    final filters = ref.watch(channelFilterProvider);
    // The list reads only the store. A resume refresh notifies busy and
    // settle and replaces the store with an equal one.
    useListenableSelector(filters, () => filters?.store.encoded);
    final selectedChannel = useState<String?>(null);
    final clock = useState(0);
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final activity = <String, AsyncValue<int?>>{};

    var nextExpiry = 0;
    for (final MapEntry(key: id, value: key) in sectionKeyOf.entries) {
      final group = sidebarGroupKey(key);
      if (display.modeFor(filters?.store, group) != ChannelFilterMode.active) {
        continue;
      }
      final evidence = ref.watch(
        display.explicitlyActive(filters?.store, group)
            ? channelFilterActivityProvider(id)
            : cachedChannelFilterActivityProvider(id),
      );
      activity[id] = evidence;
      // Solo uses the same evidence and handles its own row expiry.
      if (key == 'solo') continue;
      final at = evidence.asData?.value;
      if (at == null) continue;
      final expiry = at + display.windowFor(filters?.store, group);
      if (expiry > now && (nextExpiry == 0 || expiry < nextExpiry)) {
        nextExpiry = expiry;
      }
    }
    useEffect(() {
      if (nextExpiry == 0) return null;
      final timer = Timer(
        Duration(seconds: nextExpiry - now),
        () => clock.value++,
      );
      return timer.cancel;
    }, [nextExpiry, clock.value]);
    Future<void> openFilteredChannel(Channel channel) async {
      selectedChannel.value = channel.id;
      try {
        await onSelectChannel(channel);
      } finally {
        if (context.mounted) selectedChannel.value = null;
      }
    }

    final initialSeedComplete = useState(false);
    final seededPubkey = useRef<String?>(null);
    final seedCompleteForPubkey =
        seededPubkey.value == readState.pubkey && initialSeedComplete.value;

    useEffect(() {
      if (!readState.isReady) {
        return null;
      }

      return deferReadStateUpdate(context, () {
        if (seededPubkey.value != readState.pubkey) {
          seededPubkey.value = readState.pubkey;
          initialSeedComplete.value = false;
        }

        if (initialSeedComplete.value) {
          return;
        }

        final seeds = <String, int>{};
        for (final channel in visibleChannels) {
          if (readState.contexts.containsKey(channel.id)) {
            continue;
          }

          final lastMessageAt = dateTimeToUnixSeconds(channel.lastMessageAt);
          if (lastMessageAt != null) {
            seeds[channel.id] = lastMessageAt;
          }
        }
        // Captured now; applied once synced read state loads, since a
        // missing mark is unknown until then.
        ref.read(readStateProvider.notifier).seedContextsRead(seeds);
        initialSeedComplete.value = true;
      });
    }, [readState.isReady, readState.pubkey, visibleChannels]);

    final highlights = computeChannelListHighlights(
      channels: visibleChannels,
      readState: readState,
      channelsNotifier: ref.read(channelsProvider.notifier),
    );
    bool seeded(String channelId) =>
        seedCompleteForPubkey ||
        readState.effectiveTimestamp(channelId) != null;
    final locallyForcedChannelIds = readState.locallyForcedChannelIds;
    final unreadChannelIds = highlights.unread
        .where((id) => seeded(id) || locallyForcedChannelIds.contains(id))
        .toSet();
    final rowUnreadChannelIds = unreadChannelIds.intersection(
      highlights.rowUnread,
    );
    final attentionChannelIds = highlights.attention.where(seeded).toSet();
    // Solo rows show Solo's own unread state; filters must agree with it.
    final soloUnreadIds = soloSliver == null
        ? const <String>{}
        : ref.watch(meUnreadChannelIdsProvider);

    final targets = display.messages
        ? ref.watch(messagesActivityTargetsProvider)
        : const <String, MessagesActivityTarget>{};
    final activityRows = <Channel>[];
    const activityKey = 'activity-Unread';
    final promotedIds = <String>{};
    if (display.messages) {
      for (final channel in [...visibleChannels, ...soloChannels]) {
        final id = channel.id;
        if (!sectionKeyOf.containsKey(id)) continue;
        final unreadSession =
            soloUnreadIds.contains(id) ||
            (channel.isDm && unreadChannelIds.contains(id));
        if (!targets.containsKey(id) &&
            (!unreadSession || mutedChannelIds.contains(id))) {
          continue;
        }
        activityRows.add(channel);
        promotedIds.add(id);
      }
      int activityAt(Channel channel) =>
          targets[channel.id]?.at ??
          dateTimeToUnixSeconds(channel.lastMessageAt) ??
          0;
      activityRows.sort((a, b) {
        final time = activityAt(b).compareTo(activityAt(a));
        return time == 0 ? a.id.compareTo(b.id) : time;
      });
    }

    final liveSectionIds = [for (final s in layout.sections) s.id];
    // Desktop's unified sort record is read-only here.
    ValueChanged<ChannelSortMode>? sortSetter(String groupKey) =>
        sortState.editable
        ? (mode) => ref
              .read(channelSortProvider.notifier)
              .setSortModeFor(groupKey, mode, liveSectionIds: liveSectionIds)
        : null;

    final collapseProvider = collapsedSectionsProvider(
      ref.watch(collapsedSectionKeyProvider),
    );
    final collapsed = ref.watch(collapseProvider);
    bool sectionExpanded(String key) => !collapsed.contains(key);

    Future<void> toggleSection(String key) async {
      try {
        await ref.read(collapseProvider.notifier).toggle(key);
      } catch (_) {
        if (context.mounted) {
          ScaffoldMessenger.maybeOf(context)?.showSnackBar(
            const SnackBar(content: Text('Could not save sidebar preference.')),
          );
        }
      }
    }

    bool visible(String group, Channel channel) {
      // Pins and the Unread section only show under All, so their rows only
      // leave their own sections there.
      if (display.messages &&
          ((!filtered &&
                  (pinnedIds.contains(channel.id) ||
                      promotedIds.contains(channel.id))) ||
              mutedChannelIds.contains(channel.id))) {
        return false;
      }
      final evidence = activity[channel.id];
      return channelMatchesFilter(
        mode: display.modeFor(filters?.store, group),
        unread: isSoloRow(channel)
            ? soloUnreadIds.contains(channel.id)
            : rowUnreadChannelIds.contains(channel.id) ||
                  attentionChannelIds.contains(channel.id),
        activitySeconds: evidence?.asData?.value,
        activityKnown: evidence?.asData != null,
        nowSeconds: now,
        windowSeconds: display.windowFor(filters?.store, group),
        selected: selectedChannel.value == channel.id,
      );
    }

    // Only the team sections record can be edited, and only until desktop's
    // unified workspaces exist. The mobile display order is stored separately.
    final teamSections = sectionsState.editable
        ? (sectionsState.store.sections.toList()
            ..sort((a, b) => a.order.compareTo(b.order)))
        : const <ChannelSection>[];
    final teamSectionIds = {for (final s in teamSections) s.id};
    // A Team workspace's layout ID differs from its section ID when a Solo
    // project shares that ID.
    String? teamIdOf(String key) => switch (layout.section(key.substring(6))) {
      WorkspaceSection(:final teamId?) when teamSectionIds.contains(teamId) =>
        teamId,
      _ => null,
    };
    // A tile whose inputs are unchanged reuses its widget, so a message in
    // another channel doesn't rebuild it. Reused tiles tap through refs to the
    // latest handlers, so they never run a stale one. Rows whose channel left
    // the list are dropped, which bounds the cache by the current list.
    final tileCache = useRef(<(String, bool), (Channel, Object, Widget)>{});
    tileCache.value.removeWhere((key, _) => !sectionKeyOf.containsKey(key.$1));
    final openLatest = useRef(openFilteredChannel)..value = openFilteredChannel;
    final activityLatest = useRef<void Function(Channel)?>(null);
    Widget row(
      Channel channel,
      String key, [
      VoidCallback? onTap,
      bool activity = false,
    ]) {
      final unreadCount = targets[channel.id]?.unreadCount ?? 0;
      if (isSoloRow(channel)) {
        return SoloChatTile(
          key: ValueKey(channel.id),
          channel: channel,
          hasActivityTarget: targets.containsKey(channel.id),
          inUnreadSection: activity,
          unreadCount: unreadCount,
          onTap:
              onTap ??
              (activity ? () => activityLatest.value?.call(channel) : null),
        );
      }
      final inputs = (
        unreadCount: unreadCount,
        isUnread: unreadChannelIds.contains(channel.id),
        boldUnread: activity || rowUnreadChannelIds.contains(channel.id),
        hasAttention: attentionChannelIds.contains(channel.id),
        hasActivityTarget: targets.containsKey(channel.id),
        isMuted: mutedChannelIds.contains(channel.id),
        currentPubkey: currentPubkey,
        sectionId: key.startsWith('group:') ? teamIdOf(key) : null,
      );
      Widget tile(VoidCallback onTap) => _ChannelTile(
        key: ValueKey(channel.id),
        channel: channel,
        unreadCount: inputs.unreadCount,
        isUnread: inputs.isUnread,
        boldUnread: inputs.boldUnread,
        hasAttention: inputs.hasAttention,
        hasActivityTarget: inputs.hasActivityTarget,
        isMuted: inputs.isMuted,
        currentPubkey: inputs.currentPubkey,
        onTap: onTap,
        sectionId: inputs.sectionId,
      );
      if (onTap != null) return tile(onTap);
      final cacheKey = (channel.id, activity);
      if (tileCache.value[cacheKey] case (
        final c,
        final i,
        final widget,
      ) when identical(c, channel) && i == inputs) {
        return widget;
      }
      final widget = tile(
        _tapVia(activity ? activityLatest : openLatest, channel),
      );
      tileCache.value[cacheKey] = (channel, inputs, widget);
      return widget;
    }

    // [layoutId] keys the workspace's saved filter; it differs from the Team
    // section's ID when a Solo project shares that ID.
    _SectionEdits editsFor(ChannelSection section, String layoutId) => (
      onRename: () async {
        final config = ref.read(relayConfigProvider);
        final edit = await showSectionRenameEditor(context, section);
        if (!context.mounted || edit == null) return;
        final current = ref.read(relayConfigProvider);
        if (current.storedOrigin != config.storedOrigin ||
            current.nsec != config.nsec) {
          return;
        }
        ref
            .read(channelSectionsProvider.notifier)
            .renameSection(
              section.id,
              edit.name == section.name.trim() ? null : edit.name,
              icon: edit.icon == section.icon ? null : edit.icon,
            );
      },
      onDelete: () async {
        final account = ref.read(mobileSectionOrderKeyProvider);
        final confirmed = await showBuzzDialog<bool>(
          context: context,
          builder: (_) => AlertDialog(
            title: Text('Delete "${section.name}"?'),
            content: const Text(
              'Channels in this section will move back to the main list.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('Cancel'),
              ),
              TextButton(
                onPressed: () => Navigator.pop(context, true),
                child: Text(
                  'Delete',
                  style: TextStyle(color: context.colors.error),
                ),
              ),
            ],
          ),
        );
        // Desktop can lock legacy edits while the confirmation is open; the
        // section and its saved filter then both stay.
        if (confirmed == true &&
            context.mounted &&
            ref.read(mobileSectionOrderKeyProvider) == account &&
            ref.read(channelSectionsProvider).editable) {
          // Local section removal must work without filter-read/write
          // authority. Cleanup is optional for this never-reused ID.
          ref.read(channelSectionsProvider.notifier).deleteSection(section.id);
          try {
            await filters?.clearDeletedSection(layoutId);
          } catch (_) {
            if (context.mounted) {
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(
                  content: Text(
                    'Section deleted. Its saved filter could not be cleared.',
                  ),
                ),
              );
            }
          }
        }
      },
    );

    void openChat(Channel channel) {
      if (!context.mounted) return;
      isSoloRow(channel)
          ? openConversationPane(
              context,
              channel.id,
              (_) => ChannelDetailPage(
                channel: channel,
                personalChat: channel.isPersonalChat(
                  currentPubkey,
                  legacySoloIds,
                ),
              ),
            )
          : openFilteredChannel(channel);
    }

    Widget buildDetail(Channel channel) => isSoloRow(channel)
        ? ChannelDetailPage(
            channel: channel,
            personalChat: channel.isPersonalChat(currentPubkey, legacySoloIds),
          )
        : ChannelDetailPage(
            channel: channel,
            placement: ChannelRoutePlacement.ordinary,
          );

    Future<void> openActivity(Channel channel) async {
      final target = targets[channel.id];
      if (target == null) {
        openChat(channel);
        return;
      }
      if (target.unreadCount > 1) {
        Widget buildUnreads(BuildContext _) => CoveredRouteKeyboardInsets(
          child: unreadsPageBuilder(
            channelId: channel.id,
            channelPageBuilder: (_) => buildDetail(channel),
          ),
        );
        final pane = ConversationPaneScope.maybeOf(context);
        if (pane != null) {
          pane.open(channel.id, buildUnreads, reopen: true);
        } else {
          await Navigator.of(
            context,
          ).push(MaterialPageRoute<void>(builder: buildUnreads));
        }
        return;
      }
      final hasPane = ConversationPaneScope.maybeOf(context) != null;
      openConversationPane(
        context,
        channel.id,
        (_) => ChannelDetailPage(
          channel: channel,
          placement: isSoloRow(channel)
              ? ChannelRoutePlacement.lookup
              : ChannelRoutePlacement.ordinary,
          personalChat: channel.isPersonalChat(currentPubkey, legacySoloIds),
          initialMessageId: target.messageId,
          initialThreadRootId: target.threadHeadId,
          initialThreadRouteBehavior: hasPane
              ? InitialThreadRouteBehavior.push
              : InitialThreadRouteBehavior.replaceCurrentRoute,
        ),
        reopen: true,
      );
    }

    activityLatest.value = openActivity;

    List<Channel> orderedRows(String key) {
      final mode = display.sortFor(sortState.store, sidebarGroupKey(key));
      // DMs default to the display-label alphabetical order (labels can
      // differ from channel names); Recent mode reorders by last message.
      return key == 'dms' && mode == ChannelSortMode.alpha
          ? dmChannels
          : sortChannelsForList(buckets[key] ?? const <Channel>[], mode);
    }

    // Under a chip a section lists every row its View settings show,
    // expanded whatever its collapsed state, and the list and Next Unread
    // read the same rows.
    final chipRows = <String, List<Channel>>{};
    List<Channel> chipRowsFor(String key) => chipRows[key] ??= orderedRows(
      key,
    ).where((c) => visible(sidebarGroupKey(key), c)).toList();
    bool expandedFor(String key) => filtered || sectionExpanded(key);
    VoidCallback? toggleFor(String key) =>
        filtered ? null : () => toggleSection(key);
    // Chip rows already passed the View settings.
    bool Function(Channel) visibleIn(String group) =>
        filtered ? (_) => true : (c) => visible(group, c);

    Widget? sectionFor(String key) {
      final rows = buckets[key] ?? const <Channel>[];
      final group = sidebarGroupKey(key);
      ChannelSortMode mode() => display.sortFor(sortState.store, group);
      if (key == 'solo') return soloSliver;
      final channels = filtered ? chipRowsFor(key) : orderedRows(key);
      final previewLimit = filtered
          ? null
          : display.limitFor(filters?.store, group);
      if (key == 'starred' || key == 'channels' || key == 'dms') {
        if (key == 'starred' && rows.isEmpty) return null;
        return _ChannelSection(
          key: ValueKey(key),
          title: switch (key) {
            'starred' => 'Favorites',
            'channels' => 'Team',
            _ => 'Direct messages',
          },
          group: group,
          expanded: expandedFor(key),
          onToggle: toggleFor(key),
          channels: channels,
          isVisible: visibleIn(group),
          buildRow: (c, [onTap]) => row(c, key, onTap),
          buildDetail: buildDetail,
          previewLimit: previewLimit,
          emptyLabel: switch (key) {
            'channels' => 'No stream channels yet',
            'dms' => 'No direct messages yet',
            _ => '',
          },
          sortMode: mode(),
          onSortModeChange: sortSetter(group),
        );
      }
      final section = layout.section(key.substring(6));
      if (section == null) return null;
      final teamId = teamIdOf(key);
      final team = teamSections.where((s) => s.id == teamId).firstOrNull;
      return _CustomChannelSection(
        key: ValueKey(section.id),
        section: section,
        channels: channels,
        isVisible: visibleIn(group),
        buildRow: (c, [onTap]) => row(c, key, onTap),
        buildDetail: buildDetail,
        previewLimit: previewLimit,
        expanded: expandedFor(key),
        onToggle: toggleFor(key),
        edits: team == null ? null : editsFor(team, section.id),
        sortMode: mode(),
        onSortModeChange: sortSetter(group),
      );
    }

    final pinsCard = soloSliver != null && pins.isNotEmpty
        ? _HomePinsSection(
            duoPins: duoPins,
            pins: pins,
            onLongPress: (channel) {
              if (isSoloRow(channel)) {
                SoloChatTile.showActions(context, channel, currentPubkey);
                return;
              }
              final key = sectionKeyOf[channel.id];
              showChannelDetailsSheet(
                context: context,
                channel: channel,
                currentPubkey: currentPubkey,
                isUnread:
                    unreadChannelIds.contains(channel.id) ||
                    attentionChannelIds.contains(channel.id),
                sectionId: key != null && key.startsWith('group:')
                    ? teamIdOf(key)
                    : null,
              );
            },
            currentPubkey: currentPubkey,
            onOpen: (channel) => openPinnedConversation(
              context,
              channel.id,
              (_) => buildDetail(channel),
            ),
          )
        : null;
    final keys = layout.sectionKeys.where((key) => key != 'forums').toList();
    final orderKey = ref.watch(mobileSectionOrderKeyProvider);
    final saved = orderKey == null
        ? const <String>[]
        : ref.watch(mobileSectionOrderProvider(orderKey)).value ??
              const <String>[];
    final labels = <String, String>{};
    // Unreads shows exactly the Unread section All shows on top.
    final activityShown =
        activityRows.isNotEmpty &&
        (quickFilter == _QuickFilter.all ||
            quickFilter == _QuickFilter.unreads);
    bool sectionShown(String key) => switch (quickFilter) {
      _QuickFilter.all => true,
      _QuickFilter.unreads => false,
      _QuickFilter.favorites => key == 'starred' && chipRowsFor(key).isNotEmpty,
      _QuickFilter.project =>
        key == project.value && chipRowsFor(key).isNotEmpty,
    };
    bool exists(String key) => key == 'solo'
        ? soloSliver != null
        : !key.startsWith('group:') || layout.section(key.substring(6)) != null;
    final sections = <Widget>[
      if (!filtered) ?pinsCard,
      if (activityShown)
        _ChannelSection(
          key: const ValueKey(activityKey),
          title: 'Unread',
          group: activityKey,
          expanded: expandedFor(activityKey),
          onToggle: toggleFor(activityKey),
          channels: activityRows,
          isVisible: (_) => true,
          buildRow: (channel, [onTap]) =>
              row(channel, sectionKeyOf[channel.id]!, onTap, true),
          buildDetail: buildDetail,
          previewLimit: null,
          emptyLabel: '',
        ),
    ];
    for (final key in resolveMobileSectionOrder(keys, saved)) {
      if (!exists(key)) continue;
      labels[key] = switch (key) {
        'starred' => 'Favorites',
        'solo' => 'Solo',
        'channels' => 'Team',
        'dms' => 'Direct messages',
        _ => layout.section(key.substring(6))!.name,
      };
      // A section the chip hides is never built.
      if (!sectionShown(key) || buckets[key]?.isEmpty == true) continue;
      if (sectionFor(key) case final section?) sections.add(section);
    }
    // Option+Arrow steps through the rows each section shows, in order, as
    // desktop's sidebar does. A pin with an activity row is visited there.
    List<Channel> shownRows(String key) {
      if (key == 'solo' ||
          !exists(key) ||
          !sectionShown(key) ||
          !expandedFor(key)) {
        return const [];
      }
      if (filtered) return chipRowsFor(key);
      final group = sidebarGroupKey(key);
      final rows = orderedRows(key);
      final matching = rows.where((c) => visible(group, c));
      return matching
          .take(display.limitFor(filters?.store, group) ?? rows.length)
          .toList();
    }

    bool step({required bool forward, required bool unreadOnly}) {
      if (!context.mounted) return false;
      final pane = ConversationPaneScope.maybeOf(context);
      final visibleActivity = activityShown && expandedFor(activityKey)
          ? activityRows
          : const <Channel>[];
      final activityIds = visibleActivity.map((c) => c.id).toSet();
      final rows = [
        if (!filtered)
          for (final pin in pins)
            if (!activityIds.contains(pin.id)) pin,
        ...visibleActivity,
        for (final key in resolveMobileSectionOrder(keys, saved))
          ...shownRows(key),
      ];
      final selected = rows.indexWhere((c) => c.id == pane?.selectedId);
      // Unread as the sidebar's Unread filter counts it.
      bool eligible(Channel channel) =>
          !unreadOnly ||
          promotedIds.contains(channel.id) ||
          (isSoloRow(channel)
              ? soloUnreadIds.contains(channel.id)
              : rowUnreadChannelIds.contains(channel.id) ||
                    attentionChannelIds.contains(channel.id));
      for (var offset = 1; offset <= rows.length; offset++) {
        final start = selected < 0 ? (forward ? -1 : rows.length) : selected;
        final index = (start + (forward ? offset : -offset)) % rows.length;
        final channel = rows[index];
        if (channel.id == pane?.selectedId) return false;
        if (eligible(channel)) {
          if (activityIds.contains(channel.id)) {
            openActivity(channel);
          } else {
            openChat(channel);
          }
          return true;
        }
      }
      return false;
    }

    stepper?.step = step;
    final lastStep = useRef<ConversationStep?>(null)..value = step;
    // A key pressed after the list goes away steps nowhere and stays with the
    // focused widget.
    useEffect(
      () => () {
        final slot = stepper;
        if (slot != null && slot.step == lastStep.value) slot.step = null;
      },
      [stepper],
    );
    final empty = sectionKeyOf.isEmpty && layout.sections.isEmpty;
    // Align the start of the flat list with the bottom of the expanded
    // native title. The first section spacer then sits below the title.
    // Search and the chips lead whenever they show, so they hold their place
    // whatever the list below them holds.
    final nativeMessages =
        optionsKey != null && defaultTargetPlatform == TargetPlatform.iOS;
    final noticeVisible = readState.syncFailed || readState.syncUnsupported;
    final leadsWithControls = onSearch != null || display.messages;
    final headingInset =
        nativeMessages &&
            (leadsWithControls ||
                (inbox == null && !noticeVisible && sections.isNotEmpty))
        ? 25.0 - Grid.xxs
        : 0.0;
    final paneInsets = duoPins ? duoContentInsetsOf(context) : EdgeInsets.zero;
    Widget inset(Widget sliver) => paneInsets == EdgeInsets.zero
        ? sliver
        : SliverPadding(padding: paneInsets, sliver: sliver);
    Widget bucket(Widget section) => section is _HomePinsSection && duoPins
        ? section
        : inset(soloSliver == null ? section : _homeBucket(context, section));
    final inventory = SliverMainAxisGroup(
      slivers: [
        if (empty) ...[
          if (pinsCard != null) bucket(pinsCard),
          if (soloSliver != null) inset(soloSliver!),
          inset(const SliverToBoxAdapter(child: _EmptyState())),
        ],
        if (!empty && sections.isEmpty && filtered)
          inset(
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.all(Grid.md),
                child: Text(
                  switch (quickFilter) {
                    _QuickFilter.unreads => "You're all caught up",
                    _QuickFilter.favorites => 'No favorites yet',
                    _ => 'Nothing here yet',
                  },
                  textAlign: TextAlign.center,
                  style: context.textTheme.bodyMedium?.copyWith(
                    color: context.colors.onSurfaceVariant,
                  ),
                ),
              ),
            ),
          ),
        if (!empty)
          for (final (index, section) in sections.indexed) ...[
            if (index > 0 && sections[index - 1] is! _HomePinsSection)
              const SliverToBoxAdapter(child: SizedBox(height: Grid.xxs)),
            bucket(section),
          ],
      ],
    );
    Widget content = inventory;
    if (optionsKey != null) {
      if (showMessagesLayoutBounds) {
        content = DecoratedSliver(
          position: DecorationPosition.foreground,
          decoration: _MessagesAlignmentGuides(
            inset: MessagesSectionOptions.messagesGutter(context),
          ),
          sliver: content,
        );
      }
      content = MessagesSectionOptions(key: optionsKey, child: content);
    }
    content = SliverMainAxisGroup(
      slivers: [
        SliverToBoxAdapter(
          child: SizedBox(
            height: (headerHeight - headingInset).clamp(0.0, headerHeight),
          ),
        ),
        if (onSearch case final search?)
          inset(
            SliverToBoxAdapter(child: _MessagesSearchButton(onPressed: search)),
          ),
        // Chips sit below search so Search stays reachable wherever the
        // list shows, including a folded Duo.
        if (display.messages)
          inset(
            SliverToBoxAdapter(
              child: _QuickFilterBar(
                selected: quickFilter,
                projects: {
                  for (final key in keys)
                    if (key.startsWith('group:'))
                      if (layout.section(key.substring(6)) case final section?)
                        key: section.name,
                },
                project: project.value,
                onSelected: (filter, projectKey) {
                  quick.value = filter;
                  if (projectKey != null) project.value = projectKey;
                },
              ),
            ),
          ),
        inset(const SliverToBoxAdapter(child: _ReadStateSyncNotice())),
        if (inbox != null)
          SliverPadding(
            padding: paneInsets + const EdgeInsets.only(top: Grid.twelve),
            sliver: SliverToBoxAdapter(child: inbox),
          ),
        if (usesPinnedGradient)
          content
        else
          DecoratedSliver(
            decoration: BoxDecoration(
              color: context.colors.surface,
              borderRadius: const BorderRadius.vertical(
                top: Radius.circular(Radii.dialog),
              ),
            ),
            sliver: content,
          ),
      ],
    );
    if (orderKey == null) return content;
    return SectionOrderScope(
      labels: labels,
      sectionIds: {
        for (final key in labels.keys.where((k) => k.startsWith('group:')))
          key: ?teamIdOf(key),
      },
      edit: (key, section, remove) async {
        final actions = editsFor(section, key.substring(6));
        await (remove ? actions.onDelete : actions.onRename)();
      },
      defaultOrder: keys,
      storageKey: orderKey,
      child: content,
    );
  }
}

class _MessagesSearchButton extends StatelessWidget {
  const _MessagesSearchButton({required this.onPressed});

  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final foreground = context.colors.onSurfaceVariant;
    final surface = defaultTargetPlatform != TargetPlatform.iOS
        ? navigationSearchSurface(context)
        : context.colors.brightness == Brightness.light
        ? lightColorScheme.surfaceContainerLow
        : darkColorScheme.surfaceContainerHigh;
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: Grid.gutter,
        vertical: Grid.xxs,
      ),
      child: Semantics(
        button: true,
        child: Material(
          color: surface,
          shape: const StadiumBorder(),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onPressed,
            child: Container(
              constraints: const BoxConstraints(
                minHeight: buzzNavigationActionSize,
              ),
              padding: const EdgeInsets.only(right: Grid.gutter),
              child: Row(
                children: [
                  SizedBox(
                    width: buzzNavigationActionSize,
                    child: Icon(BuzzIcons.search, size: 22, color: foreground),
                  ),
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: Grid.xxs),
                      child: Text(
                        'Search...',
                        semanticsLabel: 'Open search',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: searchInputTextStyle.copyWith(color: foreground),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Says when unread status is not syncing with other devices: retries on tap
/// while connected, says it resumes on reconnect while offline, or, once the
/// relay refused read state for the session, says how to recover.
class _ReadStateSyncNotice extends ConsumerWidget {
  const _ReadStateSyncNotice();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final (:failed, :unsupported) = ref.watch(
      readStateProvider.select(
        (state) =>
            (failed: state.syncFailed, unsupported: state.syncUnsupported),
      ),
    );
    final online = ref.watch(
      relaySessionProvider.select(
        (session) => session.status == SessionStatus.connected,
      ),
    );
    // Unsupported outlasts unrelated successes: marks stay unsendable until
    // a new session, so it does not depend on the current error.
    if (!failed && !unsupported) return const SizedBox.shrink();
    final text = Text(
      unsupported
          ? 'Unread status can’t sync with your other devices right now. Sign in again or restart Buzz to try again.'
          : online
          ? 'Unread status isn’t syncing with your other devices. Tap to retry.'
          // Reconnecting resyncs read state on its own.
          : 'Unread status isn’t syncing with your other devices. It will retry when you’re back online.',
      style: context.textTheme.bodySmall?.copyWith(
        color: context.colors.onSurfaceVariant,
      ),
    );
    if (unsupported || !online) {
      return Padding(
        key: const Key('read-state-sync-notice'),
        padding: const EdgeInsets.fromLTRB(
          Grid.gutter,
          Grid.xs,
          Grid.gutter,
          0,
        ),
        child: Padding(padding: const EdgeInsets.all(Grid.xs), child: text),
      );
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(Grid.gutter, Grid.xs, Grid.gutter, 0),
      child: Semantics(
        button: true,
        child: InkWell(
          key: const Key('read-state-sync-notice'),
          borderRadius: BorderRadius.circular(Radii.lg),
          onTap: () =>
              unawaited(ref.read(readStateProvider.notifier).retrySync()),
          child: Padding(padding: const EdgeInsets.all(Grid.xs), child: text),
        ),
      ),
    );
  }
}
