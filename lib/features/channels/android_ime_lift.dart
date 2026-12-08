import 'dart:math' show max;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_hooks/flutter_hooks.dart';

/// Android keeps the message viewport fixed while the IME animates. Only this
/// small wrapper follows the frame-by-frame inset; timelines apply the final
/// inset once metrics settle.
class AndroidImeLift extends StatelessWidget {
  /// The composer subtree that follows the animated Android IME inset.
  final Widget child;

  /// Creates a wrapper that lifts [child] without resizing its surrounding
  /// message viewport on Android.
  const AndroidImeLift({super.key, required this.child});

  @override
  Widget build(BuildContext context) {
    if (!usesFixedAndroidImeViewport) return child;
    return Padding(
      padding: EdgeInsets.only(bottom: androidImeLiftOf(context)),
      child: child,
    );
  }
}

/// Keeps a fixed Android timeline moving with the IME between settled
/// layouts.
///
/// The timeline reserves [settledLift] in its own padding, which updates only
/// once IME metrics settle. This paints the remaining live difference, so rows
/// track the composer every frame without re-laying out the list.
///
/// The shift only moves with the keyboard and the settled layout. When it
/// would jump for another reason, such as a drag that stops the timeline
/// following mid-animation, the rows glide from where they were painted.
class AndroidImeFollow extends HookWidget {
  /// The IME lift the timeline's padding already reserves.
  final double settledLift;

  /// Set while the timeline lays out closed for a falling keyboard, so its
  /// padding reserves no lift whatever [settledLift] says.
  final ValueListenable<bool>? dropped;

  /// Whether the timeline currently follows the IME. When false the rows stay
  /// put and the keyboard covers them.
  final bool enabled;

  /// Maps the live lift the padding does not yet reserve to how far the
  /// settled layout will actually move the rows. Without it the rows move by
  /// the full difference, which is exact for a bottom-anchored timeline.
  final double Function(double delta)? shiftFor;

  /// How much taller the composer dock is than the height the timeline's
  /// padding reserves. The rows always ride it, through [shiftFor] like the
  /// IME.
  final ValueListenable<double>? dockGrowth;

  /// Whether the settled layout moves the rows by [dockGrowth]. A list laid
  /// out from an older item keeps its rows put when its padding changes.
  final bool Function()? growthMoves;

  /// The timeline to move.
  final Widget child;

  /// Creates a paint-only IME follower for a fixed Android timeline.
  const AndroidImeFollow({
    super.key,
    required this.settledLift,
    required this.enabled,
    this.dropped,
    this.shiftFor,
    this.dockGrowth,
    this.growthMoves,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    final reducedMotion = MediaQuery.disableAnimationsOf(context);
    final glide = useAnimationController(
      duration: const Duration(milliseconds: 220),
      initialValue: 1,
    );
    final glideFrom = useRef(0.0);
    final glidePending = useRef(false);
    final last = useRef<({double live, double settled, double target})?>(null);
    useListenable(dockGrowth);
    useListenable(dropped);
    final glideStarts = useState(0);
    useEffect(() {
      if (glideStarts.value == 0) return null;
      glidePending.value = false;
      glide.forward(from: 0);
      return null;
    }, [glideStarts.value]);
    final progress = useAnimation(glide);
    if (!usesFixedAndroidImeViewport) return child;

    final ime = androidImeLiftOf(context);
    final settledLift = dropped?.value == true ? 0.0 : this.settledLift;
    final growth = growthMoves?.call() == false ? 0.0 : dockGrowth?.value ?? 0;
    // The dock sits on the keyboard, so the live lift includes its growth.
    final live = ime + growth;
    final delta = (enabled ? ime - settledLift : 0.0) + growth;
    final target = delta == 0 ? 0.0 : shiftFor?.call(delta) ?? delta;
    final previous = last.value;
    last.value = (live: live, settled: settledLift, target: target);
    double remaining() =>
        glideFrom.value *
        (1 - Curves.easeOutCubic.transform(glidePending.value ? 0 : progress));
    if (previous != null && !reducedMotion) {
      // Each frame, the shift moves only as far as the keyboard and the
      // settled layout did; the rest of a jump glides.
      final explained =
          (live - previous.live).abs() + (settledLift - previous.settled).abs();
      final jump = target - previous.target;
      final excess = jump.abs() - explained;
      if (excess > 0.5) {
        glideFrom.value = remaining() - jump.sign * excess;
        glidePending.value = true;
        // This frame paints the glide's start; the glide runs after it.
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (context.mounted) glideStarts.value++;
        });
      }
    }
    final painted = target + remaining();
    // Keep the same subtree for every shift so the timeline never remounts.
    return Transform.translate(
      offset: Offset(0, -painted),
      child: RepaintBoundary(child: child),
    );
  }
}

/// How far the live Android IME rises above the bottom safe area.
///
/// The composer already reserves the bottom safe area, and Android's IME
/// inset includes that navigation area, so lifting by the full inset would
/// leave a second safe-area gap above the keyboard.
double androidImeLiftOf(BuildContext context) => max(
  0,
  MediaQuery.viewInsetsOf(context).bottom -
      MediaQuery.viewPaddingOf(context).bottom,
);

/// The keyboard inset the page at [context] lays out for, read without
/// depending on it. While a route covers the page, the page holds its inset
/// steady, and settling to that agrees with what [AndroidImeFollow] follows.
double androidPageImeInset(BuildContext context) =>
    context
        .getInheritedWidgetOfExactType<MediaQuery>()
        ?.data
        .viewInsets
        .bottom ??
    0;

/// Whether the page's keyboard has moved off [settledInset]. Until it settles,
/// [AndroidImeFollow] paints rows away from their layout positions, so those
/// can't say which rows are on screen.
bool androidImeUnsettled(BuildContext context, double settledInset) =>
    usesFixedAndroidImeViewport &&
    (androidPageImeInset(context) - settledInset).abs() >= 0.5;

/// Whether channel and thread scaffolds should keep a fixed viewport while
/// Android IME insets animate, with their composer lifted independently.
bool get usesFixedAndroidImeViewport =>
    defaultTargetPlatform == TargetPlatform.android;

/// Cache extent for an Android message list whose bottom padding follows the
/// composer and keyboard. Growing the cache with the padding holds its far
/// edge still, so a keyboard close lays out rows that were already built.
/// Other platforms resize the list instead and keep the default.
double? timelineCacheExtent(BuildContext context, double bottomPadding) =>
    usesFixedAndroidImeViewport
    ? 2 * MediaQuery.sizeOf(context).height + bottomPadding
    : null;
