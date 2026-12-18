part of '../catch_up_page.dart';

double _cardMessageAvatarSize(BuildContext context) => math.min(
  64.0,
  2 * Grid.twelve +
      MediaQuery.textScalerOf(context).scale(messageBodyTextStyle.fontSize!) *
          messageBodyTextStyle.height!,
);

class _ExpandableHomeCard extends HookWidget {
  const _ExpandableHomeCard({
    super.key,
    required this.child,
    required this.color,
    this.foreground,
    required this.initiallyExpanded,
    this.onExpansionChanged,
  });
  final Color color;
  final Color? foreground;
  final bool initiallyExpanded;
  final ValueChanged<bool>? onExpansionChanged;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final expanded = useState(initiallyExpanded);
    final overflows = useState(initiallyExpanded);
    final lineHeight =
        MediaQuery.textScalerOf(context).scale(chatBodyTextStyle.fontSize!) *
        chatBodyTextStyle.height!;
    return AnimatedSize(
      duration: reduceMotionOf(context)
          ? Duration.zero
          : const Duration(milliseconds: 240),
      curve: Curves.easeOutCubic,
      alignment: Alignment.topCenter,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Stack(
            children: [
              NotificationListener<ScrollMetricsNotification>(
                onNotification: (event) {
                  if (event.depth == 0 && !expanded.value) {
                    final clipped = event.metrics.maxScrollExtent > 0;
                    if (clipped != overflows.value) overflows.value = clipped;
                  }
                  return false;
                },
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    maxHeight: expanded.value
                        ? double.infinity
                        : 4 * lineHeight,
                  ),
                  child: SingleChildScrollView(
                    primary: false,
                    physics: const NeverScrollableScrollPhysics(),
                    child: child,
                  ),
                ),
              ),
              if (overflows.value && !expanded.value)
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  height: lineHeight,
                  child: IgnorePointer(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [color.withValues(alpha: 0), color],
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
          if (overflows.value)
            TextButton(
              onPressed: () {
                expanded.value = !expanded.value;
                onExpansionChanged?.call(expanded.value);
                if (!expanded.value) {
                  WidgetsBinding.instance.addPostFrameCallback((_) {
                    if (context.mounted) {
                      Scrollable.ensureVisible(
                        context,
                        alignmentPolicy:
                            ScrollPositionAlignmentPolicy.keepVisibleAtStart,
                      );
                    }
                  });
                }
              },
              style: TextButton.styleFrom(foregroundColor: foreground),
              child: Text(expanded.value ? 'Show less' : 'See more'),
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
    required this.ink,
    this.tags = const [],
    this.own = false,
    required this.messageId,
    required this.expansion,
  });
  final String text, channelId, messageId;
  final Color ink;
  final List<List<String>> tags;
  final bool own;
  final Map<String, String> expansion;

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
    final body = Semantics(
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
          baseStyle: chatBodyTextStyle.copyWith(color: ink),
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
    return _ExpandableHomeCard(
      key: ValueKey((messageId, text)),
      initiallyExpanded: expansion[messageId] == text,
      onExpansionChanged: (expanded) {
        if (expanded) {
          expansion[messageId] = text;
        } else {
          expansion.remove(messageId);
        }
      },
      foreground: own ? ink : null,
      color: own
          ? ChatColors.of(context).outgoing
          : _homeMessageSurface(context),
      child: body,
    );
  }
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
      Widget Function(Widget?)? layout,
      Widget? trailing,
      double avatarGutter,
    });

class _ReactionBubble extends HookConsumerWidget {
  final Color strokeColor;
  final Widget Function(Widget)? wrapMessage;
  final Widget? trailing;
  final double avatarGutter;

  const _ReactionBubble({
    required this.strokeColor,
    required this.live,
    required this.wrapMessage,
    required this.avatarGutter,
    this.trailing,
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
      widthFactor: 1,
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
    final footer = MessageFooterLayout(
      trailing: own ? trailing : null,
      footerEndPadding: own ? avatarGutter + Grid.xxs : 0,
      animateSize: entrance == null,
      overlap: Grid.xs * space,
      footer: reactions.isEmpty
          ? const SizedBox.shrink()
          : Align(
              heightFactor: space,
              alignment: own ? Alignment.topRight : Alignment.topLeft,
              widthFactor: 1,
              child: Padding(
                padding: EdgeInsets.only(
                  left: own ? 0 : avatarGutter + Grid.xxs,
                  right: own ? avatarGutter + Grid.xxs : 0,
                ),
                child: ReactionRow(
                  combined: true,
                  combinedBottomSpacing: trailing != null ? 0 : Grid.xxs,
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
                    channelId,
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
    if (own || trailing == null) return footer;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [footer, trailing!],
    );
  }
}

// Compare adjacent visible messages within one conversation. The first
// preview always owns its byline, even if earlier messages were hidden.
bool _continuesPreview(List<NostrEvent> events, int index) {
  if (index == 0 || index >= events.length) return false;
  final previous = events[index - 1], current = events[index];
  final gap = current.createdAt - previous.createdAt;
  if (previous.pubkey != current.pubkey || gap < 0 || gap > 300) return false;
  bool separate(NostrEvent event) =>
      event.kind != EventKind.streamMessage ||
      isBroadcastReply(event.tags) ||
      event.tags.any(
        (tag) =>
            tag.isNotEmpty &&
            const {
              'relayed_from',
              'buzz:workflow',
              'thread_title',
              'imeta',
            }.contains(tag.first),
      );
  if (separate(previous) || separate(current)) return false;
  return isSameDay(previous.createdAt, current.createdAt);
}

class _ChannelRecap extends StatelessWidget {
  const _ChannelRecap({
    this.sender,
    this.senderTitle,
    required this.messages,
    required this.expansion,
    required this.showSenderAvatars,
    required this.reactionBubble,
    this.exchange,
    required this.source,
    required this.item,
    required this.avatar,
    required this.footer,
    required this.openEarlier,
  });
  final Widget? sender, exchange;
  final String? senderTitle;
  final List<NostrEvent> messages;
  final Map<String, String> expansion;
  final bool showSenderAvatars;
  final _BubbleBuilder reactionBubble;
  final String? source;
  final CatchUpEntry item;
  final Widget Function(String author, {required double size}) avatar;
  final Widget? footer;
  final VoidCallback? openEarlier;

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

    final title = senderTitle ?? source;
    final twoLineMention = senderTitle != null && source != null;
    final titleStyle = typography.copyWith(fontWeight: FontWeight.w500);
    // At larger text sizes the prefix alone can fill the available lines,
    // hiding the DM name or the fact that this was a mention.
    final titleSize = titleStyle.fontSize!;
    final enlarged =
        MediaQuery.textScalerOf(context).scale(titleSize) > titleSize;
    Widget heading(String text, int lines) => Text(
      text,
      style: titleStyle,
      maxLines: enlarged ? null : lines,
      overflow: enlarged ? TextOverflow.visible : TextOverflow.ellipsis,
    );
    final avatarSize = _cardMessageAvatarSize(context);

    final multipleAuthors = messages.map((e) => e.pubkey).toSet().length > 1;
    Widget bubble(
      NostrEvent event, {
      bool grouped = false,
      bool continues = false,
    }) => reactionBubble(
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
          color: _homeMessageSurface(context),
          borderRadius: _messageBubbleCorners,
        ),
        child: _CardMessage(
          message.content,
          messageId: event.id,
          expansion: expansion,
          channelId: item.channel.id,
          tags: message.tags,
          ink: ink,
        ),
      ),
      avatarGutter: showSenderAvatars ? avatarSize + Grid.xxs : 0,
      wrapMessage: showSenderAvatars
          ? (content) => Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                if (continues)
                  SizedBox(width: avatarSize)
                else
                  ExcludeSemantics(
                    child: avatar(event.pubkey, size: avatarSize),
                  ),
                const SizedBox(width: Grid.xxs),
                Flexible(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (!grouped)
                        _CardByline(author: event.pubkey, at: event.createdAt),
                      content,
                    ],
                  ),
                ),
              ],
            )
          : null,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (sender != null || title != null) ...[
          Row(
            children: [
              ?sender,
              if (sender != null && title != null)
                SizedBox(
                  width: showSenderAvatars
                      ? Grid.xxs + messageBubbleHorizontalInset
                      : Grid.twelve,
                ),
              if (title != null)
                Flexible(
                  child: Semantics(
                    headingLevel: 3,
                    container: true,
                    child: sender == null
                        ? Text(title, style: titleStyle)
                        : item.section == 'DMs'
                        ? _DmHeading(
                            item: item,
                            style: titleStyle.copyWith(height: 1.2),
                            enlarged: enlarged,
                          )
                        : Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              heading(title, twoLineMention ? 1 : 2),
                              if (twoLineMention) heading(source!, 1),
                            ],
                          ),
                  ),
                ),
            ],
          ),
          SizedBox(height: (sender == null ? Grid.xs : Grid.twelve) + Grid.xxs),
        ],
        if (openEarlier != null)
          Padding(
            padding: EdgeInsets.only(
              left:
                  (showSenderAvatars ? avatarSize + Grid.xxs : 0) +
                  messageBubbleHorizontalInset,
            ),
            child: TextButton(
              onPressed: openEarlier,
              style: TextButton.styleFrom(
                minimumSize: const Size(44, 44),
                padding: EdgeInsets.zero,
                alignment: Alignment.centerLeft,
              ),
              child: const Text('See all messages'),
            ),
          ),
        if (exchange != null)
          exchange!
        else if (sender == null)
          _CardMessage(
            item.message,
            messageId: item.messageId,
            expansion: expansion,
            channelId: item.channel.id,
            tags: item.tags,
            ink: ink,
          )
        else if (item.channelMessages.isNotEmpty)
          for (final (index, event) in messages.indexed) ...[
            if (index > 0)
              SizedBox(
                height: _continuesPreview(messages, index)
                    ? Grid.quarter / 2
                    : Grid.twelve,
              ),
            if (multipleAuthors &&
                !showSenderAvatars &&
                !_continuesPreview(messages, index))
              _CardByline(author: event.pubkey, at: event.createdAt),
            bubble(
              event,
              grouped: _continuesPreview(messages, index),
              continues: _continuesPreview(messages, index + 1),
            ),
          ]
        else
          bubble(_recapEvent(item)),
        if (footer != null) ...[const SizedBox(height: Grid.sm), footer!],
      ],
    );
  }
}

class _CardByline extends ConsumerWidget {
  const _CardByline({required this.author, required this.at, this.metaKey});
  final Key? metaKey;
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
        key: metaKey,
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

ButtonStyle _secondaryActionStyle(BuildContext context) => TextButton.styleFrom(
  shape: const StadiumBorder(),
  backgroundColor: context.colors.surface,
  foregroundColor: context.colors.onSurface,
);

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
    return Row(
      children: [
        Expanded(
          child: _SecondaryButton(label: 'Reply', onPressed: onReply),
        ),
        const SizedBox(width: Grid.xxs),
        _ReactButton(onReact: onReact),
      ],
    );
  }
}

class _ReactButton extends StatelessWidget {
  const _ReactButton({required this.onReact});
  final VoidCallback onReact;
  @override
  Widget build(BuildContext context) => SizedBox.square(
    dimension: 48,
    child: IconButton(
      tooltip: 'React with emoji',
      onPressed: onReact,
      style: _secondaryActionStyle(context),
      icon: const Icon(BuzzIcons.smile),
    ),
  );
}
