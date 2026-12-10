part of '../message_content.dart';

const _quietLineTextStyle = TextStyle(
  fontFamily: 'Inter',
  fontSize: 14,
  fontWeight: FontWeight.w400,
  height: 20 / 14,
  letterSpacing: -0.2,
);

/// The size of each update's avatar in an open run.
const _quietEntryAvatarSize = 20.0;

/// One quiet agent message (`audience: agents`) of a run, as desktop shows
/// it; see [QuietRunSlot]. Folded, the run is one outlined line beside its
/// latest author's avatar, showing the latest update, so its other rows show
/// nothing. Tapping the line opens the run: a panel that lists every update
/// with its avatar, a preview and its time, under a Collapse row. Tapping an
/// update shows it in full as [body].
///
/// Long-pressing the line or an update offers that message's actions, and
/// either starts a reply drag when a [MessageSwipeReply] around this row
/// tests [contentKey].
class QuietAgentRunRow extends HookConsumerWidget {
  final TimelineMessage message;
  final String channelId;
  final QuietRunSlot slot;
  final String authorName;

  /// The author's avatar at a given size.
  final Widget Function(double size) avatar;
  final Map<String, String> mentionNames;
  final Map<String, String> mentionLabels;
  final Set<String> agentMentionPubkeys;
  final ValueChanged<MessageLongPressDetails> onLongPressDetails;

  /// Whether the conversation shows avatars beside messages. A two-person
  /// conversation shows none, so the line shows none either.
  final bool besideAvatars;

  /// The message in full, shown when its update is open.
  final Widget body;

  /// Marks the line or update, for a reply drag to test.
  final GlobalKey contentKey;

  /// Opens the run at this update whenever it changes to a new non-null
  /// value, as when a link lands on its message. A second link to the same
  /// message passes a new value.
  final Object? revealFor;

  const QuietAgentRunRow({
    super.key,
    required this.message,
    required this.channelId,
    required this.slot,
    required this.authorName,
    required this.avatar,
    required this.mentionNames,
    required this.mentionLabels,
    required this.agentMentionPubkeys,
    required this.onLongPressDetails,
    required this.besideAvatars,
    required this.body,
    required this.contentKey,
    this.revealFor,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final runs = quietRunsOpenProvider(channelId);
    final open = ref.watch(runs.select((ids) => ids.contains(slot.id)));
    final entryOpen = useState(revealFor != null);
    useEffect(() {
      if (revealFor == null) return null;
      entryOpen.value = true;
      // Providers can't change while the tree builds.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (context.mounted) {
          ref.read(runs.notifier).setOpen(slot.id, true);
        }
      });
      return null;
    }, [revealFor]);
    final snapshotKey = useMemoized(GlobalKey.new, const []);
    final reducedMotion = MediaQuery.disableAnimationsOf(context);
    final avatarInset = besideAvatars
        ? messageAvatarSize + messageAvatarContentGap
        : 0.0;

    final Widget child;
    if (!open && !slot.end) {
      child = const SizedBox(width: double.infinity);
    } else if (!open) {
      child = _line(context, ref, snapshotKey, avatarInset);
    } else {
      child = Padding(
        padding: EdgeInsets.only(left: avatarInset, right: Grid.xs),
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: receivedMessageSurface(context.colors.brightness),
            borderRadius: BorderRadius.vertical(
              top: slot.start ? const Radius.circular(Radii.lg) : Radius.zero,
              bottom: slot.end ? const Radius.circular(Radii.lg) : Radius.zero,
            ),
          ),
          child: Padding(
            padding: EdgeInsets.only(
              top: slot.start ? Grid.xxs : 0,
              bottom: slot.end ? Grid.xs : 0,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (slot.start) _collapse(context, ref),
                _entry(context, entryOpen, snapshotKey),
              ],
            ),
          ),
        ),
      );
    }
    return AnimatedSize(
      duration: reducedMotion
          ? Duration.zero
          : const Duration(milliseconds: 200),
      curve: Curves.easeOutCubic,
      alignment: Alignment.topCenter,
      child: child,
    );
  }

  /// The folded run: the latest update in an outlined line.
  Widget _line(
    BuildContext context,
    WidgetRef ref,
    GlobalKey snapshotKey,
    double avatarInset,
  ) {
    final style = _quietLineTextStyle.copyWith(color: context.colors.onSurface);
    final radius = BorderRadius.circular(Radii.lg);
    return Padding(
      key: ValueKey('quiet-agent-run-${slot.id}'),
      padding: const EdgeInsets.only(top: Grid.quarter, bottom: Grid.half),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          if (besideAvatars) ...[
            avatar(messageAvatarSize),
            const SizedBox(width: messageAvatarContentGap),
          ],
          Flexible(
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxWidth:
                    MediaQuery.sizeOf(context).width *
                    messageTextMaxWidthFraction,
              ),
              child: MergeSemantics(
                child: Semantics(
                  button: true,
                  expanded: false,
                  label: '$authorName, agent updates',
                  child: MessageLongPressInkWell(
                    onTap: () => ref
                        .read(quietRunsOpenProvider(channelId).notifier)
                        .setOpen(slot.id, true),
                    onLongPressDetails: onLongPressDetails,
                    borderRadius: radius,
                    highlightColor: context.colors.primary.withValues(
                      alpha: 0.1,
                    ),
                    snapshotKey: snapshotKey,
                    child: RepaintBoundary(
                      key: snapshotKey,
                      child: Container(
                        key: contentKey,
                        constraints: const BoxConstraints(minHeight: 44),
                        alignment: AlignmentDirectional.centerStart,
                        padding: const EdgeInsets.symmetric(
                          horizontal: messageBubbleHorizontalInset,
                          vertical: Grid.xxs,
                        ),
                        decoration: BoxDecoration(
                          border: Border.all(
                            color: context.colors.outlineVariant,
                          ),
                          borderRadius: radius,
                        ),
                        // Only the painted text starts a reply drag, as on a
                        // bubble.
                        child: MessageReplyDragTarget(
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              // Several agents share the run: name the
                              // latest, as desktop does.
                              if (slot.mixed)
                                Flexible(
                                  child: Text(
                                    '$authorName: ',
                                    style: style.copyWith(
                                      fontWeight: FontWeight.w600,
                                    ),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                              Flexible(
                                flex: 2,
                                child: MessagePreview(
                                  content: message.content,
                                  tags: message.tags,
                                  mentionNames: mentionNames,
                                  mentionLabels: mentionLabels,
                                  agentMentionPubkeys: agentMentionPubkeys,
                                  maxLines: 1,
                                  baseStyle: style,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// Folds the open run.
  Widget _collapse(BuildContext context, WidgetRef ref) {
    final color = context.tertiaryTextColor;
    return Semantics(
      key: ValueKey('quiet-agent-collapse-${slot.id}'),
      button: true,
      expanded: true,
      child: InkWell(
        onTap: () => ref
            .read(quietRunsOpenProvider(channelId).notifier)
            .setOpen(slot.id, false),
        borderRadius: BorderRadius.circular(Radii.md),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 44),
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: messageBubbleHorizontalInset,
            ),
            child: Row(
              children: [
                Icon(BuzzIcons.chevronUp, size: 16, color: color),
                const SizedBox(width: Grid.xs),
                Text(
                  'Collapse',
                  style: _quietLineTextStyle.copyWith(color: color),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// One update of the open run: tapping it shows or hides it in full.
  Widget _entry(
    BuildContext context,
    ValueNotifier<bool> entryOpen,
    GlobalKey snapshotKey,
  ) {
    final style = _quietLineTextStyle.copyWith(color: context.colors.onSurface);
    final time = Text(
      formatMessageTime(message.createdAt),
      style: _quietLineTextStyle.copyWith(
        fontSize: 12,
        color: context.tertiaryTextColor,
      ),
    );
    return MergeSemantics(
      key: ValueKey('quiet-agent-entry-${message.id}'),
      child: Semantics(
        button: true,
        expanded: entryOpen.value,
        label: authorName,
        child: MessageLongPressInkWell(
          onTap: () => entryOpen.value = !entryOpen.value,
          onLongPressDetails: onLongPressDetails,
          borderRadius: BorderRadius.circular(Radii.md),
          highlightColor: context.colors.primary.withValues(alpha: 0.1),
          snapshotKey: snapshotKey,
          child: RepaintBoundary(
            key: snapshotKey,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 44),
              child: Padding(
                key: contentKey,
                padding: const EdgeInsets.symmetric(
                  horizontal: messageBubbleHorizontalInset,
                  vertical: Grid.xxs,
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    ExcludeSemantics(child: avatar(_quietEntryAvatarSize)),
                    const SizedBox(width: Grid.xs),
                    Expanded(
                      child: MessageReplyDragTarget(
                        child: entryOpen.value
                            ? Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [time, body],
                              )
                            : MessagePreview(
                                content: message.content,
                                tags: message.tags,
                                mentionNames: mentionNames,
                                mentionLabels: mentionLabels,
                                agentMentionPubkeys: agentMentionPubkeys,
                                maxLines: 3,
                                baseStyle: style,
                              ),
                      ),
                    ),
                    if (!entryOpen.value) ...[
                      const SizedBox(width: Grid.xs),
                      time,
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
