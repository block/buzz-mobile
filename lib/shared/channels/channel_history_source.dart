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
/// - `liveResumes` increases when the channel re-establishes its live
///   subscription after an interruption for the same history owner. A lost
///   connection, an idle detach or a relay closure can interrupt delivery.
///   The first attachment and attachments while access is denied leave the
///   count unchanged. On an owner change, take the current count as the
///   baseline. With the same owner, a changed count tells you that live
///   delivery resumed.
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
enum ChannelEditStanding {
  /// The channel has held the edit at every publish since the edit first
  /// arrived, and no deletion delivered to the channel names it.
  established,

  /// No deletion delivered to the channel names the edit, but its presence
  /// is not known to be continuous. Either it left the channel's data and
  /// came back, or it arrived after [ChannelEditEvidence.departuresUncertain]
  /// was set, when a first arrival cannot be told from a return.
  returned,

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
/// The record of deletions, [deletedIds], is for the ids that may be an
/// edit's. Each id a delivered deletion names is judged by itself, when the
/// deletion is first delivered:
/// - It takes no room when the channel holds an event of that id that is
///   not an edit, such as a reaction or a post, in `events` or in the
///   events it published just before. Such an id is in no record here,
///   sets no flag and is not counted.
/// - Every other id takes room: the id of an edit the channel holds, and
///   an id the channel holds no event of in those two lists, which may be
///   an edit's. The channel remembers no kind of event beyond those two
///   lists, so the id of a reaction or a post whose deletion arrives later
///   than that takes room.
class ChannelEditEvidence {
  const ChannelEditEvidence({
    this.deletedIds = const {},
    this.deletionsUncertain = false,
    this.unrecordedDeletions = 0,
    this.unrecordedIds = const {},
    this.departuresUncertain = false,
    this.heldEdits = const {},
  });

  /// The ids that the deletion events delivered to the channel name, as
  /// their `e` tags spell them, in the order they were first delivered,
  /// without the ids the channel knew for an event that is not an edit:
  /// see [ChannelEditEvidence]. An id is recorded when its deletion is
  /// delivered, whether the channel holds an edit of that id or no event
  /// of it, and it stays for the life of the history owner. An id already
  /// recorded takes no room.
  ///
  /// Bound: [channelEditEvidenceLimit] distinct ids. The record takes
  /// exactly that many. It never drops one to make room.
  final Set<String> deletedIds;

  /// Whether a deletion named an id that takes room in [deletedIds] when
  /// it had none left. Once set, it stays set for the life of the history
  /// owner. From then on an id absent from [deletedIds] may still have
  /// been named by a deletion, unless [heldEdits] says otherwise for an
  /// edit the channel holds.
  final bool deletionsUncertain;

  /// How many times a deletion event has newly named an id that takes
  /// room in [deletedIds] when it had none left. Such an id is in no
  /// record: it is visible only in [unrecordedIds], for as long as the
  /// channel holds a deletion event that names it. A reader that compares
  /// this count with the ids it saw arrive there can tell whether one came
  /// and went between two of its reads.
  final int unrecordedDeletions;

  /// The ids counted in [unrecordedDeletions] that a deletion event in
  /// `events` names. An id that took no room because the channel knew it
  /// for an event that is not an edit is not among them.
  ///
  /// Bound: the ids the deletion events in `events` name. An id goes when
  /// the channel holds no deletion event that names it.
  final Set<String> unrecordedIds;

  /// Whether an edit left the channel's data when the channel's record of
  /// departed edits had no room for its id. That record has the same bound
  /// as [deletedIds], and an id already in it takes no room. Once set, this
  /// stays set for the life of the history owner. From then on an edit
  /// that arrives is [ChannelEditStanding.returned]. An edit that was
  /// [ChannelEditStanding.established] before stays so while the channel
  /// holds it.
  final bool departuresUncertain;

  /// The standing of every edit in `events`, by event id.
  ///
  /// Bound: one entry for each edit the channel holds. An entry goes when
  /// its edit leaves the channel's data.
  final Map<String, ChannelEditStanding> heldEdits;
}

/// The most distinct ids a channel keeps in each of its two records for
/// one history owner: the ids deletions name that may be an edit's, and
/// the ids of the edits that left its data.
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
