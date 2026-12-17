import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../../shared/channels/channel_history_source.dart';
import '../../shared/channels/edit_authority_evidence.dart';
import '../../shared/channels/effective_edit_lookup.dart';
import '../../shared/channels/message_edit_rules.dart';
import '../../shared/relay/relay.dart';
import 'forum_models.dart';

/// The most desktop and agent posts kept for one forum.
const _retainedPostLimit = 50;

/// How many deleted edits are remembered for one kept post.
const _rememberedDeletedEdits = 8;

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
/// A post shows with the edit [winningEdits] accepts for it applied, and
/// is left out when a deletion event names it. A post stays once loaded
/// when a later read of the channel leaves it out, with one edit stored for
/// it: the edit that last won. The stored edit is judged again on every
/// publish, so it stops showing once the evidence its authority rests on
/// no longer supports it. The forum retains the ids of the last
/// [_rememberedDeletedEdits] stored edits of a post that a deletion event
/// named, and does not show those edits again.
///
/// When a deletion names the stored edit of a post, and the channel holds
/// no other edit that qualifies, the forum cannot establish which text
/// applies: an earlier edit may be in effect that the channel no longer
/// holds, whether or not the forum ever saw it. The card then shows "Text
/// unavailable" ([ForumPost.textUnavailable]), and the relay is asked once
/// which edit is in effect: see [ForumChannelPostsNotifier._lookUp]. The
/// post's own text shows only when a verified answer says no edit is in
/// effect.
///
/// A post goes when a deletion event names it, when newer posts fill the
/// list, when the relay refuses access to the channel, and when the account
/// or the community changes.
///
/// A deletion published while the channel received no live updates is not
/// delivered, and the channel's next read only leaves the post out. So each
/// time live updates resume after such a gap, the relay is asked once for
/// the deletions of the posts kept: see
/// [ForumChannelPostsNotifier._lookUpMissedDeletions].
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
  /// event and one edit, so at most 100 events, and the ids of at most
  /// [_rememberedDeletedEdits] of its edits that a deletion took, so at
  /// most 400 ids. An edit that lost to another is not kept.
  var _kept = <String, _KeptPost>{};
  var _judgedEdits = 0;
  var _posts = const <ForumPost>[];
  var _history = ForumChannelHistory.pending;

  /// The count of the channel's resumed live updates that has been acted
  /// on: see [ChannelHistory]. Each change of it is acted on once.
  var _liveResumesSeen = 0;

  /// Stands for the posts kept since they were last all let go. An answer
  /// about posts kept before that is discarded.
  var _keptSince = Object();

  /// The ids of the posts a lookup found deleted, oldest first, so that a
  /// publish which still carries one does not show it again.
  ///
  /// Bound: at most [_retainedPostLimit] ids. When one more is found the
  /// oldest id is forgotten.
  final _deletedByLookup = <String>[];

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
      // What resumed for another owner is not a gap in this one's posts.
      _liveResumesSeen = channel.liveResumes;
    }
    final resumed = channel.liveResumes != _liveResumesSeen;
    _liveResumesSeen = channel.liveResumes;
    if (channel.denied) {
      _forgetPosts();
    } else {
      _posts = _mergeAndRetain(channel.events);
      if (resumed) unawaited(_lookUpMissedDeletions());
    }
    _history = _historyAfter(channel);
    return (posts: _posts, history: _history);
  }

  /// Requests the channel's history again after a failure or a refusal, as
  /// the channel page's own Retry does. Does nothing while a request for it
  /// is running. A refusal keeps showing until a read succeeds.
  void retry() {
    final outcome = ref.read(retryChannelHistoryProvider)(ref, channelId);
    if (outcome != ChannelHistoryRetry.scheduled) return;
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
    _keptSince = Object();
    _deletedByLookup.clear();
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
  /// one for its deletions, then the edit rules once over those and the
  /// kept events, which are at most 100. A kept post contributes one edit,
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
    // A deletion that took a kept edit still counts once the channel no
    // longer holds the deletion event.
    final remembered = [for (final kept in _kept.values) ...kept.deletedEdits];
    final deletedEdits = remembered.isEmpty
        ? deleted
        : {...deleted, ...remembered};
    final winners = winningEdits(
      judged,
      deletedIds: deletedEdits,
      agentOwners: authority.owners,
      relayPubkey: authority.relayKey,
    );

    final merged = <String, _KeptPost>{};
    final candidates = <ForumPost>[];
    for (final post in posts.values) {
      if (deleted.contains(post.id) || _deletedByLookup.contains(post.id)) {
        continue;
      }
      final id = post.id.toLowerCase();
      final winner = winners[id];
      final kept = _keep(
        post,
        winner: winner,
        earlier: _kept[post.id],
        deleted: deleted,
      );
      merged[post.id] = kept;
      candidates.add(_shownPost(post, winner, kept.textUnknown));
    }
    final shown = ForumPost.newestFirst(
      candidates,
    ).take(_retainedPostLimit).toList();
    final earlier = _kept;
    _kept = {for (final post in shown) post.eventId: merged[post.eventId]!};
    for (final MapEntry(key: id, value: kept) in _kept.entries) {
      final lookup = kept.lookup;
      if (lookup != null && !identical(lookup, earlier[id]?.lookup)) {
        unawaited(_lookUp(id, lookup));
      }
    }
    return ForumPost.keepUnchanged(_posts, shown);
  }

  /// What is kept for [post] after a publish in which [winner] is the edit
  /// that wins for it, [earlier] is what was kept for it before, and the
  /// channel's deletion events name [deleted].
  _KeptPost _keep(
    NostrEvent post, {
    required NostrEvent? winner,
    required _KeptPost? earlier,
    required Set<String> deleted,
  }) {
    final keptEdit = earlier?.edit;
    final taken = keptEdit != null && deleted.contains(keptEdit.id);
    final remembered = earlier?.deletedEdits ?? const <String>[];
    // A deletion names the kept edit. Its id is remembered from this
    // publish on, so a later publish that carries the edit without the
    // deletion does not show its text while the id is remembered.
    final deletedEdits = !taken
        ? remembered
        : [
            ...remembered.length < _rememberedDeletedEdits
                ? remembered
                : remembered.skip(1),
            keptEdit.id,
          ];
    if (winner != null) {
      // An edit that qualifies establishes the text, with no request. An
      // answer still on its way for this post is discarded.
      return _KeptPost(post, edit: winner, deletedEdits: deletedEdits);
    }
    if (!taken) {
      return _KeptPost(
        post,
        edit: keptEdit,
        deletedEdits: deletedEdits,
        textUnknown: earlier?.textUnknown ?? false,
        lookup: earlier?.lookup,
      );
    }
    // A deletion names the kept edit, and the channel holds no other that
    // qualifies. An earlier edit may be in effect that is not held here,
    // whether or not the forum ever saw one, so the text is unknown and
    // the relay is asked, once for this deletion.
    return _KeptPost(
      post,
      deletedEdits: deletedEdits,
      textUnknown: true,
      lookup: Object(),
    );
  }

  /// Asks the relay which edit of post [postId] is in effect, for the
  /// request that [lookup] stands for, and keeps what a verified answer
  /// establishes.
  ///
  /// Sends one request each time a deletion names a kept post's stored
  /// edit and the channel holds no other edit that qualifies. Tracks at
  /// most one current lookup for each retained post. A superseded response
  /// is discarded. The forum sends no automatic retries. If the lookup
  /// cannot establish the text, the card stays unavailable until the
  /// channel supplies an edit that qualifies.
  Future<void> _lookUp(String postId, Object lookup) async {
    final answer = await lookUpEffectiveEdit(
      ref.read(relaySessionProvider.notifier),
      channelId: channelId,
      eventId: postId,
    );
    if (!ref.mounted) return;
    // A superseded answer is discarded: the post was let go, with every
    // other post on a change of account or community or on a refusal of
    // access, or by newer posts; or an edit that qualifies arrived
    // meanwhile.
    final kept = _kept[postId];
    if (kept == null || !identical(kept.lookup, lookup)) return;
    final edit = answer?.edit;
    if (answer == null ||
        (edit != null && kept.deletedEdits.contains(edit.id))) {
      // Nothing is established. That includes a 404, whose cause is
      // unknown: the card is not removed on it, and its text stays
      // unavailable.
      _kept[postId] = _KeptPost(
        kept.post,
        deletedEdits: kept.deletedEdits,
        textUnknown: true,
      );
      return;
    }
    // With no edit in effect the post shows its own text. An edit is kept
    // for the next publish to judge with the shared rules: the relay does
    // not check who may edit, so the text stays unknown until it qualifies.
    _kept[postId] = _KeptPost(
      kept.post,
      edit: edit,
      deletedEdits: kept.deletedEdits,
      textUnknown: edit != null,
    );
    ref.invalidateSelf();
  }

  /// Asks the relay for the deletions of the posts kept, and lets go of
  /// each post that a deletion in the answer names. Called when the
  /// channel's live updates have resumed after a gap, during which a
  /// deletion is not delivered.
  ///
  /// Bound: one WebSocket request each time live updates resume, naming at
  /// most [_retainedPostLimit] post ids, and none when no post is kept.
  /// Nothing retries, pages or polls, and a second gap sends its own one
  /// request.
  ///
  /// The request asks only for deletion events, so no reaction answers it,
  /// and names the channel, so the relay applies the channel's visibility.
  /// An answer names a post by its `e` tag. Its own channel tag is not
  /// checked: the relay also answers with a deletion stored without one.
  ///
  /// Only a deletion in a complete answer lets a post go. An answer that is
  /// empty, refused, failed or cut short before its end lets none go, and a
  /// post it does not name stays. A refusal here is not the channel's: the
  /// channel's own read reports that.
  Future<void> _lookUpMissedDeletions() async {
    final asked = _kept.keys.toSet();
    if (asked.isEmpty) return;
    final keptSince = _keptSince;
    final List<NostrEvent> answer;
    try {
      answer = await ref
          .read(relaySessionProvider.notifier)
          .fetchHistory(
            NostrFilters.channelAux(
              asked.toList(),
              channelId: channelId,
              kinds: const [EventKind.deletion, EventKind.nip29DeleteEvent],
            ),
          );
    } catch (error) {
      debugPrint(
        '[forumChannelPostsProvider] no deletions looked up for $channelId: '
        '$error',
      );
      return;
    }
    // A late answer is discarded: every post was let go meanwhile, on a
    // change of account, community or relay or on a refusal of access.
    if (!ref.mounted || !identical(keptSince, _keptSince)) return;
    // So is what it says of a post that newer posts have since replaced.
    final deleted = deletionTargets(answer)
        .where((id) => asked.contains(id) && _kept.containsKey(id))
        .where((id) => !_deletedByLookup.contains(id))
        .toList();
    if (deleted.isEmpty) return;
    _deletedByLookup.addAll(deleted);
    if (_deletedByLookup.length > _retainedPostLimit) {
      _deletedByLookup.removeRange(
        0,
        _deletedByLookup.length - _retainedPostLimit,
      );
    }
    ref.invalidateSelf();
  }

  /// [event] as the list shows it: with [edit], the edit that wins for it,
  /// applied, or with no text when [textUnknown].
  ForumPost _shownPost(NostrEvent event, NostrEvent? edit, bool textUnknown) {
    final shown = contentWithEdit(event, edit);
    return ForumPost(
      eventId: event.id,
      pubkey: event.pubkey,
      content: textUnknown ? '' : shown.content,
      kind: event.kind,
      createdAt: event.createdAt,
      channelId: channelId,
      // An edit replaces the tags too, so the post's own are not shown.
      tags: textUnknown ? const [] : shown.tags,
      textUnavailable: textUnknown,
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
  const _KeptPost(
    this.post, {
    this.edit,
    this.deletedEdits = const [],
    this.textUnknown = false,
    this.lookup,
  });

  final NostrEvent post;

  /// The edit the shared rules last chose for [post], or the one the relay
  /// last answered a lookup with. It is judged again on every publish, and
  /// stays while no other edit wins, so it shows once the evidence for its
  /// authority supports it.
  final NostrEvent? edit;

  /// The ids of the edits kept for [post] that a deletion event named,
  /// oldest first: at most [_rememberedDeletedEdits]. When one more is
  /// deleted the oldest id is forgotten, and only then could a publish
  /// that carries that oldest edit without its deletion show it again.
  final List<String> deletedEdits;

  /// Whether the text that applies to [post] is not known: a deletion took
  /// its kept edit, and no edit that qualifies is held.
  final bool textUnknown;

  /// Stands for the one lookup in flight for [post]. Null when none is.
  final Object? lookup;
}
