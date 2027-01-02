part of '../search_page.dart';

// Mobile Search combines profile hits with managed agents and relay agents
// that respond to anyone. A profile hit alone never makes an agent eligible.
final _searchDirectory = Provider.autoDispose<List<DirectoryUser>>((ref) {
  final (query, hits) = ref.watch(
    searchProvider.select((s) => (s.query, s.userResults)),
  );
  if (query.isEmpty) return const [];
  final needle = query.toLowerCase().replaceFirst(RegExp(r'^@'), '').trim();
  final relay =
      ref.watch(agentDirectoryProvider).asData?.value ??
      const <AgentDirectoryEntry>[];
  final owned =
      ref.watch(ownedAgentDirectoryProvider).asData?.value ??
      const <OwnedAgentDirectoryEntry>[];
  final viewer = ref.watch(profileProvider).value?.pubkey.toLowerCase();
  final known = ref.watch(knownAgentPubkeysProvider);
  final eligible = {
    for (final agent in relay)
      if (agent.respondTo == 'anyone') agent.pubkey.toLowerCase(): agent,
    for (final agent in owned) agent.pubkey.toLowerCase(): agent,
  };
  final profiles = {for (final user in hits) user.pubkey.toLowerCase(): user};
  final verified = ref.watch(verifiedProfilesProvider);
  final cache = ref.watch(userCacheProvider);
  final people = <({int rank, int order, DirectoryUser user})>[];
  // Search verified names independently of the relay's kind:0 results.
  // Keep relay metadata and ordering for equally strong matches.
  for (final key in {
    ...profiles.keys,
    if (needle.isNotEmpty) ...verified.keys,
  }) {
    final hit = profiles[key];
    if (key == viewer ||
        hit?.isAgent == true ||
        known.contains(key) ||
        hit?.declaresAgent == true ||
        eligible.containsKey(key) ||
        cache[key]?.wakesInDm == true) {
      continue;
    }
    final identity = verified[key];
    var rank = MatchRank.inOrder + 1;
    if (needle.isNotEmpty) {
      for (final name in [
        ?identity?.fullName,
        ?(identity?.fullName ?? hit?.displayName)?.trim().split(' ').first,
        ?identity?.username,
        ?identity?.displayName,
        ?hit?.displayName,
        ?hit?.nip05Handle,
      ]) {
        if (!name.toLowerCase().contains(needle)) continue;
        final score = matchRank(name, needle);
        if (score != null && score < rank) rank = score;
      }
    }
    if (hit == null && rank > MatchRank.substring) continue;
    people.add((
      rank: rank,
      order: people.length,
      user:
          hit ??
          DirectoryUser(
            pubkey: key,
            displayName: identity!.displayName,
            avatarUrl: cache[key]?.avatarUrl,
          ),
    ));
  }
  people.sort(
    (a, b) => a.rank == b.rank
        ? a.order.compareTo(b.order)
        : a.rank.compareTo(b.rank),
  );
  final agents = <({int rank, DirectoryUser user})>[];
  for (final entry in eligible.entries) {
    final key = entry.key;
    if (key == viewer) continue;
    final agent = entry.value;
    final hit = profiles[key];
    final name = agent.displayName?.trim();
    final label = name == null || name.isEmpty ? hit?.displayName : name;
    final rank = needle.isEmpty || label == null
        ? null
        : matchRank(label, needle);
    if (hit == null && rank == null) continue;
    agents.add((
      rank: rank ?? MatchRank.inOrder,
      user: DirectoryUser(
        pubkey: key,
        displayName: label,
        avatarUrl: hit?.avatarUrl ?? agent.avatarUrl,
        isAgent: true,
        agentOwnerPubkey: agent is OwnedAgentDirectoryEntry
            ? viewer
            : hit?.agentOwnerPubkey,
      ),
    ));
  }
  agents.sort((a, b) {
    final order = a.rank.compareTo(b.rank);
    return order != 0 ? order : a.user.label.compareTo(b.user.label);
  });
  return [
    for (final person in people) person.user,
    for (final agent in agents) agent.user,
  ];
});

// The owned inventory intentionally stays pending offline. Cached results
// must still be usable without a connection.
bool _waitingForAgents(WidgetRef ref) {
  if (!ref.watch(
    relaySessionProvider.select((s) => s.status == SessionStatus.connected),
  )) {
    return false;
  }
  return ref.watch(agentDirectoryProvider).isLoading ||
      ref.watch(ownedAgentDirectoryProvider).isLoading;
}
