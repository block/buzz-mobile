import '../relay/nostr_models.dart';

/// Whether [event] is a deletion marker: kind:5 (NIP-09) or kind:9005
/// (Buzz-native), as on desktop.
bool isDeletionEvent(NostrEvent event) =>
    event.kind == EventKind.deletion ||
    event.kind == EventKind.nip29DeleteEvent;

/// The ids the deletion events in [events] name, as their `e` tags spell
/// them.
Set<String> deletionTargets(List<NostrEvent> events) => {
  for (final event in events)
    if (isDeletionEvent(event))
      for (final tag in event.tags)
        if (tag.length >= 2 && tag[0] == 'e') tag[1],
};

/// Selects the edit to display for each target event, keyed by the target's
/// lowercase event ID. An edit targets the first valid event ID in its `e`
/// tags. Both the target and the edit must be present and free of deletion.
/// The target's signer can edit it. For a relay-signed target, the author it
/// names can also edit it. A verified owner can edit supported message kinds
/// in the same channel. When several edits qualify, the latest timestamp
/// wins. If timestamps match, the highest event ID wins.
Map<String, NostrEvent> winningEdits(
  List<NostrEvent> events, {
  required Set<String> deletedIds,
  Map<String, String> agentOwners = const {},
  String? relayPubkey,
}) {
  Map<String, NostrEvent>? targets;
  final edits = <String, NostrEvent>{};
  for (final event in events) {
    if (event.kind != EventKind.streamMessageEdit) continue;
    if (deletedIds.contains(event.id)) continue;

    final targetId = _firstEditTarget(event.tags);
    if (targetId == null || deletedIds.contains(targetId)) continue;
    targets ??= {for (final item in events) item.id.toLowerCase(): item};
    final target = targets[targetId];
    if (target == null ||
        !_mayEditMessage(event, target, agentOwners, relayPubkey)) {
      continue;
    }

    final existing = edits[targetId];
    if (existing == null || _isLaterEdit(event, existing)) {
      edits[targetId] = event;
    }
  }
  return edits;
}

bool _isLaterEdit(NostrEvent edit, NostrEvent other) =>
    _isLater(edit.createdAt, edit.id, other.createdAt, other.id);

bool _isLater(int createdAt, String id, int otherCreatedAt, String otherId) =>
    createdAt > otherCreatedAt ||
    (createdAt == otherCreatedAt && id.compareTo(otherId) > 0);

/// The place of an edit in the order [winningEdits] chooses by: its
/// timestamp, then its event ID.
typedef EditRank = ({int createdAt, String id});

/// The [EditRank] of [edit].
EditRank editRankOf(NostrEvent edit) =>
    (createdAt: edit.createdAt, id: edit.id);

/// Whether [rank] comes after [other] in the order [winningEdits] chooses
/// by, so that an edit at [rank] would win over one at [other].
bool isLaterEditRank(EditRank rank, EditRank other) =>
    _isLater(rank.createdAt, rank.id, other.createdAt, other.id);

/// The lowercase ID of the event [edit] targets: the first valid event ID
/// in its `e` tags. Null when it has none.
String? editTargetOf(NostrEvent edit) => _firstEditTarget(edit.tags);

/// The edit [edits], from [winningEdits], holds for [message], if any.
NostrEvent? winningEditOf(Map<String, NostrEvent> edits, NostrEvent message) =>
    edits.isEmpty ? null : edits[message.id.toLowerCase()];

/// The content and tags [message] shows once [edit], the edit that wins
/// for it, is applied. An edit replaces both; without one the message
/// shows its own.
({String content, List<List<String>> tags}) contentWithEdit(
  NostrEvent message,
  NostrEvent? edit,
) => (
  content: edit?.content ?? message.content,
  tags: edit?.tags ?? message.tags,
);

/// What the cross-signer edits in [events] need before [winningEdits] can
/// judge them: `authorKeysForOwnerLookup` lists the authors whose verified
/// owner could make an edit, and `needsRelayKey` says a target names an
/// attributed author, which counts only if the relay's signing key signed
/// it. Edits by a message's own signer need neither.
typedef EditAuthorityNeeds = ({
  List<String> authorKeysForOwnerLookup,
  bool needsRelayKey,
});

/// Computes [EditAuthorityNeeds] for the edits in [events].
EditAuthorityNeeds editAuthorityNeeds(List<NostrEvent> events) {
  Map<String, NostrEvent>? targets;
  final authors = <String>{};
  var needsRelayKey = false;
  for (final edit in events) {
    if (edit.kind != EventKind.streamMessageEdit) continue;
    final targetId = _firstEditTarget(edit.tags);
    if (targetId == null) continue;
    targets ??= {for (final event in events) event.id.toLowerCase(): event};
    final target = targets[targetId];
    if (target == null ||
        edit.pubkey.toLowerCase() == target.pubkey.toLowerCase()) {
      continue;
    }
    final attributed = _attributedAuthor(target);
    needsRelayKey |= attributed != null;
    if (!_ownerMayEdit(edit, target)) continue;
    authors.add(target.pubkey.toLowerCase());
    if (attributed != null) authors.add(attributed);
  }
  return (
    authorKeysForOwnerLookup: authors.toList()..sort(),
    needsRelayKey: needsRelayKey,
  );
}

final _editHex = RegExp(r'^[0-9a-fA-F]{64}$');

bool _isEditHex(String? value) =>
    value != null && value.length == 64 && _editHex.hasMatch(value);

String? _firstEditTarget(List<List<String>> tags) {
  for (final tag in tags) {
    if (tag.length >= 2 && tag[0] == 'e' && _isEditHex(tag[1])) {
      return tag[1].toLowerCase();
    }
  }
  return null;
}

/// Message kinds whose author's verified owner may edit them.
const _ownerEditableKinds = {
  EventKind.streamMessage,
  EventKind.streamMessageV2,
  EventKind.streamMessageDiff,
};

bool _mayEditMessage(
  NostrEvent edit,
  NostrEvent target,
  Map<String, String> agentOwners,
  String? relayPubkey,
) {
  final signer = edit.pubkey.toLowerCase();
  final author = _effectiveEditAuthor(target, relayPubkey);
  if (signer == target.pubkey.toLowerCase() || signer == author) return true;
  return _ownerMayEdit(edit, target) &&
      signer == agentOwners[author]?.toLowerCase();
}

bool _ownerMayEdit(NostrEvent edit, NostrEvent target) =>
    _ownerEditableKinds.contains(target.kind) &&
    edit.channelId != null &&
    edit.channelId == target.channelId;

String _effectiveEditAuthor(NostrEvent target, String? relayPubkey) {
  final signer = target.pubkey.toLowerCase();
  if (signer != relayPubkey?.toLowerCase()) return signer;
  return _attributedAuthor(target) ?? signer;
}

/// The author a relay-signed [target] names: its `actor`, else first `p`.
/// Only meaningful once the target's signer is known to be the relay.
String? _attributedAuthor(NostrEvent target) {
  final actor = target.getTagValue('actor');
  if (_isEditHex(actor)) return actor!.toLowerCase();
  for (final tag in target.tags) {
    if (tag.length >= 2 && tag[0] == 'p' && _isEditHex(tag[1])) {
      return tag[1].toLowerCase();
    }
  }
  return null;
}
