part of '../search_page.dart';

/// Compare the best visible match in each section. Keep the relay's ordering
/// inside each group, including its more detailed relevance order for messages.
Map<_SearchFilter, Widget> _rankedSections(
  WidgetRef ref,
  SearchState state,
  _SearchFilter filter,
  List<Channel> channels,
  List<Channel> chats,
  List<DirectoryUser> people,
  List<DirectoryUser> agents,
  String? viewer,
  VoidCallback select,
  List<_SearchFilter> frozen,
) {
  final query = state.query.trim().toLowerCase();
  final groups = <_SearchFilter, ({int rank, Widget widget})>{};
  int best(Iterable<String> labels, String needle) {
    if (needle.isEmpty) return MatchRank.inOrder;
    var score = MatchRank.inOrder + 1;
    for (final label in labels) {
      final rank = matchRank(label, needle);
      if (rank != null && rank < score) score = rank;
      if (score == 0) break;
    }
    return score;
  }

  for (final (kind, rows) in [
    (_SearchFilter.agents, agents),
    (_SearchFilter.people, people),
  ]) {
    if (rows.isEmpty || (filter != _SearchFilter.all && filter != kind)) {
      continue;
    }
    final labels = <String>[];
    for (final user in rows) {
      final profile = ref.watch(
        verifiedProfilesProvider.select(
          (all) => all[user.pubkey.toLowerCase()],
        ),
      );
      labels.addAll([
        user.label,
        ?user.nip05Handle,
        ?profile?.fullName,
        if (kind == _SearchFilter.people)
          ?(profile?.fullName ?? user.displayName)?.trim().split(' ').first,
        ?profile?.displayName,
        ?profile?.username,
      ]);
    }
    groups[kind] = (
      rank: best(labels, query.replaceFirst(RegExp(r'^@'), '')),
      widget: _PeopleSection(
        key: ValueKey(kind),
        users: rows,
        isAgents: kind == _SearchFilter.agents,
        viewer: viewer,
        onResultSelected: select,
      ),
    );
  }
  for (final (kind, rows) in [
    (_SearchFilter.chats, chats),
    (_SearchFilter.channels, channels),
  ]) {
    if (rows.isEmpty || (filter != _SearchFilter.all && filter != kind)) {
      continue;
    }
    groups[kind] = (
      rank: best(
        rows.map((c) => c.name),
        kind == _SearchFilter.channels
            ? query.replaceFirst(RegExp(r'^#'), '')
            : query,
      ),
      widget: _ChannelsSection(
        key: ValueKey(kind),
        channels: rows,
        chats: kind == _SearchFilter.chats,
        onResultSelected: select,
      ),
    );
  }
  if (state.messageResults.isNotEmpty &&
      (filter == _SearchFilter.all || filter == _SearchFilter.messages)) {
    // Desktop keeps messages below name prefixes and channel word starts.
    // Five hits or a three-word query beats a non-channel word start.
    final strong =
        query.split(RegExp(r'\s+')).length >= 3 ||
        state.messageResults.length >= 5;
    final rank = strong ? MatchRank.wordStart : MatchRank.substring;
    groups[_SearchFilter.messages] = (
      rank: rank,
      widget: _MessagesSection(
        hits: state.messageResults,
        currentPubkey: viewer,
        onResultSelected: select,
      ),
    );
  }
  const ties = [
    _SearchFilter.agents,
    _SearchFilter.chats,
    _SearchFilter.channels,
    _SearchFilter.people,
    _SearchFilter.messages,
  ];
  final order =
      groups.keys.where((kind) => kind != _SearchFilter.messages).toList()
        ..sort((a, b) {
          final diff = groups[a]!.rank.compareTo(groups[b]!.rank);
          return diff != 0 ? diff : ties.indexOf(a).compareTo(ties.indexOf(b));
        });
  if (groups[_SearchFilter.messages] case final messages?) {
    final index = order.indexWhere((kind) {
      final rank = groups[kind]!.rank;
      if (kind == _SearchFilter.channels && rank == MatchRank.wordStart) {
        return false;
      }
      return rank >= messages.rank;
    });
    order.insert(index < 0 ? order.length : index, _SearchFilter.messages);
  }
  return {
    for (final kind in {...frozen, ...order})
      if (groups[kind] case final group?) kind: group.widget,
  };
}

typedef _Sections = ({
  List<Channel> channels,
  List<Channel> chats,
  List<DirectoryUser> people,
  List<DirectoryUser> agents,
});
_Sections _sections(WidgetRef ref, SearchState state) {
  final legacy = state.channelResults.isEmpty
      ? const <String>[]
      : ref.watch(meGroupsProvider).asData?.value.channels ?? const <String>[];
  final channels = <Channel>[], chats = <Channel>[];
  for (final channel in state.channelResults) {
    final group = channel.isSoloChat(legacy) ? chats : channels;
    group.add(channel);
  }
  // Known-archived people leave the results. The search asks for more
  // people than are shown, so they do not push live people out.
  final archived = ref.watch(hiddenArchivedIdentitiesProvider);
  final people = <DirectoryUser>[];
  final agents = <DirectoryUser>[];
  if (state.userResults.isNotEmpty) {
    for (final user in state.userResults) {
      if (archived.contains(user.pubkey.toLowerCase())) continue;
      final group = user.isAgent ? agents : people;
      if (group.length < searchPeopleShown) group.add(user);
    }
  }

  return (channels: channels, chats: chats, people: people, agents: agents);
}
