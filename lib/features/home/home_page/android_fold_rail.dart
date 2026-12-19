part of '../home_page.dart';

Size _workspaceSize(Size size, double rail) =>
    Size(size.width - rail, size.height);

double _androidFoldRailWidth(BuildContext context) {
  final size = MediaQuery.sizeOf(context);
  final width = 76.0 + MediaQuery.viewPaddingOf(context).right;
  // Leave room for both panes and keep ordinary tablets on their bottom bar.
  if (size.width - width < 640) return 0;
  return MediaQuery.displayFeaturesOf(context).any(
        (feature) =>
            feature.type == DisplayFeatureType.fold ||
            feature.type == DisplayFeatureType.hinge,
      )
      ? width
      : 0;
}

class _AndroidFoldWorkspace extends HookWidget {
  const _AndroidFoldWorkspace({
    required this.pane,
    required this.railWidth,
    required this.chatOpen,
    required this.visible,
    required this.profile,
    required this.tabs,
    required this.newButton,
    required this.destinations,
    required this.mayCover,
    required this.child,
  });

  final ConversationPaneController pane;
  final double railWidth;
  final bool chatOpen;
  final bool visible;
  final Widget Function() profile;
  final Widget Function(Axis) tabs;
  final Widget Function(ValueChanged<bool>) newButton;
  final List<HostedExtensionDestination> destinations;
  final bool Function() mayCover;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final huddle = useValueNotifier<({String label, VoidCallback? onPressed})?>(
      null,
    );
    final media = MediaQuery.of(context);
    // Keep the pane subtree mounted across folds. Only the available width changes.
    return Stack(
      fit: StackFit.expand,
      children: [
        Positioned.fill(
          right: railWidth,
          child: MediaQuery(
            data: railWidth == 0
                ? media
                : media
                      .removePadding(removeRight: true)
                      .copyWith(
                        size: _workspaceSize(media.size, railWidth),
                        // A camera entirely in the rail cannot cover the chat.
                        displayFeatures: media.displayFeatures
                            .where(
                              (feature) =>
                                  feature.type != DisplayFeatureType.cutout ||
                                  feature.bounds.left <
                                      media.size.width - railWidth,
                            )
                            .toList(),
                      ),
            child: ConversationRailBackScope(
              enabled: railWidth > 0 && visible,
              huddle: huddle,
              child: child,
            ),
          ),
        ),
        if (railWidth > 0 && visible)
          Positioned(
            right: 0,
            top: 0,
            bottom: 0,
            width: railWidth,
            child: Material(
              key: const ValueKey('android-fold-rail'),
              color: chatOpen
                  ? context.conversationCanvas
                  : context.colors.surface,
              child: ConversationHeaderSurface(
                buttonColor: chatOpen
                    ? context.colors.surface
                    : context.buzz.affordanceSubtle,
                child: Padding(
                  padding: EdgeInsets.only(
                    top:
                        media.viewPadding.top +
                        (buzzNavigationRowHeight -
                                androidNavigationActionSize) /
                            2,
                    right: media.viewPadding.right,
                    bottom:
                        math.max(
                          media.viewPadding.bottom,
                          media.viewInsets.bottom,
                        ) +
                        Grid.xs,
                  ),
                  child: CustomScrollView(
                    primary: false,
                    slivers: [
                      SliverFillRemaining(
                        hasScrollBody: false,
                        child: Column(
                          children: [
                            KeyedSubtree(
                              key: const ValueKey('home-rail-profile'),
                              child: profile(),
                            ),
                            if (chatOpen)
                              ValueListenableBuilder(
                                valueListenable: huddle,
                                builder: (context, action, _) => action == null
                                    ? const SizedBox.shrink()
                                    : Padding(
                                        padding: const EdgeInsets.only(
                                          top: Grid.sm,
                                        ),
                                        child: IconButton(
                                          key: const ValueKey(
                                            'channel-huddle-button',
                                          ),
                                          tooltip: action.label,
                                          style: androidNavigationButtonStyle(
                                            context,
                                          ),
                                          icon: const Icon(
                                            BuzzIcons.headphones,
                                            size: 22,
                                          ),
                                          onPressed: action.onPressed,
                                        ),
                                      ),
                              ),
                            ExtensionDestinationStrip(
                              destinations: destinations,
                              axis: Axis.vertical,
                              size: floatingRowHeight,
                              floating: true,
                              canOpen: mayCover,
                            ),
                            if (chatOpen)
                              ValueListenableBuilder(
                                valueListenable: pane.railRoute,
                                builder: (context, route, _) {
                                  if (route == null) {
                                    return const SizedBox.shrink();
                                  }
                                  return Padding(
                                    padding: const EdgeInsets.only(
                                      top: Grid.sm,
                                    ),
                                    child: IconButton(
                                      tooltip: 'Back',
                                      style: androidNavigationButtonStyle(
                                        context,
                                      ),
                                      icon: const Icon(BuzzIcons.chevronLeft),
                                      onPressed: () {
                                        if (route.isCurrent &&
                                            route.navigator ==
                                                pane.detailNavigator) {
                                          pane.maybePopConversation();
                                        }
                                      },
                                    ),
                                  );
                                },
                              ),
                            const Spacer(),
                            tabs(Axis.vertical),
                            const SizedBox(height: Grid.xxs),
                            newButton((_) {}),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}
