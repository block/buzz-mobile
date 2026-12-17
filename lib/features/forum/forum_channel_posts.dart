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

/// The most ids of deleted events recorded for one pending lookup.
const _lookupDeletionLimit = 16;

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
/// no longer supports it.
///
/// For each post the forum also retains one cutoff: the place, in the
/// order [winningEdits] chooses by, of the latest edit of the post that a
/// deletion event has been seen to name. A deletion counts when it names
/// the stored edit, or an edit the channel holds at that publish. A
/// deletion of the stored edit applies at once, and any other from the
/// next publish on: an edit from the channel then shows only if it ranks
/// above the cutoff, so the text of the edits the cutoff covers does not
/// show again from the channel's data. The cutoff stands in for the ids of
/// those edits, which are not retained. Two limits follow. An edit that is
/// in effect but ranks at or below the cutoff shows only if a lookup names
/// it. A deletion that names an edit neither stored nor held by the
/// channel cannot be matched to a post: it is recorded only while a lookup
/// is pending, and if that edit ranks above the cutoff it can show when
/// the channel delivers it later. What is retained for a post goes with
/// the post.
///
/// When a deletion names the stored edit of a post, and no edit above the
/// cutoff qualifies, the forum cannot establish which text applies. The
/// card then shows "Text unavailable" ([ForumPost.textUnavailable]), and
/// the relay is asked once which edit is in effect: see
/// [ForumChannelPostsNotifier._lookUp]. An edit that a verified answer
/// names is stored, and the cutoff does not apply to it. The post's own
/// text shows only when a verified answer says no edit is in effect. In
/// every other case the card keeps showing "Text unavailable".
///
/// A post goes when a deletion event names it, when newer posts fill the
/// list, when the relay refuses access to the channel, and when the account
/// or the community changes.
///
/// A deletion published while the channel's live subscription was
/// interrupted is not delivered, and the channel's next read only leaves
/// the post out. So on each re-establishment of an interrupted channel
/// subscription, the relay is asked once for the deletions of the posts
/// kept: see [ForumChannelPostsNotifier._lookUpMissedDeletions].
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
  /// Bound: at most [_retainedPostLimit] posts. Each has its original
  /// event, at most one edit and at most one cutoff, which is a timestamp
  /// and an event id: at most 100 events and 50 cutoffs. While a lookup is
  /// pending for a post, it also has at most [_lookupDeletionLimit] ids:
  /// at most 800 ids. An edit that lost to another is not kept.
  var _kept = <String, _KeptPost>{};

  /// The ids the channel's deletion events named at the last publish. A
  /// later publish that names another id shows that a deletion arrived.
  /// Held only while a lookup is pending, and replaced on every publish.
  ///
  /// Size: the number of distinct target ids that the deletion events in
  /// that snapshot of the channel's data name. One deletion event can name
  /// several targets, so this is not the number of deletion events. It is
  /// separate from the [_lookupDeletionLimit] ids recorded for each pending
  /// lookup.
  Set<String>? _deletedAtLastPublish;

  var _judgedEdits = 0;
  var _posts = const <ForumPost>[];
  var _history = ForumChannelHistory.pending;

  /// The count of re-establishments of the channel's interrupted live
  /// subscription that has been acted on: see [ChannelHistory]. Each change
  /// of it is acted on once.
  var _liveResumesSeen = 0;

  /// Stands for the posts kept since they were last all let go. An answer
  /// about posts kept before that is discarded.
  var _keptSince = Object();

  /// The ids of the posts a lookup found deleted, so that a publish which
  /// still carries one does not show it again. An id stays while its post
  /// is in the channel's snapshot or kept here, however many there are, and
  /// is forgotten at the first publish that finds the post in neither. All
  /// are forgotten with the kept posts.
  ///
  /// Bound: after a publish, at most one id for each post the channel's
  /// snapshot holds and each of the [_retainedPostLimit] posts kept before
  /// it. Until the publish it causes, an answer adds at most the
  /// [_retainedPostLimit] ids its request named.
  final _deletedByLookup = <String>{};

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
      // A subscription re-established for another owner interrupted
      // nothing of this one's.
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

  /// How many ids of posts a lookup found deleted are remembered, for
  /// tests that bound them.
  @visibleForTesting
  int get debugDeletedByLookup => _deletedByLookup.length;

  void _forgetPosts() {
    _kept = {};
    _deletedAtLastPublish = null;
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
  /// Work per publish: one pass over [events] for its deletions and one for
  /// its posts and edits, then the edit rules once over those posts and
  /// edits and the kept ones, which are at most 100. While a lookup is
  /// pending, one more pass over the ids the deletions name. A kept post
  /// contributes one edit, however many edits of it there have been. Each
  /// id in [_deletedByLookup] is looked up once among those posts.
  List<ForumPost> _mergeAndRetain(List<NostrEvent> events) {
    final deleted = deletionTargets(events);
    final deletedBefore = _deletedAtLastPublish;
    final arrived = deletedBefore == null
        ? const <String>{}
        : deleted.difference(deletedBefore);
    // Only the posts, with what can change or remove one, are judged: the
    // list shows no replies, reactions or notices.
    final posts = <String, NostrEvent>{};
    final edits = <String, NostrEvent>{};
    // Each kept post's cutoff, by lowercase post id: as it applies to this
    // publish's edits, and as it stands after this publish's deletions.
    final applied = <String, EditRank>{};
    final cutoffs = <String, EditRank>{};
    for (final kept in _kept.values) {
      posts[kept.post.id] = kept.post;
      var cutoff = kept.cutoff;
      if (kept.edit case final edit?) {
        if (deleted.contains(edit.id)) {
          // A deletion of the stored edit applies at once: the forum can
          // no longer tell a lower edit that is in effect from a stale one.
          cutoff = _laterRank(cutoff, editRankOf(edit));
        } else {
          edits[edit.id] = edit;
        }
      }
      if (cutoff != null) applied[kept.post.id.toLowerCase()] = cutoff;
    }
    cutoffs.addAll(applied);
    for (final event in events) {
      if (_isPost(event)) {
        posts.putIfAbsent(event.id, () => event);
        continue;
      }
      if (event.kind != EventKind.streamMessageEdit) continue;
      if (deleted.contains(event.id)) {
        // A deletion of any edit the channel holds raises the cutoff of
        // the post it edits, for the publishes that follow.
        if (editTargetOf(event) case final target?) {
          cutoffs[target] = _laterRank(cutoffs[target], editRankOf(event));
        }
        continue;
      }
      if (applied.isNotEmpty) {
        final cutoff = applied[editTargetOf(event)];
        if (cutoff != null && !isLaterEditRank(editRankOf(event), cutoff)) {
          continue;
        }
      }
      edits.putIfAbsent(event.id, () => event);
    }
    // A post found deleted that is neither kept nor in the channel's
    // snapshot cannot show again, so its id is forgotten.
    _deletedByLookup.retainWhere(posts.containsKey);
    _judgedEdits = edits.length;
    final judged = [...posts.values, ...edits.values];
    final authority = watchEditAuthority(ref, judged);
    final winners = winningEdits(
      judged,
      deletedIds: deleted,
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
        cutoff: cutoffs[id],
        deleted: deleted,
        arrived: arrived,
      );
      merged[post.id] = kept;
      candidates.add(_shownPost(post, winner, kept.textUnknown));
    }
    final shown = ForumPost.newestFirst(
      candidates,
    ).take(_retainedPostLimit).toList();
    final earlier = _kept;
    _kept = {for (final post in shown) post.eventId: merged[post.eventId]!};
    var lookupPending = false;
    for (final MapEntry(key: id, value: kept) in _kept.entries) {
      final lookup = kept.lookup;
      if (lookup == null) continue;
      lookupPending = true;
      if (!identical(lookup, earlier[id]?.lookup)) {
        unawaited(_lookUp(id, lookup));
      }
    }
    _deletedAtLastPublish = lookupPending ? deleted : null;
    return ForumPost.keepUnchanged(_posts, shown);
  }

  /// What is kept for [post] after a publish in which [winner] is the edit
  /// that wins for it, [earlier] is what was kept for it before, [cutoff]
  /// is its cutoff after the publish, the channel's deletion events name
  /// [deleted], and [arrived] are the ids among those that the publish
  /// before did not name.
  _KeptPost _keep(
    NostrEvent post, {
    required NostrEvent? winner,
    required _KeptPost? earlier,
    required EditRank? cutoff,
    required Set<String> deleted,
    required Set<String> arrived,
  }) {
    if (winner != null) {
      // An edit that qualifies establishes the text, with no request. An
      // answer still on its way for this post is discarded.
      return _KeptPost(post, edit: winner, cutoff: cutoff);
    }
    final stored = earlier?.edit;
    if (stored != null && deleted.contains(stored.id)) {
      // A deletion names the stored edit, and no edit above the cutoff
      // qualifies. An earlier edit may be in effect, held here or not, so
      // the text is unknown and the relay is asked, once for this
      // deletion: the stored edit is gone, so no later deletion and no
      // repeat of this one starts another request.
      return _KeptPost(
        post,
        cutoff: cutoff,
        textUnknown: true,
        lookup: _EditLookup(stored.id),
      );
    }
    final lookup = earlier?.lookup;
    return _KeptPost(
      post,
      edit: stored,
      cutoff: cutoff,
      textUnknown: earlier?.textUnknown ?? false,
      // A deletion that arrives during a lookup may name the edit the
      // relay has already chosen. Once the ids no longer fit, the lookup
      // is given up, and the text stays unknown.
      lookup: lookup != null && lookup.record(arrived) ? lookup : null,
    );
  }

  /// Asks the relay which edit of post [postId] is in effect, for
  /// [lookup], and keeps what a verified answer establishes.
  ///
  /// Sends one request each time a deletion names a kept post's stored
  /// edit and no edit above the cutoff qualifies. Tracks at most one
  /// current lookup for each retained post. A superseded response is
  /// discarded. The forum sends no automatic retries. If the lookup cannot
  /// establish the text, the card stays unavailable until the channel
  /// supplies an edit that qualifies. That edit must rank above the post's
  /// cutoff. A response that names an edit which a deletion event named
  /// while the lookup was pending is discarded, and the card stays
  /// unavailable.
  Future<void> _lookUp(String postId, _EditLookup lookup) async {
    final answer = await lookUpEffectiveEdit(
      ref.read(relaySessionProvider.notifier),
      channelId: channelId,
      eventId: postId,
    );
    if (!ref.mounted) return;
    // A superseded answer is discarded: the post was let go, with every
    // other post on a change of account or community or on a refusal of
    // access, or by newer posts; an edit that qualifies arrived meanwhile;
    // or the lookup was given up.
    final kept = _kept[postId];
    if (kept == null || !identical(kept.lookup, lookup)) return;
    final edit = answer?.edit;
    final editDeleted =
        edit != null &&
        (lookup.names(edit.id) ||
            (_deletedAtLastPublish?.contains(edit.id) ?? false));
    if (answer == null || editDeleted) {
      // Nothing is established. That includes a 404, whose cause is
      // unknown: the card is not removed on it, and its text stays
      // unavailable. An edit the relay chose before its deletion is now
      // known as a deleted edit of the post, so the cutoff covers it.
      _kept[postId] = _KeptPost(
        kept.post,
        cutoff: editDeleted
            ? _laterRank(kept.cutoff, editRankOf(edit))
            : kept.cutoff,
        textUnknown: true,
      );
    } else {
      // With no edit in effect the post shows its own text. An edit is
      // stored, where the cutoff does not apply to it, for the next
      // publish to judge with the shared rules: the relay does not check
      // who may edit, so the text stays unknown until the edit qualifies.
      // The cutoff stays as it is in both cases.
      _kept[postId] = _KeptPost(
        kept.post,
        edit: edit,
        cutoff: kept.cutoff,
        textUnknown: edit != null,
      );
      ref.invalidateSelf();
    }
    if (_kept.values.every((kept) => kept.lookup == null)) {
      _deletedAtLastPublish = null;
    }
  }

  /// Asks the relay for the deletions of the posts kept, and lets go of
  /// each post that a deletion in the answer names. Called on the
  /// re-establishment of an interrupted channel subscription: a deletion
  /// published during the interruption is not delivered.
  ///
  /// Bound: one WebSocket request for each re-establishment, naming at
  /// most [_retainedPostLimit] post ids, and none when no post is kept.
  /// Nothing retries, pages or polls.
  ///
  /// The request asks only for deletion events, so no reaction answers it,
  /// and names the channel, so the relay applies the channel's visibility.
  /// An answer names a post by its `e` tag. Its own channel tag is not
  /// checked: the relay also answers with a deletion stored without one.
  ///
  /// An answer is complete when the relay sends end-of-stored-events for
  /// this request. Every deletion in a complete answer that names a post
  /// asked about is applied, and a post it does not name stays. A complete
  /// answer is not exhaustive: the filter's limit is 1,000 events, and an
  /// answer that ends there is used as it stands, with no second request.
  /// An answer that is refused, fails or times out before its end is
  /// discarded whole. A refusal here is not the channel's: the channel's
  /// own read reports that.
  ///
  /// A deletion is applied to a post asked about even when newer posts
  /// have replaced it since: see [_deletedByLookup]. A late answer is
  /// discarded whole once every post was let go, on a change of account,
  /// community or relay or on a refusal of access.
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
    // What it says of a post that newer posts have since replaced is kept:
    // the channel may still hold that post, which would show again once
    // there was room for it.
    final remembered = _deletedByLookup.length;
    _deletedByLookup.addAll(deletionTargets(answer).where(asked.contains));
    if (_deletedByLookup.length != remembered) ref.invalidateSelf();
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

/// The later of [cutoff] and [rank] in the order the edit rules choose by.
EditRank _laterRank(EditRank? cutoff, EditRank rank) =>
    cutoff == null || isLaterEditRank(rank, cutoff) ? rank : cutoff;

/// A post the forum keeps, with at most one edit of it.
class _KeptPost {
  const _KeptPost(
    this.post, {
    this.edit,
    this.cutoff,
    this.textUnknown = false,
    this.lookup,
  });

  final NostrEvent post;

  /// The stored edit: the one the shared rules last chose for [post], or
  /// the one a verified lookup last named. It is judged again on every
  /// publish, so it shows once the evidence for its authority supports it.
  /// It stays until another edit wins or a deletion names it, and [cutoff]
  /// does not apply to it: a deletion that names it is always recognised.
  final NostrEvent? edit;

  /// The place of the latest edit of [post] that a deletion is known to
  /// have named: the stored edit, an edit the channel held with its
  /// deletion, or an edit a lookup named after its deletion arrived. An
  /// edit from the channel is judged only if it ranks above this. It
  /// stands for every such edit, so no ids are kept, and it never goes
  /// down while the post is kept.
  final EditRank? cutoff;

  /// Whether the text that applies to [post] cannot be established: a
  /// deletion named its stored edit, and no edit that qualifies is held.
  final bool textUnknown;

  /// The one lookup pending for [post]. Null when none is.
  final _EditLookup? lookup;
}

/// One lookup of which edit of a post is in effect, from the deletion that
/// starts it until its answer is used or discarded.
class _EditLookup {
  _EditLookup(String deletedEditId) : _deleted = {deletedEditId};

  /// The id of the stored edit whose deletion started the lookup, and the
  /// ids that deletion events have named since. Such an id can be an edit
  /// the forum has never held, which is why the ids are recorded and not
  /// matched to a post.
  ///
  /// Bound: at most [_lookupDeletionLimit] ids.
  final Set<String> _deleted;

  /// Whether a deletion named [editId] at the start of the lookup or since.
  bool names(String editId) => _deleted.contains(editId);

  /// Records [arrived], the ids that deletion events newly name. Returns
  /// false, and records none, when they do not fit within the bound.
  bool record(Set<String> arrived) {
    if (arrived.isEmpty) return true;
    final added = arrived.where((id) => !_deleted.contains(id)).length;
    if (_deleted.length + added > _lookupDeletionLimit) return false;
    _deleted.addAll(arrived);
    return true;
  }
}
