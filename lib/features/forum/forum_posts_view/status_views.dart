part of '../forum_posts_view.dart';

/// What shows in place of the list: why there are no posts to show.
class _NoPosts extends ConsumerWidget {
  const _NoPosts({required this.channel, required this.topInset});

  final Channel channel;
  final double topInset;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final provider = forumListStatusProvider(channel.id);
    return switch (ref.watch(provider)) {
      ForumListStatus.loading ||
      ForumListStatus.refusedReading => _Loading(topInset: topInset),
      ForumListStatus.offline => _Offline(topInset: topInset),
      ForumListStatus.failed || ForumListStatus.refused => _LoadFailed(
        topInset: topInset,
        message: 'Failed to load posts',
        onRetry: ref.read(provider.notifier).retry,
      ),
      // The forum is empty only once both sources say so.
      ForumListStatus.current => Center(
        child: SingleChildScrollView(
          child: _EmptyState(
            isMember: channel.isMember,
            isArchived: channel.isArchived,
          ),
        ),
      ),
    };
  }
}

/// What the sources of the list report while it shows posts. Nothing while
/// they are current.
class _ListStatus extends ConsumerWidget {
  const _ListStatus({required this.channelId});

  final String channelId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final provider = forumListStatusProvider(channelId);
    final Widget report;
    switch (ref.watch(provider)) {
      case ForumListStatus.current ||
          ForumListStatus.refused ||
          ForumListStatus.refusedReading:
        return const SizedBox.shrink();
      case ForumListStatus.loading:
        report = const Center(
          child: BuzzLoadingIndicator(
            size: 20,
            semanticLabel: 'Loading more posts',
          ),
        );
      case ForumListStatus.offline:
        report = const _StatusText(_offlineText);
      case ForumListStatus.failed:
        report = Row(
          children: [
            const Expanded(child: _StatusText('Couldn’t load all posts')),
            TextButton(
              onPressed: ref.read(provider.notifier).retry,
              child: const Text('Retry'),
            ),
          ],
        );
    }
    return Material(
      key: const ValueKey('forum-list-status'),
      color: context.colors.surfaceContainerHighest,
      elevation: 2,
      borderRadius: BorderRadius.circular(Radii.row),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: kMinInteractiveDimension),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: Grid.xs),
          child: report,
        ),
      ),
    );
  }
}

class _StatusText extends StatelessWidget {
  const _StatusText(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Semantics(
    liveRegion: true,
    child: Text(text, style: context.textTheme.bodyMedium),
  );
}

const _offlineText = 'No connection';

class _Offline extends StatelessWidget {
  const _Offline({required this.topInset});

  final double topInset;

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.only(top: topInset),
    child: Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            BuzzIcons.wifiOff,
            size: Grid.lg,
            color: context.colors.onSurfaceVariant,
          ),
          const SizedBox(height: Grid.xxs),
          Semantics(
            liveRegion: true,
            child: Text(
              _offlineText,
              style: context.textTheme.bodyMedium?.copyWith(
                color: context.colors.onSurfaceVariant,
              ),
            ),
          ),
        ],
      ),
    ),
  );
}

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
