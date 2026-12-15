part of '../forum_posts_view.dart';

const _messagesFailedText = 'Couldn’t load desktop and agent posts';

class _Loading extends StatelessWidget {
  const _Loading({required this.topInset});

  final double topInset;

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.only(top: topInset),
    child: const Center(
      child: BuzzLoadingIndicator(size: 44, semanticLabel: 'Loading posts'),
    ),
  );
}

class _LoadFailed extends StatelessWidget {
  const _LoadFailed({
    required this.topInset,
    required this.message,
    required this.onRetry,
  });

  final double topInset;
  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.only(top: topInset),
    child: Center(
      child: SingleChildScrollView(
        child: LoadErrorView(message: message, onRetry: onRetry),
      ),
    ),
  );
}

/// The loading or failure row of the desktop and agent read, shown above
/// the posts that did load: loading when [onRetry] is null, failed otherwise.
class _MessagesNotice extends StatelessWidget {
  const _MessagesNotice({required this.onRetry});

  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    final onRetry = this.onRetry;
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: kMinInteractiveDimension),
      child: onRetry == null
          ? const Center(
              child: BuzzLoadingIndicator(
                size: 20,
                semanticLabel: 'Loading desktop and agent posts',
              ),
            )
          : Row(
              children: [
                Expanded(
                  child: Semantics(
                    liveRegion: true,
                    child: Text(
                      _messagesFailedText,
                      style: context.textTheme.bodyMedium?.copyWith(
                        color: context.colors.error,
                      ),
                    ),
                  ),
                ),
                TextButton(onPressed: onRetry, child: const Text('Retry')),
              ],
            ),
    );
  }
}

class _EmptyState extends StatelessWidget {
  final bool isMember;
  final bool isArchived;

  const _EmptyState({required this.isMember, required this.isArchived});

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: Grid.sm),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              BuzzIcons.messageSquareText,
              size: Grid.xl,
              color: context.colors.onSurfaceVariant,
            ),
            const SizedBox(height: Grid.xxs),
            Text(
              'No posts yet',
              style: context.textTheme.bodyLarge?.copyWith(
                color: context.colors.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: Grid.half),
            Text(
              isArchived
                  ? 'This forum is archived.'
                  : isMember
                  ? 'Start a discussion by creating the first post.'
                  : 'Join this forum to create posts.',
              style: context.textTheme.bodySmall?.copyWith(
                color: context.colors.onSurfaceVariant,
              ),
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
  }
}
