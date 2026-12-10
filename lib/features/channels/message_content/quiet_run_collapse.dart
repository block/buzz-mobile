part of '../message_content.dart';

const _quietLineTextStyle = TextStyle(
  fontFamily: 'Inter',
  fontSize: 14,
  fontWeight: FontWeight.w400,
  height: 20 / 14,
  letterSpacing: -0.2,
);

/// The Collapse row above an open run of quiet agent messages
/// (`audience: agents`), which folds the run back into one line. The run's
/// updates show below it as ordinary message rows; see [QuietRunHead].
class QuietRunCollapse extends ConsumerWidget {
  final String channelId;

  /// The ids of every message in the run.
  final List<String> runIds;

  /// The author of the run's first update, whose bubble sits below this row.
  final String authorPubkey;
  final String? currentPubkey;

  const QuietRunCollapse({
    super.key,
    required this.channelId,
    required this.runIds,
    required this.authorPubkey,
    required this.currentPubkey,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Line up with the text of the bubble below. A two-person conversation
    // shows no avatars, so it leaves no room for one.
    final besideAvatars =
        currentPubkey?.toLowerCase() != authorPubkey.toLowerCase() &&
        showMessageAuthorName(ref, channelId, authorPubkey, currentPubkey);
    final color = context.tertiaryTextColor;
    return Semantics(
      key: ValueKey('quiet-agent-collapse-${runIds.first}'),
      button: true,
      expanded: true,
      child: InkWell(
        onTap: () => ref
            .read(quietRunsOpenProvider(channelId).notifier)
            .collapse(runIds),
        borderRadius: BorderRadius.circular(Radii.lg),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 44),
          child: Padding(
            padding: EdgeInsets.only(
              left:
                  messageBubbleHorizontalInset +
                  (besideAvatars
                      ? messageAvatarSize + messageAvatarContentGap
                      : 0),
              right: messageBubbleHorizontalInset,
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
}
