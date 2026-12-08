import 'package:flutter/material.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';

import '../theme/theme.dart';
import 'concentric_sheet_surface.dart';
import 'outer_shadow.dart';

/// Native iOS glass with an opaque Material capsule on other platforms.
class NavigationButtonSurface extends StatelessWidget {
  const NavigationButtonSurface({
    required this.child,
    this.capsule = false,
    this.floating = false,
    this.backgroundColor,
    super.key,
  });

  /// Lifts the Material surface off the content it floats over, as the
  /// bottom bar does; iOS glass separates itself.
  final bool floating;

  final Widget child;

  /// Optional Material background; native iOS glass retains its own treatment.
  final Color? backgroundColor;

  /// Uses fully rounded ends instead of device-concentric corners.
  final bool capsule;

  @override
  Widget build(BuildContext context) {
    if (NavigationGlassGroup.maybeOf(context)) return child;
    if (chromePlatform != TargetPlatform.iOS) {
      final tokens = context.buzz;
      final shape = StadiumBorder(
        side: floating
            ? BorderSide(color: tokens.rimLit)
            : context.navigationControlStroke,
      );
      return ValueListenableBuilder(
        valueListenable: liquidGlassTrial,
        builder: (context, liquid, _) {
          if (usesLiquidGlass) return _liquidGlass();
          if (floating && usesSolidFloatingChrome) {
            return _solidFloating(tokens, shape);
          }
          if (!floating) {
            return Material(
              // Desktop's quiet app gray, shared with the header controls.
              color: backgroundColor ?? tokens.surfaceApp,
              shape: shape,
              clipBehavior: Clip.antiAlias,
              child: child,
            );
          }
          return _frostedGlass(tokens, shape);
        },
      );
    }
    return ConcentricSheetSurface(
      enabled: true,
      usesGlass: true,
      capsule: capsule,
      providesSheetSurface: false,
      padding: EdgeInsets.zero,
      minimumRadius: Radii.navigationCapsule,
      contentClipRadius: capsule ? 9999 : Radii.navigationCapsule,
      child: child,
    );
  }

  /// liquid_glass_widgets' glass, the same material as its tab bar.
  Widget _liquidGlass() => liquidGlassSurface(
    color: backgroundColor,
    child: Material(
      type: MaterialType.transparency,
      shape: const StadiumBorder(),
      clipBehavior: Clip.antiAlias,
      child: child,
    ),
  );

  /// Android's floating chrome: an opaque popover surface with the shared
  /// floating lift, no blur or glass.
  Widget _solidFloating(BuzzTokens tokens, ShapeBorder shape) => OuterShadow(
    shape: const StadiumBorder(),
    shadows: tokens.shadowFloating,
    child: Material(
      color: backgroundColor ?? tokens.surfacePopover,
      shape: shape,
      clipBehavior: Clip.antiAlias,
      child: child,
    ),
  );

  /// Frosted glass: a light tint over a heavy saturated blur, a lit rim, and
  /// a smooth stacked lift.
  Widget _frostedGlass(BuzzTokens tokens, ShapeBorder shape) {
    return OuterShadow(
      shape: const StadiumBorder(),
      shadows: tokens.shadowFloating,
      child: ClipPath(
        clipper: const ShapeBorderClipper(shape: StadiumBorder()),
        child: BackdropFilter(
          filter: BuzzTokens.frostChrome,
          child: Material(
            color: backgroundColor ?? tokens.glassChrome,
            shape: shape,
            clipBehavior: Clip.antiAlias,
            child: child,
          ),
        ),
      ),
    );
  }
}

/// The glass trial's round or capsule glass for navigation controls.
Widget liquidGlassSurface({required Widget child, Color? color}) =>
    GlassContainer(
      useOwnLayer: true,
      shape: const LiquidOval(),
      clipBehavior: Clip.antiAlias,
      color: color,
      child: child,
    );

/// Uses the shared native navigation glass instead of a separate surface.
class NavigationGlassGroup extends InheritedWidget {
  const NavigationGlassGroup({
    super.key,
    required super.child,
    this.diameter = 56,
  });

  final double diameter;

  static double diameterOf(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<NavigationGlassGroup>()
          ?.diameter ??
      56;

  static bool maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<NavigationGlassGroup>() !=
      null;

  @override
  bool updateShouldNotify(NavigationGlassGroup oldWidget) =>
      diameter != oldWidget.diameter;
}
