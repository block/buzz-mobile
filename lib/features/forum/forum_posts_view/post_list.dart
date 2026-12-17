part of '../forum_posts_view.dart';

class _PostList extends ConsumerWidget {
  const _PostList({
    required this.posts,
    required this.channelId,
    required this.isMember,
    required this.isArchived,
    required this.currentPubkey,
    required this.topInset,
    required this.composing,
  });

  final List<ForumPost> posts;
  final String channelId;
  final bool isMember;
  final bool isArchived;
  final String? currentPubkey;
  final double topInset;

  /// Whether the composer is open, which takes the New post button away.
  final ValueListenable<bool> composing;

  static const _statusRoomKey = ValueKey('forum-list-status-room');

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final postsProvider = forumPostsProvider(channelId);
    return BeeRefreshIndicator(
      // Reads the forum posts. Desktop and agent posts are already live.
      onRefresh: () async {
        ref.invalidate(postsProvider);
        await ref.read(postsProvider.future);
      },
      child: ListView.custom(
        padding: EdgeInsets.only(
          top: topInset,
          left: Grid.gutter,
          right: Grid.gutter,
          bottom: MediaQuery.viewPaddingOf(context).bottom + Grid.xs,
        ),
        // The posts. The room for the status, after them, is not one.
        semanticChildCount: posts.length,
        childrenDelegate: SliverChildBuilderDelegate(
          childCount: posts.length + 1,
          semanticIndexCallback: (_, index) =>
              index < posts.length ? index : null,
          // A card keeps its place in the tree when posts arrive above it.
          findChildIndexCallback: (key) {
            if (key == _statusRoomKey) return posts.length;
            final index = posts.indexWhere(
              (post) => ValueKey(post.eventId) == key,
            );
            return index < 0 ? null : index;
          },
          (context, index) {
            if (index == posts.length) {
              // Only the room is built again when the composer opens or
              // closes, not the cards.
              return ValueListenableBuilder(
                key: _statusRoomKey,
                valueListenable: composing,
                builder: (context, composing, _) => _StatusBannerSpacer(
                  showsNewPost: _showsNewPost(
                    isMember: isMember,
                    isArchived: isArchived,
                    composing: composing,
                  ),
                ),
              );
            }
            final post = posts[index];
            return Padding(
              key: ValueKey(post.eventId),
              padding: EdgeInsets.only(top: index == 0 ? 0 : Grid.xxs),
              child: ForumPostCard(
                post: post,
                currentPubkey: currentPubkey,
                onTap: () => _openThread(context, post),
                onDelete: (eventId) => deleteForumEvent(
                  ref,
                  channelId: channelId,
                  eventId: eventId,
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  void _openThread(BuildContext context, ForumPost post) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ForumThreadPage(
          channelId: channelId,
          postEventId: post.eventId,
          currentPubkey: currentPubkey,
          isMember: isMember,
          isArchived: isArchived,
        ),
      ),
    );
  }
}
