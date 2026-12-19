import 'package:buzz/shared/widgets/android_foldable.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../../shared/identity_names/identity_names_provider.dart';
import '../../shared/profile/user_cache_provider.dart';
import '../../shared/theme/buzz_icons.dart';
import '../../shared/theme/grid.dart';
import '../../shared/widgets/dm_header_cluster.dart';
import '../../shared/widgets/dm_header_portrait.dart';
import '../../shared/widgets/ios_navigation_bar.dart';
import '../../shared/widgets/profile_workspace.dart';
import 'channel.dart';
import 'channel_management_provider.dart';
import 'dm_channel_labels.dart';

bool usesPhoneConversationHeader(BuildContext context) {
  if (defaultTargetPlatform != TargetPlatform.android) return false;
  final size = ProfileWorkspace.windowSizeOf(context);
  return size.width < 600 &&
      size.height > size.width &&
      !AndroidFoldable.compactOf(context);
}

const _phoneTitleHeight = 18.0;
const phoneChatHeaderHeight = Grid.xxl + _phoneTitleHeight;
const phoneThreadHeaderHeight = 96.0;

/// Separate portraits keep the identity shape and animation of each member.
class PhoneConversationHeader extends StatelessWidget {
  const PhoneConversationHeader({
    required this.avatars,
    required this.label,
    required this.prefix,
    required this.onTap,
    required this.semanticLabel,
    this.isChat = false,
    this.subtitle,
    this.badge,
    super.key,
  });
  final List<IosNavigationAction> avatars;
  final String label;
  final String prefix;
  final VoidCallback onTap;
  final String semanticLabel;
  final bool isChat;
  final String? subtitle;
  final Widget? badge;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final titleStyle = theme.textTheme.titleSmall?.copyWith(
      fontSize: 14,
      height: _phoneTitleHeight / 14,
      fontWeight: FontWeight.w600,
    );
    final thread = subtitle != null;
    final scaler = MediaQuery.textScalerOf(context);
    final showSubtitle =
        thread &&
        subtitle!.isNotEmpty &&
        scaler.scale(14) * _phoneTitleHeight / 14 + scaler.scale(12) * 1.25 <=
            38;
    const chevronSize = 14.0;
    final badgeWidth = badge == null ? 0.0 : Grid.xs;
    // Follow the character's lift without moving the sheet or the tap target.
    final liftTitle =
        isChat &&
        avatars.length == 1 &&
        DmHeaderPortrait.playsAnimation(
          avatars.single.imageUrl,
          avatars.single.avatarIsAgent,
        );
    final title = Row(
      key: ValueKey('$prefix-header-text-stack'),
      mainAxisSize: MainAxisSize.min,
      children: [
        // A group centers the visible name and controls as one unit.
        if (thread || avatars.length == 1)
          SizedBox(width: badgeWidth + Grid.half + chevronSize),
        Flexible(
          child: Text(
            label,
            key: ValueKey(
              thread ? 'thread-app-bar-title' : '$prefix-header-name',
            ),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: titleStyle,
          ),
        ),
        if (badge != null) SizedBox(width: badgeWidth, child: badge),
        const SizedBox(width: Grid.half),
        const Icon(BuzzIcons.chevronDown, size: chevronSize),
      ],
    );
    final button = Semantics(
      button: true,
      label: semanticLabel,
      excludeSemantics: true,
      onTap: onTap,
      child: InkWell(
        key: ValueKey(
          thread
              ? 'thread-app-bar-title-button'
              : '$prefix-header-settings-trigger',
        ),
        onTap: onTap,
        borderRadius: BorderRadius.circular(16),
        child: SizedBox(
          height: thread ? phoneThreadHeaderHeight : phoneChatHeaderHeight,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: _PhonePortraits(avatars),
                ),
              ),
              if (thread) const SizedBox(height: Grid.half),
              if (liftTitle)
                Transform.translate(
                  offset: DmHeaderPortrait.standaloneArtworkOffset,
                  child: title,
                )
              else
                title,
              if (showSubtitle)
                Text(
                  subtitle!,
                  key: const ValueKey('thread-app-bar-channel'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    fontSize: 12,
                    height: 1.25,
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
    // A full-width title gets equal margins from FrostedAppBar, even
    // with Back on only one side. Keep the tap target around the content.
    return Center(child: button);
  }
}

class _PhonePortraits extends StatelessWidget {
  const _PhonePortraits(this.avatars);
  final List<IosNavigationAction> avatars;

  @override
  Widget build(BuildContext context) {
    // (left, top, diameter), ordered by conversation membership.
    const layouts = [
      [(0.0, 0.0, 64.0)],
      [(0.0, 0.0, 48.0), (50.0, 18.0, 40.0)],
      [(0.0, 12.0, 40.0), (42.0, 0.0, 32.0), (74.0, 18.0, 44.0)],
      [
        (0.0, 7.0, 40.0),
        (44.0, 0.0, 28.0),
        (39.0, 31.0, 33.0),
        (75.0, 12.0, 44.0),
      ],
    ];
    final layout = layouts[avatars.length - 1];
    return SizedBox(
      key: const ValueKey('dm-header-avatar'),
      width: layout.last.$1 + layout.last.$3,
      height: Grid.xxl,
      child: Stack(
        children: [
          for (final (i, (x, y, size)) in layout.indexed)
            Positioned(
              left: x,
              top: y,
              child: DmHeaderPortrait(
                imageUrl: avatars[i].imageUrl,
                isAgent: avatars[i].avatarIsAgent,
                initial: avatars[i].avatarInitial ?? '?',
                standalone: avatars.length == 1,
                size: size,
              ),
            ),
        ],
      ),
    );
  }
}

Widget conversationHeaderPortrait(
  List<IosNavigationAction> avatars, {
  Key? portraitKey,
  double size = 36,
}) => ExcludeSemantics(
  child: SizedBox.square(
    key: portraitKey,
    dimension: size,
    child: FittedBox(
      child: DmHeaderCluster(
        count: avatars.length,
        builder: (i, size) => Transform.scale(
          scale: avatars[i].avatarIsAgent ? 0.9 : 1,
          child: DmHeaderPortrait(
            imageUrl: avatars[i].imageUrl,
            size: size,
            standalone: avatars.length == 1,
            isAgent: avatars[i].avatarIsAgent,
            initial: avatars[i].avatarInitial ?? '?',
          ),
        ),
      ),
    ),
  ),
);

// Both renderers subscribe to the same conversation identities.
({String label, List<IosNavigationAction> avatars}) watchConversationHeader(
  WidgetRef ref,
  Channel channel,
  String? currentPubkey,
  Set<String> agentPubkeys, {
  List<ChannelMember>? soloMembers,
  bool personalChat = false,
}) {
  final normalizedCurrent = currentPubkey?.toLowerCase();
  final members = !channel.isDm
      ? (soloMembers?.map((member) => member.pubkey) ??
            (personalChat ? [?currentPubkey] : const <String>[]))
      : channel.participantPubkeys;
  final normalized = members.map((key) => key.toLowerCase()).toSet().toList();
  final others = normalized.where((key) => key != normalizedCurrent).toList();
  final portraits =
      (channel.isDm || personalChat
              ? (others.isEmpty ? normalized : others)
              : normalized)
          .take(4)
          .toList();
  if (personalChat && portraits.isEmpty && normalizedCurrent != null) {
    portraits.add(normalizedCurrent);
  }
  final avatars = <IosNavigationAction>[];
  for (final key in portraits) {
    final person = ref.watch(userCacheProvider.select((users) => users[key]));
    if (person == null) ref.read(userCacheProvider.notifier).preload([key]);
    avatars.add(
      IosNavigationAction(
        label: person?.label ?? key,
        avatarIdentity: key,
        avatarInitial:
            person?.initial ?? (key.isEmpty ? '?' : key[0].toUpperCase()),
        imageUrl: person?.avatarUrl,
        avatarIsAgent:
            agentPubkeys.contains(key) ||
            (person?.isAgent ?? false) ||
            (soloMembers?.any(
                  (member) =>
                      member.pubkey.toLowerCase() == key && member.isBot,
                ) ??
                false),
      ),
    );
  }
  if (avatars.isEmpty) {
    avatars.add(
      IosNavigationAction(
        label: channel.name,
        avatarInitial: dmAvatarInitial(channel, currentPubkey: currentPubkey),
      ),
    );
  }
  return (
    avatars: avatars,
    label: !channel.isDm
        ? channel.name
        : ref.watch(
            identityNameSourcesProvider.select(
              (names) => resolveDmChannelDisplayLabel(
                channel,
                currentPubkey: currentPubkey,
                names: names,
              ),
            ),
          ),
  );
}
