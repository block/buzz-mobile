import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../../shared/theme/buzz_icons.dart';
import '../../shared/widgets/agent_navigation_icon.dart';
import '../../shared/widgets/buzz_navigation_metrics.dart';
import 'messages_navigation_bar.dart' show MobileTab;

/// Comparison switch: Android uses Material's standard bottom navigation bar
/// and floating action button instead of the Cash-style floating pill.
/// Settings flips it on Android; iOS is unaffected.
final ValueNotifier<bool> useMaterialHomeNavigation = ValueNotifier(false);

/// Whether this build shows the Material bottom bar.
bool get showsMaterialHomeNavigation =>
    useMaterialHomeNavigation.value &&
    defaultTargetPlatform == TargetPlatform.android;

const _order = [
  MobileTab.home,
  MobileTab.activity,
  MobileTab.messages,
  MobileTab.agents,
];

/// Home, Activity, Messages and Agents in Material 3's [NavigationBar].
class MaterialHomeNavigationBar extends StatelessWidget {
  const MaterialHomeNavigationBar({
    required this.selectedTab,
    required this.selectTab,
    this.activityUnread = false,
    super.key,
  });

  final MobileTab selectedTab;
  final ValueChanged<MobileTab> selectTab;
  final bool activityUnread;

  @override
  Widget build(BuildContext context) {
    Widget filled(String asset) => Builder(
      builder: (context) => SvgPicture.asset(
        asset,
        width: buzzNavigationIconSize,
        height: buzzNavigationIconSize,
        colorFilter: ColorFilter.mode(
          IconTheme.of(context).color!,
          BlendMode.srcIn,
        ),
        excludeFromSemantics: true,
      ),
    );
    return NavigationBar(
      selectedIndex: _order.indexOf(selectedTab),
      onDestinationSelected: (index) {
        if (_order[index] != selectedTab) selectTab(_order[index]);
      },
      destinations: [
        NavigationDestination(
          icon: const Icon(BuzzIcons.house300),
          selectedIcon: filled(
            'ios/Runner/Assets.xcassets/tabler-home-filled.imageset/icon.svg',
          ),
          label: 'Home',
        ),
        NavigationDestination(
          icon: Badge(
            isLabelVisible: activityUnread,
            child: const Icon(BuzzIcons.bell),
          ),
          label: 'Activity',
          tooltip: activityUnread ? 'Activity, unread items' : 'Activity',
        ),
        NavigationDestination(
          icon: const Icon(BuzzIcons.messageCircle),
          selectedIcon: filled(
            'ios/Runner/Assets.xcassets/tabler-message-circle-filled.imageset/icon.svg',
          ),
          label: 'Messages',
        ),
        const NavigationDestination(
          icon: AgentNavigationIcon(size: buzzNavigationIconSize),
          label: 'Agents',
        ),
      ],
    );
  }
}

/// New message as Material's floating action button, opening the same
/// creation menu.
class MaterialNewMessageButton extends StatelessWidget {
  const MaterialNewMessageButton({required this.actions, super.key});

  final List<({String label, String symbol, VoidCallback? onPressed})> actions;

  @override
  Widget build(BuildContext context) => MenuAnchor(
    menuChildren: [
      for (final action in actions)
        MenuItemButton(onPressed: action.onPressed, child: Text(action.label)),
    ],
    builder: (context, controller, _) => FloatingActionButton(
      tooltip: 'New message',
      onPressed: () =>
          controller.isOpen ? controller.close() : controller.open(),
      child: const Icon(BuzzIcons.edit),
    ),
  );
}
