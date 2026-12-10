part of '../message_content.dart';

const _quietLineTextStyle = TextStyle(
  fontFamily: 'Inter',
  fontSize: 14,
  fontWeight: FontWeight.w400,
  height: 20 / 14,
  letterSpacing: -0.2,
);

/// A [QuietRun] of quiet agent messages (`audience: agents`) as one timeline
/// row, as desktop shows it. Folded, the run is one outlined line showing its
/// latest update. Tapping the line opens a panel that lists every update under
/// a Collapse row.
///
/// [row] builds each message's own row as a [QuietRunPart]; see
/// [QuietAgentMessage].
class QuietAgentRun extends HookConsumerWidget {
  final String channelId;
  final List<TimelineMessage> messages;
  final String? currentPubkey;

  /// Builds the row of [message] as [part].
  final Widget Function(TimelineMessage message, QuietRunPart part) row;

  const QuietAgentRun({
    super.key,
    required this.channelId,
    required this.messages,
    required this.currentPubkey,
    required this.row,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final runs = quietRunsOpenProvider(channelId);
    final open = ref.watch(
      runs.select((state) => quietRunIsOpen(state, messages)),
    );
    final latest = messages.last;
    final author = latest.pubkey.toLowerCase();
    final Widget child;
    if (!open) {
      child = row(
        latest,
        messages.any((message) => message.pubkey.toLowerCase() != author)
            ? QuietRunPart.namedLine
            : QuietRunPart.line,
      );
    } else {
      // A two-person conversation shows no avatars, so neither does the run.
      final besideAvatars =
          currentPubkey?.toLowerCase() != author &&
          showMessageAuthorName(ref, channelId, latest.pubkey, currentPubkey);
      final color = context.tertiaryTextColor;
      child = Padding(
        padding: EdgeInsets.only(
          left: besideAvatars ? messageAvatarSize + messageAvatarContentGap : 0,
          right: Grid.xs,
          top: Grid.quarter,
          bottom: Grid.half,
        ),
        child: DecoratedBox(
          decoration: BoxDecoration(
            border: Border.all(color: context.colors.outlineVariant),
            borderRadius: BorderRadius.circular(Radii.lg),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: Grid.xxs),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Semantics(
                  key: ValueKey('quiet-agent-collapse-${messages.first.id}'),
                  button: true,
                  expanded: true,
                  child: InkWell(
                    onTap: () => ref
                        .read(runs.notifier)
                        .collapse(messages.map((message) => message.id)),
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
                ),
                for (final message in messages)
                  KeyedSubtree(
                    key: ValueKey('quiet-agent-update-${message.id}'),
                    child: row(message, QuietRunPart.update),
                  ),
              ],
            ),
          ),
        ),
      );
    }
    // A zero-length AnimatedSize re-dirties itself in its own layout.
    if (MediaQuery.disableAnimationsOf(context)) return child;
    return AnimatedSize(
      duration: const Duration(milliseconds: 200),
      curve: Curves.easeOutCubic,
      alignment: Alignment.topCenter,
      child: child,
    );
  }
}
