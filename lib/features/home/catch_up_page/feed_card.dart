part of '../catch_up_page.dart';

class _FeedCard extends HookConsumerWidget {
  const _FeedCard({
    required super.key,
    required this.item,
    this.anchor,
    this.openOnStack = false,
    required this.strokeColor,
    required this.cardColor,
  });

  /// Held by the [_VisibleHomeValue] above while Home is hidden, so a post
  /// that arrives meanwhile neither rebuilds nor animates this card.
  final CatchUpEntry? item;
  final Color strokeColor, cardColor;
  final GlobalKey? anchor;
  final bool openOnStack;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final duoRoute =
        defaultTargetPlatform == TargetPlatform.iOS &&
        (FoldGeometry.of(context).strip != null ||
            context
                    .findAncestorWidgetOfExactType<
                      CenteredConversationColumn
                    >() !=
                null);
    void openDuoRoute(WidgetBuilder builder) {
      Navigator.of(context).push(CenteredConversationRoute(builder: builder));
    }

    final item = this.item;
    if (item == null) return const SizedBox.shrink();
    final community = ref.watch(relayConfigProvider);
    final viewer = ref.watch(myPubkeyProvider);
    final pageSize = openOnStack ? 12 : 3;
    final newestFirst = item.section == 'DMs' || item.section == 'Solo';
    final page = useState<int?>(null);
    final allMessages = item.channelMessages;
    final lastPage = allMessages.isEmpty
        ? 0
        : (allMessages.length - 1) ~/ pageSize;
    final currentPage = math.min(
      lastPage,
      page.value ?? (newestFirst ? lastPage : 0),
    );
    final end = newestFirst
        ? allMessages.length - (lastPage - currentPage) * pageSize
        : math.min((currentPage + 1) * pageSize, allMessages.length);
    final start = newestFirst
        ? math.max(0, end - pageSize)
        : currentPage * pageSize;
    final messages = lastPage == 0
        ? allMessages
        : allMessages.sublist(start, end);
    final visibleMarks = {
      for (final event in messages)
        if (item.marks.containsKey(event.id)) event.id: event.createdAt,
      if ((allMessages.isEmpty ||
              (item.section == 'Mentions' &&
                  item.messageId == item.replyRootId)) &&
          item.marks.containsKey(item.messageId))
        item.messageId: item.at,
    };
    final entrance = useState<_ReactionEntrance?>(null);
    final selected = useState<String?>(null);
    useEffect(() {
      selected.value = null;
      entrance.value = null;
      return null;
    }, [community.baseUrl, viewer]);
    VoidCallback reactTo(String channelId, TimelineMessage message) => () {
      entrance.value = null;
      selected.value = message.id;
      addReactionPickerFor(
        context: context,
        message: message,
        onPicked: (emoji) {
          if (!context.mounted || MediaQuery.disableAnimationsOf(context)) {
            return;
          }
          final existing = ref.read(
            catchUpReactionsProvider((
              channelId: channelId,
              messageId: message.id,
            )),
          );
          if (!existing.any(
            (r) => r.emoji == emoji && r.reactedByCurrentUser,
          )) {
            entrance.value = (
              id: message.id,
              emoji: emoji,
              previous: existing,
              token: Object(),
            );
          }
        },
        onDismiss: () {
          if (context.mounted && selected.value == message.id) {
            selected.value = null;
          }
        },
        onAdded: (emoji) {
          if (!context.mounted) return;
          ref.invalidate(
            catchUpReactionHistoryProvider((
              channelId: channelId,
              messageId: message.id,
            )),
          );
        },
        onFailed: () {
          if (context.mounted && entrance.value?.id == message.id) {
            entrance.value = null;
          }
        },
      )();
    };
    void markRead(CatchUpEntry item) {
      if (!context.mounted ||
          ref.read(myPubkeyProvider) != viewer ||
          ref.read(relayConfigProvider).baseUrl != community.baseUrl) {
        return;
      }
      ref.read(inboxLocalStateProvider.notifier).clearUnread([
        if (visibleMarks.length == item.marks.length) item.id,
        ...visibleMarks.keys,
      ]);
      final source = item.id == 'source:${item.channel.id}';
      final ordinaryRecap = source && !item.channel.isDm;
      String? frontier;
      if (ordinaryRecap) {
        final observed = ref
            .read(channelsProvider.notifier)
            .observedUnreadEventsByChannel[item.channel.id];
        // This marker covers ordinary posts only. Broadcast replies require
        // individual message marks even when shown in a channel recap.
        if (item.marks.keys.every(
          (id) => observed?[id]?.channelCatchUp == true,
        )) {
          frontier = activityContextKey(item.channel.id);
        }
      } else if (source) {
        frontier = item.channel.id;
      }
      final current = ref.read(catchUpFeedProvider);
      final overlapping = current
          .where(
            (entry) =>
                entry.channel.id == item.channel.id &&
                (ordinaryRecap
                    ? entry.id == item.id
                    : source ||
                          entry.replyRootId == item.replyRootId ||
                          entry.id == 'source:${entry.channel.id}'),
          )
          .expand((entry) => entry.marks.entries)
          .any(
            (mark) =>
                mark.value <= item.at && !item.marks.containsKey(mark.key),
          );
      if (visibleMarks.length == item.marks.length &&
          frontier != null &&
          !overlapping &&
          ref
              .read(channelsProvider.notifier)
              .hasCompleteUnreadWindow(item.channel.id) &&
          ref.read(catchUpCountReadyProvider)) {
        ref
            .read(readStateProvider.notifier)
            .markContextRead(frontier, item.at, explicit: true);
        return;
      }
      for (final entry in visibleMarks.entries) {
        ref
            .read(readStateProvider.notifier)
            .markContextRead(
              msgContextKey(entry.key),
              entry.value,
              explicit: true,
            );
      }
    }

    void openMessage(
      CatchUpEntry item, {
      bool focusComposer = false,
      String? selectedId,
      String? threadRootId,
      NostrEvent? reply,
    }) {
      final thread = reply == null
          ? threadRootId ?? item.threadId
          : reply.parentEventId;
      final messageId = reply?.id ?? selectedId ?? item.messageId;
      final pane = ConversationPaneScope.maybeOf(context);
      final compactThread =
          thread != null &&
          !usesConversationPanes(
            context,
            windowSize: MediaQuery.sizeOf(context),
          );
      // Only an explicit Reply opens a forum thread directly. That page has
      // no open-read, so read the card here.
      final forumReply = item.channel.isForum && focusComposer;
      if (forumReply) markRead(item);
      // A plain tap focuses the reply field only on phones. Home's column
      // reports its own narrow MediaQuery, so check the whole window.
      final phoneThread =
          thread != null &&
          !item.channel.isForum &&
          !usesConversationPanes(
            context,
            windowSize:
                View.of(context).physicalSize /
                View.of(context).devicePixelRatio,
          );
      Widget destination(BuildContext _) => ChannelDetailPage(
        channel: item.channel,
        initialMessageId: messageId,
        focusComposer: focusComposer || phoneThread,
        initialThreadRootId: forumReply
            ? threadRootId ?? item.replyRootId
            : thread,
        initialThreadRouteBehavior:
            openOnStack || compactThread || duoRoute || pane == null
            ? InitialThreadRouteBehavior.replaceCurrentRoute
            : InitialThreadRouteBehavior.push,
      );
      if (duoRoute && !openOnStack) {
        openDuoRoute(destination);
      } else if (openOnStack || compactThread) {
        Navigator.of(
          context,
        ).push(MaterialPageRoute<void>(builder: destination));
      } else {
        openConversationPane(context, messageId, destination, reopen: true);
      }
    }

    Widget reactionBubble(
      String channelId,
      NostrEvent event,
      Widget Function(double, TimelineMessage) child, {
      Widget Function(Widget)? wrapMessage,
      Widget? trailing,
      double avatarGutter = 0,
    }) => _VisibleHomeValue<List<NostrEvent>>(
      key: ValueKey((channelId, event.id)),
      initial: const [],
      equals: listEquals,
      read: (ref) => ref.watch(
        (openOnStack
            ? channelThreadPreviewAuxProvider
            : catchUpMessageAuxProvider)((
          channelId: channelId,
          messageId: event.id,
        )),
      ),
      builder: (aux) => HookConsumer(
        builder: (context, ref, _) {
          final hasEdit = aux.any((e) => e.kind == EventKind.streamMessageEdit);
          final formatPreview = openOnStack || hasEdit;
          final events = formatPreview
              ? mergeThreadEvents([event], aux)
              : const <NostrEvent>[];
          final authority = useEditAuthority(ref, events);
          final formatted = formatPreview
              ? formatTimeline(
                  events,
                  currentPubkey: viewer,
                  agentOwners: authority.owners,
                  relayPubkey: authority.relayKey,
                ).where((m) => m.id == event.id).firstOrNull
              : null;
          if (openOnStack && formatted == null) return const SizedBox.shrink();
          final message = formatted ?? _originalMessage(event);
          return _ReactionBubble(
            live: catchUpMessageReactions(aux, event.id, viewer),
            wrapMessage: wrapMessage,
            trailing: trailing,
            avatarGutter: avatarGutter,
            strokeColor: strokeColor,
            channelId: channelId,
            message: message,
            onReact: reactTo(channelId, message),
            onActions: () {
              final channel = ref.read(channelByIdProvider(channelId));
              // Either source can hold the newest edit: the channel cache, or
              // Home's own history for this message. Format both together,
              // with edit authority, so Edit never seeds an older revision.
              final events = {
                for (final e in [
                  ...?ref.read(channelMessagesProvider(channelId)).value,
                  event,
                  ...aux,
                ])
                  e.id: e,
              }.values.toList();
              final authority = readEditAuthority(ref.read, events);
              final timeline = formatTimeline(
                events,
                currentPubkey: viewer,
                agentOwners: authority.owners,
                relayPubkey: authority.relayKey,
              );
              // A deletion may reach the channel cache before Home drops it.
              if (events.any(
                (e) =>
                    (e.kind == EventKind.deletion ||
                        e.kind == EventKind.nip29DeleteEvent) &&
                    e.tags.any(
                      (t) => t.length > 1 && t[0] == 'e' && t[1] == message.id,
                    ),
              )) {
                return;
              }
              // Forum kinds aren't timeline messages, so they keep Home's own
              // and, as on the forum page, can't be edited here.
              final resolved = timeline
                  .where((m) => m.id == message.id)
                  .firstOrNull;
              final selected = resolved ?? message;
              final reactions = ref.read(
                catchUpReactionsProvider((
                  channelId: channelId,
                  messageId: message.id,
                )),
              );
              showMessageActions(
                context: context,
                ref: ref,
                message: selected,
                onReply: () => openMessage(
                  item,
                  focusComposer: true,
                  selectedId: message.id,
                  threadRootId: item.channel.isForum
                      ? parseThreadReference(event.tags).rootId ?? event.id
                      : event.parentEventId ?? event.id,
                ),
                channelId: channelId,
                canManageMessage: readCanManageMessage(
                  ref,
                  message.pubkey,
                  viewer,
                ),
                canEdit: resolved != null,
                currentPubkey: viewer,
                isMember: channel?.isMember ?? false,
                isArchived: channel?.isArchived ?? false,
                reactions: reactions,
                allMessages: [
                  ...timeline,
                  if (!timeline.any((m) => m.id == message.id)) selected,
                ],
              );
            },
            selected: selected.value == message.id,
            onLanded: (completed) {
              if (context.mounted && entrance.value == completed) {
                entrance.value = null;
              }
            },
            entrance: entrance.value?.id == message.id ? entrance.value : null,
            child: (inset) => child(inset, message),
          );
        },
      ),
    );
    Widget senderAvatar(
      String author, {
      double size = 64,
      bool alignWithHeading = false,
    }) {
      return ExcludeSemantics(
        child: Consumer(
          builder: (context, ref, _) {
            final profile = ref.watch(
              userCacheProvider.select((p) => p[author]),
            );
            final isAgent = profile?.ownerPubkey != null;
            final descriptor = parseAnimatedAvatarUrl(profile?.avatarUrl);
            final fallback = Center(
              child: Text(
                (profile?.label ?? shortPubkey(author)).characters.first,
                style: _recapSpacing.copyWith(fontSize: size * .4),
              ),
            );
            final poster = descriptor?.posterUrl ?? profile?.avatarUrl;
            if (usesInsetAgentArtwork(poster) || descriptor != null) {
              const inset = 2.0;
              final Widget artwork;
              if (usesInsetAgentArtwork(poster)) {
                artwork = PresetAgentAvatar(
                  imageUrl: poster!,
                  size: size - 2 * inset,
                  artworkScale: 1,
                  fallback: fallback,
                );
              } else if (MediaQuery.disableAnimationsOf(context)) {
                artwork = AvatarImageContent(
                  imageUrl: poster,
                  fallback: fallback,
                );
              } else {
                artwork = ProgressiveAnimatedAvatar(
                  descriptor: descriptor!,
                  fallback: fallback,
                  preferPosterThumbnail: false,
                );
              }
              final portrait = SizedBox.square(
                dimension: size,
                child: Padding(
                  padding: const EdgeInsets.all(inset),
                  child: artwork,
                ),
              );
              // The portrait canvas includes transparent space around the character.
              return alignWithHeading
                  ? Transform.translate(
                      offset: const Offset(-Grid.xxs, 0),
                      child: portrait,
                    )
                  : portrait;
            }
            return AvatarImage(
              imageUrl: profile?.avatarUrl,
              radius: size / 2,
              isAgent: isAgent,
              backgroundColor: context.controlSurface,
              fallback: fallback,
            );
          },
        ),
      );
    }

    final cardShape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(40),
    );

    final peers = item.channel.isDm
        ? item.channel.participantPubkeys
              .map((p) => p.toLowerCase())
              .where((p) => p != viewer?.toLowerCase())
              .toSet()
        : const <String>{};
    final standaloneMention =
        item.section == 'Mentions' &&
        item.threadId == null &&
        item.channelMessages.isEmpty;
    final threadCard =
        item.section == 'Thread replies' ||
        (item.section == 'Mentions' && !standaloneMention) ||
        (item.section == 'DMs' && item.threadId != null);
    void openCard() => openMessage(
      item,
      threadRootId: openOnStack && threadCard
          ? item.threadId ?? item.replyHeadId
          : null,
    );
    final directMessage = item.section == 'DMs' && item.threadId == null;
    final mentionAuthor = standaloneMention
        ? ref.watch(userCacheProvider.select((p) => p[item.author]?.label)) ??
              shortPubkey(item.author)
        : null;
    final groupAvatar = directMessage && peers.length > 1;
    final shownPeers = groupAvatar ? peers.take(4).toList() : const <String>[];
    ref.read(userCacheProvider.notifier).requestLinked({
      item.author,
      ...shownPeers,
      ...messages.map((event) => event.pubkey),
    });
    final content = GestureDetector(
      excludeFromSemantics: true,
      behavior: HitTestBehavior.opaque,
      onTap: openCard,
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: Grid.sm,
          vertical: Grid.md,
        ),
        child: _ChannelRecap(
          messages: messages,
          showSenderAvatars: groupAvatar,
          exchange: threadCard && item.channelMessages.isNotEmpty
              ? _UnreadThreadExchange(
                  replies: messages,
                  cachedPreview: openOnStack,
                  item: item,
                  avatar: senderAvatar,
                  openThread: (id) =>
                      openMessage(item, selectedId: id, threadRootId: id),
                  openReply: (event) => openMessage(item, reply: event),
                  reactionBubble: reactionBubble,
                )
              : null,
          sender: threadCard
              ? null
              : groupAvatar
              ? _PreviewAuthors(
                  authors: shownPeers,
                  size: 64,
                  avatar: senderAvatar,
                )
              : senderAvatar(item.author, alignWithHeading: true),
          senderTitle: directMessage
              ? item.source
              : mentionAuthor != null
              ? '$mentionAuthor mentioned you'
              : null,
          source: switch ((threadCard, openOnStack)) {
            (true, true) => 'Thread reply',
            (true, false) => 'Thread in ${item.source}',
            _ => openOnStack || directMessage ? null : item.source,
          },
          item: item,
          avatar: senderAvatar,
          reactionBubble: reactionBubble,
          footer: Column(
            children: [
              if (lastPage > 0)
                Wrap(
                  alignment: WrapAlignment.center,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    TextButton(
                      onPressed: currentPage > 0
                          ? () => page.value = currentPage - 1
                          : null,
                      child: const Text('Previous'),
                    ),
                    Text(
                      '${start + 1}–${start + messages.length} of ${allMessages.length}',
                    ),
                    TextButton(
                      onPressed: currentPage < lastPage
                          ? () => page.value =
                                newestFirst && currentPage + 1 == lastPage
                                ? null
                                : currentPage + 1
                          : null,
                      child: const Text('Next'),
                    ),
                  ],
                ),
              _ReplyFooter(
                onReact: reactTo(
                  item.channel.id,
                  _originalMessage(messages.lastOrNull ?? _recapEvent(item)),
                ),
                onReply: () => openMessage(
                  item,
                  focusComposer: true,
                  selectedId: threadCard ? messages.lastOrNull?.id : null,
                  threadRootId: threadCard
                      ? messages.lastOrNull?.parentEventId ?? item.replyHeadId
                      : null,
                ),
              ),
            ],
          ),
        ),
      ),
    );
    return Semantics(
      key: anchor,
      container: true,
      explicitChildNodes: true,
      onTap: openCard,
      customSemanticsActions: {
        const CustomSemanticsAction(label: 'Mark as read'): () =>
            markRead(item),
      },
      child: Padding(
        padding: const EdgeInsets.only(bottom: Grid.half),
        child: _MarkReadSwipe(
          id: item.id,
          onRead: () => markRead(item),
          child: Card(
            margin: EdgeInsets.zero,
            elevation: 0,
            color: cardColor,
            shape: cardShape,
            clipBehavior: Clip.antiAlias,
            child: content,
          ),
        ),
      ),
    );
  }
}

typedef _FeedRow = ({String id, String section});

final _feedIndexProvider = Provider(
  (ref) => {for (final item in ref.watch(catchUpFeedProvider)) item.id: item},
);
final _feedLayoutProvider = Provider(
  (ref) => _FeedLayout([
    for (final item in ref.watch(catchUpFeedProvider))
      (id: item.id, section: item.section),
  ]),
);

class _FeedLayout {
  const _FeedLayout(this.rows);
  final List<_FeedRow> rows;
  @override
  bool operator ==(Object other) =>
      other is _FeedLayout && listEquals(rows, other.rows);
  @override
  int get hashCode => Object.hashAll(rows);
}

class _SelectedEntry {
  const _SelectedEntry(this.entry);
  final CatchUpEntry? entry;
  @override
  bool operator ==(Object other) {
    if (other is! _SelectedEntry) return false;
    final a = entry, b = other.entry;
    if (a == null || b == null) return a == b;
    return identical(a, b) ||
        (a.id == b.id &&
            a.channel == b.channel &&
            a.messageId == b.messageId &&
            a.messageKind == b.messageKind &&
            a.replyHeadId == b.replyHeadId &&
            a.replyRootId == b.replyRootId &&
            a.threadId == b.threadId &&
            a.section == b.section &&
            a.source == b.source &&
            a.title == b.title &&
            a.message == b.message &&
            a.author == b.author &&
            a.kind == b.kind &&
            a.at == b.at &&
            _sameTags(a.tags, b.tags) &&
            mapEquals(a.marks, b.marks) &&
            a.channelMessages.length == b.channelMessages.length &&
            Iterable<int>.generate(a.channelMessages.length).every((i) {
              final x = a.channelMessages[i], y = b.channelMessages[i];
              return x.id == y.id &&
                  x.content == y.content &&
                  x.pubkey == y.pubkey &&
                  x.createdAt == y.createdAt &&
                  _sameTags(x.tags, y.tags);
            }));
  }

  @override
  int get hashCode => entry?.id.hashCode ?? 0;
}

bool _sameTags(List<List<String>> a, List<List<String>> b) =>
    identical(a, b) ||
    (a.length == b.length &&
        Iterable<int>.generate(a.length).every((i) => listEquals(a[i], b[i])));
