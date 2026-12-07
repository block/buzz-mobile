import '../../shared/relay/relay.dart';

final _eventId = RegExp(r'^[0-9a-fA-F]{64}$');

/// The message an edit applies to: the first `e` tag holding a 64-character
/// hex event id, lowercased. The relay authorizes this target and the
/// timeline formatter applies the edit to it; later `e` tags are ignored.
String? forumEditTarget(NostrEvent event) {
  for (final tag in event.tags) {
    if (tag.length >= 2 &&
        tag[0] == 'e' &&
        tag[1].length == 64 &&
        _eventId.hasMatch(tag[1])) {
      return tag[1].toLowerCase();
    }
  }
  return null;
}

/// Whether an edit names one event only. The relay authorizes an edit
/// against its first valid target ([forumEditTarget]), and the timeline
/// formatter applies it there. An edit whose last `e` tag names another
/// event is left out of forum reads and reported as unconfirmed history.
bool forumEditTargetsAgree(NostrEvent event) {
  if (event.kind != EventKind.streamMessageEdit) return true;
  final first = forumEditTarget(event);
  final last = event.tags
      .where((tag) => tag.length >= 2 && tag[0] == 'e')
      .lastOrNull;
  return first != null && first == last?[1].toLowerCase();
}

/// Checks effects without relay authority against known targets' authors.
/// An edit must target a known event signed by the edit's own signer.
/// Unknown deletion references have no effect on known targets.
bool forumAuxiliaryAuthorMatches(
  NostrEvent event,
  Map<String, NostrEvent> targets,
) {
  if (event.kind == EventKind.streamMessageEdit) {
    final target = targets[forumEditTarget(event)];
    return target != null &&
        target.pubkey.toLowerCase() == event.pubkey.toLowerCase();
  }
  if (event.kind != EventKind.deletion &&
      event.kind != EventKind.nip29DeleteEvent) {
    return true;
  }
  for (final tag in event.tags) {
    if (tag.length < 2 || tag[0] != 'e') continue;
    final target = targets[tag[1]];
    if (target != null && target.pubkey != event.pubkey) return false;
  }
  return true;
}

/// Captures the known deletion references authorized on this fetched page.
Set<String> forumKnownDeletionTargets(
  NostrEvent event,
  Set<String> knownIds,
) => {
  for (final tag in event.tags)
    if (tag.length >= 2 && tag[0] == 'e' && knownIds.contains(tag[1])) tag[1],
};
