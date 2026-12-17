import 'package:flutter/foundation.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../../shared/channels/channel_history_source.dart';
import '../../shared/channels/edit_authority_evidence.dart';
import '../../shared/channels/message_edit_rules.dart';
import '../../shared/relay/relay.dart';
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
/// Uses the channel's own history and live updates, through
/// [watchChannelHistoryProvider]. Watching this provider can start the
/// channel's history request or restart it when the channel's read resumes
/// after its live subscription closed or was refused. Polling and
/// pull-to-refresh add no separate history request for desktop or agent
/// posts. The channel normally requests up to 50 top-level events across
/// event kinds. When it falls back to legacy history, it requests up to 200
/// events total, including replies. Use [ForumChannelPostsNotifier.retry]
/// after a failed or refused channel read.
///
/// A post shows as the channel timeline would show it: with the edit
/// [winningEdits] accepts for it applied, and left out when a deletion
/// event names it. A post stays once loaded, with the one edit that wins
/// for it, when a later read of the channel leaves it out. That edit is
/// judged again on every publish, so it stops showing once the evidence
/// its authority rests on no longer supports it. A post goes when a
/// deletion event names it, when newer posts fill the list, when the relay
/// refuses access to the channel, and when the account or the community
/// changes.
final forumChannelPostsProvider =
    NotifierProvider.family<
      ForumChannelPostsNotifier,
      ForumChannelPosts,
      String
    >(ForumChannelPostsNotifier.new);

class ForumChannelPostsNotifier extends Notifier<ForumChannelPosts> {
  ForumChannelPostsNotifier(this.channelId);

  final String channelId;

  /// What the channel keeps its history for: one object per account and
  /// community.
  Object? _historyOwner;

  /// The posts shown, by event id, each with at most one edit of it.
  ///
  /// Bound: at most [_retainedPostLimit] posts, each with its original
  /// event and one edit, so at most 100 events. An edit that lost to
  /// another, or that the rules rejected, is not kept.
  var _kept = <String, _KeptPost>{};
  var _judgedEdits = 0;
  var _posts = const <ForumPost>[];
  var _history = ForumChannelHistory.pending;

  @override
  ForumChannelPosts build() {
    // The channel's messages start over when their owner changes, and so
    // does what is kept here: no post or failure of one account shows to
    // another.
    final channel = ref.watch(watchChannelHistoryProvider)(ref, channelId);
    if (!identical(channel.owner, _historyOwner)) {
      _historyOwner = channel.owner;
      _forgetPosts();
      _history = ForumChannelHistory.pending;
    }
    if (channel.denied) {
      _forgetPosts();
    } else {
      _posts = _mergeAndRetain(channel.events);
    }
    _history = _historyAfter(channel);
    return (posts: _posts, history: _history);
  }

  /// Requests the channel's history again after a failure or a refusal, as
  /// the channel page's own Retry does. Does nothing while a request for it
  /// is running. A refusal keeps showing until a read succeeds.
  void retry() {
    final outcome = ref.read(retryChannelHistoryProvider)(ref, channelId);
    if (outcome != ChannelHistoryRetry.started) return;
    _history = ForumChannelHistory.pending;
    state = (posts: _posts, history: _history);
  }

  /// How many events are kept from earlier publishes, and how many edits
  /// the last publish judged, for tests that bound them.
  @visibleForTesting
  ({int keptEvents, int judgedEdits}) get debugEditWork => (
    keptEvents:
        _kept.length + _kept.values.where((kept) => kept.edit != null).length,
    judgedEdits: _judgedEdits,
  );

  void _forgetPosts() {
    _kept = {};
    _judgedEdits = 0;
    _posts = const [];
  }

  ForumChannelHistory _historyAfter(ChannelHistory channel) {
    if (channel.denied) return ForumChannelHistory.denied;
    if (channel.failed) return ForumChannelHistory.failed;
    if (channel.reading && _history != ForumChannelHistory.denied) {
      return _history;
    }
    return channel.loaded
        ? ForumChannelHistory.ready
        : ForumChannelHistory.pending;
  }

  /// Merges [events], the channel's messages, with the posts and edits
  /// kept from earlier, and keeps the newest [_retainedPostLimit] posts of
  /// the result, each with the edit that wins for it. Returns those posts.
  ///
  /// Work per publish: one pass over [events] for its posts and edits and
  /// one for its deletions, then the edit rules over those and the kept
  /// events, which are at most 100. A kept post contributes one edit,
  /// however many edits of it there have been.
  List<ForumPost> _mergeAndRetain(List<NostrEvent> events) {
    // Only the posts, with what can change or remove one, are judged: the
    // list shows no replies, reactions or notices.
    final posts = <String, NostrEvent>{};
    final edits = <String, NostrEvent>{};
    for (final kept in _kept.values) {
      posts[kept.post.id] = kept.post;
      if (kept.edit case final edit?) edits[edit.id] = edit;
    }
    for (final event in events) {
      if (_isPost(event)) {
        posts.putIfAbsent(event.id, () => event);
      } else if (event.kind == EventKind.streamMessageEdit) {
        edits.putIfAbsent(event.id, () => event);
      }
    }
    _judgedEdits = edits.length;
    final judged = [...posts.values, ...edits.values];
    final authority = watchEditAuthority(ref, judged);
    final deleted = deletionTargets(events);
    final winners = winningEdits(
      judged,
      deletedIds: deleted,
      agentOwners: authority.owners,
      relayPubkey: authority.relayKey,
    );
    final shown = ForumPost.newestFirst([
      for (final post in posts.values)
        if (!deleted.contains(post.id))
          _shownPost(post, winningEditOf(winners, post)),
    ]).take(_retainedPostLimit).toList();
    _kept = {
      for (final post in shown)
        post.eventId: _KeptPost(
          posts[post.eventId]!,
          winners[post.eventId.toLowerCase()] ??
              _undeleted(_kept[post.eventId]?.edit, deleted),
        ),
    };
    return ForumPost.keepUnchanged(_posts, shown);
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

/// A post the forum keeps, with at most one edit of it.
class _KeptPost {
  const _KeptPost(this.post, this.edit);

  final NostrEvent post;

  /// The edit the shared rules last chose for [post]. It is judged again on
  /// every publish, and stays while no other edit wins, so it shows again
  /// if the evidence for its authority returns.
  final NostrEvent? edit;
}

/// [edit], unless a deletion in [deleted] names it.
NostrEvent? _undeleted(NostrEvent? edit, Set<String> deleted) =>
    edit == null || deleted.contains(edit.id) ? null : edit;
