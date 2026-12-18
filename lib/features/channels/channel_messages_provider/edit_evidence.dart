part of '../channel_messages_provider.dart';

/// The bound of each of the two records below, for tests that reach it
/// with a few events. It is [channelEditEvidenceLimit] in the app.
@visibleForTesting
int debugChannelEditEvidenceLimit = channelEditEvidenceLimit;

/// What [ChannelMessagesNotifier.editEvidence] is built from.
///
/// It only observes. Nothing here starts a request, changes when the channel
/// reads, subscribes or closes its live subscription, or publishes messages.
///
/// The channel hands every list of events it publishes to
/// [_observeEditEvidence], as it publishes it. So a deletion is recorded
/// when it is delivered, and an edit that leaves the channel's data and
/// comes back is seen to have left, however rarely a reader looks.
///
/// What is kept for one history owner, and its bound:
/// - the ids deletions have named: [debugChannelEditEvidenceLimit] ids;
/// - the ids of the edits that left the channel's data: as many again;
/// - the standing of each edit the channel holds, and the ids the deletion
///   events it holds name: one entry for each, which go with them.
///
/// When a record is full, the next id it has no room for sets that record's
/// flag, and the record stays as it is. See [ChannelEditEvidence] for what
/// each flag leaves uncertain.
///
/// Work per publish: one pass over the events published, and one over the
/// edits among them. A list that was observed last is not read again.
mixin _EditEvidence {
  /// What the records below belong to: one object per account, community
  /// and relay. They start over when it changes.
  Object? _evidenceOwner;

  /// The list observed last.
  List<NostrEvent>? _evidenceEvents;

  /// The ids the deletion events in [_evidenceEvents] name.
  Set<String> _evidenceNamed = const {};

  /// The ids of the edits that left the channel's data.
  final _departedEdits = <String>{};

  ChannelEditEvidence _editEvidence = const ChannelEditEvidence();

  /// What the channel has observed of the edits it holds and of the
  /// deletions delivered to it: see [ChannelEditEvidence]. It describes the
  /// events of the channel's last publish.
  ///
  /// A change of it notifies nobody by itself: it changes only as the
  /// channel publishes.
  ChannelEditEvidence get editEvidence => _editEvidence;

  /// Observes [events], which the channel publishes for [owner].
  void _observeEditEvidence(Object owner, List<NostrEvent> events) {
    if (!identical(owner, _evidenceOwner)) {
      _evidenceOwner = owner;
      _evidenceEvents = null;
      _evidenceNamed = const {};
      _departedEdits.clear();
      _editEvidence = const ChannelEditEvidence();
    }
    if (identical(events, _evidenceEvents)) return;
    _evidenceEvents = events;

    final edits = <String>[];
    final named = <String>{};
    for (final event in events) {
      if (event.kind == EventKind.streamMessageEdit) {
        edits.add(event.id);
      } else if (event.kind == EventKind.deletion ||
          event.kind == EventKind.nip29DeleteEvent) {
        for (final tag in event.tags) {
          if (tag.length >= 2 && tag[0] == 'e') named.add(tag[1]);
        }
      }
    }
    final before = _editEvidence;
    final limit = debugChannelEditEvidenceLimit;

    // A deletion is recorded when it is first delivered, whether or not the
    // channel holds what it names.
    var deletedIds = before.deletedIds;
    var deletionsUncertain = before.deletionsUncertain;
    var unrecordedDeletions = before.unrecordedDeletions;
    List<String>? recorded;
    for (final id in named) {
      if (_evidenceNamed.contains(id) || deletedIds.contains(id)) continue;
      if (deletedIds.length + (recorded?.length ?? 0) < limit) {
        (recorded ??= []).add(id);
      } else {
        deletionsUncertain = true;
        unrecordedDeletions++;
      }
    }
    if (recorded != null) {
      deletedIds = Set.unmodifiable({...deletedIds, ...recorded});
    }
    _evidenceNamed = named;

    // An edit that arrives is judged by the records as they were before
    // this publish: an id that this publish found no room for is still in
    // the events published, or left with them.
    final held = <String, ChannelEditStanding>{};
    for (final id in edits) {
      final standing = before.heldEdits[id];
      if (deletedIds.contains(id) || named.contains(id)) {
        held[id] = ChannelEditStanding.deleted;
      } else if (standing != null) {
        // That includes an edit a deletion named when the record had no
        // room for its id: it stays deleted while the channel holds it.
        held[id] = standing;
      } else if (before.deletionsUncertain) {
        held[id] = ChannelEditStanding.uncertain;
      } else if (before.departuresUncertain || _departedEdits.contains(id)) {
        held[id] = ChannelEditStanding.returned;
      } else {
        held[id] = ChannelEditStanding.established;
      }
    }
    var departuresUncertain = before.departuresUncertain;
    for (final id in before.heldEdits.keys) {
      if (held.containsKey(id) || _departedEdits.contains(id)) continue;
      if (_departedEdits.length < limit) {
        _departedEdits.add(id);
      } else {
        departuresUncertain = true;
      }
    }

    final heldChanged = !mapEquals(held, before.heldEdits);
    if (!heldChanged &&
        identical(deletedIds, before.deletedIds) &&
        deletionsUncertain == before.deletionsUncertain &&
        unrecordedDeletions == before.unrecordedDeletions &&
        departuresUncertain == before.departuresUncertain) {
      return;
    }
    _editEvidence = ChannelEditEvidence(
      deletedIds: deletedIds,
      deletionsUncertain: deletionsUncertain,
      unrecordedDeletions: unrecordedDeletions,
      departuresUncertain: departuresUncertain,
      heldEdits: heldChanged ? Map.unmodifiable(held) : before.heldEdits,
    );
  }
}
