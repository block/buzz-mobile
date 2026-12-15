import '../../shared/widgets/adaptive_conversation_pane.dart';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:buzz/shared/theme/buzz_icons.dart';

import '../../shared/relay/relay_closed_policy.dart';
import '../../shared/theme/theme.dart';
import '../../shared/widgets/buzz_loading_indicator.dart';
import '../../shared/widgets/frosted_app_bar.dart';
import '../../shared/widgets/load_error_view.dart';
import '../../shared/widgets/bee_refresh_indicator.dart';
import '../channels/channel.dart';
import '../channels/compose_bar.dart';
import 'forum_models.dart';
import 'forum_post_card.dart';
import 'forum_provider.dart';
import 'forum_thread_page.dart';

/// Main forum view — replaces the old _ForumPlaceholder.
///
/// Shows a list of forum posts for the channel with a FAB to open the compose
/// bar, and navigates to [ForumThreadPage] when a post is tapped.
class ForumPostsView extends HookConsumerWidget {
  final Channel channel;
  final String? currentPubkey;
  final double? headerHeight;

  const ForumPostsView({
    super.key,
    required this.channel,
    required this.currentPubkey,
    this.headerHeight,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final postsProvider = forumPostsProvider(channel.id);
    final messagesProvider = forumMessagesProvider(channel.id);
    final postsAsync = ref.watch(postsProvider);
    final messagesAsync = ref.watch(messagesProvider);
    final posts = ref.watch(forumPostListProvider(channel.id));
    final isComposing = useState(false);
    // A queued attachment can finish after this view is popped. Capture the
    // app-level provider container instead of retaining the route's WidgetRef.
    final providerContainer = ProviderScope.containerOf(context, listen: false);
    final forumDelivery = ForumEventDelivery.capture(providerContainer);

    // The timer, pull to refresh and Retry start a desktop and agent read
    // only when none is in flight: an HTTP timeout followed by the WebSocket
    // request can outlast the refresh interval.
    void reloadMessages() {
      if (!ref.read(messagesProvider).isLoading) {
        ref.invalidate(messagesProvider);
      }
    }

    // Retry for a list that is not shown: reads the forum posts again, and
    // the desktop and agent posts too if that read failed or was refused.
    void reloadHiddenList() {
      ref.invalidate(postsProvider);
      final messages = ref.read(messagesProvider);
      if (messages.hasError || (messages.value?.accessDenied ?? false)) {
        reloadMessages();
      }
    }

    final paneShown = ConversationPaneScope.isShownOf(context);
    // Periodic refresh (every 15s, matching desktop). A settled deadline
    // pauses polling of the read it settled on; reopening the forum is the
    // explicit retry.
    useEffect(() {
      // A conversation hidden behind another tab doesn't poll.
      if (!paneShown) return null;
      // Only a deadline already settled when this surface mounts is a
      // reopen; a first load that fails after mounting is not retried.
      // Hooks run effects during build, so defer the invalidation past it.
      if (isSettledRelayDeadline(ref.read(postsProvider))) {
        Future.microtask(() {
          if (context.mounted) ref.invalidate(postsProvider);
        });
      }
      if (isSettledRelayDeadline(ref.read(messagesProvider))) {
        Future.microtask(() {
          if (context.mounted) ref.invalidate(messagesProvider);
        });
      }
      final timer = Stream.periodic(const Duration(seconds: 15)).listen((_) {
        if (!isSettledRelayDeadline(ref.read(postsProvider))) {
          ref.invalidate(postsProvider);
        }
        if (!isSettledRelayDeadline(ref.read(messagesProvider))) {
          reloadMessages();
        }
      });
      return timer.cancel;
    }, [channel.id, paneShown]);

    // Access to the channel was refused and no read has succeeded since, so
    // nothing of it is shown. The refusal outlasts later failures of the
    // read: the posts from before it must not return until a read succeeds.
    final accessDenied = messagesAsync.value?.accessDenied ?? false;
    // A first read, or a retry of a failed one. A read that follows a
    // successful one shows no loading indicator, like the forum-post read.
    final messagesLoading =
        messagesAsync.isLoading &&
        (messagesAsync.hasError || !messagesAsync.hasValue);
    final messagesFailed = messagesAsync.hasError && !messagesAsync.isLoading;

    final topInset = headerHeight ?? frostedAppBarHeight(context);
    final canPost = channel.isMember && !channel.isArchived;

    return Column(
      children: [
        Expanded(
          child: Scaffold(
            // Transparent so the parent Scaffold's background shows through.
            backgroundColor: Colors.transparent,
            floatingActionButton: canPost && !isComposing.value
                ? FloatingActionButton(
                    heroTag: 'forum-fab',
                    onPressed: () => isComposing.value = true,
                    tooltip: 'New post',
                    shape: const CircleBorder(),
                    child: const Icon(BuzzIcons.plus),
                  )
                : null,
            bottomNavigationBar: isComposing.value
                ? Align(
                    alignment: Alignment.centerRight,
                    heightFactor: 1,
                    child: Padding(
                      padding: const EdgeInsets.only(right: Grid.xxs),
                      child: IconButton(
                        onPressed: () => isComposing.value = false,
                        icon: const Icon(BuzzIcons.x, size: 18),
                        tooltip: 'Dismiss',
                        visualDensity: VisualDensity.compact,
                      ),
                    ),
                  )
                : null,
            body: accessDenied
                ? messagesAsync.isLoading
                      ? _Loading(topInset: topInset)
                      : _LoadFailed(
                          topInset: topInset,
                          message: 'Failed to load posts',
                          onRetry: reloadHiddenList,
                        )
                : postsAsync.when(
                    // A retry from an error shows loading, not the stale error and its Retry.
                    skipLoadingOnRefresh: !postsAsync.hasError,
                    loading: () => _Loading(topInset: topInset),
                    error: (e, _) => _LoadFailed(
                      topInset: topInset,
                      message: 'Failed to load posts',
                      onRetry: reloadHiddenList,
                    ),
                    data: (_) {
                      if (posts.isEmpty) {
                        // The forum is empty only once both reads say so.
                        if (messagesLoading) {
                          return _Loading(topInset: topInset);
                        }
                        if (messagesFailed) {
                          return _LoadFailed(
                            topInset: topInset,
                            message: _messagesFailedText,
                            onRetry: reloadMessages,
                          );
                        }
                        return Center(
                          child: SingleChildScrollView(
                            child: _EmptyState(
                              isMember: channel.isMember,
                              isArchived: channel.isArchived,
                            ),
                          ),
                        );
                      }
                      // The desktop and agent read reports above the posts
                      // that did load.
                      final noticeRows = messagesLoading || messagesFailed
                          ? 1
                          : 0;
                      return BeeRefreshIndicator(
                        onRefresh: () async {
                          ref.invalidate(postsProvider);
                          reloadMessages();
                          await ref.read(postsProvider.future);
                        },
                        child: ListView.separated(
                          padding: EdgeInsets.only(
                            top: topInset,
                            left: Grid.gutter,
                            right: Grid.gutter,
                            bottom:
                                MediaQuery.viewPaddingOf(context).bottom +
                                Grid.xs,
                          ),
                          itemCount: posts.length + noticeRows,
                          separatorBuilder: (_, _) =>
                              const SizedBox(height: Grid.xxs),
                          itemBuilder: (context, index) {
                            if (index < noticeRows) {
                              return _MessagesNotice(
                                onRetry: messagesFailed ? reloadMessages : null,
                              );
                            }
                            final post = posts[index - noticeRows];
                            return ForumPostCard(
                              post: post,
                              currentPubkey: currentPubkey,
                              onTap: () => _openThread(context, post),
                              onDelete: (eventId) async {
                                await deleteForumEvent(
                                  ref,
                                  channelId: channel.id,
                                  eventId: eventId,
                                );
                              },
                            );
                          },
                        ),
                      );
                    },
                  ),
          ),
        ),
        if (isComposing.value) ...[
          ComposeBar(
            channelId: channel.id,
            hintText: 'Write your post\u2026',
            textStyle: messageBodyTextStyle,
            onSend:
                (
                  content,
                  mentionPubkeys, {
                  mediaTags = const <List<String>>[],
                }) async {
                  await forumDelivery.createPost(
                    channelId: channel.id,
                    content: content,
                    mentionPubkeys: mentionPubkeys,
                    mediaTags: mediaTags,
                  );
                  if (context.mounted) isComposing.value = false;
                },
          ),
        ],
      ],
    );
  }

  void _openThread(BuildContext context, ForumPost post) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ForumThreadPage(
          channelId: channel.id,
          postEventId: post.eventId,
          currentPubkey: currentPubkey,
          isMember: channel.isMember,
          isArchived: channel.isArchived,
        ),
      ),
    );
  }
}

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
