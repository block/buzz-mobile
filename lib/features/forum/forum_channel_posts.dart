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
/// is left out when a deletion is known to name it. A post stays once loaded
/// when a later read of the channel leaves it out, with one edit stored for
/// it: the edit that last won. The stored edit is judged again on every
/// publish, so it stops showing once the evidence its authority rests on
/// no longer supports it.
///
/// The forum keeps up to 50 posts, each with its original event and up to
/// one edit. It uses [ChannelEditEvidence] to exclude edits whose deletions
/// the channel observed. It ranks the remaining candidates after checking
/// each signer's authority. When a deletion removes the displayed edit, a
/// winning edit that the channel has held continuously can replace it
/// immediately. If the winning edit cannot be shown, or the forum cannot
/// establish replacement text, the card shows "Text unavailable"
/// ([ForumPost.textUnavailable]). The forum asks the relay once, with one
/// edit lookup, only when it observed the displayed edit's deletion and
/// cannot establish replacement text: see
/// [ForumChannelPostsNotifier._lookUp]. Reconnecting or exceeding a
/// record's limit does not trigger an edit lookup.
///
/// A post goes when a deletion is known to name it, when newer posts fill
/// the list, when the relay refuses access to the channel, and when the
/// account or the community changes. What is retained for a post goes with
/// it. A deletion is known to name a post when a deletion event in the
/// channel's data names it, when the channel's record of deletions holds
/// its id ([ChannelEditEvidence.deletedIds]), or when the lookup below
/// found one. The record holds the id of a post only when the channel
/// could not tell what the deletion named, and only while it has room, so
/// an id absent from it removes nothing: a post the channel held when its
/// deletion arrived, or one deleted after the record filled, stays if the
/// forum builds from none of the channel's data that held the deletion.
///
/// When an interrupted channel subscription resumes, the forum sends one
/// WebSocket request for deletions naming its retained post IDs, if it has
/// any. The request covers post deletions. If the app misses a deletion
/// that names only an earlier edit, that edit can still appear when the
/// displayed edit is deleted. See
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

  /// Identity of the current channel history. An account, community or
  /// relay change replaces it.
  Object? _historyOwner;

  /// The posts shown, by event id, each with at most one edit of it.
  ///
  /// Bound: at most [_retainedPostLimit] posts. Each has its original
  /// event, at most one edit, and at most one place, which is a timestamp
  /// and an event id: at most 100 events and 50 places. While a lookup is
  /// pending for a post, it also has one more place and at most
  /// [_lookupDeletionLimit] ids: at most 800 ids. An edit that lost to
  /// another is not kept.
  var _kept = <String, _KeptPost>{};

  /// What the last publish knew of deletions, for the next one to tell
  /// what has arrived since. Null until a publish follows the last time
  /// every post was let go.
  ///
  /// Size: the number of distinct ids that the deletion events in that
  /// snapshot of the channel's data name, and a reference to the channel's
  /// own record. One deletion event can name several ids, so this is not
  /// the number of deletion events. It is separate from the
  /// [_lookupDeletionLimit] ids recorded for each pending lookup.
  _Deletions? _lastPublish;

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
      _posts = _mergeAndRetain(channel.events, channel.editEvidence);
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
  ///
  /// `judgedEdits` counts the candidate edits handed to the edit rules: the
  /// stored edits and the channel's edits that no deletion names and no
  /// cutoff leaves out. It is counted before the rules run. It is not the
  /// number of times an edit is visited, and it measures no running time.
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
    _lastPublish = null;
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
  /// the result, each with the edit that shows for it. [evidence] is the
  /// channel's record of the edits in [events]. Returns those posts.
  ///
  /// Work per publish: one pass over [events] for its deletions and one for
  /// its posts and edits, one pass over the ids its deletions name, and the
  /// edit rules once, over those posts with the edits to judge, which
  /// include at most 50 kept ones. A kept post contributes one edit,
  /// however many edits of it there have been. Each id in
  /// [_deletedByLookup] is looked up once among those posts.
  List<ForumPost> _mergeAndRetain(
    List<NostrEvent> events,
    ChannelEditEvidence evidence,
  ) {
    final deletions = _Deletions(
      deletionTargets(events),
      evidence,
      since: _lastPublish,
    );
    _lastPublish = deletions;
    // Only the posts, with what can change or remove one, are judged: the
    // list shows no replies, reactions or notices. The record of deletions
    // applies before any edit is chosen.
    final posts = <String, NostrEvent>{};
    final edits = <String, NostrEvent>{};
    // What was kept for each post before this publish, by lowercase id.
    final earlier = <String, _KeptPost>{};
    for (final kept in _kept.values) {
      posts[kept.post.id] = kept.post;
      earlier[kept.post.id.toLowerCase()] = kept;
      final edit = kept.edit;
      if (edit != null && !deletions.names(edit.id)) edits[edit.id] = edit;
    }
    for (final event in events) {
      if (_isPost(event)) {
        posts.putIfAbsent(event.id, () => event);
      } else if (event.kind == EventKind.streamMessageEdit &&
          !edits.containsKey(event.id) &&
          _isCandidate(event, earlier, deletions)) {
        edits[event.id] = event;
      }
    }
    // A post found deleted that is neither kept nor in the channel's
    // snapshot cannot show again, so its id is forgotten.
    _deletedByLookup.retainWhere(posts.containsKey);
    _judgedEdits = edits.length;
    final judged = [...posts.values, ...edits.values];
    final authority = watchEditAuthority(ref, judged);
    final winners = winningEdits(
      judged,
      deletedIds: deletions.named,
      agentOwners: authority.owners,
      relayPubkey: authority.relayKey,
    );

    final merged = <String, _KeptPost>{};
    final candidates = <ForumPost>[];
    for (final post in posts.values) {
      // The channel's record counts as well as its deletion events: a
      // deletion of a kept post can come and go between two publishes here.
      if (deletions.names(post.id) || _deletedByLookup.contains(post.id)) {
        continue;
      }
      final id = post.id.toLowerCase();
      final kept = _keep(post, earlier[id], winners[id], deletions);
      merged[post.id] = kept;
      candidates.add(
        _shownPost(post, kept.editShown ? kept.edit : null, kept.textUnknown),
      );
    }
    final shown = ForumPost.newestFirst(
      candidates,
    ).take(_retainedPostLimit).toList();
    final before = _kept;
    _kept = {for (final post in shown) post.eventId: merged[post.eventId]!};
    for (final MapEntry(key: id, value: kept) in _kept.entries) {
      final lookup = kept.lookup;
      if (lookup != null && !identical(lookup, before[id]?.lookup)) {
        unawaited(_lookUp(id, lookup));
      }
    }
    return ForumPost.keepUnchanged(_posts, shown);
  }

  /// Whether [edit], an edit the channel holds, is judged: it names a
  /// post, no deletion names it, and it is established or ranks above the
  /// cutoff of the post it names, if that post has one.
  bool _isCandidate(
    NostrEvent edit,
    Map<String, _KeptPost> earlier,
    _Deletions deletions,
  ) {
    final target = editTargetOf(edit);
    // An edit that names no event edits nothing.
    if (target == null || deletions.names(edit.id)) return false;
    final cutoff = earlier[target]?.cutoff;
    return cutoff == null ||
        isLaterEditRank(editRankOf(edit), cutoff) ||
        deletions.standingOf(edit.id) == ChannelEditStanding.established;
  }

  /// What is kept for [post] after a publish that knew [deletions], in
  /// which [winner] is the highest-ranked edit of it that the edit rules
  /// accept, and [earlier] is what was kept for it before.
  _KeptPost _keep(
    NostrEvent post,
    _KeptPost? earlier,
    NostrEvent? winner,
    _Deletions deletions,
  ) {
    final stored = earlier?.edit;
    final storedDeleted = stored != null && deletions.names(stored.id);
    // Whether a deletion names the edit the card showed.
    final shownDeleted = storedDeleted && earlier!.editShown;
    final carried = storedDeleted ? null : stored;
    // After the channel's record of deletions is full, a deletion of a
    // stored edit that the channel does not hold may have come and gone
    // unseen.
    final carriedUncertain =
        carried != null &&
        (earlier!.editUncertain || !deletions.vouchesFor(carried.id));
    final textWasUnknown = earlier?.textUnknown ?? false;
    final cutoff = earlier?.cutoff;
    if (winner != null) {
      final shows = identical(winner, carried)
          ? !carriedUncertain
          : switch (deletions.standingOf(winner.id)) {
              ChannelEditStanding.established => true,
              // It may not stand in for a deleted edit.
              ChannelEditStanding.continuityUnverified =>
                !textWasUnknown && !shownDeleted,
              _ => false,
            };
      // An edit that shows establishes the text, with no request. An
      // answer still on its way for this post is discarded.
      if (shows) {
        return _KeptPost(post, edit: winner, editShown: true, cutoff: cutoff);
      }
    }
    if (shownDeleted) {
      // A deletion names the edit the card showed, and no established edit
      // takes its place. An earlier edit may be in effect, held here or
      // not, so the text is unknown and the relay is asked, once for this
      // deletion: the stored edit is gone, so no later deletion and no
      // repeat of this one starts another request.
      return _KeptPost(
        post,
        cutoff: cutoff,
        textUnknown: true,
        lookup: _EditLookup(stored),
      );
    }
    final lookup = earlier?.lookup;
    return _KeptPost(
      post,
      edit: carried,
      editUncertain: carriedUncertain,
      cutoff: cutoff,
      // The highest-ranked edit may not show, and nothing below it may
      // show in its place.
      textUnknown: winner != null || textWasUnknown,
      // A deletion that arrives during a lookup may name the edit the
      // relay has already chosen. Once the ids that may be an edit's no
      // longer fit, or one may have come and gone unseen, the lookup is
      // given up, and the text stays unknown.
      lookup:
          lookup != null &&
              deletions.complete &&
              lookup.record(deletions.arrived)
          ? lookup
          : null,
    );
  }

  /// Asks the relay which edit of post [postId] is in effect, for
  /// [lookup], and keeps what a verified answer establishes.
  ///
  /// Sends one request each time a deletion names the edit a kept post's
  /// card shows and no established edit takes its place. Tracks at most one
  /// current lookup for each retained post. A superseded response is
  /// discarded. Evicting a post or superseding its lookup leaves the
  /// request already sent in flight. If new deletion targets that may be
  /// an edit's would exceed the lookup's tracking limit, the forum discards
  /// the response and the text stays unavailable. A target the channel
  /// identified as a non-edit event, such as a reaction, does not count:
  /// see [_Deletions.arrived]. The forum sends no automatic retries. If the
  /// lookup cannot establish the text, the card stays unavailable until the
  /// channel supplies an established edit that the edit rules accept. A
  /// response that names an edit which a deletion is known to name,
  /// whether the deletion arrived before the lookup or while it was
  /// pending, is discarded, and the card stays unavailable.
  Future<void> _lookUp(String postId, _EditLookup lookup) async {
    final answer = await lookUpEffectiveEdit(
      ref.read(relaySessionProvider.notifier),
      channelId: channelId,
      eventId: postId,
    );
    if (!ref.mounted) return;
    // A superseded answer is discarded: the post was let go, with every
    // other post on a change of account or community or on a refusal of
    // access, or by newer posts; an edit that shows arrived meanwhile; or
    // the lookup was given up.
    final kept = _kept[postId];
    if (kept == null || !identical(kept.lookup, lookup)) return;
    final edit = answer?.edit;
    final editDeleted =
        edit != null &&
        (lookup.names(edit.id) || (_lastPublish?.names(edit.id) ?? false));
    if (answer == null || editDeleted) {
      // Nothing is established. That includes a 404, whose cause is
      // unknown: the card is not removed on it, and its text stays
      // unavailable. An edit the relay chose before its deletion stays
      // out: the channel's record holds its id.
      _kept[postId] = _KeptPost(
        kept.post,
        cutoff: kept.cutoff,
        textUnknown: true,
      );
      return;
    }
    // With no edit in effect the post shows its own text. An edit is
    // stored for the next publish to judge with the shared rules and with
    // the channel's record of deletions as it is then: the relay does not
    // check who may edit, so the text stays unknown until the edit shows.
    // The answer has settled which edit at or below the deleted one is in
    // effect, so the cutoff rises to that one.
    final cutoff = kept.cutoff;
    _kept[postId] = _KeptPost(
      kept.post,
      edit: edit,
      cutoff: cutoff != null && isLaterEditRank(cutoff, lookup.rank)
          ? cutoff
          : lookup.rank,
      textUnknown: edit != null,
    );
    ref.invalidateSelf();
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

/// What one publish knows of deletions: the ids the channel's deletion
/// events name, the channel's record, and which ids that may be an edit's
/// deletions have named since the publish before.
class _Deletions {
  _Deletions(this.named, this._evidence, {required _Deletions? since}) {
    // The channel counts each id that its record had no room for, and
    // lists those its deletion events still name. If every one counted
    // since the publish before is newly among them, none came and went
    // unseen. An id the channel knew for an event that is not an edit, such
    // as a reaction, is neither counted nor listed: its deletion, seen or
    // not, says nothing of an edit.
    final unrecorded =
        _evidence.unrecordedDeletions -
        (since?._evidence.unrecordedDeletions ?? 0);
    final seen = _evidence.unrecordedIds
        .where((id) => !(since?.named.contains(id) ?? false))
        .toList();
    complete = unrecorded == seen.length;
    arrived = {
      ..._evidence.deletedIds.skip(since?._evidence.deletedIds.length ?? 0),
      ...seen,
    };
  }

  /// The ids the channel's deletion events name at this publish, whatever
  /// they are the ids of. A post that one of them names leaves the list, as
  /// does one the channel's record names: see [names].
  final Set<String> named;

  /// The channel's record of deletions and of the edits it holds.
  final ChannelEditEvidence _evidence;

  /// The ids that may be an edit's which deletions are known to name now
  /// and were not at the publish before: those the channel has added to
  /// its record since, and those it had no room for that its deletion
  /// events newly name. The channel decides which ids may be an edit's: see
  /// [ChannelEditEvidence]. An id it knew for an event that is not an edit,
  /// such as a reaction, is not among them.
  late final Set<String> arrived;

  /// Whether the forum has evidence for every deletion target that could be
  /// an edit and was newly named since the previous build. The forum
  /// compares the increase in the channel's overflow count with the number
  /// of newly named overflow targets still visible in the snapshot. The
  /// record covers every qualifying target until a new target would exceed
  /// its limit.
  late final bool complete;

  /// Whether a deletion is known to name [id], the id of an edit or of a
  /// post: a deletion event at this publish names it, or the channel's
  /// record holds it. The record holds only ids that deletion events named,
  /// so an id in it that is a post's names that post, whatever the channel
  /// took it for. An id absent from the record may still have been named:
  /// see [ChannelEditEvidence.deletedIds].
  bool names(String id) =>
      named.contains(id) ||
      _evidence.deletedIds.contains(id) ||
      standingOf(id) == ChannelEditStanding.deleted;

  /// The standing of edit [id], if the channel holds it.
  ChannelEditStanding? standingOf(String id) => _evidence.heldEdits[id];

  /// Whether edit [id], which no deletion is known to name, is known not
  /// to have been named by one that came and went unseen: either none
  /// did, or the channel held the edit and so recorded any deletion of it.
  bool vouchesFor(String id) =>
      complete ||
      standingOf(id) == ChannelEditStanding.established ||
      standingOf(id) == ChannelEditStanding.continuityUnverified;
}

/// A post the forum keeps, with at most one edit of it.
class _KeptPost {
  const _KeptPost(
    this.post, {
    this.edit,
    this.editShown = false,
    this.editUncertain = false,
    this.cutoff,
    this.textUnknown = false,
    this.lookup,
  });

  final NostrEvent post;

  /// The stored edit: the one that last showed for [post], or the one a
  /// verified lookup last named. It is judged again on every publish, so
  /// it shows once the evidence for its authority supports it. It stays
  /// until another edit shows or a deletion names it, and [cutoff] does
  /// not apply to it.
  final NostrEvent? edit;

  /// Whether the card showed [edit] at the last publish. A deletion of it
  /// then asks the relay, if no established edit takes its place. An edit
  /// that a lookup named has not shown until a publish judges it, and one
  /// whose authority lost its evidence no longer shows.
  final bool editShown;

  /// Whether a deletion of [edit] may have come and gone unseen: see
  /// [_Deletions.vouchesFor]. It then does not show, and no edit below it
  /// shows in its place.
  final bool editUncertain;

  /// The place of the latest deleted edit of [post] that a verified answer
  /// was asked for. The answer settled which edit at or below it is in
  /// effect, so an edit from the channel at or below it is judged only if
  /// it is established. It never goes down while the post is kept.
  final EditRank? cutoff;

  /// Whether the text that applies to [post] cannot be established: a
  /// deletion named the edit its card showed, or the highest-ranked edit
  /// of it may not show.
  final bool textUnknown;

  /// The one lookup pending for [post]. Null when none is.
  final _EditLookup? lookup;
}

/// One lookup of which edit of a post is in effect, from the deletion that
/// starts it until its answer is used or discarded.
class _EditLookup {
  _EditLookup(NostrEvent deletedEdit)
    : rank = editRankOf(deletedEdit),
      _deleted = {deletedEdit.id};

  /// The place of the edit whose deletion started the lookup.
  final EditRank rank;

  /// The id of the edit whose deletion started the lookup, and the ids
  /// that may be an edit's which deletion events have named since: see
  /// [_Deletions.arrived]. Such an id can be an edit the forum has never
  /// held, which is why the ids are recorded and not matched to a post. An
  /// id the channel knew for an event that is not an edit, such as a
  /// reaction, is not recorded and takes none of the room.
  ///
  /// Bound: at most [_lookupDeletionLimit] ids.
  final Set<String> _deleted;

  /// Whether a deletion named [editId] at the start of the lookup or since.
  bool names(String editId) => _deleted.contains(editId);

  /// Records [arrived], the ids that may be an edit's which deletion
  /// events newly name. Returns false, and records none, when they do not
  /// fit within the bound.
  bool record(Set<String> arrived) {
    if (arrived.isEmpty) return true;
    final added = arrived.where((id) => !_deleted.contains(id)).length;
    if (_deleted.length + added > _lookupDeletionLimit) return false;
    _deleted.addAll(arrived);
    return true;
  }
}
