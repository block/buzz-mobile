import '../../shared/profile/user_profile.dart';

/// Semantic recipients for an outgoing mobile message.
///
/// Explicit mentions are always preserved. In a DM ([dmPartners] non-null),
/// the partners from [dmAgentPartners] are also addressed with a `p` tag
/// without inserting a visible `@mention`. Outside a DM, only explicit
/// mentions are addressed.
List<String> messageMentionPubkeys({
  required String? senderPubkey,
  required Iterable<String> explicitMentions,
  Iterable<String>? dmPartners,
  Set<String> knownAgentPubkeys = const {},
  Map<String, UserProfile> profiles = const {},
}) {
  final sender = senderPubkey?.toLowerCase();
  final candidates = <String>[
    ...explicitMentions,
    if (dmPartners != null)
      ...dmAgentPartners(
        dmPartners.where((partner) => partner.toLowerCase() != sender),
        knownAgentPubkeys: knownAgentPubkeys,
        profiles: profiles,
      ),
  ];

  final seen = <String>{?sender};
  return [
    for (final candidate in candidates)
      if (candidate.trim().isNotEmpty && seen.add(candidate.toLowerCase()))
        candidate.toLowerCase(),
  ];
}

/// The DM partners a message tags, like desktop: only agents, because a
/// hosted agent wakes only on a `p` tag naming it, and a `p` tag on a person
/// is a mention that gets through their mute. Decided from what the app
/// already holds, with no waiting: a partner is known from the agent
/// directory ([knownAgentPubkeys]) or a cached profile ([profiles]). When
/// any partner is unknown, every partner is tagged, since a missed agent
/// wake is worse than one stray tag on a person.
Iterable<String> dmAgentPartners(
  Iterable<String> partners, {
  required Set<String> knownAgentPubkeys,
  required Map<String, UserProfile> profiles,
}) {
  final keys = {
    for (final partner in partners)
      if (partner.trim().isNotEmpty) partner.toLowerCase(),
  };
  bool isAgent(String key) =>
      knownAgentPubkeys.contains(key) || profiles[key]?.isAgent == true;
  if (keys.any((key) => !isAgent(key) && profiles[key] == null)) return keys;
  return keys.where(isAgent);
}
