part of '../home_page.dart';

/// Builds [builder] with whether Home's native controls may show: Home is the
/// current route and nothing is covering it.
///
/// Only this leaf depends on Home's route, so a route or sheet opening above
/// Home rebuilds these controls and not the channel inventory.
class _NativeControlsGate extends HookWidget {
  const _NativeControlsGate({required this.builder});

  final Widget Function(BuildContext context, bool nativeControlsVisible)
  builder;

  @override
  Widget build(BuildContext context) {
    return builder(context, useNativeRouteControlsVisible(context));
  }
}

/// Keeps a bar the keyboard covers out of screen reader and keyboard focus
/// traversal. Only this leaf rebuilds as the keyboard moves.
class _HiddenUnderKeyboard extends StatelessWidget {
  const _HiddenUnderKeyboard({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final covered = MediaQuery.viewInsetsOf(context).bottom > 0;
    return ExcludeSemantics(
      excluding: covered,
      child: ExcludeFocus(excluding: covered, child: child),
    );
  }
}

/// A tab that keeps its conversation while another tab is shown. Hidden, it
/// pauses and owns no toolbar controls or Back. Its pane holds the keyboard
/// insets, so what happens in the shown tab costs it nothing.
class _HiddenTab extends StatelessWidget {
  const _HiddenTab({required this.hidden, required this.child});

  final bool hidden;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final pane = DuoToolbarScope.maybeOf(context);
    return TickerMode(
      enabled: !hidden,
      child: PauseWhenCovered(
        enabled: true,
        child: pane == null
            ? child
            : DuoToolbarScope(
                strip: pane.strip,
                active: pane.active && !hidden,
                showsAdjacentConversation: pane.showsAdjacentConversation,
                contentInsets: pane.contentInsets,
                leadingSlots: pane.leadingSlots,
                child: child,
              ),
      ),
    );
  }
}

/// The fade under the tab bar. It steps aside with the bar while a sheet
/// covers [activityChat], which shares the bar's stack, unlike Messages' chat.
class _TabBarFade extends StatelessWidget {
  const _TabBarFade({
    required this.width,
    required this.activityChat,
    required this.tint,
  });

  /// The list pane's width beside a tablet's chat, or null for full width.
  final double? width;
  final ValueListenable<bool>? activityChat;
  final Color tint;

  @override
  Widget build(BuildContext context) => Positioned(
    left: 0,
    right: width == null ? 0 : null,
    width: width,
    bottom: 0,
    child: ValueListenableBuilder(
      valueListenable: activityChat ?? const AlwaysStoppedAnimation(false),
      builder: (context, covered, _) => covered
          ? const SizedBox.shrink()
          : IgnorePointer(
              child: MobileTabFooterBackdrop(
                height: mobileTabFooterBackdropHeight(context),
                tint: tint,
              ),
            ),
    ),
  );
}
