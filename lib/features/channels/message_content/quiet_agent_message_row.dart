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
/// Long-pressing the line offers the message's actions, like its bubble.
class QuietAgentMessageRow extends HookConsumerWidget {
  final TimelineMessage message;
  final String authorName;
  final Map<String, String> mentionNames;
  final Map<String, String> mentionLabels;
  final Set<String> agentMentionPubkeys;
  final ValueChanged<MessageLongPressDetails> onLongPressDetails;

  /// The message's ordinary row, shown below the line while it is open.
  final Widget expanded;

  /// Opens the line, as when a link lands on its message, so the landing
  /// highlight on [expanded] shows.
  final bool reveal;

  const QuietAgentMessageRow({
    super.key,
    required this.message,
    required this.authorName,
    required this.mentionNames,
    required this.mentionLabels,
    required this.agentMentionPubkeys,
    required this.onLongPressDetails,
    required this.expanded,
    this.reveal = false,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final open = useState(reveal);
    useEffect(() {
      if (reveal) open.value = true;
      return null;
    }, [reveal]);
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
              // around it, and the author's bubbles name them.
              padding: const EdgeInsets.only(
                left:
                    messageAvatarSize +
                    messageAvatarContentGap +
                    messageBubbleHorizontalInset,
                top: Grid.half,
                bottom: Grid.half,
                right: Grid.xs,
              ),
              child: open.value
                  ? Row(
                      children: [
                        Icon(BuzzIcons.chevronUp, size: 16, color: color),
                        const SizedBox(width: Grid.half),
                        Text('Collapse', style: style, maxLines: 1),
                      ],
                    )
                  : MessagePreview(
                      content: message.content,
                      tags: message.tags,
                      mentionNames: mentionNames,
                      mentionLabels: mentionLabels,
                      agentMentionPubkeys: agentMentionPubkeys,
                      maxLines: 1,
                      baseStyle: style,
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
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [line, if (open.value) expanded],
      ),
    );
  }
}
