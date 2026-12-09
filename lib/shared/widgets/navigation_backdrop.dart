import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../theme/theme.dart';
import 'ios_navigation_bar.dart';
import 'duo_toolbar.dart';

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
    this.fade = false,
  });

  /// Lets content scroll under the whole header with no surface: the page
  /// color is strongest behind the status bar and title and fades to clear
  /// at the bottom, so glass controls and chips sit over the content.
  final bool fade;

  final Widget child;

  /// Activates the Flutter blur; UIKit owns native scroll-edge visibility.
  final bool active;

  /// Flutter backdrop transitions cannot composite over a native platform view.
  final bool suppressNativeView;

  @override
  Widget build(BuildContext context) {
    if (defaultTargetPlatform == TargetPlatform.iOS && !suppressNativeView) {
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
    if (fade) {
      if (!active) return child;
      // Gradient themes make the Scaffold transparent; fall back to the
      // opaque surface so the fade still hides rows under the status bar.
      final scaffoldColor =
          Scaffold.maybeOf(context)?.widget.backgroundColor ??
          Theme.of(context).scaffoldBackgroundColor;
      final page = scaffoldColor.a == 1
          ? scaffoldColor
          : context.colors.surface;
      final statusInset = MediaQuery.paddingOf(context).top;
      return Stack(
        children: [
          Positioned.fill(
            child: IgnorePointer(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final height = constraints.maxHeight;
                  final status = height > 0
                      ? (statusInset / height).clamp(0.0, 0.5)
                      : 0.0;
                  return DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        stops: [0, status, 0.6, 1],
                        colors: [
                          page,
                          page.withValues(alpha: 0.95),
                          page.withValues(alpha: 0.75),
                          page.withValues(alpha: 0),
                        ],
                      ),
                    ),
                  );
                },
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
