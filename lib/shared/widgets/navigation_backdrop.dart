import 'dart:ui';

import 'package:flutter/material.dart';

import '../theme/theme.dart';
import 'ios_navigation_bar.dart';
import 'duo_toolbar.dart';
import 'frosted_scroll_under_scope.dart';

/// The shared top-edge treatment, independent of a header's controls.
///
/// iOS uses the same native soft edge as [IosNavigationBar]. Other platforms
/// use Home's translucent Flutter blur. The child remains interactive and
/// supplies its own safe-area padding.
class NavigationBackdrop extends StatelessWidget {
  const NavigationBackdrop({
    super.key,
    required this.child,
    this.active = true,
    this.suppressNativeView = false,
    this.scrim = false,
  });

  /// Paints a solid page-colored header that feathers into the content
  /// below, like the tab bar's scrim, instead of a hard-edged blur. Use it
  /// for page headers over the page's own background.
  final bool scrim;

  final Widget child;

  /// Activates the Flutter blur; UIKit owns native scroll-edge visibility.
  final bool active;

  /// Flutter backdrop transitions cannot composite over a native platform view.
  final bool suppressNativeView;

  @override
  Widget build(BuildContext context) {
    if (chromePlatform == TargetPlatform.iOS && !suppressNativeView) {
      return Stack(
        children: [
          Positioned.fill(
            child: IgnorePointer(
              child: ExcludeSemantics(
                child: IosNavigationBar(
                  title: '',
                  centerTitleInPane:
                      DuoToolbarScope.maybeOf(context)?.strip != null,
                  backdropOnly: true,
                  alwaysFrosted: true,
                ),
              ),
            ),
          ),
          child,
        ],
      );
    }
    if (scrim) {
      if (!active) return child;
      // Gradient themes make the Scaffold transparent; the scrim must still
      // hide rows scrolled under it, so fall back to the opaque surface.
      final scaffoldColor =
          Scaffold.maybeOf(context)?.widget.backgroundColor ??
          Theme.of(context).scaffoldBackgroundColor;
      final page = scaffoldColor.a == 1
          ? scaffoldColor
          : context.colors.surface;
      final scrolledUnder =
          FrostedScrollUnderScope.maybeOf(context)?.isScrolledUnder ?? false;
      return Stack(
        clipBehavior: Clip.none,
        children: [
          Positioned.fill(child: ColoredBox(color: page)),
          if (scrolledUnder)
            Positioned(
              left: 0,
              right: 0,
              bottom: -Grid.sm,
              height: Grid.sm,
              child: IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [page, page.withValues(alpha: 0)],
                    ),
                  ),
                ),
              ),
            ),
          child,
        ],
      );
    }
    return ClipRect(
      child: BackdropFilter(
        enabled: active,
        filter: ImageFilter.blur(sigmaX: 20, sigmaY: 20),
        child: ColoredBox(
          color: active
              ? context.colors.surface.withValues(alpha: 0.45)
              : Colors.transparent,
          child: child,
        ),
      ),
    );
  }
}
