import '../../shared/channels/edit_authorization.dart';
import '../../shared/relay/relay.dart';

/// Returns the lowercase message ID from the first `e` tag with a valid
/// 64-character hexadecimal ID, or null if there is no such tag. Only that ID
/// is checked when deciding whether and where to apply the edit.
String? forumEditTarget(NostrEvent event) => firstEditTarget(event.tags);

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
