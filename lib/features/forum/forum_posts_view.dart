import '../../shared/widgets/adaptive_conversation_pane.dart';
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:buzz/shared/theme/buzz_icons.dart';

import '../../shared/relay/relay.dart';
import '../../shared/theme/theme.dart';
import '../../shared/widgets/buzz_loading_indicator.dart';
import '../../shared/widgets/frosted_app_bar.dart';
import '../../shared/widgets/load_error_view.dart';
import '../../shared/widgets/bee_refresh_indicator.dart';
import '../channels/channel.dart';
import '../channels/compose_bar.dart';
import 'forum_list_status.dart';
import 'forum_models.dart';
import 'forum_post_card.dart';
import 'forum_provider.dart';
import 'forum_thread_page.dart';

part 'forum_posts_view/post_list.dart';
part 'forum_posts_view/status_views.dart';

/// The width the New post button takes at the end of the list's bottom edge:
/// the button, its margin and a gap.
const _newPostButtonExtent = kFloatingActionButtonMargin + 56.0 + Grid.xxs;

/// Whether the New post button shows: to a member of a forum that is not
/// archived, while the composer is closed.
bool _showsNewPost({
  required bool isMember,
  required bool isArchived,
  required bool composing,
}) => isMember && !isArchived && !composing;

/// What [_ListStatus] keeps clear at the right of the list's bottom edge: the
/// New post button when it shows, the list's gutter when it does not.
double _statusRightInset({required bool showsNewPost}) =>
    showsNewPost ? _newPostButtonExtent : Grid.gutter;

/// The body of a forum channel: its posts, newest first, with the state of
/// the reads they come from.
///
/// The New post button opens the composer, and a tap on a post opens its
/// thread in [ForumThreadPage].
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
    final statusProvider = forumListStatusProvider(channel.id);
    final posts = ref.watch(forumPostListProvider(channel.id));
    // The reads report through [_NoPosts] and [_ListStatus], which watch the
    // status themselves, so a change of it builds no card again.
    final hidesPosts = ref.watch(
      statusProvider.select((status) => status.hidesPosts),
    );
    final isComposing = useState(false);
    // A queued attachment can finish after this view is popped. Capture the
    // app-level provider container instead of retaining the route's WidgetRef.
    final providerContainer = ProviderScope.containerOf(context, listen: false);
    final forumDelivery = ForumEventDelivery.capture(providerContainer);

    final paneShown = ConversationPaneScope.isShownOf(context);
    // False while an opaque route covers the forum. Riverpod pauses what this
    // view and the channel page watch for as long. A read from the timer
    // would then resume the channel's provider, which requests its history
    // again when its live subscription was closed or refused.
    final routeShown = TickerMode.valuesOf(context).enabled;
    // Poll the mobile forum-post request every 15 seconds while the forum is
    // visible. Desktop and agent posts come from the channel subscription.
    // Pause polling while another tab hides the conversation or another
    // route covers the forum. Also pause while either source reports access
    // denied or the mobile request has ended with a relay deadline error.
    // When the forum is opened or becomes visible again, retry the mobile
    // request once if either condition already holds. The Retry button can
    // also retry a failed channel history request.
    useEffect(() {
      if (!paneShown || !routeShown) return null;
      // Hooks run effects during build, so defer the read past it.
      if (ref.read(statusProvider).hidesPosts ||
          isSettledRelayDeadline(ref.read(postsProvider))) {
        Future.microtask(() {
          if (context.mounted) ref.invalidate(postsProvider);
        });
      }
      final timer = Stream.periodic(const Duration(seconds: 15)).listen((_) {
        if (ref.read(statusProvider).hidesPosts) return;
        if (!isSettledRelayDeadline(ref.read(postsProvider))) {
          ref.invalidate(postsProvider);
        }
      });
      return timer.cancel;
    }, [channel.id, paneShown, routeShown]);

    // The forum posts are read again when the connection comes back after
    // a read failed, as the channel reads its messages again.
    ref.listen(
      relaySessionProvider.select(
        (session) => session.status == SessionStatus.connected,
      ),
      (_, connected) {
        final posts = ref.read(postsProvider);
        if (connected && posts.hasError && !isSettledRelayDeadline(posts)) {
          ref.invalidate(postsProvider);
        }
      },
    );

    final topInset = headerHeight ?? frostedAppBarHeight(context);
    // The channel page builds this view again for every message the channel
    // takes in. The same list widget is handed back until what it shows
    // changes, so those builds reach no card.
    final postList = useMemoized(
      () => _PostList(
        posts: posts,
        channelId: channel.id,
        isMember: channel.isMember,
        isArchived: channel.isArchived,
        currentPubkey: currentPubkey,
        topInset: topInset,
        composing: isComposing,
      ),
      [
        posts,
        channel.id,
        channel.isMember,
        channel.isArchived,
        currentPubkey,
        topInset,
        isComposing,
      ],
    );
    final showsNewPost = _showsNewPost(
      isMember: channel.isMember,
      isArchived: channel.isArchived,
      composing: isComposing.value,
    );

    return Column(
      children: [
        Expanded(
          child: Scaffold(
            // Transparent so the parent Scaffold's background shows through.
            backgroundColor: Colors.transparent,
            floatingActionButton: showsNewPost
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
            body: hidesPosts || posts.isEmpty
                ? _NoPosts(channel: channel, topInset: topInset)
                : Stack(
                    fit: StackFit.expand,
                    children: [
                      postList,
                      // Over the list, not a row of it: the status comes and
                      // goes without moving a post.
                      Positioned(
                        left: Grid.gutter,
                        right: _statusRightInset(showsNewPost: showsNewPost),
                        bottom:
                            MediaQuery.viewPaddingOf(context).bottom + Grid.xs,
                        child: _ListStatus(channelId: channel.id),
                      ),
                    ],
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
}
