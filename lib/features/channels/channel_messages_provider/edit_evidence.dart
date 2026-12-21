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
/// - deletion target IDs that may be an edit's:
///   [debugChannelEditEvidenceLimit] distinct deletion target IDs;
/// - the ids of the edits that left the channel's data: as many again,
///   distinct IDs of edits that left the channel snapshot;
/// - the standing of each edit the channel holds, and the ids the deletion
///   events it holds name: one entry for each, which go with them.
///
/// Which deletion targets take room in the first record, each judged by
/// itself when its deletion is first delivered:
/// - A target the channel can identify as a non-edit event, such as a
///   reaction or a post, from the snapshot it publishes with the deletion
///   or from the snapshot it published just before, takes no room. It is
///   not recorded, sets no flag and is not counted.
/// - Every other target takes room: an edit the channel holds, and a
///   target of unknown kind, which may be an edit.
///
/// The snapshot published just before is all that is remembered of what
/// the channel held. It is the one list observed last, so it is bounded by
/// the size of one snapshot, and it is let go as the next list is
/// observed. No kind of any event is kept beyond it. So the target of a
/// reaction or a post whose deletion arrives later than that is of unknown
/// kind and takes room.
///
/// When a record is full, the next id it has no room for sets that record's
/// flag, and the record stays as it is. See [ChannelEditEvidence] for what
/// each flag leaves uncertain.
///
/// Work per publish: one pass over the events published, and one over the
/// edits among them. A publish in which a deletion newly names an id adds
/// one pass over those events and one over the list observed last. A list
/// that was observed last is not read again.
mixin _EditEvidence {
  /// What the records below belong to: one object per account, community
  /// and relay. They start over when it changes.
  Object? _evidenceOwner;

  /// The list observed last. While the next one is observed, it is the
  /// list published just before, in which an event a deletion names is
  /// looked for.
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
    final preceding = _evidenceEvents;
    if (identical(events, preceding)) return;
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
    // channel holds what it names, unless what it names is known not to be
    // an edit.
    var deletedIds = before.deletedIds;
    var deletionsUncertain = before.deletionsUncertain;
    var unrecordedDeletions = before.unrecordedDeletions;
    final newlyNamed = {
      for (final id in named)
        if (!_evidenceNamed.contains(id) && !deletedIds.contains(id)) id,
    };
    List<String>? recorded;
    List<String>? unrecorded;
    for (final id in _possibleEditIds(newlyNamed, events, preceding)) {
      if (deletedIds.length + (recorded?.length ?? 0) < limit) {
        (recorded ??= []).add(id);
      } else {
        deletionsUncertain = true;
        unrecordedDeletions++;
        (unrecorded ??= []).add(id);
      }
    }
    if (recorded != null) {
      deletedIds = Set.unmodifiable({...deletedIds, ...recorded});
    }
    var unrecordedIds = before.unrecordedIds;
    if (unrecorded != null || !named.containsAll(unrecordedIds)) {
      unrecordedIds = Set.unmodifiable({
        ...unrecordedIds.where(named.contains),
        ...?unrecorded,
      });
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
        held[id] = ChannelEditStanding.continuityUnverified;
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
        identical(unrecordedIds, before.unrecordedIds) &&
        departuresUncertain == before.departuresUncertain) {
      return;
    }
    _editEvidence = ChannelEditEvidence(
      deletedIds: deletedIds,
      deletionsUncertain: deletionsUncertain,
      unrecordedDeletions: unrecordedDeletions,
      unrecordedIds: unrecordedIds,
      departuresUncertain: departuresUncertain,
      heldEdits: heldChanged ? Map.unmodifiable(held) : before.heldEdits,
    );
  }
}

/// Those of [ids] that may be the id of an edit: every one that neither
/// [events] nor [preceding], the list published just before it, holds as an
/// event that is not an edit. They keep their order.
Iterable<String> _possibleEditIds(
  Set<String> ids,
  List<NostrEvent> events,
  List<NostrEvent>? preceding,
) {
  if (ids.isEmpty) return ids;
  final notEdits = <String>{};
  for (final held in [events, ?preceding]) {
    for (final event in held) {
      if (event.kind != EventKind.streamMessageEdit && ids.contains(event.id)) {
        notEdits.add(event.id);
      }
    }
  }
  return ids.where((id) => !notEdits.contains(id));
}
