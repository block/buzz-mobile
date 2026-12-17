import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../../shared/channels/edit_authority_evidence.dart';
import '../../shared/channels/message_edit_rules.dart';
import '../../shared/relay/relay.dart';
import '../channels/channel_messages_provider.dart';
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
/// Uses [channelMessagesProvider] for channel history and live updates.
/// Watching this provider can start the channel's history request or restart
/// it when the channel provider resumes after its live subscription closed
/// or was refused. Polling and pull-to-refresh add no separate history
/// request for desktop or agent posts. The channel normally requests up to
/// 50 top-level events across event kinds. When it falls back to legacy
/// history, it requests up to 200 events total, including replies. Use
/// [ForumChannelPostsNotifier.retry] after a failed or refused channel read.
///
/// A post shows as the channel timeline would show it: with the edit
/// [winningEdits] accepts for it applied, and left out when a deletion
/// event names it. A post stays once loaded, with the edits of it, when a
/// later read of the channel leaves it out. It goes when a deletion event
/// names it, when newer posts fill the list, when the relay refuses access
/// to the channel, and when the account or the community changes.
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
    // Only the posts, with what can change or remove one, are kept: the
    // list shows no replies, reactions or notices.
    final loaded = {
      ..._kept,
      for (final event in events)
        if (_isPost(event) || _changesPosts(event)) event.id: event,
    }.values.toList();
    final authority = watchEditAuthority(ref, loaded);
    final deleted = deletionTargets(loaded);
    final edits = winningEdits(
      loaded,
      deletedIds: deleted,
      agentOwners: authority.owners,
      relayPubkey: authority.relayKey,
    );
    final posts = ForumPost.newestFirst([
      for (final event in loaded)
        if (_isPost(event) && !deleted.contains(event.id))
          _shownPost(event, winningEditOf(edits, event)),
    ]).take(_retainedPostLimit).toList();
    final ids = {for (final post in posts) post.eventId};
    _kept = {
      for (final event in loaded)
        if (ids.contains(event.id) || _editsOneOf(event, ids)) event.id: event,
    };
    return ForumPost.keepUnchanged(_posts, posts);
  }

  /// [event] as the list shows it, with [edit], the edit that wins for it,
  /// applied.
  ForumPost _shownPost(NostrEvent event, NostrEvent? edit) {
    final shown = contentWithEdit(event, edit);
    return ForumPost(
      eventId: event.id,
      pubkey: event.pubkey,
      content: shown.content,
      kind: event.kind,
      createdAt: event.createdAt,
      channelId: channelId,
      tags: shown.tags,
    );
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

bool _changesPosts(NostrEvent event) =>
    isDeletionEvent(event) || event.kind == EventKind.streamMessageEdit;

bool _editsOneOf(NostrEvent event, Set<String> ids) =>
    event.kind == EventKind.streamMessageEdit &&
    event.tags.any(
      (tag) =>
          tag.length >= 2 &&
          tag[0] == 'e' &&
          ids.contains(tag[1].toLowerCase()),
    );
