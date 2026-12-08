import 'package:flutter/material.dart';

import '../theme/theme.dart';
import 'navigation_button_surface.dart';

/// Shared geometry for page and sheet navigation chrome.
const double buzzNavigationRowHeight = 56;

/// Touch-target size for navigation actions such as Back, Close, and Set.
const double buzzNavigationActionSize = 44;

/// Glyph size inside navigation controls, matching the native iOS glass
/// buttons and tab bar.
const double buzzNavigationIconSize = 24;

/// Community avatar diameter inside a [buzzNavigationActionSize] control.
const double buzzNavigationAvatarSize = 36;

/// Diameter of the standalone glass controls on the Duo cover rail.
const double duoCoverRailActionSize = 48;

/// Round Material action containers shared by Android navigation headers.
///
/// The same size, glyph size and surface as iOS's glass controls, so one
/// layout serves both platforms.
ButtonStyle androidNavigationButtonStyle(BuildContext context) {
  final style = _materialNavigationButtonStyle(context);
  if (!liquidGlassTrial.value) return style;
  // Glass trial: the same glass as the tab bar behind the button's ink.
  return style.copyWith(
    backgroundColor: const WidgetStatePropertyAll(Colors.transparent),
    side: const WidgetStatePropertyAll(BorderSide.none),
    backgroundBuilder: (context, states, child) =>
        liquidGlassSurface(child: child ?? const SizedBox.shrink()),
  );
}

ButtonStyle _materialNavigationButtonStyle(BuildContext context) =>
    IconButton.styleFrom(
      backgroundColor: context.buzz.surfaceApp,
      foregroundColor: context.buzz.textNavigation,
      side: context.navigationControlStroke,
      shape: const CircleBorder(),
      padding: EdgeInsets.zero,
      iconSize: buzzNavigationIconSize,
      minimumSize: const Size.square(buzzNavigationActionSize),
      fixedSize: const Size.square(buzzNavigationActionSize),
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    );
