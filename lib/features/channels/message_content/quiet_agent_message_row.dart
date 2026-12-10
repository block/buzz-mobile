part of '../message_content.dart';

/// The size of each update's avatar in an open run.
const _quietUpdateAvatarSize = 20.0;

/// One message of a [QuietAgentRun], shown as [part].
///
/// As a line, it is the folded run: an outlined line beside the author's
/// avatar that shows the message, and opens the run when tapped. As an update
/// of the open run, it shows the author's avatar, a preview and the time;
/// tapping it shows [body], the conversation's ordinary row for the message,
/// with its reactions, media and links.
///
/// Long-pressing the line or an update offers the message's actions, and
/// either starts a reply drag when a [MessageSwipeReply] around this row
/// tests [contentKey].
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

  /// The conversation's ordinary row for the message, shown when its update
  /// is open.
  final Widget body;

  /// Marks the line or update, for a reply drag to test.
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
    required this.body,
    required this.contentKey,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final snapshotKey = useMemoized(GlobalKey.new, const []);
    final runs = quietRunsOpenProvider(channelId);
    final style = _quietLineTextStyle.copyWith(color: context.colors.onSurface);
    Widget preview(int maxLines) => MessagePreview(
      content: message.content,
      tags: message.tags,
      mentionNames: mentionNames,
      mentionLabels: mentionLabels,
      agentMentionPubkeys: agentMentionPubkeys,
      maxLines: maxLines,
      baseStyle: style,
    );
    if (part == QuietRunPart.update) {
      final open = ref.watch(
        runs.select((state) => state.updates.contains(message.id)),
      );
      return _update(context, ref, open, snapshotKey, preview(3));
    }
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
                    onTap: () => ref.read(runs.notifier).open(message.id),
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
                              if (part == QuietRunPart.namedLine)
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
                              Flexible(flex: 2, child: preview(1)),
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

  /// One update of the open run: tapping it shows or hides [body].
  Widget _update(
    BuildContext context,
    WidgetRef ref,
    bool open,
    GlobalKey snapshotKey,
    Widget preview,
  ) {
    final time = Text(
      formatMessageTime(message.createdAt),
      style: _quietLineTextStyle.copyWith(
        fontSize: 12,
        color: context.tertiaryTextColor,
      ),
    );
    final header = MessageLongPressInkWell(
      onTap: () => ref
          .read(quietRunsOpenProvider(channelId).notifier)
          .toggleUpdate(message.id),
      onLongPressDetails: onLongPressDetails,
      borderRadius: BorderRadius.circular(Radii.md),
      highlightColor: context.colors.primary.withValues(alpha: 0.1),
      snapshotKey: snapshotKey,
      child: RepaintBoundary(
        key: snapshotKey,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 44),
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: messageBubbleHorizontalInset,
              vertical: Grid.xxs,
            ),
            child: Row(
              crossAxisAlignment: open
                  ? CrossAxisAlignment.center
                  : CrossAxisAlignment.start,
              children: [
                ExcludeSemantics(child: avatar(_quietUpdateAvatarSize)),
                const SizedBox(width: Grid.xs),
                if (open)
                  time
                else ...[
                  Expanded(child: MessageReplyDragTarget(child: preview)),
                  const SizedBox(width: Grid.xs),
                  time,
                ],
              ],
            ),
          ),
        ),
      ),
    );
    final control = MergeSemantics(
      key: ValueKey('quiet-agent-entry-${message.id}'),
      child: Semantics(
        button: true,
        expanded: open,
        label: authorName,
        child: header,
      ),
    );
    return Column(
      key: contentKey,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        control,
        // The ordinary row, with its own semantics, so a screen reader reaches
        // each of its links.
        if (open)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: Grid.xxs),
            child: body,
          ),
      ],
    );
  }
}
