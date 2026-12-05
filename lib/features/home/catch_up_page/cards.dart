part of '../catch_up_page.dart';

class _ExpandableHomeCard extends HookWidget {
  const _ExpandableHomeCard({
    required this.child,
    required this.color,
    this.previewHeight,
    this.controlColor,
  });
  final Color color;
  final double? previewHeight;
  final Color? controlColor;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final expanded = useState(false);
    final overflows = useState(false);
    final limit = previewHeight ?? MediaQuery.sizeOf(context).height / 3;
    final buttonSpace =
        expanded.value || (previewHeight != null && overflows.value)
        ? 48.0
        : 0.0;
    return AnimatedSize(
      duration: MediaQuery.disableAnimationsOf(context)
          ? Duration.zero
          : const Duration(milliseconds: 240),
      curve: Curves.easeOutCubic,
      alignment: Alignment.topCenter,
      child: Stack(
        alignment: Alignment.bottomCenter,
        children: [
          NotificationListener<ScrollMetricsNotification>(
            onNotification: (event) {
              if (event.depth == 0 && !expanded.value) {
                final clipped = event.metrics.maxScrollExtent > 0;
                if (clipped != overflows.value) overflows.value = clipped;
              }
              return false;
            },
            child: Padding(
              padding: EdgeInsets.only(bottom: buttonSpace),
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: expanded.value ? double.infinity : limit,
                ),
                child: SingleChildScrollView(
                  primary: false,
                  physics: const NeverScrollableScrollPhysics(),
                  child: child,
                ),
              ),
            ),
          ),
          if (overflows.value)
            Positioned(
              left: 0,
              right: 0,
              bottom: -8,
              height: expanded.value ? 56 : math.min(96.0, limit + buttonSpace),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: expanded.value
                      ? null
                      : LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [color.withValues(alpha: 0), color, color],
                          stops: const [0, .65, 1],
                        ),
                ),
                child: TextButton(
                  onPressed: () {
                    expanded.value = !expanded.value;
                    if (!expanded.value) {
                      WidgetsBinding.instance.addPostFrameCallback((_) {
                        if (context.mounted) {
                          Scrollable.ensureVisible(
                            context,
                            alignmentPolicy: ScrollPositionAlignmentPolicy
                                .keepVisibleAtStart,
                          );
                        }
                      });
                    }
                  },
                  style: TextButton.styleFrom(
                    alignment: Alignment.bottomCenter,
                    foregroundColor: controlColor,
                    padding: const EdgeInsets.only(bottom: 16),
                  ),
                  child: Text(expanded.value ? 'Show less' : 'See more'),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _CardMessage extends ConsumerWidget {
  const _CardMessage(
    this.text, {
    required this.channelId,
    required this.style,
    this.tags = const [],
    this.own = false,
  });
  final String text, channelId;
  final TextStyle style;
  final List<List<String>> tags;
  final bool own;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final keys = mentionedPubkeysFromTags(tags);
    requestLinkedProfiles(ref, keys);
    final profiles = keys.isEmpty
        ? const <String, UserProfile>{}
        : {
            for (final key in keys)
              key: ?ref.watch(userCacheProvider.select((p) => p[key])),
          };
    final agents = keys.isEmpty
        ? const <String>{}
        : agentPubkeysWithProfileOwners(
            knownAgentPubkeys: ref.watch(
              agentMentionPubkeysProvider(channelId),
            ),
            profileOwnedAgentPubkeys: keys.where(
              (key) => profiles[key]?.ownerPubkey != null,
            ),
          );
    final actions = context
        .findAncestorWidgetOfExactType<_ReactionBubble>()
        ?.onActions;
    return Semantics(
      container: true,
      customSemanticsActions: actions == null
          ? null
          : {const CustomSemanticsAction(label: 'Message actions'): actions},
      child: IdentityLinkChannel(
        neutralMentionChips: !own,
        channelId: channelId,
        child: MessageContent(
          content: text,
          tags: tags,
          baseStyle: style,
          ownMessage: own,
          externalBubble: own,
          mentionNames: keys.isEmpty
              ? const {}
              : mentionNamesWithDirectoryLabels(
                  mentionPubkeys: keys,
                  profileMentionNames: {
                    for (final key in keys) key: ?profiles[key]?.displayName,
                  },
                  directoryDisplayNames: ref.watch(
                    agentDirectoryDisplayNamesProvider,
                  ),
                  agentMentionPubkeys: agents,
                ),
          mentionLabels: watchChannelIdentityLabels(ref, channelId, keys),
          agentMentionPubkeys: agents,
          onMentionTap: (key) => showUserProfileSheet(
            context,
            key,
            names: channelIdentityNamesProvider(channelId),
          ),
        ),
      ),
    );
  }
}

class _MarkReadSwipe extends HookWidget {
  const _MarkReadSwipe({
    required this.id,
    required this.onRead,
    required this.child,
  });
  final String id;
  final VoidCallback onRead;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    const threshold = .58;
    final gestureRead = useRef<VoidCallback?>(null);
    final progress = useValueNotifier(0.0);
    final pulse = useAnimationController(
      duration: const Duration(milliseconds: 180),
    );
    final reducedMotion = MediaQuery.disableAnimationsOf(context);
    final accent = context.appColors.success;
    final android = defaultTargetPlatform == TargetPlatform.android;
    final gestures = MediaQuery.gestureSettingsOf(context);
    final swipe = Dismissible(
      dragStartBehavior: android
          ? DragStartBehavior.down
          : DragStartBehavior.start,
      key: ValueKey(id),
      direction: DismissDirection.endToStart,
      dismissThresholds: const {DismissDirection.endToStart: threshold},
      confirmDismiss: (_) async {
        (gestureRead.value ?? onRead)();
        gestureRead.value = null;
        return false;
      },
      onUpdate: (details) {
        if (details.progress == 0) {
          gestureRead.value = null;
        } else {
          gestureRead.value ??= onRead;
        }
        progress.value = (details.progress / threshold).clamp(0.0, 1.0);
        if (details.reached == details.previousReached) return;
        if (details.reached) {
          HapticFeedback.mediumImpact();
          if (!reducedMotion) pulse.forward(from: 0);
        } else {
          pulse.reset();
        }
      },
      background: Padding(
        padding: const EdgeInsetsDirectional.only(end: Grid.sm),
        child: Align(
          alignment: AlignmentDirectional.centerEnd,
          child: ExcludeSemantics(
            child: AnimatedBuilder(
              animation: Listenable.merge([progress, pulse]),
              builder: (context, _) {
                final amount = progress.value;
                return Opacity(
                  opacity: amount,
                  child: Transform.scale(
                    scale: reducedMotion
                        ? 1
                        : (.5 + .5 * amount) *
                              (1 + .12 * math.sin(math.pi * pulse.value)),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        SizedBox.square(
                          dimension: 44,
                          child: Stack(
                            fit: StackFit.expand,
                            children: [
                              DecoratedBox(
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  color: amount == 1
                                      ? accent
                                      : Colors.transparent,
                                ),
                              ),
                              CircularProgressIndicator(
                                value: amount,
                                strokeWidth: 2,
                                strokeAlign: -1,
                                color: accent,
                                backgroundColor: Colors.transparent,
                              ),
                              Icon(
                                BuzzIcons.check,
                                size: 22,
                                color: amount == 1
                                    ? Colors.white
                                    : context.colors.primary,
                              ),
                            ],
                          ),
                        ),
                        ...[
                          const SizedBox(height: Grid.quarter),
                          Text(
                            'Mark as read',
                            style: context.textTheme.labelSmall?.copyWith(
                              color: context.colors.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
        ),
      ),
      child: android
          ? MediaQueryOverride(
              transform: (media) => media.copyWith(gestureSettings: gestures),
              child: child,
            )
          : child,
    );
    if (!android) return swipe;
    // Give the feed a chance to claim diagonal drags at its normal scroll slop.
    // Leaf overrides keep keyboard frames from rebuilding every card.
    return MediaQueryOverride(
      transform: (media) => media.copyWith(
        gestureSettings: DeviceGestureSettings(
          touchSlop: 2 * (gestures.touchSlop ?? kTouchSlop),
        ),
      ),
      child: swipe,
    );
  }
}

String _sectionCount(String section, int count) {
  final label = switch (section) {
    'Mentions' => 'mention',
    'Thread replies' => 'thread reply',
    'DMs' => 'DM',
    'Solo' => 'Solo update',
    'Channels' => 'unread channel',
    _ => section,
  };
  if (count == 1) return '1 $label';
  return section == 'Thread replies'
      ? '$count thread replies'
      : '$count ${label}s';
}

NostrEvent _recapEvent(CatchUpEntry item) => NostrEvent(
  kind: item.messageKind,
  id: item.messageId,
  pubkey: item.author,
  createdAt: item.at,
  content: item.message,
  tags: item.tags,
  sig: '',
);
TimelineMessage _originalMessage(NostrEvent e) {
  final thread = parseThreadReference(e.tags);
  return TimelineMessage(
    rootId: thread.rootId,
    parentId: thread.parentId,
    mentionPubkeys: mentionedPubkeysFromTags(e.tags).toList(),
    id: e.id,
    pubkey: e.pubkey,
    createdAt: e.createdAt,
    content: e.content,
    tags: e.tags,
  );
}

typedef _ReactionEntrance = ({
  String id,
  String emoji,
  List<TimelineReaction> previous,
  Object token,
});
const _messageBubbleCorners = BorderRadius.all(Radius.circular(Grid.sm));

typedef _BubbleBuilder =
    Widget Function(
      String channelId,
      NostrEvent event,
      Widget Function(double, TimelineMessage) child, {
      Widget Function(Widget)? wrapMessage,
      double avatarGutter,
    });

class _ReactionBubble extends HookConsumerWidget {
  final Color strokeColor;
  final Widget Function(Widget)? wrapMessage;
  final double avatarGutter;

  const _ReactionBubble({
    required this.strokeColor,
    required this.live,
    required this.wrapMessage,
    required this.avatarGutter,
    required this.channelId,
    required this.message,
    required this.onReact,
    required this.selected,
    required this.entrance,
    required this.onActions,
    required this.onLanded,
    required this.child,
  });
  final List<TimelineReaction> live;
  final String channelId;
  final TimelineMessage message;
  final VoidCallback onReact;
  final bool selected;
  final _ReactionEntrance? entrance;
  final VoidCallback onActions;
  final ValueChanged<_ReactionEntrance> onLanded;
  final Widget Function(double) child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final reactions = live.isEmpty && entrance != null
        ? entrance!.previous
        : live;
    final own = message.pubkey == ref.watch(myPubkeyProvider);
    final container = ProviderScope.containerOf(context, listen: false);
    final motion = useAnimationController(
      duration: const Duration(milliseconds: 400),
      initialValue: 1,
    );
    final reduced = MediaQuery.disableAnimationsOf(context);
    final ready =
        !selected &&
        reactions.any(
          (r) => r.emoji == entrance?.emoji && r.reactedByCurrentUser,
        );
    useEffect(() {
      if (entrance == null || reduced) {
        motion.value = 1;
      } else if (!ready) {
        motion.value = 0;
      } else {
        final current = entrance!;
        motion.forward(from: 0).then((_) {
          if (context.mounted) onLanded(current);
        });
      }
      return null;
    }, [entrance, ready, reduced]);
    final progress = useAnimation(motion);
    final space = reactions.isEmpty
        ? 0.0
        : entrance?.previous.isEmpty == true
        ? ReactionRow.entranceLayoutCurve.transform(progress)
        : 1.0;
    final bubble = Align(
      alignment: own ? Alignment.centerRight : Alignment.centerLeft,
      child: GestureDetector(
        excludeFromSemantics: true,
        onLongPress: onActions,
        child: DecoratedBox(
          position: DecorationPosition.foreground,
          decoration: BoxDecoration(
            borderRadius: _messageBubbleCorners,
            color: selected
                ? context.colors.onSurface.withValues(alpha: .10)
                : Colors.transparent,
          ),
          child: child(Grid.xs * space),
        ),
      ),
    );
    return MessageFooterLayout(
      animateSize: entrance == null,
      overlap: Grid.xs * space,
      footer: reactions.isEmpty
          ? const SizedBox.shrink()
          : Align(
              heightFactor: space,
              alignment: own ? Alignment.topRight : Alignment.topLeft,
              child: Padding(
                padding: EdgeInsets.only(
                  left: own ? 0 : avatarGutter + Grid.xxs,
                  right: own ? avatarGutter + Grid.xxs : 0,
                ),
                child: ReactionRow(
                  combined: true,
                  enteringEmoji: entrance?.emoji,
                  strokeColor: strokeColor,
                  enteringCapsule: entrance?.previous.isEmpty ?? false,
                  entranceProgress: progress,
                  messageId: message.id,
                  channelId: channelId,
                  reactions: reactions,
                  showAddButton: true,
                  onAddReaction: onReact,
                  onToggle: (emoji) => toggleReaction(
                    context,
                    container,
                    TimelineMessage(
                      id: message.id,
                      pubkey: message.pubkey,
                      createdAt: message.createdAt,
                      content: message.content,
                      reactions: reactions,
                    ),
                    emoji,
                  ),
                ),
              ),
            ),
      child: wrapMessage?.call(bubble) ?? bubble,
    );
  }
}

class _ChannelRecap extends StatelessWidget {
  const _ChannelRecap({
    this.sender,
    this.senderTitle,
    required this.reactionBubble,
    this.exchange,
    required this.source,
    required this.item,
    required this.footer,
  });
  final Widget? sender, exchange;
  final String? senderTitle;
  final _BubbleBuilder reactionBubble;
  final String source;
  final CatchUpEntry item;
  final Widget footer;

  @override
  Widget build(BuildContext context) {
    final ink = context.colors.onSurface;
    final typography = Theme.of(context).textTheme.bodyMedium!.copyWith(
      fontFamily: 'Inter',
      fontSize: 16,
      height: 1.5,
      letterSpacing: messageBodyTextStyle.letterSpacing,
      color: ink,
    );
    final multipleAuthors =
        item.channelMessages.map((e) => e.pubkey).toSet().length > 1;
    Widget bubble(NostrEvent event) => reactionBubble(
      item.channel.id,
      event,
      (bottomInset, message) => Container(
        padding: EdgeInsets.fromLTRB(
          Grid.xs,
          Grid.twelve,
          Grid.xs,
          Grid.twelve + bottomInset,
        ),
        decoration: BoxDecoration(
          color: context.colors.surface,
          borderRadius: _messageBubbleCorners,
        ),
        child: _ExpandableHomeCard(
          color: context.colors.surface,
          child: _CardMessage(
            message.content,
            channelId: item.channel.id,
            tags: message.tags,
            style: messageBodyTextStyle.copyWith(color: ink),
          ),
        ),
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(source, style: typography.copyWith(fontWeight: FontWeight.w600)),
        const SizedBox(height: Grid.xs),
        if (sender != null) ...[sender!, const SizedBox(height: Grid.twelve)],
        if (senderTitle case final title?) ...[
          Semantics(
            header: true,
            container: true,
            child: Text(
              title,
              style: typography.copyWith(
                fontSize: 32,
                fontWeight: FontWeight.w500,
                height: 1.15,
              ),
            ),
          ),
          const SizedBox(height: Grid.twelve),
        ],
        if (exchange != null)
          exchange!
        else if (sender == null)
          _CardMessage(
            item.message,
            channelId: item.channel.id,
            tags: item.tags,
            style: typography,
          )
        else if (item.channelMessages.isNotEmpty)
          for (final (index, event) in item.channelMessages.indexed) ...[
            if (index > 0) const SizedBox(height: Grid.twelve),
            if (multipleAuthors)
              _CardByline(author: event.pubkey, at: event.createdAt),
            bubble(event),
          ]
        else
          bubble(_recapEvent(item)),
        const SizedBox(height: Grid.sm),
        footer,
      ],
    );
  }
}

class _CardByline extends ConsumerWidget {
  const _CardByline({required this.author, required this.at});
  final String author;
  final int at;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final own = author == ref.watch(myPubkeyProvider);
    final profile = ref.watch(userCacheProvider.select((p) => p[author]));
    return Padding(
      padding: EdgeInsets.only(
        left: own ? 0 : messageBubbleHorizontalInset,
        right: own ? messageBubbleHorizontalInset : 0,
        bottom: Grid.quarter,
      ),
      child: MessageAuthorMeta(
        mainAxisSize: MainAxisSize.min,
        timestampGap: Grid.half,
        displayName: own ? 'You' : profile?.label ?? shortPubkey(author),
        username: own ? null : messageUsernameLabel(profile),
        timestamp: formatMessageTime(at),
        nameColor: context.tertiaryTextColor,
        metadataColor: context.tertiaryTextColor,
        nameStyle: messageBylineTextStyle.copyWith(fontWeight: FontWeight.w500),
        metadataStyle: messageBylineTextStyle,
        timestampStyle: messageBylineTextStyle,
      ),
    );
  }
}

class _ThreadExchange extends ConsumerWidget {
  const _ThreadExchange({
    required this.item,
    required this.avatar,
    required this.openThread,
    required this.reactionBubble,
  });
  final CatchUpEntry item;
  final ValueChanged<String> openThread;
  final Widget Function(String author, {required double size}) avatar;
  final _BubbleBuilder reactionBubble;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final me = ref.watch(myPubkeyProvider);
    Widget message(NostrEvent event, double avatarSize, {bool opener = false}) {
      final author = event.pubkey;
      final at = event.createdAt;
      final own = author == me;
      final palette = ChatColors.of(context);
      final strong = own && !opener;
      final fill = strong
          ? palette.outgoing
          : own
          ? palette.subtle ?? context.colors.surface
          : context.colors.surface;
      final ink = strong ? palette.foreground : context.colors.onSurface;
      final card = reactionBubble(
        item.channel.id,
        event,
        (bottomInset, effective) => Container(
          padding: EdgeInsets.fromLTRB(
            Grid.xs,
            Grid.twelve,
            Grid.xs,
            Grid.twelve + bottomInset,
          ),
          decoration: BoxDecoration(
            color: fill,
            borderRadius: _messageBubbleCorners,
          ),
          child: _ExpandableHomeCard(
            color: fill,
            previewHeight: opener
                ? 2 *
                      MediaQuery.textScalerOf(
                        context,
                      ).scale(messageBodyTextStyle.fontSize!) *
                      messageBodyTextStyle.height!
                : null,
            controlColor: own ? ink : null,
            child: _CardMessage(
              effective.content,
              channelId: item.channel.id,
              tags: effective.tags,
              own: strong,
              style: messageBodyTextStyle.copyWith(color: ink),
            ),
          ),
        ),
        avatarGutter: opener ? 0 : avatarSize + Grid.xxs,
        wrapMessage: (bubble) => Row(
          textDirection: own ? TextDirection.rtl : TextDirection.ltr,
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            if (!opener) ...[
              avatar(author, size: avatarSize),
              const SizedBox(width: Grid.xxs),
            ],
            Flexible(
              child: Column(
                crossAxisAlignment: own
                    ? CrossAxisAlignment.end
                    : CrossAxisAlignment.start,
                children: [
                  _CardByline(author: author, at: at),
                  bubble,
                ],
              ),
            ),
          ],
        ),
      );
      if (!opener) return card;
      // Below the reactions, which overlap the bottom of the bubble's row.
      return Column(
        crossAxisAlignment: own
            ? CrossAxisAlignment.end
            : CrossAxisAlignment.start,
        children: [
          card,
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: Grid.twelve),
            child: _OpenerThreadLink(
              item: item,
              opener: event,
              own: own,
              onPressed: () => openThread(event.id),
            ),
          ),
        ],
      );
    }

    if (item.channelMessages.isNotEmpty) {
      return Column(
        children: [
          for (final (index, event) in item.channelMessages.indexed) ...[
            if (index > 0) const SizedBox(height: Grid.twelve),
            message(event, messageAvatarSize),
          ],
        ],
      );
    }

    final reply = _recapEvent(item);
    // Stable instances let a reloading parent skip rebuilding the reply.
    late final smallReply = message(reply, messageAvatarSize);
    late final largeReply = message(reply, 64);
    // A followed reply in someone else's nested exchange may show its opener.
    // Reading both at once keeps them in one history request and one
    // reactions batch.
    final readsOpener =
        item.section == 'Thread replies' &&
        item.author != me &&
        item.replyRootId != item.replyHeadId;
    return _VisibleHomeValue<({NostrEvent? parent, NostrEvent? root})>(
      key: ValueKey((item.channel.id, item.replyHeadId)),
      initial: (parent: null, root: null),
      requireCurrentRoute: true,
      read: (ref) => (
        parent: ref
            .watch(
              catchUpParentProvider((
                channelId: item.channel.id,
                messageId: item.replyHeadId,
              )),
            )
            .value,
        root: readsOpener
            ? ref
                  .watch(
                    catchUpParentProvider((
                      channelId: item.channel.id,
                      messageId: item.replyRootId,
                    )),
                  )
                  .value
            : null,
      ),
      builder: (loaded) {
        final (:parent, :root) = loaded;
        if (parent != null) {
          ref.read(userCacheProvider.notifier).requestLinked([parent.pubkey]);
        }
        final compact =
            item.section == 'Thread replies' &&
            (parent != null && parent.pubkey != me && item.author != me);
        final size = compact ? messageAvatarSize : 64.0;
        final opener = compact && item.replyRootId != parent.id ? root : null;
        if (opener != null) {
          ref.read(userCacheProvider.notifier).requestLinked([opener.pubkey]);
        }
        return Column(
          children: [
            if (opener != null)
              Padding(
                padding: const EdgeInsets.only(bottom: Grid.twelve),
                child: message(opener, size, opener: true),
              ),
            if (parent == null)
              const SizedBox.shrink()
            else
              Padding(
                padding: const EdgeInsets.only(bottom: Grid.twelve),
                child: message(
                  parent,
                  size,
                  opener: compact && item.replyRootId == parent.id,
                ),
              ),
            compact ? smallReply : largeReply,
          ],
        );
      },
    );
  }
}

ButtonStyle _secondaryActionStyle(BuildContext context) => TextButton.styleFrom(
  shape: const StadiumBorder(),
  backgroundColor: context.colors.surface,
  foregroundColor: context.colors.onSurface,
);

/// Links a thread opener to its full thread, counting replies outside the
/// preview when the relay has a settled count.
class _OpenerThreadLink extends StatelessWidget {
  const _OpenerThreadLink({
    required this.item,
    required this.opener,
    required this.own,
    required this.onPressed,
  });
  final CatchUpEntry item;
  final NostrEvent opener;
  final bool own;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final direction = own ? TextDirection.rtl : TextDirection.ltr;
    return _VisibleHomeValue<ThreadSummary?>(
      initial: null,
      requireCurrentRoute: true,
      // Channel windows serve stream messages only, so forum openers skip the
      // lookup and show View thread.
      read: (ref) => EventKind.channelWindowPageKinds.contains(opener.kind)
          ? ref
                .watch(
                  homeThreadSummaryProvider((
                    channelId: item.channel.id,
                    messageId: opener.id,
                    createdAt: opener.createdAt,
                    newestReply: item.messageId,
                  )),
                )
                .value
          : null,
      builder: (summary) {
        final visibleReplies = {item.replyHeadId, item.messageId}
          ..remove(opener.id);
        final older = (summary?.replyCount ?? 0) - visibleReplies.length;
        final label = summary == null || summary.isCountPending || older <= 0
            ? 'View thread'
            : '$older${summary.isLowerBound ? '+' : ''} older ${older == 1 && !summary.isLowerBound ? 'reply' : 'replies'}';
        return TextButton(
          onPressed: onPressed,
          style: TextButton.styleFrom(
            padding: EdgeInsets.zero,
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            minimumSize: const Size(44, 44),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            textDirection: direction,
            children: [
              CustomPaint(
                size: const Size(Grid.twelve, 44),
                painter: ReplyConnectorPainter(
                  context.colors.outlineVariant,
                  direction,
                  0,
                ),
              ),
              const SizedBox(width: Grid.xxs),
              Flexible(child: Text(label)),
            ],
          ),
        );
      },
    );
  }
}

class _SecondaryButton extends StatelessWidget {
  const _SecondaryButton({required this.label, required this.onPressed});
  final String label;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => ConstrainedBox(
    constraints: const BoxConstraints(minHeight: 48),
    child: TextButton(
      style: _secondaryActionStyle(context),
      onPressed: onPressed,
      child: Text(label),
    ),
  );
}

class _ReplyFooter extends StatelessWidget {
  const _ReplyFooter({required this.onReply, required this.onReact});
  final VoidCallback onReply;
  final VoidCallback onReact;
  @override
  Widget build(BuildContext context) {
    const height = 48.0;
    final style = _secondaryActionStyle(context);
    return Row(
      children: [
        Expanded(
          child: _SecondaryButton(label: 'Reply', onPressed: onReply),
        ),
        const SizedBox(width: Grid.xxs),
        SizedBox.square(
          dimension: height,
          child: IconButton(
            tooltip: 'React with emoji',
            onPressed: onReact,
            style: style,
            icon: const Icon(BuzzIcons.smile),
          ),
        ),
      ],
    );
  }
}
