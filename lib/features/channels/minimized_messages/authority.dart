part of '../timeline_message.dart';

/// What the cross-signer edits in [events] need before [formatTimeline] can
/// judge them: [owners] lists the authors whose verified owner could make an
/// edit, and [relayKey] says a target names an attributed author, which
/// counts only if the relay's signing key signed it. Edits by a message's
/// own signer need neither. A [relayedMention] needs the key only for
/// display attribution, so a saved preview may reuse a learned key.
typedef EditAuthorityNeeds = ({
  List<String> owners,
  bool relayKey,
  bool relayedMention,
});

/// Computes [EditAuthorityNeeds] for the edits in [events].
EditAuthorityNeeds editAuthorityNeeds(List<NostrEvent> events) {
  Map<String, NostrEvent>? targets;
  final owners = <String>{};
  var relayKey = false;
  var relayedMention = false;
  for (final edit in events) {
    if (!relayedMention &&
        edit.kind == EventKind.streamMessage &&
        edit.getTagValue('relayed-from') != null &&
        _attributedAuthor(edit) != null) {
      relayedMention = true;
    }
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
    relayKey |= attributed != null;
    if (!_ownerMayEdit(edit, target)) continue;
    owners.add(target.pubkey.toLowerCase());
    if (attributed != null) owners.add(attributed);
  }
  return (
    owners: owners.toList()..sort(),
    relayKey: relayKey,
    relayedMention: relayedMention,
  );
}
