import 'dart:math' show max;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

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
/// track the composer every frame without re-laying out the list. With
/// [clip], the follower clips to its own bounds instead, so a [child] that
/// paints past its viewport fills the top while the keyboard closes.
class AndroidImeFollow extends StatelessWidget {
  /// The IME lift the timeline's padding already reserves.
  final double settledLift;

  /// Whether the timeline currently follows the IME. When false the rows stay
  /// put and the keyboard covers them.
  final bool enabled;

  /// Whether to clip the moved [child] to this widget's unmoved bounds.
  final bool clip;

  /// Maps the live lift the padding does not yet reserve to how far the
  /// settled layout will actually move the rows. Without it the rows move by
  /// the full difference, which is exact for a bottom-anchored timeline.
  final double Function(double delta)? shiftFor;

  /// The timeline to move.
  final Widget child;

  /// Creates a paint-only IME follower for a fixed Android timeline.
  const AndroidImeFollow({
    super.key,
    required this.settledLift,
    required this.enabled,
    this.clip = false,
    this.shiftFor,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    if (!usesFixedAndroidImeViewport) return child;
    final delta = enabled ? androidImeLiftOf(context) - settledLift : 0.0;
    final shift = delta == 0 ? 0.0 : shiftFor?.call(delta) ?? delta;
    // Keep the same subtree for every shift so the timeline never remounts.
    final moved = Transform.translate(
      offset: Offset(0, -shift),
      child: RepaintBoundary(child: child),
    );
    return clip ? ClipRect(child: moved) : moved;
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

/// Whether channel and thread scaffolds should keep a fixed viewport while
/// Android IME insets animate, with their composer lifted independently.
bool get usesFixedAndroidImeViewport =>
    defaultTargetPlatform == TargetPlatform.android;
