import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../../shared/theme/grid.dart';
import '../../shared/widgets/mobile_tab_footer_backdrop.dart';

const composerHorizontalGutter = Grid.twelve;

/// Additional inset inside the dock's existing horizontal gutters.
double closedComposerExtraInset(double innerWidth) =>
    switch (defaultTargetPlatform) {
      TargetPlatform.iOS => math.max(
        Grid.gutter - composerHorizontalGutter,
        (innerWidth - iosTabGroupMaxWidth) / 2,
      ),
      TargetPlatform.android => 2 * Grid.twelve,
      _ => 0,
    };

double get collapsedComposerWidthFactor =>
    (defaultTargetPlatform == TargetPlatform.iOS ||
        defaultTargetPlatform == TargetPlatform.android)
    ? 1.0
    : 0.85;

double get messageListHorizontalGutter =>
    defaultTargetPlatform == TargetPlatform.iOS
    ? composerHorizontalGutter
    : Grid.gutter;

/// Width of the resting composer surface within its full-width dock.
double collapsedComposerWidth(double availableWidth) {
  final innerWidth = availableWidth - 2 * composerHorizontalGutter;
  return math.max(0.0, innerWidth - 2 * closedComposerExtraInset(innerWidth)) *
      collapsedComposerWidthFactor;
}

/// Maximum conversation title width, relative to the resting composer.
double conversationTitleMaxWidth(double availableWidth) =>
    collapsedComposerWidth(availableWidth) * 2 / 3;
