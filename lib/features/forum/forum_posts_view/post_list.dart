part of '../forum_posts_view.dart';

/// The room kept under the last post for [_ListStatus], whether or not a
/// status shows, so the list is the same length either way.
const _statusRoom = kMinInteractiveDimension + Grid.xxs;

class _PostList extends ConsumerWidget {
  const _PostList({
    required this.posts,
    required this.channelId,
    required this.isMember,
    required this.isArchived,
    required this.currentPubkey,
    required this.topInset,
  });

  final List<ForumPost> posts;
  final String channelId;
  final bool isMember;
  final bool isArchived;
  final String? currentPubkey;
  final double topInset;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final postsProvider = forumPostsProvider(channelId);
    return BeeRefreshIndicator(
      // Reads the forum posts. Desktop and agent posts are already live.
      onRefresh: () async {
        ref.invalidate(postsProvider);
        await ref.read(postsProvider.future);
      },
      child: ListView.builder(
        padding: EdgeInsets.only(
          top: topInset,
          left: Grid.gutter,
          right: Grid.gutter,
          bottom:
              MediaQuery.viewPaddingOf(context).bottom + Grid.xs + _statusRoom,
        ),
        itemCount: posts.length,
        // A card keeps its place in the tree when posts arrive above it.
        findChildIndexCallback: (key) {
          final index = posts.indexWhere(
            (post) => ValueKey(post.eventId) == key,
          );
          return index < 0 ? null : index;
        },
        itemBuilder: (context, index) {
          final post = posts[index];
          return Padding(
            key: ValueKey(post.eventId),
            padding: EdgeInsets.only(top: index == 0 ? 0 : Grid.xxs),
            child: ForumPostCard(
              post: post,
              currentPubkey: currentPubkey,
              onTap: () => _openThread(context, post),
              onDelete: (eventId) =>
                  deleteForumEvent(ref, channelId: channelId, eventId: eventId),
            ),
          );
        },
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
