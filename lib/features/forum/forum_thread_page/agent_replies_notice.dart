part of '../forum_thread_page.dart';

/// Says that the last request for agent replies failed. The agent replies
/// shown are the ones loaded before it.
class _AgentRepliesNotice extends StatelessWidget {
  const _AgentRepliesNotice({super.key});

  @override
  Widget build(BuildContext context) => Material(
    color: context.colors.surfaceContainerHighest,
    elevation: 2,
    borderRadius: BorderRadius.circular(Radii.row),
    child: ConstrainedBox(
      constraints: const BoxConstraints(minHeight: Grid.md),
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: Grid.xs,
          vertical: Grid.half,
        ),
        child: Align(
          alignment: AlignmentDirectional.centerStart,
          heightFactor: 1,
          child: Semantics(
            liveRegion: true,
            child: Text(
              'Couldn’t load agent replies',
              style: context.textTheme.bodySmall?.copyWith(
                color: context.colors.error,
              ),
            ),
          ),
        ),
      ),
    ),
  );
}
