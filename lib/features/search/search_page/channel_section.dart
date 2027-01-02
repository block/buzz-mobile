part of '../search_page.dart';

class _ChannelsSection extends ConsumerWidget {
  final List<Channel> channels;
  final VoidCallback onResultSelected;
  final bool chats;
  const _ChannelsSection({
    super.key,
    required this.chats,
    required this.channels,
    required this.onResultSelected,
  });
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return SliverList.builder(
      itemCount: channels.length + 1,
      itemBuilder: (context, index) {
        if (index == 0) {
          return _SectionLabel(label: chats ? 'Chats' : 'Channels');
        }
        final channel = channels[index - 1];
        return _resultRow(
          context,
          index - 1,
          channels.length,
          _searchTile(
            key: ValueKey('search-channel-row-${channel.id}'),
            leading: SizedBox.square(
              key: ValueKey('search-channel-leading-${channel.id}'),
              dimension: activityAvatarSize,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: context.controlSurface,
                  borderRadius: BorderRadius.circular(Radii.md),
                ),
                child: Icon(
                  chats ? BuzzIcons.messageCircle : channelIcon(channel),
                  size: 24,
                  color: context.colors.onSurface,
                ),
              ),
            ),
            title: Text(
              channel.name,
              key: ValueKey('search-channel-title-${channel.id}'),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: activityUsernameTextStyle,
            ),
            subtitle: !chats
                ? Text(
                    channel.isMember
                        ? '${channel.memberCount} member${channel.memberCount == 1 ? '' : 's'}'
                        : 'Not joined',
                    style: chatBodyTextStyle.copyWith(
                      color: context.colors.onSurfaceVariant,
                    ),
                  )
                : null,
            onTap: () {
              onResultSelected();
              _openSearchChannel(context, channel);
            },
          ),
        );
      },
    );
  }
}
