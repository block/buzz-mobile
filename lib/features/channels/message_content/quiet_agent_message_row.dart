part of '../message_content.dart';

const _quietLineTextStyle = TextStyle(
  fontFamily: 'Inter',
  fontSize: 14,
  fontWeight: FontWeight.w400,
  height: 20 / 14,
  letterSpacing: -0.2,
);

/// A quiet agent message (`audience: agents`) as one line in a conversation,
/// as desktop shows it: a one-line preview, without an avatar. Tapping
/// the line shows [message] in full as [expanded]; tapping it again folds it.
///
/// Long-pressing the line offers the message's actions, like its bubble, and
/// the line starts a reply drag when a [MessageSwipeReply] around this row
/// tests [contentKey].
class QuietAgentMessageRow extends HookConsumerWidget {
  final TimelineMessage message;
  final String authorName;
  final Map<String, String> mentionNames;
  final Map<String, String> mentionLabels;
  final Set<String> agentMentionPubkeys;
  final ValueChanged<MessageLongPressDetails> onLongPressDetails;

  /// Whether the folded line names its author, when the row above isn't
  /// theirs.
  final bool showAuthor;

  /// Whether the bubbles around leave room for an avatar, which the line's
  /// text lines up past. A two-person conversation leaves none.
  final bool besideAvatars;

  /// The message's ordinary row, shown below the line while it is open.
  final Widget expanded;

  /// Marks this row, the line and [expanded], for a reply drag to test.
  final GlobalKey contentKey;

  /// Opens the line whenever it changes to a new non-null value, as when a
  /// link lands on its message, so the landing highlight on [expanded]
  /// shows. A second link to the same message passes a new value.
  final Object? revealFor;

  const QuietAgentMessageRow({
    super.key,
    required this.message,
    required this.authorName,
    required this.mentionNames,
    required this.mentionLabels,
    required this.agentMentionPubkeys,
    required this.onLongPressDetails,
    required this.showAuthor,
    required this.besideAvatars,
    required this.expanded,
    required this.contentKey,
    this.revealFor,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final open = useState(revealFor != null);
    useEffect(() {
      if (revealFor != null) open.value = true;
      return null;
    }, [revealFor]);
    final snapshotKey = useMemoized(GlobalKey.new, const []);
    final reducedMotion = MediaQuery.disableAnimationsOf(context);
    final color = open.value
        ? context.tertiaryTextColor
        : context.colors.onSurfaceVariant;
    final style = _quietLineTextStyle.copyWith(color: color);

    // One stop for a screen reader: the author, then the preview or
    // Collapse, with the line's tap and long press.
    final line = MergeSemantics(
      key: ValueKey('quiet-agent-line-${message.id}'),
      child: Semantics(
        button: true,
        expanded: open.value,
        label: authorName,
        child: MessageLongPressInkWell(
          onTap: () => open.value = !open.value,
          onLongPressDetails: onLongPressDetails,
          borderRadius: BorderRadius.circular(Radii.md),
          highlightColor: context.colors.primary.withValues(alpha: 0.1),
          snapshotKey: snapshotKey,
          child: RepaintBoundary(
            key: snapshotKey,
            child: Padding(
              // No avatar: the text lines up with the text of the bubbles
              // around it.
              padding: EdgeInsets.only(
                left:
                    (besideAvatars
                        ? messageAvatarSize + messageAvatarContentGap
                        : 0) +
                    messageBubbleHorizontalInset,
                right: Grid.xs,
              ),
              // A full tap target, so stacked lines are easy to tell apart.
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 44),
                child: LayoutBuilder(
                  builder: (context, constraints) => Align(
                    alignment: AlignmentDirectional.centerStart,
                    // Only the painted text starts a reply drag, as on a bubble.
                    child: MessageReplyDragTarget(
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: open.value
                            ? [
                                Icon(
                                  BuzzIcons.chevronUp,
                                  size: 16,
                                  color: color,
                                ),
                                const SizedBox(width: Grid.half),
                                Text('Collapse', style: style, maxLines: 1),
                              ]
                            : [
                                if (showAuthor) ...[
                                  // The label above already reads the name. It
                                  // takes at most half the line, so a long
                                  // name leaves room for the preview.
                                  ExcludeSemantics(
                                    child: ConstrainedBox(
                                      constraints: BoxConstraints(
                                        maxWidth: constraints.maxWidth / 2,
                                      ),
                                      child: Text(
                                        authorName,
                                        key: ValueKey(
                                          'quiet-agent-author-${message.id}',
                                        ),
                                        style: style.copyWith(
                                          fontWeight: FontWeight.w600,
                                        ),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: Grid.xs),
                                ],
                                Flexible(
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
    );

    return AnimatedSize(
      duration: reducedMotion
          ? Duration.zero
          : const Duration(milliseconds: 200),
      curve: Curves.easeOutCubic,
      alignment: Alignment.topCenter,
      child: Column(
        key: contentKey,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [line, if (open.value) expanded],
      ),
    );
  }
}
