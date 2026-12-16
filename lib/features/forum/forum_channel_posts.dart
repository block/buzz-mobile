import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../../shared/relay/relay.dart';
import '../channels/channel_messages_provider.dart';
import '../channels/edit_authority.dart';
import '../channels/timeline_message.dart';
import 'forum_models.dart';

/// The most desktop and agent posts kept for one forum.
const _retainedPostLimit = 50;

/// How far the channel's own read of its history has come, as the forum
/// list reports it.
enum ForumChannelHistory {
  /// No read has finished for the account in use.
  pending,

  /// A read gave the channel's history, and none has failed since.
  ready,

  /// The last read to finish failed. A read that follows on its own, as
  /// after a reconnect, leaves this as it is until it finishes.
  failed,

  /// The relay refused access to the channel.
  denied,
}

/// The desktop and agent posts of a forum, with the state of the read they
/// come from.
typedef ForumChannelPosts = ({
  List<ForumPost> posts,
  ForumChannelHistory history,
});

/// The desktop (kind:9) and agent (kind:40002) posts of forum [channelId],
/// newest first.
///
/// They come from [channelMessagesProvider], whose history the channel page
/// requests and keeps live for every channel it shows. Opening, polling and
/// pulling to refresh a forum add no separate history request for these
/// posts. The channel's first history request shares its fifty rows with
/// other kinds of message, so a forum can start with fewer than fifty of
/// them, and nothing pages to fill the list.
///
/// Watching this watches [channelMessagesProvider], and the first listener
/// of that provider starts its history request. On the channel page the
/// page is already listening. Reading this while nothing listens to the
/// channel, as under a route that covers the page, resumes the channel,
/// which requests its history again when its live subscription was closed
/// or refused. The forum view therefore reads nothing here from a timer
/// while it is covered.
///
/// A post shows as the channel timeline would show it: [TimelineFormatter]
/// applies the edits it accepts and leaves out a post that a deletion event
/// names. A post stays once loaded, with the edits of it, when a later read
/// of the channel leaves it out. It goes when a deletion event names it,
/// when newer posts fill the list, when the relay refuses access to the
/// channel, and when the account or the community changes.
final forumChannelPostsProvider =
    NotifierProvider.family<
      ForumChannelPostsNotifier,
      ForumChannelPosts,
      String
    >(ForumChannelPostsNotifier.new);

class ForumChannelPostsNotifier extends Notifier<ForumChannelPosts> {
  ForumChannelPostsNotifier(this.channelId);

  final String channelId;

  /// What [channelMessagesProvider] keeps its history for: one object per
  /// account and community.
  Object? _historyOwner;
  var _formatter = TimelineFormatter();

  /// The posts shown and the edits that name them, by event id.
  var _kept = <String, NostrEvent>{};
  var _posts = const <ForumPost>[];
  var _history = ForumChannelHistory.pending;

  @override
  ForumChannelPosts build() {
    // The channel's messages start over when this changes, and so does what
    // is kept here: no post or failure of one account shows to another.
    final historyOwner = ref.watch(channelTimelineSnapshotProvider(channelId));
    if (!identical(historyOwner, _historyOwner)) {
      _historyOwner = historyOwner;
      _forgetPosts();
      _history = ForumChannelHistory.pending;
    }
    final provider = channelMessagesProvider(channelId);
    final messages = ref.watch(provider);
    final channel = ref.read(provider.notifier);
    if (channel.isAccessDenied) {
      _forgetPosts();
    } else {
      _posts = _mergeAndRetain(messages.value ?? const []);
    }
    _history = _historyAfter(messages, channel);
    return (posts: _posts, history: _history);
  }

  /// Requests the channel's history again after a failure or a refusal, as
  /// the channel page's own Retry does. Does nothing while a request for it
  /// is running.
  void retry() {
    final provider = channelMessagesProvider(channelId);
    final channel = ref.read(provider.notifier);
    if (ref.read(provider).isLoading || channel.isCatchingUp) return;
    ref.invalidate(provider);
    // A refusal stands until a read succeeds.
    if (channel.isAccessDenied) return;
    _history = ForumChannelHistory.pending;
    state = (posts: _posts, history: _history);
  }

  void _forgetPosts() {
    _formatter = TimelineFormatter();
    _kept = {};
    _posts = const [];
  }

  ForumChannelHistory _historyAfter(
    AsyncValue<List<NostrEvent>> messages,
    ChannelMessagesNotifier channel,
  ) {
    if (channel.isAccessDenied) return ForumChannelHistory.denied;
    if (messages.hasError || channel.historyRefreshFailed) {
      return ForumChannelHistory.failed;
    }
    final reading = messages.isLoading || channel.isCatchingUp;
    if (reading && _history != ForumChannelHistory.denied) return _history;
    return channel.hasLoadedHistory
        ? ForumChannelHistory.ready
        : ForumChannelHistory.pending;
  }

  /// Merges [events], the channel's messages, with the posts and edits
  /// retained from earlier, and retains the newest [_retainedPostLimit] posts
  /// of the result with the edits that name them. Returns those posts.
  List<ForumPost> _mergeAndRetain(List<NostrEvent> events) {
    // Only the posts, with what can change or remove one, are formatted:
    // the list shows no replies, reactions or notices.
    final loaded = {
      ..._kept,
      for (final event in events)
        if (_isPost(event) || _changesPosts(event)) event.id: event,
    };
    final formatted = loaded.values.toList();
    final authority = watchEditAuthority(ref, formatted);
    final shown = _formatter.format(
      formatted,
      agentOwners: authority.owners,
      relayPubkey: authority.relayKey,
    );
    final posts = ForumPost.newestFirst([
      for (final message in shown)
        ForumPost(
          eventId: message.id,
          pubkey: message.pubkey,
          content: message.content,
          kind: loaded[message.id]!.kind,
          createdAt: message.createdAt,
          channelId: channelId,
          tags: message.tags,
        ),
    ]).take(_retainedPostLimit).toList();
    final ids = {for (final post in posts) post.eventId};
    _kept = {
      for (final event in formatted)
        if (ids.contains(event.id) || _editsOneOf(event, ids)) event.id: event,
    };
    return ForumPost.keepUnchanged(_posts, posts);
  }

  bool _isPost(NostrEvent event) =>
      (event.kind == EventKind.streamMessage ||
          event.kind == EventKind.streamMessageV2) &&
      event.channelId == channelId &&
      event.threadReference.parentId == null;

  @override
  bool updateShouldNotify(ForumChannelPosts previous, ForumChannelPosts next) =>
      previous != next;
}

bool _isDeletion(NostrEvent event) =>
    event.kind == EventKind.deletion ||
    event.kind == EventKind.nip29DeleteEvent;

bool _changesPosts(NostrEvent event) =>
    _isDeletion(event) || event.kind == EventKind.streamMessageEdit;

bool _editsOneOf(NostrEvent event, Set<String> ids) =>
    event.kind == EventKind.streamMessageEdit &&
    event.tags.any(
      (tag) =>
          tag.length >= 2 &&
          tag[0] == 'e' &&
          ids.contains(tag[1].toLowerCase()),
    );
