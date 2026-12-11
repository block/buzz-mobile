import '../../shared/profile/user_profile.dart';
import 'channel.dart';
import 'channel_management_provider.dart';

/// Semantic recipients for an outgoing mobile message.
///
/// Explicit mentions are always preserved. In a DM, a recipient that is an
/// agent ([isAgent]) is also addressed with a `p` tag without inserting a
/// visible `@mention`, because a hosted agent wakes only on a `p` tag naming
/// it. A human recipient is never tagged implicitly: a `p` tag is a mention,
/// and it would get through their mute. Non-DM channels remain explicit-only.
List<String> messageMentionPubkeys({
  required Channel channel,
  required String? senderPubkey,
  required Iterable<String> explicitMentions,
  required Iterable<String> dmRecipientPubkeys,
  required bool Function(String pubkey) isAgent,
}) {
  final sender = senderPubkey?.toLowerCase();
  final candidates = <String>[
    ...explicitMentions,
    if (channel.isDm) ...dmRecipientPubkeys.where(isAgent),
  ];

  final seen = <String>{?sender};
  return [
    for (final candidate in candidates)
      if (candidate.trim().isNotEmpty && seen.add(candidate.toLowerCase()))
        candidate.toLowerCase(),
  ];
}

/// Whether a DM recipient is an agent: the relay's agent directory, a
/// verified profile with an owner, or a `bot` membership role. With no
/// directory read yet ([knownAgentPubkeys] null), every recipient counts as
/// one: a missed agent wake is worse than one stray tag on a person.
bool Function(String pubkey) dmAgentPredicate({
  required Set<String>? knownAgentPubkeys,
  required Map<String, UserProfile> profiles,
  Iterable<ChannelMember>? members,
}) {
  final bots = {
    for (final member in members ?? const <ChannelMember>[])
      if (member.isBot) member.pubkey.toLowerCase(),
  };
  if (knownAgentPubkeys == null) return (_) => true;
  return (pubkey) {
    final key = pubkey.toLowerCase();
    return knownAgentPubkeys.contains(key) ||
        bots.contains(key) ||
        (profiles[key] ?? profiles[pubkey])?.isAgent == true;
  };
}
