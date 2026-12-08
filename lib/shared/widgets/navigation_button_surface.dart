import 'package:flutter/material.dart';
import 'package:glass/glass.dart';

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
      if (!floating) {
        return Material(
          // Desktop's quiet app gray, shared with the header controls.
          color: backgroundColor ?? tokens.surfaceApp,
          shape: shape,
          clipBehavior: Clip.antiAlias,
          child: child,
        );
      }
      return ValueListenableBuilder(
        valueListenable: liquidGlassTrial,
        builder: (context, liquid, _) =>
            liquid ? _liquidGlass(tokens) : _frostedGlass(tokens, shape),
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

  /// The `glass` package's liquid glass, tinted with Buzz's glass color:
  /// a bending edge, a lit rim and the preset's soft shadow.
  Widget _liquidGlass(BuzzTokens tokens) =>
      Material(
        type: MaterialType.transparency,
        shape: const StadiumBorder(),
        clipBehavior: Clip.antiAlias,
        child: child,
      ).asGlass(
        clipper: const _StadiumClipper(),
        liquid: LiquidGlass.regular.copyWith(
          tintColor: (backgroundColor ?? tokens.glassFloating).withValues(
            alpha: 1,
          ),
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

class _StadiumClipper extends CustomClipper<RRect> {
  const _StadiumClipper();

  @override
  RRect getClip(Size size) => RRect.fromRectAndRadius(
    Offset.zero & size,
    Radius.circular(size.shortestSide / 2),
  );

  @override
  bool shouldReclip(_StadiumClipper oldClipper) => false;
}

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
