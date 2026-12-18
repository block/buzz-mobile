import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../relay/nostr_models.dart';

/// The events and read state for one channel, for features that render
/// channel content outside its timeline.
///
/// - `owner` identifies the current history for this channel. Discard
///   retained events when its identity changes, such as after an account,
///   community or relay change.
/// - `events` contains the events the channel has available, including live
///   updates and events such as edits and deletions.
/// - `reading` means a history request is in progress.
/// - `loaded` means the channel has loaded history for this owner.
/// - `failed` means the channel reports a history error and may still have
///   events available.
/// - `denied` means the relay has refused access to the channel.
/// - `liveResumes` increases by one when the channel's live subscription
///   is re-established after an interruption for the same history owner. A
///   lost connection, an idle detach or a relay closure interrupts
///   delivery. Retrying a failed history read can replace the live
///   subscription. If delivery was already interrupted, the replacement
///   inherits that interruption. Further closures or disconnects still
///   count as part of the same interruption. The first event or
///   end-of-stored-events response on the current subscription counts one
///   resume. Responses on replaced subscriptions are ignored.
///   The first attachment, a history retry while delivery is healthy and
///   attachments while access is denied leave the count unchanged. A
///   refusal of access discards an interruption that is open. On an owner
///   change, take the current count as the baseline. With the same owner,
///   a changed count tells you that live delivery resumed.
/// - `editEvidence` is what the channel has observed, for this `owner`, of
///   the edits in `events` and of the deletions delivered to it: see
///   [ChannelEditEvidence]. It describes `events` as they are in the same
///   [ChannelHistory].
typedef ChannelHistory = ({
  Object owner,
  List<NostrEvent> events,
  bool reading,
  bool loaded,
  bool failed,
  bool denied,
  int liveResumes,
  ChannelEditEvidence editEvidence,
});

/// How the channel classifies an edit that it holds, from what it has
/// observed of that edit for the current history owner.
///
/// These states describe presence and deletion evidence. Callers still
/// check whether the signer may edit the post.
enum ChannelEditStanding {
  /// The channel has held the edit at every publish since the edit first
  /// arrived, and no deletion delivered to the channel names it.
  established,

  /// The channel can rule out an observed deletion for this edit. The edit
  /// either left and came back, or its earlier presence is unknown because
  /// the departure record exceeded its limit.
  continuityUnverified,

  /// The edit arrived after [ChannelEditEvidence.deletionsUncertain] was
  /// set, so the channel cannot tell whether a deletion that names it was
  /// delivered before it arrived.
  uncertain,

  /// A deletion delivered to the channel names the edit.
  deleted,
}

/// What a channel has observed of its edits and of the deletions delivered
/// to it, for one history owner. Every value is immutable: the channel
/// replaces the whole object when anything in it changes.
///
/// The channel observes each of its publishes as it is made, so nothing
/// here depends on how often a reader looks.
///
/// The record of deletions, [deletedIds], is for the deletion target IDs
/// that may be an edit's. Each target ID is judged by itself, when its
/// deletion is first delivered:
/// - A target the channel can identify as a non-edit event, such as a
///   reaction or a post, from `events` or from the snapshot it published
///   just before, takes no room. It is not added to [deletedIds] or
///   [unrecordedIds], sets no flag and is not counted.
/// - Every other target takes room: an edit the channel holds, and a
///   target of unknown kind, which may be an edit. The channel remembers
///   the kind of no event beyond those two snapshots, so the target of a
///   reaction or a post whose deletion arrives later than that is of
///   unknown kind and takes room.
class ChannelEditEvidence {
  const ChannelEditEvidence({
    this.deletedIds = const {},
    this.deletionsUncertain = false,
    this.unrecordedDeletions = 0,
    this.unrecordedIds = const {},
    this.departuresUncertain = false,
    this.heldEdits = const {},
  });

  /// The target IDs of the deletion events delivered to the channel, as
  /// their `e` tags spell them, in the order they were first delivered,
  /// without the targets the channel identified as non-edit events: see
  /// [ChannelEditEvidence]. A target is recorded when its deletion is
  /// delivered, whether it is an edit the channel holds or of unknown
  /// kind, and it stays for the life of the history owner. A target
  /// already recorded takes no room.
  ///
  /// Bound: [channelEditEvidenceLimit] distinct deletion target IDs per
  /// history owner. The record takes exactly that many. It never drops one
  /// to make room.
  final Set<String> deletedIds;

  /// Whether a deletion named a target that takes room in [deletedIds]
  /// when it had none left. Once set, it stays set for the life of the
  /// history owner. From then on an id absent from [deletedIds] may still
  /// have been named by a deletion, unless [heldEdits] says otherwise for
  /// an edit the channel holds.
  final bool deletionsUncertain;

  /// Counts each newly observed deletion target ID that takes room in
  /// [deletedIds] and did not fit in it. An ID can count again if it
  /// leaves the snapshot and later appears as a deletion target again.
  /// Compare the change in this count with the new IDs in [unrecordedIds]
  /// to check whether a deletion may have come and gone between reads.
  /// [heldEdits] can still report a currently held edit as deleted.
  final int unrecordedDeletions;

  /// The IDs counted in [unrecordedDeletions] that a deletion event in
  /// `events` names. A target the channel identified as a non-edit event
  /// took no room and is not among them.
  ///
  /// Bound: the IDs the deletion events in `events` name. An ID goes when
  /// the channel holds no deletion event that names it.
  final Set<String> unrecordedIds;

  /// Whether an edit left the channel's data when the channel's record of
  /// departed edits had no room for its id. That record holds at most
  /// [channelEditEvidenceLimit] distinct IDs of edits that left the
  /// channel snapshot, per history owner, and an id already in it takes no
  /// room. Once set, this stays set for the life of the history owner.
  /// From then on it applies to newly held edits whose deletion status is
  /// known: an edit that arrives, that no deletion names, while
  /// [deletionsUncertain] is unset, is
  /// [ChannelEditStanding.continuityUnverified]. An edit that was
  /// [ChannelEditStanding.established] before stays so while the channel
  /// holds it.
  final bool departuresUncertain;

  /// The standing of every edit in `events`, by event id.
  ///
  /// Bound: one entry for each edit the channel holds. An entry goes when
  /// its edit leaves the channel's data.
  final Map<String, ChannelEditStanding> heldEdits;
}

/// The most a channel keeps in each of its two records, per history owner:
/// distinct deletion target IDs that may be an edit's, and distinct IDs of
/// edits that left the channel snapshot.
const channelEditEvidenceLimit = 256;

/// Watches the [ChannelHistory] of [channelId] through [ref], so the
/// provider is built again when the history changes. The caller shares the
/// channel's existing history and live subscription. The first watcher can
/// start the channel's normal requests.
typedef WatchChannelHistory =
    ChannelHistory Function(Ref ref, String channelId);

/// What a [RetryChannelHistory] call did.
enum ChannelHistoryRetry {
  /// A history request was already in progress. No reload was scheduled.
  alreadyReading,

  /// A reload was scheduled while the relay's refusal of access stood. The
  /// caller keeps showing the refusal until a read succeeds.
  scheduledWhileRefused,

  /// A reload was scheduled, with no refusal standing.
  scheduled,
}

/// Schedules a history reload for [channelId] if a request is not already
/// in progress. The outcome reports whether a reload was scheduled and
/// whether access was denied when the call began.
typedef RetryChannelHistory =
    ChannelHistoryRetry Function(Ref ref, String channelId);

/// The app binds the channels feature's history at the composition root.
final watchChannelHistoryProvider = Provider<WatchChannelHistory>(
  (ref) =>
      (_, _) => throw StateError('No channel history source is bound.'),
);

/// The app binds the channels feature's retry at the composition root.
final retryChannelHistoryProvider = Provider<RetryChannelHistory>(
  (ref) =>
      (_, _) => throw StateError('No channel history source is bound.'),
);
