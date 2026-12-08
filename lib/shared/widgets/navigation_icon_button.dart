import 'package:flutter/material.dart';
import 'package:flutter_hooks/flutter_hooks.dart';

import '../theme/theme.dart';
import 'buzz_navigation_metrics.dart';
import 'ios_glass_navigation_button.dart';
import 'native_route_controls.dart';

/// A round icon control for page headers: native glass on iOS and the shared
/// Material navigation surface elsewhere, at one size with one glyph size.
///
/// Use this instead of building platform branches at each call site.
class NavigationIconButton extends HookWidget {
  const NavigationIconButton({
    required this.icon,
    required this.semanticLabel,
    required this.onPressed,
    super.key,
  });

  final IosGlassNavigationIcon icon;
  final String semanticLabel;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    if (chromePlatform == TargetPlatform.iOS) {
      // Native glass can't sit under a covering route, so hold its place.
      if (!useNativeRouteControlsVisible(context)) {
        return const SizedBox.square(dimension: buzzNavigationActionSize);
      }
      return IosGlassNavigationButton(
        icon: icon,
        semanticLabel: semanticLabel,
        width: buzzNavigationActionSize,
        height: buzzNavigationActionSize,
        controlSize: buzzNavigationActionSize,
        iconSize: buzzNavigationIconSize,
        foregroundColor: context.colors.onSurface,
        onPressed: onPressed,
      );
    }
    return IconButton(
      tooltip: semanticLabel,
      style: androidNavigationButtonStyle(context),
      icon: Icon(navigationIconData(icon)),
      onPressed: onPressed,
    );
  }
}
