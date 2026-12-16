import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../../shared/relay/relay.dart';
import 'forum_channel_posts.dart';
import 'forum_models.dart';
import 'forum_provider.dart';

/// What the forum list says about its two sources: the forum-post read
/// ([forumPostsProvider]) and the channel's history
/// ([forumChannelPostsProvider]).
enum ForumListStatus {
  /// Both sources gave their history, and neither has failed since.
  current,

  /// A source has yet to give its history, or a Retry is reading.
  loading,

  /// As [loading], with the relay disconnected.
  offline,

  /// The last read of a source to finish failed. The reads that follow on
  /// their own leave this as it is until one succeeds, so Retry stays.
  failed,

  /// The relay refused a source access to the channel.
  refused,

  /// As [refused], while a Retry reads again.
  refusedReading;

  /// Whether the list is hidden, with the posts already loaded: a refusal is
  /// for the whole channel.
  bool get hidesPosts => this == refused || this == refusedReading;
}

/// The [ForumListStatus] of forum [channelId].
///
/// Only a change of status notifies, so a poll that starts and ends with the
/// same status builds nothing again.
final forumListStatusProvider =
    NotifierProvider.family<ForumListStatusNotifier, ForumListStatus, String>(
      ForumListStatusNotifier.new,
    );

class ForumListStatusNotifier extends Notifier<ForumListStatus> {
  ForumListStatusNotifier(this.channelId);

  final String channelId;

  /// Whether a forum-post read that [retry] started is running. It shows as
  /// loading, where a read that follows a failure on its own does not.
  var _retrying = false;

  @override
  ForumListStatus build() {
    final posts = ref.watch(forumPostsStateProvider(channelId));
    final history = ref.watch(
      forumChannelPostsProvider(channelId).select((state) => state.history),
    );
    final offline = ref.watch(
      relaySessionProvider.select(
        (session) => session.status == SessionStatus.disconnected,
      ),
    );
    if (!posts.isLoading) _retrying = false;
    if (_refused(posts) || history == ForumChannelHistory.denied) {
      return _retrying
          ? ForumListStatus.refusedReading
          : ForumListStatus.refused;
    }
    final postsFailed = posts.hasError && !_retrying;
    if (posts.hasValue &&
        !posts.hasError &&
        history == ForumChannelHistory.ready) {
      return ForumListStatus.current;
    }
    if (offline) return ForumListStatus.offline;
    return postsFailed || history == ForumChannelHistory.failed
        ? ForumListStatus.failed
        : ForumListStatus.loading;
  }

  /// Reads again each source that failed or was refused. After a refusal
  /// the forum-post read runs again too, whichever source was refused.
  void retry() {
    final posts = ref.read(forumPostsStateProvider(channelId));
    final history = ref.read(forumChannelPostsProvider(channelId)).history;
    final channelRefused = history == ForumChannelHistory.denied;
    if (posts.hasError || _refused(posts) || channelRefused) {
      _retrying = true;
      ref.invalidate(forumPostsProvider(channelId));
    }
    if (channelRefused || history == ForumChannelHistory.failed) {
      ref.read(forumChannelPostsProvider(channelId).notifier).retry();
    }
    ref.invalidateSelf();
  }
}

/// Whether the channel page can show connection placeholders over forum
/// [channelId].
///
/// True only while the forum's list is empty and its combined status is
/// [ForumListStatus.loading]. A refusal of either source, a failed read, an
/// offline forum and a forum that loaded with no posts do not qualify: each
/// shows its own state, and the page leaves it uncovered.
final forumAwaitsPostsProvider = Provider.family<bool, String>((
  ref,
  channelId,
) {
  final loading = ref.watch(
    forumListStatusProvider(
      channelId,
    ).select((status) => status == ForumListStatus.loading),
  );
  final noPosts = ref.watch(
    forumPostListProvider(channelId).select((posts) => posts.isEmpty),
  );
  return noPosts && loading;
});

bool _refused(AsyncValue<ForumPostsResponse> posts) =>
    posts.value?.accessDenied ?? false;
