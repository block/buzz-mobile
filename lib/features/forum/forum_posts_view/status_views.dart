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
    final status = ref.watch(provider);
    if (!_StatusBanner.statuses.contains(status)) {
      return const SizedBox.shrink();
    }
    return _StatusBanner(
      key: const ValueKey('forum-list-status'),
      status: status,
      onRetry: ref.read(provider.notifier).retry,
    );
  }
}

/// The banner [_ListStatus] shows for [status], one of [statuses].
class _StatusBanner extends StatelessWidget {
  const _StatusBanner({super.key, required this.status, required this.onRetry});

  /// The statuses that [_ListStatus] shows a banner for.
  static const statuses = [
    ForumListStatus.loading,
    ForumListStatus.offline,
    ForumListStatus.failed,
  ];

  final ForumListStatus status;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) => Material(
    color: context.colors.surfaceContainerHighest,
    elevation: 2,
    borderRadius: BorderRadius.circular(Radii.row),
    child: ConstrainedBox(
      constraints: const BoxConstraints(minHeight: kMinInteractiveDimension),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: Grid.xs),
        child: switch (status) {
          ForumListStatus.loading => const Center(
            child: BuzzLoadingIndicator(
              size: 20,
              semanticLabel: 'Loading more posts',
            ),
          ),
          ForumListStatus.offline => const _StatusText(_offlineText),
          // Retry goes under the message when the two do not fit side by
          // side, so large text leaves the message its width.
          ForumListStatus.failed => Wrap(
            alignment: WrapAlignment.spaceBetween,
            runAlignment: WrapAlignment.center,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              const _StatusText('Couldn’t load all posts'),
              TextButton(onPressed: onRetry, child: const Text('Retry')),
            ],
          ),
          ForumListStatus.current ||
          ForumListStatus.refused ||
          ForumListStatus.refusedReading => throw StateError(
            'The forum list shows no banner for $status',
          ),
        },
      ),
    ),
  );
}

/// The room under the last post for [_ListStatus]. It is there whether or
/// not a status shows, so the list is the same length either way.
///
/// It lays out every banner [_ListStatus] can show, at the banner's width and
/// the text size in use, and shows none of them. Its height is the tallest
/// banner's, so at the end of the list the last post is clear of whichever
/// banner shows, however far its text wraps.
class _StatusBannerSpacer extends StatelessWidget {
  const _StatusBannerSpacer({required this.showsNewPost});

  /// Whether the New post button shows, which narrows the banner.
  final bool showsNewPost;

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.only(
      top: Grid.xxs,
      // The list's own padding is the gutter.
      right: _statusRightInset(showsNewPost: showsNewPost) - Grid.gutter,
    ),
    // With no index, the stack lays out every banner and shows none: nothing
    // in it is painted, can be pressed or focused, or reaches a screen
    // reader.
    child: IndexedStack(
      index: null,
      sizing: StackFit.passthrough,
      children: [
        for (final status in _StatusBanner.statuses)
          _StatusBanner(status: status, onRetry: () {}),
      ],
    ),
  );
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
