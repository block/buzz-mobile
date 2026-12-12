import '../relay/relay.dart';

final _editHex = RegExp(r'^[0-9a-fA-F]{64}$');

bool _isEditHex(String? value) =>
    value != null && value.length == 64 && _editHex.hasMatch(value);

/// The message an edit applies to: its first `e` tag holding a 64-character
/// hex event id, lowercased. Later `e` tags are ignored.
String? firstEditTarget(List<List<String>> tags) {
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

/// Whether [edit] may change [target]: signed by the target's signer, by
/// the author a relay-signed target names, or by that author's verified
/// owner in [agentOwners] for an owner-editable kind in the same channel.
bool mayEditMessage(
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

/// What the cross-signer edits in [events] need before the timeline
/// formatter can judge them: [owners] lists the authors whose verified
/// owner could make an edit, and [relayKey] says a target names an
/// attributed author, which counts only if the relay's signing key signed
/// it. Edits by a message's own signer need neither.
typedef EditAuthorityNeeds = ({List<String> owners, bool relayKey});

/// Computes [EditAuthorityNeeds] for the edits in [events].
EditAuthorityNeeds editAuthorityNeeds(List<NostrEvent> events) {
  Map<String, NostrEvent>? targets;
  final owners = <String>{};
  var relayKey = false;
  for (final edit in events) {
    if (edit.kind != EventKind.streamMessageEdit) continue;
    final targetId = firstEditTarget(edit.tags);
    if (targetId == null) continue;
    targets ??= {for (final event in events) event.id.toLowerCase(): event};
    final target = targets[targetId];
    if (target == null ||
        edit.pubkey.toLowerCase() == target.pubkey.toLowerCase()) {
      continue;
    }
    final attributed = _attributedAuthor(target);
    relayKey |= attributed != null;
    if (!_ownerMayEdit(edit, target)) continue;
    owners.add(target.pubkey.toLowerCase());
    if (attributed != null) owners.add(attributed);
  }
  return (owners: owners.toList()..sort(), relayKey: relayKey);
}
