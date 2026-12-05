part of '../channel_detail_page.dart';

/// Explicit destination identity; generic entries allow ordinary sending.
enum ChannelRoutePlacement { lookup, ordinary, solo, unresolved }

/// Resolves Solo placement at the destination, including Activity/deep links.
class ChannelDetailPage extends ConsumerWidget {
  final Channel channel;
  final bool personalChat;

  /// Caller identity; known Solo organization always takes precedence.
  final ChannelRoutePlacement placement;
  final String? initialAssistant;
  final String? initialMessageId;
  final String? initialThreadRootId;
  final bool focusComposer;

  /// Reads targets only once the newest window is current, which usually
  /// holds them, as for a Search hit. A page closed first reads nothing.
  final bool targetsAwaitWindow;
  final InitialThreadRouteBehavior initialThreadRouteBehavior;

  const ChannelDetailPage({
    super.key,
    required this.channel,
    this.personalChat = false,
    this.placement = ChannelRoutePlacement.lookup,
    this.initialAssistant,
    this.initialMessageId,
    this.focusComposer = false,
    this.initialThreadRootId,
    this.targetsAwaitWindow = false,
    this.initialThreadRouteBehavior = InitialThreadRouteBehavior.push,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final groups = ref.watch(meGroupsProvider).value;
    final details = ref.watch(channelDetailsProvider(channel.id)).value;
    final current = details == null ? channel : channel.mergeDetails(details);
    final placed =
        current.isPersonalChat(
          ref.watch(myPubkeyProvider),
          groups?.channels ?? const [],
        ) ||
        personalChat ||
        placement == ChannelRoutePlacement.solo;
    final lookup = ref.watch(meSearchPlacementProvider(channel.id));
    if (!placed &&
        placement != ChannelRoutePlacement.ordinary &&
        groups == null &&
        lookup.isLoading) {
      return FrostedScaffold(
        appBar: FrostedAppBar(title: Text(channel.name)),
        body: const Center(child: BuzzLoadingIndicator()),
      );
    }
    return CoveredRouteKeyboardInsets(
      child: _ResolvedChannelDetailPage(
        key: ValueKey((channel.id, placed)),
        channel: current,
        personalChat: placed,
        welcomeAgent: current.isDm
            ? ref.watch(bestieWelcomeProvider(channel.id))
            : null,
        placementKnown:
            placed ||
            groups != null ||
            placement != ChannelRoutePlacement.unresolved,
        initialAssistant: initialAssistant,
        initialMessageId: initialMessageId,
        initialThreadRootId: initialThreadRootId,
        targetsAwaitWindow: targetsAwaitWindow,
        initialThreadRouteBehavior: initialThreadRouteBehavior,
        focusComposer: focusComposer,
      ),
    );
  }
}

Channel? _watchListedChannel(
  WidgetRef ref,
  String channelId, {
  required bool ignoreStreamActivity,
}) {
  Channel? findChannel(AsyncValue<List<Channel>> channels) =>
      channels.value?.where((channel) => channel.id == channelId).firstOrNull;

  if (!ignoreStreamActivity) {
    return ref.watch(channelsProvider.select(findChannel));
  }
  ref.watch(
    channelsProvider.select((channels) {
      final channel = findChannel(channels);
      return channel == null ? null : _channelPageMetadata(channel);
    }),
  );
  return findChannel(ref.read(channelsProvider));
}

// The sidebar's activity timestamp is not a stream page input.
Object _channelPageMetadata(Channel c) => (
  c.id,
  c.name,
  c.labels,
  c.channelType,
  c.visibility,
  c.description,
  c.topic,
  c.purpose,
  c.createdBy,
  c.createdAt,
  c.memberCount,
  c.isStream ? null : c.lastMessageAt,
  c.archivedAt,
  c.participants,
  c.participantPubkeys,
  c.isMember,
  c.ttlSeconds,
  c.ttlDeadline,
  c.isUnlisted,
  c.joinsAsGuest,
);
