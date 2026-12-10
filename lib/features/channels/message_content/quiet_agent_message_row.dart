part of '../message_content.dart';

/// The folded line of a [QuietRun], showing [message], its latest
/// update, as [part]: an outlined line beside the author's avatar that opens
/// the run when tapped.
///
/// Long-pressing the line offers the message's actions, and it starts a reply
/// drag when a [MessageSwipeReply] around this row tests [contentKey].
class QuietAgentMessage extends HookConsumerWidget {
  final TimelineMessage message;
  final String channelId;
  final QuietRunPart part;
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

  /// Marks the line, for a reply drag to test.
  final GlobalKey contentKey;

  const QuietAgentMessage({
    super.key,
    required this.message,
    required this.channelId,
    required this.part,
    required this.authorName,
    required this.avatar,
    required this.mentionNames,
    required this.mentionLabels,
    required this.agentMentionPubkeys,
    required this.onLongPressDetails,
    required this.besideAvatars,
    required this.contentKey,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final snapshotKey = useMemoized(GlobalKey.new, const []);
    final runs = quietRunsOpenProvider(channelId);
    final style = _quietLineTextStyle.copyWith(color: context.colors.onSurface);
    final radius = BorderRadius.circular(Radii.lg);
    return Padding(
      key: ValueKey('quiet-agent-run-${message.id}'),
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
                        .read(runs.notifier)
                        .open(message.id, keepPlace: true),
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
                              // The line's label already names the author.
                              if (part == QuietRunPart.namedLine)
                                Flexible(
                                  child: ExcludeSemantics(
                                    child: Text(
                                      '$authorName: ',
                                      style: style.copyWith(
                                        fontWeight: FontWeight.w600,
                                      ),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                    ),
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
}
