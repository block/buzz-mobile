part of '../search_page.dart';

class _AgentOwnerBadge extends ConsumerWidget {
  const _AgentOwnerBadge({
    required this.agent,
    required this.owner,
    required this.ownerName,
    required this.isViewer,
    required this.child,
  });

  final String agent, owner;
  final String? ownerName;
  final bool isViewer;
  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final profile = isViewer ? ref.watch(profileProvider).value : null;
    final cached = ref.watch(userCacheProvider.select((all) => all[owner]));
    final current = profile?.pubkey.toLowerCase() == owner ? profile : null;
    final name = (ownerName ?? current?.displayName ?? cached?.displayName)
        ?.trim();
    final fill = context.colors.surfaceContainerHighest;
    const overhang = Grid.xxs + activityBadgeGap;
    return ActivityBadge(
      badgeKey: ValueKey('search-owner-badge-$agent'),
      isAgent: false,
      contained: true,
      background: context.colors.surface,
      fill: fill,
      icon: AvatarImage(
        key: ValueKey('search-owner-avatar-$agent'),
        imageUrl: current?.avatarUrl ?? cached?.avatarUrl,
        radius: activityBadgeSize / 2,
        backgroundColor: fill,
        fallbackWhileLoading: true,
        fallback: name == null || name.isEmpty
            ? Icon(
                BuzzIcons.user,
                size: activityBadgeIconSize,
                color: context.colors.onSurfaceVariant,
              )
            : FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  name.characters.first.toUpperCase(),
                  style: activityContextTextStyle.copyWith(
                    color: context.colors.onSurfaceVariant,
                  ),
                ),
              ),
      ),
      child: Padding(
        padding: const EdgeInsetsDirectional.only(
          top: overhang,
          bottom: overhang,
          end: overhang,
        ),
        child: child,
      ),
    );
  }
}
