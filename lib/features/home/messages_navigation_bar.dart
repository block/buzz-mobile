import 'dart:async';

import '../../shared/widgets/agent_navigation_icon.dart';
import '../../shared/widgets/buzz_navigation_metrics.dart';
import '../../shared/widgets/mobile_tab_footer_backdrop.dart';
import '../../shared/widgets/navigation_button_surface.dart';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';

import '../../shared/theme/theme.dart';
import '../../shared/theme/buzz_icons.dart';

bool _reduceShortcutMotion(BuildContext context) =>
    MediaQuery.disableAnimationsOf(context) ||
    (chromePlatform == TargetPlatform.iOS &&
        View.of(context).platformDispatcher.accessibilityFeatures.reduceMotion);

enum MobileTab { messages, home, activity, agents }

/// The capsule's left-to-right tab order.
const _capsuleOrder = [
  MobileTab.home,
  MobileTab.activity,
  MobileTab.messages,
  MobileTab.agents,
];

// Four 56-point items keep the selection fill snug around each icon.
const _nativeTabWidth = 264.0;

// A Material tab inside the capsule's inset: the bar height less its padding.
const _tabWidth = 56.0;
const _tabHeight = mobileTabBarHeight - Grid.half * 2;
// UIKit insets the glass capsule by 20 points on each side.
const _navigationWidth = _nativeTabWidth - 40;

/// Home, Activity, Messages and Agents tabs for the bottom bar or Duo rail.
class MessagesNavigationBar extends StatelessWidget {
  const MessagesNavigationBar({
    super.key,
    required this.selectedTab,
    required this.selectTab,
    this.axis = Axis.horizontal,
    this.activityUnread = false,
    this.stretch = false,
  });
  final MobileTab selectedTab;

  /// Fills the available width, spreading the tabs across it.
  final bool stretch;

  /// Marks the Activity tab while anything in it is unread.
  final bool activityUnread;
  final ValueChanged<MobileTab> selectTab;
  final Axis axis;

  @override
  Widget build(BuildContext context) {
    final vertical = axis == Axis.vertical;
    Widget tab(
      String label,
      Widget icon,
      MobileTab destination, {
      bool badge = false,
    }) {
      final selected = selectedTab == destination;
      // Tapping the selected tab again returns it to its root.
      void select() {
        if (!selected) unawaited(HapticFeedback.selectionClick());
        selectTab(destination);
      }

      // Desktop sidebar: the accent fill carries its own ink. Android's
      // solid pill marks the tab with a quiet neutral fill instead.
      final solid = usesSolidFloatingChrome;
      final glyph = IconTheme.merge(
        data: IconThemeData(
          color: selected
              ? (solid
                    ? context.colors.onSurface
                    : context.buzz.textNavigationSelected)
              : context.buzz.textNavigation,
        ),
        child: icon,
      );
      final item = _PressSpring(
        enabled: solid && !_reduceShortcutMotion(context),
        child: Semantics(
          label: label,
          selected: selected,
          button: true,
          onTap: select,
          child: InkWell(
            excludeFromSemantics: true,
            customBorder: const StadiumBorder(),
            // The sliding fill is the tap's feedback; a ripple under it would
            // be a second effect fighting the first.
            splashFactory: NoSplash.splashFactory,
            highlightColor: Colors.transparent,
            onTap: select,
            // A rail turns each tab on its side: as tall as a bar tab is wide.
            child: SizedBox(
              width: vertical ? _tabHeight : (stretch ? null : _tabWidth),
              height: vertical ? _tabWidth : _tabHeight,
              child: Center(
                child: badge
                    ? Badge(
                        smallSize: Grid.xxs,
                        // On the accent fill, the dot takes the fill's ink.
                        backgroundColor: selected && !solid
                            ? context.buzz.textNavigationSelected
                            : context.colors.primary,
                        child: glyph,
                      )
                    : glyph,
              ),
            ),
          ),
        ),
      );
      return stretch ? Expanded(child: item) : item;
    }

    if (vertical && chromePlatform == TargetPlatform.iOS) {
      return SizedBox(
        width: 50,
        height: 226,
        child: _IosHomeTabs(
          selected: selectedTab,
          onSelect: selectTab,
          activityUnread: activityUnread,
          vertical: true,
        ),
      );
    }
    if (chromePlatform == TargetPlatform.iOS) {
      if (stretch) {
        return LayoutBuilder(
          builder: (context, constraints) => SizedBox(
            width: constraints.maxWidth,
            height: 56,
            child: OverflowBox(
              alignment: Alignment.center,
              // UIKit insets the glass capsule by 20 points on each side.
              minWidth: constraints.maxWidth + 40,
              maxWidth: constraints.maxWidth + 40,
              child: _IosHomeTabs(
                selected: selectedTab,
                onSelect: selectTab,
                activityUnread: activityUnread,
              ),
            ),
          ),
        );
      }
      return SizedBox(
        width: _navigationWidth,
        height: 56,
        child: OverflowBox(
          alignment: Alignment.center,
          minWidth: _nativeTabWidth,
          maxWidth: _nativeTabWidth,
          child: _IosHomeTabs(
            selected: selectedTab,
            onSelect: selectTab,
            activityUnread: activityUnread,
          ),
        ),
      );
    }
    if (!vertical) {
      return ValueListenableBuilder(
        valueListenable: liquidGlassTrial,
        builder: (context, liquid, capsule) => usesLiquidGlass
            ? _liquidGlassTabs(context, stretch: stretch)
            : capsule!,
        child: _capsule(context, tab, vertical: false),
      );
    }
    return _capsule(context, tab, vertical: vertical);
  }

  /// Glass trial: liquid_glass_widgets' tab bar, whose glass selection
  /// bubble slides, stretches and can be dragged between tabs.
  Widget _liquidGlassTabs(BuildContext context, {required bool stretch}) {
    void select(int index) {
      final destination = _capsuleOrder[index];
      if (destination != selectedTab) {
        unawaited(HapticFeedback.selectionClick());
      }
      selectTab(destination);
    }

    Widget icon(Widget glyph, {bool badge = false}) => badge
        ? Badge(
            smallSize: Grid.xxs,
            backgroundColor: context.colors.primary,
            child: glyph,
          )
        : glyph;
    return SizedBox(
      width: stretch ? null : _tabWidth * _capsuleOrder.length,
      height: mobileTabBarHeight,
      child: GlassTabBar.bottom(
        selectedIndex: _capsuleOrder.indexOf(selectedTab),
        onTabSelected: select,
        horizontalPadding: 0,
        verticalPadding: 0,
        barHeight: mobileTabBarHeight,
        tabWidth: stretch ? null : _tabWidth,
        iconSize: buzzNavigationIconSize,
        selectedIconColor: context.colors.onSurface,
        unselectedIconColor: context.buzz.textNavigation,
        tabs: [
          GlassTab(
            icon: icon(const Icon(BuzzIcons.house300)),
            semanticLabel: 'Home',
          ),
          GlassTab(
            icon: icon(const Icon(BuzzIcons.bell), badge: activityUnread),
            semanticLabel: activityUnread
                ? 'Activity, unread items'
                : 'Activity',
          ),
          GlassTab(
            icon: icon(const Icon(BuzzIcons.messageCircle)),
            semanticLabel: 'Messages',
          ),
          GlassTab(
            icon: icon(const AgentNavigationIcon(size: buzzNavigationIconSize)),
            semanticLabel: 'Agents',
          ),
        ],
      ),
    );
  }

  Widget _capsule(
    BuildContext context,
    Widget Function(String, Widget, MobileTab, {bool badge}) tab, {
    required bool vertical,
  }) {
    final index = _capsuleOrder.indexOf(selectedTab);
    return NavigationButtonSurface(
      capsule: true,
      floating: true,
      child: Material(
        type: MaterialType.transparency,
        child: Padding(
          padding: const EdgeInsets.all(Grid.half),
          child: Stack(
            children: [
              Positioned.fill(
                child: AnimatedAlign(
                  alignment: vertical
                      ? AlignmentDirectional(
                          0,
                          -1 + 2 * index / (_capsuleOrder.length - 1),
                        )
                      : AlignmentDirectional(
                          -1 + 2 * index / (_capsuleOrder.length - 1),
                          0,
                        ),
                  duration: _reduceShortcutMotion(context)
                      ? Duration.zero
                      : BuzzMotion.selection,
                  curve: BuzzMotion.selectionCurve,
                  child: FractionallySizedBox(
                    widthFactor: vertical ? 1 : 1 / _capsuleOrder.length,
                    heightFactor: vertical ? 1 / _capsuleOrder.length : 1,
                    child: DecoratedBox(
                      decoration: ShapeDecoration(
                        shape: const StadiumBorder(),
                        color: usesSolidFloatingChrome
                            ? context.buzz.affordanceFloatingSelected
                            : context.buzz.surfaceNavigationSelected,
                      ),
                    ),
                  ),
                ),
              ),
              Flex(
                direction: axis,
                mainAxisSize: stretch ? MainAxisSize.max : MainAxisSize.min,
                children: [
                  tab('Home', const Icon(BuzzIcons.house300), MobileTab.home),
                  tab(
                    activityUnread ? 'Activity, unread items' : 'Activity',
                    const Icon(BuzzIcons.bell),
                    MobileTab.activity,
                    badge: activityUnread,
                  ),
                  tab(
                    'Messages',
                    const Icon(BuzzIcons.messageCircle),
                    MobileTab.messages,
                  ),
                  tab(
                    'Agents',
                    const AgentNavigationIcon(size: buzzNavigationIconSize),
                    MobileTab.agents,
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _IosHomeTabs extends HookWidget {
  const _IosHomeTabs({
    required this.selected,
    required this.onSelect,
    this.vertical = false,
    this.activityUnread = false,
  });
  final bool vertical;
  final bool activityUnread;
  final MobileTab selected;
  final ValueChanged<MobileTab> onSelect;

  @override
  Widget build(BuildContext context) {
    final bridge = useState<MethodChannel?>(null);
    final active = navigationPrimaryForeground(context).toARGB32();
    final inactive = navigationSecondaryForeground(context).toARGB32();
    final dot = context.colors.primary.toARGB32();
    final appearance = {
      'selected': selected.name,
      'vertical': vertical,
      'active': active,
      'inactive': inactive,
      'activityUnread': activityUnread,
      'dot': dot,
    };
    final callback = useRef(onSelect)..value = onSelect;
    final latest = useRef(appearance)..value = appearance;
    useEffect(() {
      final channel = bridge.value;
      if (channel == null) return null;
      channel.setMethodCallHandler((call) async {
        if (call.method == 'selected') {
          switch (call.arguments) {
            case 'home':
              callback.value(MobileTab.home);
            case 'messages':
              callback.value(MobileTab.messages);
            case 'activity':
              callback.value(MobileTab.activity);
            case 'agents':
              callback.value(MobileTab.agents);
          }
          // UIKit highlights a tapped tab before Flutter decides, so a
          // refused switch has to move the highlight back.
          unawaited(
            WidgetsBinding.instance.endOfFrame.then((_) {
              if (context.mounted) {
                return channel.invokeMethod<void>('update', latest.value);
              }
            }),
          );
        }
      });
      return () => channel.setMethodCallHandler(null);
    }, [bridge.value]);
    useEffect(() {
      bridge.value?.invokeMethod<void>('update', appearance);
      return null;
    }, [bridge.value, selected, active, inactive, dot, activityUnread]);
    return UiKitView(
      viewType: 'buzz/home_tabs',
      creationParamsCodec: const StandardMessageCodec(),
      creationParams: appearance,
      onPlatformViewCreated: (id) =>
          bridge.value = MethodChannel('buzz/home_tabs/$id'),
    );
  }
}

/// Squeezes a tab slightly while pressed and springs it back on release,
/// the Android pill's press response in place of a ripple.
class _PressSpring extends StatefulWidget {
  const _PressSpring({required this.enabled, required this.child});

  final bool enabled;
  final Widget child;

  @override
  State<_PressSpring> createState() => _PressSpringState();
}

class _PressSpringState extends State<_PressSpring> {
  var _pressed = false;

  void _set(bool pressed) {
    if (_pressed != pressed) setState(() => _pressed = pressed);
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.enabled) return widget.child;
    return Listener(
      onPointerDown: (_) => _set(true),
      onPointerUp: (_) => _set(false),
      onPointerCancel: (_) => _set(false),
      child: AnimatedScale(
        scale: _pressed ? 0.88 : 1,
        duration: BuzzMotion.selection,
        curve: BuzzMotion.pressCurve,
        child: widget.child,
      ),
    );
  }
}
