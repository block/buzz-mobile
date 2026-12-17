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

/// The most signers of one post whose deleted edits are recorded apart from
/// the post's cutoff.
const _signerCutoffLimit = 4;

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
/// deletion event has been seen to name and whose signer may edit the
/// post. A deletion counts when it names the stored edit while the card
/// shows it, or an edit the channel holds at that publish which the edit
/// rules accept with the evidence of authority that publish holds. A
/// deletion of the stored edit applies at once, and any other from the
/// next publish on: an edit from the channel then shows only if it ranks
/// above the cutoff, so the text of the edits the cutoff covers does not
/// show again from the channel's data. The cutoff stands in for the ids of
/// those edits, which are not retained.
///
/// A deleted edit whose signer the edit rules reject does not move the
/// cutoff, so a signer who may not edit cannot keep an edit by one who may
/// from showing, whatever its timestamp. Its place is recorded for its
/// signer alone: an edit of the post by that signer at or below that place
/// is not judged again, whatever evidence of authority arrives later. This
/// is recorded for at most [_signerCutoffLimit] signers of a post. A
/// deleted edit by a further signer is not recorded, and nothing is held
/// back on its account: it can show if its signer is later found to have
/// authority and the channel delivers it again without its deletion.
///
/// For each post the forum retains the id of one more edit, the runner-up:
/// the edit that would win if the stored one were absent. It is retained
/// only while it has been continuously available: the channel's data has
/// held it at every publish since the forum first saw it, the edit rules
/// have accepted it at each, and no deletion event has named it. An edit is
/// first seen when it ranks above every edit of the post that the channel's
/// data held before, by any signer, which the forum tracks with one place
/// for each post. An edit that arrives at or below that place may be a
/// copy of one seen before, and is not taken as the runner-up. An
/// interruption of the channel's live subscription does not end this by
/// itself: it ends only if a publish of the channel's data leaves the edit
/// out. When a deletion names the stored edit, the runner-up shows at once
/// in its place, with no request. It is then the stored edit, and no edit
/// below it becomes the runner-up, since each ranks below the cutoff. If
/// the runner-up was deleted while the phone was not listening, and the
/// phone never receives that deletion, the card can show it when the
/// stored edit is deleted.
///
/// Two more limits follow. An edit that is in effect but ranks at or below
/// the cutoff, and is not the runner-up, shows only if a lookup names it.
/// A deletion that names an edit neither stored nor held by the channel
/// cannot be matched to a post: it is recorded only while a lookup is
/// pending, and if that edit ranks above the cutoff it can show when the
/// channel delivers it later. What is retained for a post goes with the
/// post.
///
/// When a deletion names the stored edit of a post, and neither the
/// runner-up nor an edit above the cutoff qualifies, the forum cannot
/// establish which text applies. The card then shows "Text unavailable"
/// ([ForumPost.textUnavailable]), and the relay is asked once which edit
/// is in effect: see [ForumChannelPostsNotifier._lookUp]. An edit that a
/// verified answer names is stored, and the cutoff does not apply to it.
/// The post's own text shows only when a verified answer says no edit is
/// in effect. In every other case the card keeps showing "Text
/// unavailable".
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
  /// event, at most one edit, the id of at most one runner-up, at most two
  /// places, which are a timestamp and an event id each, and at most
  /// [_signerCutoffLimit] signers' places, which are a public key and a
  /// place each: at most 100 events, 50 runner-up ids, 100 places and 200
  /// signers' places. While a lookup is pending for a post, it also has at
  /// most [_lookupDeletionLimit] ids: at most 800 ids. An edit that lost
  /// to another is not kept: of the runner-up, only the id is.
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
  /// its posts and edits, then the edit rules at most three times: over
  /// those posts with the edits to judge, which include at most 50 kept
  /// ones, over the same without the edits that won, and over the posts
  /// with the edits a deletion names. While a lookup is pending, one more
  /// pass over the ids the deletions name. A kept post contributes one
  /// edit, however many edits of it there have been. Each id in
  /// [_deletedByLookup] is looked up once among those posts.
  List<ForumPost> _mergeAndRetain(List<NostrEvent> events) {
    final deleted = deletionTargets(events);
    final deletedBefore = _deletedAtLastPublish;
    final gathered = _Gathered(
      _kept.values,
      deleted: deleted,
      arrived: deletedBefore == null
          ? const {}
          : deleted.difference(deletedBefore),
    );
    // Only the posts, with what can change or remove one, are judged: the
    // list shows no replies, reactions or notices.
    final posts = gathered.posts;
    final edits = gathered.edits;
    for (final event in events) {
      if (_isPost(event)) {
        posts.putIfAbsent(event.id, () => event);
      } else if (event.kind == EventKind.streamMessageEdit) {
        gathered.addChannelEdit(event);
      }
    }
    // A post found deleted that is neither kept nor in the channel's
    // snapshot cannot show again, so its id is forgotten.
    _deletedByLookup.retainWhere(posts.containsKey);
    _judgedEdits = edits.length;
    final judged = [...posts.values, ...edits.values];
    final authority = watchEditAuthority(ref, judged);
    Map<String, NostrEvent> winnersAmong(
      List<NostrEvent> events, {
      Set<String> deletedIds = const {},
    }) => winningEdits(
      events,
      deletedIds: deletedIds,
      agentOwners: authority.owners,
      relayPubkey: authority.relayKey,
    );
    final winners = winnersAmong(judged, deletedIds: deleted);
    // The edit that would win for each post if the one that wins were
    // absent.
    final runnersUp = edits.length == winners.length
        ? const <String, NostrEvent>{}
        : winnersAmong([
            for (final event in judged)
              if (!identical(winners[editTargetOf(event)], event)) event,
          ], deletedIds: deleted);
    // The latest deleted edit of each post that the rules accept, with the
    // evidence of authority that the edits above needed: no more is
    // watched for an edit a deletion names.
    final deletedEdits = gathered.deletedEdits;
    final deletedWinners = deletedEdits.isEmpty
        ? const <String, NostrEvent>{}
        : winnersAmong([...posts.values, ...deletedEdits]);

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
        gathered.placesAfter(id, deletedWinners[id]),
        winner: winner,
        runnerUp: runnersUp[id],
        from: gathered,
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

  /// What is kept for [post] after the publish that gathered [from], in
  /// which [winner] is the edit that wins for it, [runnerUp] is the edit
  /// that would win without [winner], and [places] are its places.
  _KeptPost _keep(
    NostrEvent post,
    _EditPlaces places, {
    required NostrEvent? winner,
    required NostrEvent? runnerUp,
    required _Gathered from,
  }) {
    final earlier = from.earlier[post.id.toLowerCase()];
    if (winner != null) {
      // An edit that qualifies establishes the text, with no request. An
      // answer still on its way for this post is discarded. That includes
      // the runner-up, which wins once a deletion names the stored edit.
      final runnerUpHeld =
          runnerUp != null && from.heldThroughout(runnerUp, earlier);
      return _KeptPost(
        post,
        places,
        edit: winner,
        editShown: true,
        editHeldThroughout: from.heldThroughout(winner, earlier),
        runnerUp: runnerUpHeld ? runnerUp.id : null,
      );
    }
    final stored = earlier?.edit;
    if (stored != null && from.deleted.contains(stored.id)) {
      // A deletion names the stored edit, and neither the runner-up nor an
      // edit above the cutoff qualifies. An earlier edit may be in effect,
      // held here or not, so the text is unknown and the relay is asked,
      // once for this deletion: the stored edit is gone, so no later
      // deletion and no repeat of this one starts another request.
      return _KeptPost(
        post,
        places,
        textUnknown: true,
        lookup: _EditLookup(stored.id),
      );
    }
    final lookup = earlier?.lookup;
    return _KeptPost(
      post,
      places,
      edit: stored,
      textUnknown: earlier?.textUnknown ?? false,
      // A deletion that arrives during a lookup may name the edit the
      // relay has already chosen. Once the ids no longer fit, the lookup
      // is given up, and the text stays unknown.
      lookup: lookup != null && lookup.record(from.arrived) ? lookup : null,
    );
  }

  /// Asks the relay which edit of post [postId] is in effect, for
  /// [lookup], and keeps what a verified answer establishes.
  ///
  /// Sends one request each time a deletion names a kept post's stored
  /// edit and neither the runner-up nor an edit above the cutoff
  /// qualifies. Tracks at most one current lookup for each retained post.
  /// A superseded response is discarded. The forum sends no automatic
  /// retries. If the lookup cannot establish the text, the card stays
  /// unavailable until the channel supplies an edit that qualifies. That
  /// edit must rank above the post's cutoff, and above its signer's place
  /// if a deleted edit by that signer is recorded. A response that names
  /// an edit which a deletion event named while the lookup was pending is
  /// discarded, and the card stays unavailable.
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
      // known as a deleted edit of the post. No publish has judged who
      // signed it, so the cutoff covers it only if the post's own signer
      // did, who may always edit. Otherwise its signer's place covers it.
      var places = kept.places;
      if (editDeleted) {
        final bySigner =
            edit.pubkey.toLowerCase() == kept.post.pubkey.toLowerCase();
        places = bySigner
            ? places.withCutoffAt(edit)
            : places.withSignerCutoffAt(edit);
      }
      _kept[postId] = _KeptPost(kept.post, places, textUnknown: true);
    } else {
      // With no edit in effect the post shows its own text. An edit is
      // stored, where no cutoff applies to it, for the next publish to
      // judge with the shared rules: the relay does not check who may
      // edit, so the text stays unknown until the edit qualifies. The
      // places stay as they are in both cases.
      _kept[postId] = _KeptPost(
        kept.post,
        kept.places,
        edit: edit,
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

/// Whether [rank] is at or below [place] in the order the edit rules choose
/// by. Nothing is below a place that is not set.
bool _atOrBelow(EditRank rank, EditRank? place) =>
    place != null && !isLaterEditRank(rank, place);

/// What one publish judges: the posts and edits kept from earlier with
/// those the channel holds, and what the channel's deletion events say of
/// the edits.
class _Gathered {
  _Gathered(
    Iterable<_KeptPost> keptPosts, {
    required this.deleted,
    required this.arrived,
  }) {
    for (final kept in keptPosts) {
      final id = kept.post.id.toLowerCase();
      posts[kept.post.id] = kept.post;
      earlier[id] = kept;
      _places[id] = kept.places;
      final edit = kept.edit;
      if (edit == null) continue;
      if (!deleted.contains(edit.id)) {
        edits[edit.id] = edit;
        continue;
      }
      (_deletedEdits[id] ??= []).add(edit);
      // A deletion of the edit the card shows applies at once: the forum
      // can no longer tell a lower edit that is in effect from a stale
      // one, unless that edit is the runner-up.
      if (kept.editShown) _places[id] = kept.places.withCutoffAt(edit);
    }
  }

  /// The ids the channel's deletion events name, and those among them that
  /// the publish before did not name.
  final Set<String> deleted;
  final Set<String> arrived;

  /// The posts, and the edits to judge, by event id.
  final posts = <String, NostrEvent>{};
  final edits = <String, NostrEvent>{};

  /// What was kept for each post before this publish, by lowercase post
  /// id, as the three maps below are.
  final earlier = <String, _KeptPost>{};

  /// Each kept post's places as they apply to this publish's edits.
  final _places = <String, _EditPlaces>{};

  /// The edits of each post that a deletion names: its stored edit, and
  /// those the channel holds.
  final _deletedEdits = <String, List<NostrEvent>>{};

  /// The top place among the edits of each post that the channel holds.
  final _seen = <String, EditRank>{};

  /// The ids of the stored edits that the channel holds.
  final _heldStored = <String>{};

  /// Every edit that a deletion names.
  Iterable<NostrEvent> get deletedEdits =>
      _deletedEdits.values.expand((edits) => edits);

  /// Takes [edit], an edit the channel holds, to be judged, unless a
  /// deletion names it or a deletion seen earlier covers it.
  void addChannelEdit(NostrEvent edit) {
    final target = editTargetOf(edit);
    // An edit that names no event edits nothing.
    if (target == null) return;
    final rank = editRankOf(edit);
    if (!_atOrBelow(rank, _seen[target])) _seen[target] = rank;
    if (deleted.contains(edit.id)) {
      (_deletedEdits[target] ??= []).add(edit);
    } else if (edits.containsKey(edit.id)) {
      _heldStored.add(edit.id);
    } else if (!_isCovered(edit, target)) {
      edits[edit.id] = edit;
    }
  }

  /// Whether a deletion seen earlier covers [edit], an edit of post
  /// [target]. None covers the runner-up, as none covers the stored edit:
  /// a deletion that names either is recognised by its id.
  bool _isCovered(NostrEvent edit, String target) =>
      edit.id != earlier[target]?.runnerUp &&
      (_places[target]?.covers(edit) ?? false);

  /// Whether [edit], which this publish judged and accepted for a post
  /// kept as [earlier], has been continuously available: the channel's
  /// data has held it at every publish since the forum first saw it, and
  /// the edit rules accepted it at each. That holds for an edit first seen
  /// now, and for one that an earlier publish found so if the channel
  /// still holds it.
  bool heldThroughout(NostrEvent edit, _KeptPost? earlier) {
    // Nothing was kept for the post, so every edit of it is first seen.
    if (earlier == null) return true;
    if (edit.id == earlier.edit?.id) {
      return earlier.editHeldThroughout && _heldStored.contains(edit.id);
    }
    // The channel holds every edit judged that was not stored.
    if (edit.id == earlier.runnerUp) return true;
    // At or below the top place seen, it may be a copy of an edit that
    // left the channel's data and was delivered again.
    return !_atOrBelow(editRankOf(edit), earlier.places.seen);
  }

  /// The places of post [id] after this publish, in which [deletedWinner]
  /// is the latest deleted edit of it that the edit rules accept.
  _EditPlaces placesAfter(String id, NostrEvent? deletedWinner) {
    var places = _places[id] ?? const _EditPlaces();
    if (deletedWinner != null) places = places.withCutoffAt(deletedWinner);
    for (final edit in _deletedEdits[id] ?? const <NostrEvent>[]) {
      // A deleted edit still above the cutoff is one the rules reject.
      if (!places.covers(edit)) places = places.withSignerCutoffAt(edit);
    }
    return places.withSeen(_seen[id]);
  }
}

/// The places, in the order the edit rules choose by, that the forum
/// retains for one post in place of the ids of its edits.
class _EditPlaces {
  const _EditPlaces({this.seen, this.cutoff, this.signerCutoffs = const {}});

  /// The top place among the edits of the post that the channel's data
  /// held at any publish so far, whoever signed them. An edit above it has
  /// not been seen before.
  final EditRank? seen;

  /// The place of the latest edit of the post that a deletion is known to
  /// have named and whose signer may edit: the stored edit while the card
  /// showed it, an edit the channel held with its deletion that the edit
  /// rules accepted, or an edit by the post's own signer that a lookup
  /// named after its deletion arrived. An edit from the channel is judged
  /// only if it ranks above this. It stands for every such edit, so no ids
  /// are kept, and it never goes down while the post is kept.
  final EditRank? cutoff;

  /// For each signer, by lowercase public key, the place of that signer's
  /// latest edit of the post that a deletion is known to have named while
  /// the edit rules rejected it, or before any publish judged it. An edit
  /// by that signer is judged only if it ranks above this, so evidence of
  /// authority that arrives later does not show the deleted edit.
  ///
  /// Bound: at most [_signerCutoffLimit] signers. A further signer is not
  /// recorded, so no place here ever covers another signer's edit.
  final Map<String, EditRank> signerCutoffs;

  /// Whether a deletion seen earlier covers [edit], so that it is not
  /// judged.
  bool covers(NostrEvent edit) {
    final rank = editRankOf(edit);
    return _atOrBelow(rank, cutoff) ||
        _atOrBelow(rank, signerCutoffs[edit.pubkey.toLowerCase()]);
  }

  /// These places with the cutoff at [edit] or above.
  _EditPlaces withCutoffAt(NostrEvent edit) {
    final rank = editRankOf(edit);
    if (_atOrBelow(rank, cutoff)) return this;
    return _EditPlaces(seen: seen, cutoff: rank, signerCutoffs: signerCutoffs);
  }

  /// These places with the place of the signer of [edit] at [edit] or
  /// above, if that signer has a place or there is room for one more.
  _EditPlaces withSignerCutoffAt(NostrEvent edit) {
    final rank = editRankOf(edit);
    final signer = edit.pubkey.toLowerCase();
    final known = signerCutoffs[signer];
    final full = signerCutoffs.length >= _signerCutoffLimit;
    if (_atOrBelow(rank, known) || (known == null && full)) return this;
    return _EditPlaces(
      seen: seen,
      cutoff: cutoff,
      signerCutoffs: {...signerCutoffs, signer: rank},
    );
  }

  /// These places with the top place seen at [top] or above.
  _EditPlaces withSeen(EditRank? top) {
    if (top == null || _atOrBelow(top, seen)) return this;
    return _EditPlaces(seen: top, cutoff: cutoff, signerCutoffs: signerCutoffs);
  }
}

/// A post the forum keeps, with at most one edit of it.
class _KeptPost {
  const _KeptPost(
    this.post,
    this.places, {
    this.edit,
    this.editShown = false,
    this.editHeldThroughout = false,
    this.runnerUp,
    this.textUnknown = false,
    this.lookup,
  });

  final NostrEvent post;

  /// What earlier publishes established about the edits of [post] that
  /// are not kept.
  final _EditPlaces places;

  /// The stored edit: the one the shared rules last chose for [post], or
  /// the one a verified lookup last named. It is judged again on every
  /// publish, so it shows once the evidence for its authority supports it.
  /// It stays until another edit wins or a deletion names it, and no place
  /// in [places] applies to it: a deletion that names it is always
  /// recognised.
  final NostrEvent? edit;

  /// Whether [edit] won at the last publish, so that the card showed it.
  /// A deletion of it then moves the cutoff. An edit that a lookup named
  /// has not won until a publish judges it, and one whose authority lost
  /// its evidence no longer wins.
  final bool editShown;

  /// Whether [edit] has been continuously available: see
  /// [_Gathered.heldThroughout]. When a later edit wins, it can then be
  /// the runner-up.
  final bool editHeldThroughout;

  /// The id of the runner-up: the edit that would have won at the last
  /// publish without [edit], if it has been continuously available. The
  /// channel held it then. It wins, whatever the cutoff, at the publish in
  /// which a deletion names [edit], if the channel still holds it, the
  /// edit rules still accept it and no deletion names it. Null when there
  /// is none, or when it may be a copy delivered again.
  final String? runnerUp;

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
