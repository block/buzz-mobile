import 'adaptive_conversation_pane.dart';
import 'bottom_up_page_route.dart';
import 'package:duo_kit/duo_kit.dart';

import 'duo_toolbar.dart';

import 'dart:math' show max, min;

import 'package:flutter/material.dart';
import 'package:flutter/cupertino.dart' show CupertinoTheme;
import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart'
    show BoxParentData, RenderProxyBox, RenderShiftedBox;
import 'package:buzz/shared/theme/buzz_icons.dart';

import '../theme/theme.dart';
import 'buzz_navigation_metrics.dart';
import 'directional_transition_scope.dart';
import 'frosted_scroll_under_scope.dart';
import 'ios_glass_navigation_button.dart';
import 'ios_glass_navigation_action.dart';
import 'ios_navigation_bar.dart';
import 'navigation_backdrop.dart';
export 'buzz_navigation_metrics.dart' show androidNavigationButtonStyle;
export 'ios_navigation_bar.dart' show IosNavigationAction;

/// Space below the Android conversation toolbar controls.
double conversationNavigationBottomPadding(BuildContext context) =>
    Theme.of(context).platform == TargetPlatform.android ? Grid.xxs : 0;

/// Minimum height of the frosted app bar content area below the safe area.
const _kBarContentMinHeight = buzzNavigationRowHeight;

TextStyle _effectiveTitleStyle(BuildContext context, TextStyle? titleStyle) {
  final baseStyle =
      context.textTheme.titleSmall ??
      const TextStyle(fontSize: 16, height: 1.4);
  return baseStyle.copyWith(fontWeight: FontWeight.w600).merge(titleStyle);
}

double _barContentHeight(
  BuildContext context,
  TextStyle? titleStyle,
  double titleContentHeight,
) {
  final style = _effectiveTitleStyle(context, titleStyle);
  final scaledFontSize = MediaQuery.textScalerOf(
    context,
  ).scale(style.fontSize ?? 16);
  final scaledTitleHeight = scaledFontSize * (style.height ?? 1);
  final effectiveTitleHeight = titleContentHeight > scaledTitleHeight
      ? titleContentHeight
      : scaledTitleHeight;
  final accessibleHeight = Grid.xxs + effectiveTitleHeight + Grid.xxs;
  final strip =
      DuoToolbarScope.maybeStripOf(context) ?? FoldGeometry.of(context).strip;
  final minimumHeight =
      defaultTargetPlatform == TargetPlatform.iOS &&
          strip != null &&
          !isCompactDuoWindow(context)
      ? _nativeCompactHeight(context)
      : _kBarContentMinHeight;
  return accessibleHeight > minimumHeight ? accessibleHeight : minimumHeight;
}

/// Height for a compact title rail below the app bar's action row.
///
/// The rail normally stays at 40dp, but grows with an accessible title rather
/// than clipping text at larger system text sizes.
double frostedAppBarLowerTitleHeight(
  BuildContext context, {
  TextStyle? titleStyle,
}) {
  final style = _effectiveTitleStyle(context, titleStyle);
  final scaledFontSize = MediaQuery.textScalerOf(
    context,
  ).scale(style.fontSize ?? 16);
  final titleHeight = scaledFontSize * (style.height ?? 1);
  return titleHeight > 40 ? titleHeight : 40;
}

// Duo has no top status inset in the content panes. Reserve breathing room
// around the native 44-point controls instead of collapsing the header to them.
double _nativeCompactHeight(BuildContext context, [double titleHeight = 0]) {
  final strip = context.getInheritedWidgetOfExactType<DuoToolbarScope>() == null
      ? FoldGeometry.of(context).strip
      : DuoToolbarScope.maybeStripOf(context);
  final height = IosNavigationMetrics.of(context).compactHeight;
  return strip == null
      ? max(height, titleHeight)
      : max(height.clamp(44.0, double.infinity), titleHeight) +
            duoHeaderTopClearance;
}

bool hasIosPortraitHeader(BuildContext context) {
  if (defaultTargetPlatform != TargetPlatform.iOS) return false;
  final view = View.of(context);
  return IosNavigationMetrics.of(
        context,
      ).portraitHeaderFor(view.physicalSize / view.devicePixelRatio) !=
      null;
}

/// Returns the total height of the [FrostedAppBar] including safe area padding.
///
/// Use this to add top spacing to body content so it starts below the bar.
/// Pass the same [titleStyle] and [titleContentHeight] to the bar and this
/// helper when customizing them.
double frostedAppBarHeight(
  BuildContext context, {
  double bottomHeight = 0,
  TextStyle? titleStyle,
  double titleContentHeight = 0,
  bool nativeLargeTitle = false,
  bool useNativeNavigation = true,
  bool alignWithStatusRegion = false,
}) {
  final portraitHeader =
      alignWithStatusRegion && defaultTargetPlatform == TargetPlatform.iOS
      ? IosNavigationMetrics.of(context).portraitHeaderFor(
          View.of(context).physicalSize / View.of(context).devicePixelRatio,
        )
      : null;
  if (portraitHeader != null && useNativeNavigation) {
    return max(MediaQuery.paddingOf(context).top, portraitHeader.bottom) +
        (nativeLargeTitle
            ? IosNavigationMetrics.of(context).largeTitleHeight
            : 0) +
        bottomHeight;
  }
  if (portraitHeader != null) {
    return portraitHeader.top +
        _barContentHeight(context, titleStyle, titleContentHeight) +
        bottomHeight;
  }
  if (useNativeNavigation && defaultTargetPlatform == TargetPlatform.iOS) {
    return MediaQuery.paddingOf(context).top +
        _nativeCompactHeight(context, titleContentHeight) +
        (nativeLargeTitle
            ? IosNavigationMetrics.of(context).largeTitleHeight
            : 0) +
        bottomHeight;
  }
  return MediaQuery.paddingOf(context).top +
      _barContentHeight(context, titleStyle, titleContentHeight) +
      bottomHeight;
}

/// A frosted-glass floating app bar designed to sit inside a [Stack].
///
/// Renders as a [Positioned] widget pinned to the top of its parent Stack.
/// Content scrolls underneath with a translucent backdrop blur effect.
class FrostedAppBar extends StatelessWidget {
  /// Widget displayed on the leading (left) side. If null and the navigator
  /// can pop, a back button is shown automatically.
  final Widget? leading;

  /// Whether to infer a back button from the current navigator.
  final bool automaticallyImplyLeading;

  /// Widget displayed in the center/title area.
  final Widget? title;

  /// Whether [title] is centered in the full bar rather than flowing after the
  /// leading control. Page titles should keep the default; identity-style
  /// headers can opt out.
  final bool centerTitle;

  /// Optional style merged over the default title style.
  final TextStyle? titleStyle;

  /// Scaled height needed by a custom title with multiple text lines.
  ///
  /// Pass the same value to [frostedAppBarHeight] when spacing body content.
  final double titleContentHeight;

  /// Scroll-driven title drawn over the toolbar and its bottom extension.
  final Widget Function(double toolbarHeight)? titleOverlay;

  /// Optional content displayed below the title row in the same surface.
  final Widget? bottom;

  /// Height reserved for [bottom].
  final double bottomHeight;

  /// Whether content scrolls under the whole header, [bottom] included,
  /// with no surface. Once content is under it, it fades out toward the top
  /// of the screen on both platforms, so the glass controls sit over it.
  final bool seeThrough;

  /// Widgets displayed on the trailing (right) side.
  final List<Widget> actions;

  /// Horizontal inset for the app bar's leading, title, and actions.
  final double? horizontalInset;

  /// Color applied to icons in the app bar.
  final Color? iconColor;

  /// Whether to apply the translucent blur treatment behind the app bar.
  ///
  /// The backdrop stays clear at rest. This enables the treatment when the
  /// surrounding scroll scope reports content beneath the controls.
  final bool frosted;

  /// Keeps the backdrop stable regardless of scroll state on both platforms.
  /// Conversation headers use this while their timeline and composer resize.
  final bool alwaysFrosted;

  /// Explicit UIKit title for headers whose Flutter title is a custom widget.
  final String? nativeTitle;

  /// Optional second line and action for a native channel title.
  final String? nativeSubtitle;

  /// Retention disclosure displayed by the native conversation title. It is a
  /// listenable so a countdown can tick in the header alone.
  final ValueListenable<String?>? nativeEphemeralLabel;

  /// Reactive counterpart avatar and presence badge for a native DM title.
  final IosNavigationAction? nativeTitleAvatar;

  /// Portraits floating above a DM title; empty for ordinary channel headers.
  final List<IosNavigationAction> nativeTitleAvatars;
  final double? nativeTitleMaxWidth;
  final Color? nativeTitlePresenceColor;

  /// Shows a refresh bar in the native iOS title capsule.
  final bool nativeTitleRefreshing;
  final VoidCallback? onNativeTitlePressed;
  final String? nativeTitleAccessibilityLabel;

  /// Whether UIKit should expand the title at the top of the page.
  final bool nativeLargeTitle;

  /// Keeps custom Home controls beside the system navigation title.
  final bool nativeLargeTitleWithActions;
  final bool alignLargeTitleWithActions;
  final bool centerLargeTitleBelowActions;
  final bool nativePaneSoftEdge;
  final bool leadingInlineTitleOnDuo;

  /// Aligns a full-width native backdrop title with the inset page content.
  final EdgeInsets nativeTitleInsets;

  /// Whether UIKit owns the title and actions. Custom Flutter layouts still
  /// use the native soft backdrop on iOS.
  final bool useNativeNavigation;

  /// Places the header beside the unfolded portrait status cluster.
  final bool alignWithStatusRegion;

  /// Duration for coordinated native header and overlapping control movement.
  final Duration nativeLayoutDuration;

  /// Native replacement for a custom leading widget.
  final IosNavigationAction? nativeLeading;

  /// Native replacements for composite Flutter actions, including menus.
  final List<IosNavigationAction>? nativeActions;

  /// Reports when native header images and layout are ready to reveal.
  final ValueChanged<bool>? onNativeReadyChanged;

  /// Uses a composable Flutter header while a backdrop covers the native view.
  final ValueListenable<bool>? nativeViewSuppressed;

  /// Projects controls into Duo's rail without a header over the content.
  final bool railOnly;

  const FrostedAppBar({
    super.key,
    this.nativeTitle,
    this.nativeSubtitle,
    this.nativeEphemeralLabel,
    this.nativeTitleAvatar,
    this.nativeTitleAvatars = const [],
    this.nativeTitleMaxWidth,
    this.nativeTitlePresenceColor,
    this.nativeTitleRefreshing = false,
    this.onNativeTitlePressed,
    this.nativeTitleAccessibilityLabel,
    this.nativeLargeTitle = false,
    this.nativeLargeTitleWithActions = false,
    this.alignLargeTitleWithActions = false,
    this.centerLargeTitleBelowActions = false,
    this.nativePaneSoftEdge = false,
    this.leadingInlineTitleOnDuo = false,
    this.nativeTitleInsets = EdgeInsets.zero,
    this.useNativeNavigation = true,
    this.alignWithStatusRegion = false,
    this.nativeLayoutDuration = Duration.zero,
    this.nativeLeading,
    this.nativeActions,
    this.onNativeReadyChanged,
    this.nativeViewSuppressed,
    this.railOnly = false,
    this.leading,
    this.automaticallyImplyLeading = true,
    this.title,
    this.centerTitle = false,
    this.titleStyle,
    this.titleContentHeight = 0,
    this.titleOverlay,
    this.bottom,
    this.bottomHeight = 0,
    this.seeThrough = false,
    this.actions = const [],
    this.horizontalInset,
    this.iconColor,
    this.frosted = true,
    this.alwaysFrosted = false,
  }) : assert(bottom == null || bottomHeight > 0);

  @override
  Widget build(BuildContext context) {
    final suppression = nativeViewSuppressed;
    final ephemeralLabel = nativeEphemeralLabel;
    if (defaultTargetPlatform == TargetPlatform.iOS &&
        (suppression != null || ephemeralLabel != null)) {
      return ListenableBuilder(
        listenable: Listenable.merge([suppression, ephemeralLabel]),
        builder: (context, _) => _build(context, suppression?.value ?? false),
      );
    }
    return _build(context, false);
  }

  /// The two-panel Messages list, whose expanded title centers in its pane.
  bool _isSplitMessages(BuildContext context, FoldStrip? strip) {
    final view = View.of(context);
    return nativeLargeTitleWithActions &&
        (nativeLargeTitle || nativeTitle == '') &&
        strip != null &&
        usesConversationPanes(
          context,
          strip: strip,
          windowSize: view.physicalSize / view.devicePixelRatio,
        );
  }

  bool _centersExpandedTitle({
    required bool splitMessages,
    required FoldStrip? strip,
    required Rect? portraitHeader,
  }) =>
      splitMessages ||
      (centerLargeTitleBelowActions && strip == null) ||
      (nativeLargeTitleWithActions && portraitHeader != null);

  /// The native bar's size and offset at [scrollOffset]. [bottom] hangs from
  /// its end, and so does the Flutter stand-in's while a route covers the
  /// page, so [bottom] holds still through a push or a back-swipe.
  /// How far the native bar sits from its resting place while the large
  /// title is fully expanded. It eases to zero as the title collapses.
  double _expandedNativeBarTop(bool centerExpandedTitle) =>
      nativeLargeTitleWithActions && !centerExpandedTitle
      ? centerLargeTitleBelowActions
            ? Grid.quarter
            : alignLargeTitleWithActions
            ? Grid.xxs - buzzNavigationActionSize
            : Grid.xxs
      : 0.0;

  ({double extra, double barHeight, double barTop, double bottomLift})
  _nativeBarGeometry(
    BuildContext context,
    double scrollOffset, {
    required Rect? portraitHeader,
    required bool centerExpandedTitle,
  }) {
    final largeTitleHeight = IosNavigationMetrics.of(context).largeTitleHeight;
    final extra = nativeLargeTitle
        ? (largeTitleHeight - scrollOffset).clamp(0.0, largeTitleHeight)
        : 0.0;
    final barHeight = portraitHeader == null
        ? MediaQuery.paddingOf(context).top +
              _nativeCompactHeight(context, titleContentHeight) +
              extra
        : max(MediaQuery.paddingOf(context).top, portraitHeader.bottom) + extra;
    // Without a large title (iPhone landscape) both are 0; 0 / 0 is NaN.
    final barTop = extra > 0
        ? _expandedNativeBarTop(centerExpandedTitle) *
              (extra / largeTitleHeight)
        : 0.0;
    // A large title raised into the actions row takes [bottom] with it, so
    // the content below it doesn't open a gap or slide under it.
    final bottomLift = alignLargeTitleWithActions ? min(0.0, barTop) : 0.0;
    return (
      extra: extra,
      barHeight: barHeight,
      barTop: barTop,
      bottomLift: bottomLift,
    );
  }

  Widget _build(BuildContext context, bool nativeSuppressed) {
    final horizontalInset =
        this.horizontalInset ??
        (Theme.of(context).platform == TargetPlatform.android
            ? Grid.gutter
            : Grid.xxs);
    final railInsets = duoContentInsetsOf(context);
    if (useNativeNavigation &&
        defaultTargetPlatform == TargetPlatform.iOS &&
        !nativeSuppressed) {
      if (ConversationPaneScope.isReplacedBaseRouteOf(context)) {
        return const SizedBox.shrink();
      }
      final toolbarScope = DuoToolbarScope.maybeOf(context);
      final strip = toolbarScope == null
          ? FoldGeometry.of(context).strip
          : toolbarScope.strip;
      final leadingAction = nativeLeading ?? _nativeAction(leading);
      final onBack =
          automaticallyImplyLeading &&
              leading == null &&
              Navigator.canPop(context)
          ? () {
              Navigator.of(context).maybePop();
            }
          : null;
      final trailingActions =
          nativeActions ??
          actions.map(_nativeAction).whereType<IosNavigationAction>().toList();
      final stripActions = <IosNavigationAction>[
        if (leadingAction != null && !leadingAction.keepInHeaderOnDuo)
          leadingAction
        else if (leadingAction == null && onBack != null)
          IosNavigationAction(
            label: 'Back',
            symbol: 'chevron.backward',
            onPressed: onBack,
          ),
        ...trailingActions.where((action) => !action.keepInHeaderOnDuo),
      ];
      final toolbarActive =
          (toolbarScope?.active ?? true) &&
          ((ModalRoute.isCurrentOf(context) ?? true) ||
              BottomUpPageRoute.hasRetainedControls(ModalRoute.of(context)));
      if (railOnly && strip != null) {
        return Positioned(
          top: 0,
          left: 0,
          right: 0,
          child: DuoToolbarPortal(
            strip: strip,
            active: toolbarActive,
            actions: stripActions,
            child: NavigationBackdrop(
              child: SizedBox(height: MediaQuery.paddingOf(context).top),
            ),
          ),
        );
      }
      final offset = IosNavigationScrollScope.maybeOf(context);
      // The bar reads the scroll offset itself, so scrolling rebuilds only
      // the frame around it, not its native payload.
      final view = View.of(context);
      final portraitHeader = alignWithStatusRegion
          ? IosNavigationMetrics.of(
              context,
            ).portraitHeaderFor(view.physicalSize / view.devicePixelRatio)
          : null;
      final portraitTitleRow = nativeLargeTitleWithActions
          ? portraitHeader
          : null;
      final splitMessages = _isSplitMessages(context, strip);
      final insetNativeBar =
          nativeLargeTitleWithActions &&
          portraitTitleRow == null &&
          !(strip != null && isCompactDuoWindow(context));
      final centerExpandedTitle = _centersExpandedTitle(
        splitMessages: splitMessages,
        strip: strip,
        portraitHeader: portraitHeader,
      );
      var actionsTop =
          MediaQuery.paddingOf(context).top +
          (_barContentHeight(context, titleStyle, titleContentHeight) - 44) / 2;
      final window = View.of(context);
      if (nativeLargeTitleWithActions &&
          strip != null &&
          isCompactDuoWindow(context) &&
          window.physicalSize.height > window.physicalSize.width) {
        // duo_kit's portrait cover camera is 37pt wide, inset 29.3pt.
        // Some OS versions report only the status strip, without its camera.
        final camera = FoldGeometry.of(context).occlusions
            .where(
              (rect) =>
                  strip.rect.overlaps(rect) &&
                  rect.width > 0 &&
                  (rect.width - rect.height).abs() < 1 &&
                  rect.center.dy < 100,
            )
            .firstOrNull;
        actionsTop = (camera?.center.dy ?? 47.8) - 22;
      }
      if (splitMessages) {
        // Match the gap from the portrait controls to the large-title area.
        actionsTop =
            MediaQuery.paddingOf(context).top +
            _nativeCompactHeight(context, titleContentHeight) -
            buzzNavigationActionSize -
            Grid.twelve;
      }
      if (portraitHeader != null) actionsTop = portraitHeader.center.dy - 22;
      final nativeBar = IosNavigationBar(
        externalExpandedTitle: centerExpandedTitle,
        key: ConversationPaneScope.nativeHeaderKeyOf(context),
        centerTitleInPane:
            (portraitTitleRow != null || strip != null) && !nativeLargeTitle,
        titleInsets: portraitTitleRow != null
            ? EdgeInsets.only(
                left: portraitTitleRow.left + nativeTitleInsets.left,
                right:
                    max(
                      0,
                      MediaQuery.sizeOf(context).width - portraitTitleRow.right,
                    ) +
                    nativeTitleInsets.right,
              )
            : nativeTitleInsets == EdgeInsets.zero
            ? railInsets
            : nativeTitleInsets,
        alignCollapsedTitleToLeading:
            portraitTitleRow == null &&
            strip != null &&
            (leadingInlineTitleOnDuo ||
                (nativeLargeTitle &&
                    (!nativeLargeTitleWithActions ||
                        alignLargeTitleWithActions))),
        prefersSoftTopEdge:
            nativeLargeTitleWithActions ||
            (nativePaneSoftEdge && strip != null),
        leadingTitleRowTop: nativeLargeTitleWithActions ? actionsTop : null,
        // The compact title cancels the bar's shift so it fades in place.
        leadingTitleRowLift: _expandedNativeBarTop(centerExpandedTitle),
        // Flutter draws the leading button and the actions in the title row,
        // so keep a scaled compact title clear of both groups.
        compactTitleClearance:
            nativeLargeTitleWithActions && portraitTitleRow == null
            ? horizontalInset + 2 * buzzNavigationActionSize + Grid.xs
            : null,
        compactTitleLeadingClearance:
            nativeLargeTitleWithActions && portraitTitleRow == null
            ? horizontalInset +
                  (leading == null ? 0 : buzzNavigationActionSize + Grid.xs)
            : null,
        leadingTitleTopPadding: strip == null ? 0 : 24,
        horizontalControls:
            strip != null &&
            ((leadingAction?.keepInHeaderOnDuo ?? false) ||
                trailingActions.any((action) => action.keepInHeaderOnDuo)),
        onReadyChanged: onNativeReadyChanged,
        title: nativeTitle ?? (title is Text ? (title as Text).data ?? '' : ''),
        subtitle: nativeSubtitle,
        ephemeralLabel: nativeEphemeralLabel?.value,
        titleAvatar: nativeTitleAvatar,
        titleAvatars: nativeTitleAvatars,
        titleMaxWidth: nativeTitleMaxWidth,
        titlePresenceColor: nativeTitlePresenceColor,
        titleRefreshing: nativeTitleRefreshing,
        onTitlePressed: onNativeTitlePressed,
        titleAccessibilityLabel: nativeTitleAccessibilityLabel,
        largeTitle: nativeLargeTitle,
        alwaysFrosted: alwaysFrosted || strip != null,
        foregroundColor: iconColor,
        leading: portraitTitleRow != null && leading != null
            ? null
            : strip == null || (leadingAction?.keepInHeaderOnDuo ?? false)
            ? leadingAction
            : null,
        onBack: strip == null ? onBack : null,
        actions: strip == null
            ? trailingActions
            : trailingActions
                  .where((action) => action.keepInHeaderOnDuo)
                  .toList(),
      );
      Widget buildNative(double scrollOffset) {
        // Scrolling tracks the finger directly; only the search focus change
        // uses the coordinated layout transition.
        final layoutDuration = nativeLargeTitle && scrollOffset > 0
            ? Duration.zero
            : nativeLayoutDuration;
        final largeTitleHeight = IosNavigationMetrics.of(
          context,
        ).largeTitleHeight;
        final (
          :extra,
          :barHeight,
          barTop: nativeBarTop,
          :bottomLift,
        ) = _nativeBarGeometry(
          context,
          scrollOffset,
          portraitHeader: portraitHeader,
          centerExpandedTitle: centerExpandedTitle,
        );
        return AnimatedPositioned(
          duration: layoutDuration,
          curve: Curves.easeInOutCubic,
          top: 0,
          left: 0,
          right: 0,
          height: barHeight + bottomLift + bottomHeight,
          child: DuoToolbarPortal(
            strip: strip,
            active: toolbarActive,
            actions: stripActions,
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                // Once content scrolls under, it fades out toward the top of
                // the screen across the whole header, as on Android. The slot
                // stays fixed so the native bar above is never rebuilt.
                Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  height: barHeight + bottomLift + bottomHeight,
                  // Fade the edge in over the first stretch of scroll so it
                  // never pops on or off at the top.
                  child: seeThrough && scrollOffset > 0
                      ? IgnorePointer(
                          child: Opacity(
                            opacity: (scrollOffset / Grid.xs).clamp(0.0, 1.0),
                            child: NavigationBackdrop(
                              fade: true,
                              fadeFrom: barHeight + bottomLift,
                              suppressNativeView: true,
                              child: const SizedBox.expand(),
                            ),
                          ),
                        )
                      : const SizedBox.shrink(),
                ),
                Positioned(
                  top: nativeBarTop,
                  left: insetNativeBar ? railInsets.left : 0,
                  right: insetNativeBar ? railInsets.right : 0,
                  height: barHeight,
                  child: nativeBar,
                ),
                if (centerExpandedTitle && extra > 0)
                  Positioned(
                    left: Grid.xs + (splitMessages ? railInsets.left : 0),
                    right: Grid.xs + (splitMessages ? railInsets.right : 0),
                    top: actionsTop + buzzNavigationActionSize,
                    // Centered in the title's own space, above [bottom].
                    bottom: bottomHeight,
                    child: IgnorePointer(
                      child: Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: Opacity(
                          opacity: (extra / (largeTitleHeight * .65)).clamp(
                            0.0,
                            1.0,
                          ),
                          child: Semantics(
                            header: true,
                            child: Text(
                              nativeTitle ?? '',
                              key: const ValueKey('expanded-navigation-title'),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: CupertinoTheme.of(context)
                                  .textTheme
                                  .navLargeTitleTextStyle
                                  .copyWith(
                                    color:
                                        iconColor ?? context.colors.onSurface,
                                    leadingDistribution:
                                        TextLeadingDistribution.even,
                                  ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                if (nativeLargeTitleWithActions && leading != null)
                  PositionedDirectional(
                    top: actionsTop,
                    start: horizontalInset + railInsets.left,
                    height: 44,
                    child: leading!,
                  ),
                if (nativeLargeTitleWithActions)
                  PositionedDirectional(
                    top: actionsTop,
                    end:
                        horizontalInset +
                        (portraitHeader == null
                            ? railInsets.right
                            : max(
                                0.0,
                                MediaQuery.sizeOf(context).width -
                                    portraitHeader.right,
                              )),
                    height: 44,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: actions,
                    ),
                  ),
                if (bottom != null)
                  AnimatedPositioned(
                    duration: layoutDuration,
                    curve: Curves.easeInOutCubic,
                    top: barHeight + bottomLift,
                    left: 0,
                    right: 0,
                    height: bottomHeight,
                    child: Padding(
                      padding: railInsets,
                      child: bottom is SizedBox
                          ? bottom!
                          : ColoredBox(
                              // See-through, it still catches taps beside the
                              // chips, as Android's bar does.
                              color: seeThrough
                                  ? Colors.transparent
                                  : context.colors.surface,
                              child: bottom!,
                            ),
                    ),
                  ),
              ],
            ),
          ),
        );
      }

      return offset == null
          ? buildNative(0)
          : ValueListenableBuilder<double>(
              valueListenable: offset,
              builder: (context, value, child) => buildNative(value),
            );
    }
    // While a route covers the page, Flutter stands in for the native bar,
    // so it follows the scroll offset the native bar would.
    final offset = nativeSuppressed && useNativeNavigation
        ? IosNavigationScrollScope.maybeOf(context)
        : null;
    if (offset == null) {
      return _buildFlutter(
        context,
        nativeSuppressed: nativeSuppressed,
        horizontalInset: horizontalInset,
        railInsets: railInsets,
      );
    }
    return ValueListenableBuilder<double>(
      valueListenable: offset,
      builder: (context, scrollOffset, _) => _buildFlutter(
        context,
        nativeSuppressed: nativeSuppressed,
        horizontalInset: horizontalInset,
        railInsets: railInsets,
        scrollOffset: scrollOffset,
      ),
    );
  }

  Widget _buildFlutter(
    BuildContext context, {
    required bool nativeSuppressed,
    required double horizontalInset,
    required EdgeInsets railInsets,
    double scrollOffset = 0,
  }) {
    final portraitHeader =
        alignWithStatusRegion && defaultTargetPlatform == TargetPlatform.iOS
        ? IosNavigationMetrics.of(context).portraitHeaderFor(
            View.of(context).physicalSize / View.of(context).devicePixelRatio,
          )
        : null;
    final topPadding = portraitHeader?.top ?? MediaQuery.paddingOf(context).top;
    final scrollUnder = FrostedScrollUnderScope.maybeOf(context);
    final isScrolledUnder =
        alwaysFrosted || (scrollUnder?.isScrolledUnder ?? false);
    final paintsFrost = frosted && isScrolledUnder;
    final canPop = Navigator.canPop(context);
    final effectiveTitleStyle = _effectiveTitleStyle(context, titleStyle);
    final barContentHeight = _barContentHeight(
      context,
      titleStyle,
      titleContentHeight,
    );
    // Standing in for the native bar, [bottom] stays where the native bar
    // put it, so it doesn't jump while a route covers the page.
    final double bottomTop;
    if (nativeSuppressed && useNativeNavigation) {
      final toolbarScope = DuoToolbarScope.maybeOf(context);
      final strip = toolbarScope == null
          ? FoldGeometry.of(context).strip
          : toolbarScope.strip;
      final native = _nativeBarGeometry(
        context,
        scrollOffset,
        portraitHeader: portraitHeader,
        centerExpandedTitle: _centersExpandedTitle(
          splitMessages: _isSplitMessages(context, strip),
          strip: strip,
          portraitHeader: portraitHeader,
        ),
      );
      bottomTop = native.barHeight + native.bottomLift - topPadding;
    } else {
      bottomTop = barContentHeight;
    }
    final usesAutomaticIosGlassBackButton =
        !nativeSuppressed &&
        leading == null &&
        automaticallyImplyLeading &&
        canPop &&
        Theme.of(context).platform == TargetPlatform.iOS;
    final effectiveIconColor = iconColor ?? context.colors.primary;

    final effectiveLeading =
        leading ??
        (automaticallyImplyLeading && canPop
            ? usesAutomaticIosGlassBackButton
                  ? IosGlassNavigationButton(
                      icon: IosGlassNavigationIcon.back,
                      semanticLabel: 'Back',
                      onPressed: () => Navigator.of(context).maybePop(),
                      width: iosGlassChannelHeaderLeadingWidth,
                      buttonCenterX: iosGlassChannelHeaderButtonCenterX,
                      foregroundColor: effectiveIconColor,
                    )
                  : SizedBox(
                      width: 48,
                      height: 48,
                      child: IconButton(
                        onPressed: () => Navigator.of(context).pop(),
                        color: defaultTargetPlatform == TargetPlatform.android
                            ? context.colors.onSurface
                            : effectiveIconColor,
                        style: defaultTargetPlatform == TargetPlatform.android
                            ? androidNavigationButtonStyle(context)
                            : null,
                        icon: const Icon(BuzzIcons.chevronLeft),
                        tooltip: 'Back',
                      ),
                    )
            : null);

    final isPortraitHeading = portraitHeader != null && !useNativeNavigation;
    // Kept across builds: a collapsing title can be laid out before the row
    // that measures it, and then uses the row's last measurement.
    final room = _titleRooms[context] ??= _TitleRoom();
    final titleRow = SizedBox(
      height: barContentHeight,
      child: Padding(
        padding: EdgeInsets.only(
          left: horizontalInset,
          right:
              horizontalInset +
              (portraitHeader == null
                  ? 0
                  : max(
                      0.0,
                      MediaQuery.sizeOf(context).width - portraitHeader.right,
                    )),
        ),
        child: IconTheme.merge(
          data: IconThemeData(color: effectiveIconColor),
          child: _CenteredNavigationLayout(
            centerOffset:
                portraitHeader != null &&
                    centerTitle &&
                    (effectiveLeading == null || actions.isEmpty)
                ? (MediaQuery.sizeOf(context).width - portraitHeader.right) / 2
                : 0,
            leading: effectiveLeading,
            topAlignedActions: nativeTitleAvatars.isNotEmpty,
            title: title == null
                ? null
                : Semantics(
                    header: isPortraitHeading ? true : null,
                    headingLevel: isPortraitHeading ? 1 : null,
                    child: DefaultTextStyle.merge(
                      style: effectiveTitleStyle,
                      overflow: TextOverflow.ellipsis,
                      maxLines: 1,
                      textAlign: centerTitle
                          ? TextAlign.center
                          : TextAlign.start,
                      child: centerTitle
                          ? title!
                          : Padding(
                              padding: EdgeInsets.only(
                                left: effectiveLeading != null
                                    ? usesAutomaticIosGlassBackButton
                                          ? iosGlassChannelHeaderTitleSpacing
                                          : defaultTargetPlatform ==
                                                    TargetPlatform.android &&
                                                nativeTitleAvatars.isNotEmpty
                                          ? 16
                                          : 0
                                    : horizontalInset < Grid.gutter
                                    ? Grid.gutter - horizontalInset
                                    : 0,
                                right:
                                    actions.isEmpty &&
                                        horizontalInset < Grid.gutter
                                    ? Grid.gutter - horizontalInset
                                    : 0,
                              ),
                              child: title!,
                            ),
                    ),
                  ),
            actions: actions.isEmpty
                ? null
                : Row(mainAxisSize: MainAxisSize.min, children: actions),
            centered: centerTitle,
            // Text is sized to its content, so filling its room means it's
            // too long, and it keeps the extra room rather than being cut
            // shorter.
            titleIsText: title is Text || title is RichText,
            room: room..rowStart = horizontalInset,
          ),
        ),
      ),
    );
    final contentBody = bottomHeight > 0
        ? _TitleRoomScope(
            room: room,
            child: SizedBox(
              height: max(barContentHeight, bottomTop) + bottomHeight,
              child: Stack(
                children: [
                  Positioned(top: 0, left: 0, right: 0, child: titleRow),
                  if (bottom != null)
                    Positioned(
                      top: bottomTop,
                      left: 0,
                      right: 0,
                      height: bottomHeight,
                      child: bottom!,
                    ),
                  if (titleOverlay != null) titleOverlay!(barContentHeight),
                ],
              ),
            ),
          )
        : titleRow;

    final content = DirectionalTransitionMotion(
      transformKey: const ValueKey(
        'frosted-app-bar-content-transition-transform',
      ),
      opacityKey: const ValueKey('frosted-app-bar-content-transition-opacity'),
      child: defaultTargetPlatform == TargetPlatform.android
          ? IconButtonTheme(
              data: IconButtonThemeData(
                style: androidNavigationButtonStyle(context),
              ),
              child: contentBody,
            )
          : contentBody,
    );

    final background = Container(
      key: const ValueKey('frosted-app-bar-background'),
      padding: railInsets.copyWith(top: topPadding),
      decoration: const BoxDecoration(),
      child: content,
    );

    if (defaultTargetPlatform == TargetPlatform.android &&
        nativeTitleAvatars.isNotEmpty) {
      return Positioned(
        top: 0,
        left: 0,
        right: 0,
        child: Stack(
          children: [
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              height: topPadding + barContentHeight + bottomHeight,
              child: IgnorePointer(
                child: NavigationBackdrop(
                  active: paintsFrost,
                  child: const SizedBox.expand(),
                ),
              ),
            ),
            background,
          ],
        ),
      );
    }

    final child = NavigationBackdrop(
      active: paintsFrost,
      fade: seeThrough,
      fadeFrom: topPadding + bottomTop,
      suppressNativeView: nativeSuppressed,
      child: background,
    );

    return Positioned(top: 0, left: 0, right: 0, child: child);
  }
}

enum _NavigationSlot { leading, title, actions }

class _CenteredNavigationLayout extends StatelessWidget {
  const _CenteredNavigationLayout({
    this.leading,
    this.title,
    this.actions,
    required this.centered,
    this.centerOffset = 0,
    this.topAlignedActions = false,
    this.titleIsText = false,
    required this.room,
  });

  final Widget? leading;
  final Widget? title;
  final Widget? actions;
  final bool centered;
  final double centerOffset;
  final bool topAlignedActions;
  final bool titleIsText;
  final _TitleRoom room;

  @override
  Widget build(BuildContext context) {
    if (!centered) {
      return Row(
        children: [
          ?leading,
          if (title != null) Expanded(child: title!) else const Spacer(),
          ?actions,
        ],
      );
    }
    return CustomMultiChildLayout(
      delegate: _CenteredNavigationLayoutDelegate(
        topAlignedActions,
        centerOffset,
        room,
      ),
      children: [
        if (leading != null)
          LayoutId(id: _NavigationSlot.leading, child: leading!),
        if (title != null)
          LayoutId(
            id: _NavigationSlot.title,
            child: titleIsText ? title! : _TitleFit(room: room, child: title!),
          ),
        if (actions != null)
          LayoutId(id: _NavigationSlot.actions, child: actions!),
      ],
    );
  }
}

class _CenteredNavigationLayoutDelegate extends MultiChildLayoutDelegate {
  _CenteredNavigationLayoutDelegate(
    this.topAlignedActions,
    this.centerOffset,
    this.room,
  );
  final double centerOffset;
  final bool topAlignedActions;
  final _TitleRoom room;
  @override
  void performLayout(Size size) {
    Size leadingSize = Size.zero;
    if (hasChild(_NavigationSlot.leading)) {
      leadingSize = layoutChild(
        _NavigationSlot.leading,
        BoxConstraints.loose(size),
      );
      positionChild(
        _NavigationSlot.leading,
        Offset(
          0,
          topAlignedActions ? Grid.xxs : (size.height - leadingSize.height) / 2,
        ),
      );
    }

    Size actionsSize = Size.zero;
    if (hasChild(_NavigationSlot.actions)) {
      actionsSize = layoutChild(
        _NavigationSlot.actions,
        BoxConstraints.loose(size),
      );
      positionChild(
        _NavigationSlot.actions,
        Offset(
          size.width - actionsSize.width,
          topAlignedActions ? Grid.xxs : (size.height - actionsSize.height) / 2,
        ),
      );
    }

    // Measured even without a title, for a collapsing title drawn over the
    // bar (see [FrostedCollapsingTitle]).
    room
      ..width = size.width
      ..left = leadingSize.width == 0 ? 0.0 : leadingSize.width + Grid.xs
      ..right = actionsSize.width == 0 ? 0.0 : actionsSize.width + Grid.xs
      ..actionsWidth = actionsSize.width
      ..centerOffset = centerOffset;
    if (hasChild(_NavigationSlot.title)) {
      final titleSize = layoutChild(
        _NavigationSlot.title,
        BoxConstraints(maxWidth: room.freeWidth, maxHeight: size.height),
      );
      positionChild(
        _NavigationSlot.title,
        Offset(
          room.titleX(titleSize.width),
          (size.height - titleSize.height) / 2,
        ),
      );
    }
  }

  @override
  bool shouldRelayout(
    covariant _CenteredNavigationLayoutDelegate oldDelegate,
  ) =>
      topAlignedActions != oldDelegate.topAlignedActions ||
      centerOffset != oldDelegate.centerOffset ||
      !identical(room, oldDelegate.room);
}

/// The room a centered title has between the bar's leading control and its
/// actions, which the layout delegate measures before it lays out the title.
///
/// The title may use whatever room the leading and actions leave free. It
/// stays centered whenever it fits between equal side margins, and slides
/// toward the narrower side only when centering would clip it, so a long or
/// large-text title isn't cut short by an uneven header. A title that fills
/// the room it's given keeps the equal margins, so it stays centered as well
/// (see [_TitleFit]).
class _TitleRoom {
  /// Where the title row starts in the bar's content, past its inset.
  double rowStart = 0;

  /// The title row's width, zero until it's laid out.
  double width = 0;

  /// The leading control's width and the gap after it, if there is one.
  double left = 0;

  /// The actions' width and the gap before them, if there are any.
  double right = 0;
  double actionsWidth = 0;
  double centerOffset = 0;

  bool get measured => width > 0;

  /// The width between the leading control and the actions.
  double get freeWidth => max(0.0, width - left - right);

  /// The width between equal side margins.
  double get symmetricWidth =>
      measured ? max(0.0, width - 2 * max(left, right)) : double.infinity;

  /// Where a title [titleWidth] wide starts in the title row.
  double titleX(double titleWidth) {
    final centeredX =
        (width - titleWidth) / 2 +
        min(
          centerOffset,
          max(0.0, (width - titleWidth) / 2 - actionsWidth - Grid.xs),
        );
    return centeredX.clamp(left, max(left, width - right - titleWidth));
  }
}

final _titleRooms = Expando<_TitleRoom>('title room');

class _TitleRoomScope extends InheritedWidget {
  const _TitleRoomScope({required this.room, required super.child});

  final _TitleRoom room;

  @override
  bool updateShouldNotify(_TitleRoomScope oldWidget) =>
      !identical(room, oldWidget.room);
}

/// A bar's large title, collapsing into its centered title as [progress]
/// goes from 0 to 1, for [FrostedAppBar.titleOverlay].
///
/// Place it across the bar's full width, in the band the title moves through,
/// whose top is [top] below the bar's toolbar row top. At rest it starts at
/// the bar's gutter. Whenever it reaches up into the toolbar row, which is
/// [toolbarHeight] tall, it keeps clear of the leading control and actions
/// there, and at 1 it ends exactly where the bar places its centered title.
class FrostedCollapsingTitle extends SingleChildRenderObjectWidget {
  const FrostedCollapsingTitle({
    super.key,
    required this.progress,
    required this.top,
    required this.toolbarHeight,
    required super.child,
  });

  final double progress;
  final double top;
  final double toolbarHeight;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderCollapsingTitle(
        room: _roomOf(context),
        progress: progress,
        top: top,
        toolbarHeight: toolbarHeight,
      );

  @override
  void updateRenderObject(BuildContext context, RenderObject renderObject) {
    (renderObject as _RenderCollapsingTitle)
      ..room = _roomOf(context)
      ..progress = progress
      ..top = top
      ..toolbarHeight = toolbarHeight;
  }

  static _TitleRoom _roomOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_TitleRoomScope>()?.room ??
      _TitleRoom();
}

class _RenderCollapsingTitle extends RenderShiftedBox {
  _RenderCollapsingTitle({
    required _TitleRoom room,
    required double progress,
    required double top,
    required double toolbarHeight,
  }) : _room = room,
       _progress = progress,
       _top = top,
       _toolbarHeight = toolbarHeight,
       super(null);

  _TitleRoom _room;
  set room(_TitleRoom value) {
    if (identical(value, _room)) return;
    _room = value;
    markNeedsLayout();
  }

  double _progress;
  set progress(double value) {
    if (value == _progress) return;
    _progress = value;
    markNeedsLayout();
  }

  double _top;
  set top(double value) {
    if (value == _top) return;
    _top = value;
    markNeedsLayout();
  }

  double _toolbarHeight;
  set toolbarHeight(double value) {
    if (value == _toolbarHeight) return;
    _toolbarHeight = value;
    markNeedsLayout();
  }

  @override
  void performLayout() {
    size = constraints.biggest;
    final child = this.child;
    if (child == null) return;
    final room = _room;
    final restStart = Grid.gutter;
    final restEnd = max(restStart, size.width - Grid.gutter);
    BoxConstraints within(double start, double end) =>
        BoxConstraints(maxWidth: max(0.0, end - start), maxHeight: size.height);
    child.layout(within(restStart, restEnd), parentUsesSize: true);
    final y = (size.height - child.size.height) / 2;
    // In the toolbar row the title keeps to the room between its controls.
    final inRow =
        room.measured && _top + y < _toolbarHeight - precisionErrorTolerance;
    var start = restStart;
    var end = restEnd;
    if (inRow) {
      start = room.rowStart + room.left;
      end = room.rowStart + room.width - room.right;
      child.layout(within(start, end), parentUsesSize: true);
    }
    final width = child.size.width;
    final collapsedX = room.measured
        ? room.rowStart + room.titleX(width)
        : restStart;
    final x = (restStart + (collapsedX - restStart) * _progress)
        .clamp(start, max(start, end - width))
        .toDouble();
    (child.parentData! as BoxParentData).offset = Offset(x, y);
  }
}

/// Lays out a centered title in all the room it's offered, and again between
/// equal side margins if it fills that room.
///
/// A title sized to its content that only fits in the extra room keeps it, so
/// it can slide aside rather than be cut short. One that fills its room, such
/// as a conversation title that centers its own content, keeps the equal
/// margins so its center stays the bar's. Plain text titles skip this, since
/// text fills its room only when it's too long for it.
class _TitleFit extends SingleChildRenderObjectWidget {
  const _TitleFit({required this.room, required super.child});

  final _TitleRoom room;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderTitleFit(room);

  @override
  void updateRenderObject(BuildContext context, _RenderTitleFit renderObject) {
    renderObject.room = room;
  }
}

class _RenderTitleFit extends RenderProxyBox {
  _RenderTitleFit(this._room);

  _TitleRoom _room;
  set room(_TitleRoom value) {
    if (identical(value, _room)) return;
    _room = value;
    markNeedsLayout();
  }

  @override
  void performLayout() {
    final child = this.child;
    if (child == null) {
      size = constraints.smallest;
      return;
    }
    child.layout(constraints, parentUsesSize: true);
    final symmetric = _room.symmetricWidth;
    if (symmetric < constraints.maxWidth &&
        child.size.width >= constraints.maxWidth - precisionErrorTolerance) {
      child.layout(
        constraints.copyWith(
          minWidth: min(constraints.minWidth, symmetric),
          maxWidth: symmetric,
        ),
        parentUsesSize: true,
      );
    }
    size = constraints.constrain(child.size);
  }
}

IosNavigationAction? _nativeAction(Widget? widget) {
  if (widget is Padding) return _nativeAction(widget.child);
  if (widget is SizedBox) return _nativeAction(widget.child);
  if (widget is IosGlassNavigationAction) {
    return IosNavigationAction(
      label: widget.label,
      onPressed: widget.isBusy ? null : widget.onPressed,
    );
  }
  if (widget is IosGlassNavigationButton) {
    final symbol = switch (widget.icon) {
      IosGlassNavigationIcon.plus => 'plus',
      IosGlassNavigationIcon.send => 'arrow.up',
      IosGlassNavigationIcon.microphone => 'mic',
      IosGlassNavigationIcon.more => 'ellipsis',
      IosGlassNavigationIcon.bell => 'bell',
      IosGlassNavigationIcon.search => 'magnifyingglass',
      IosGlassNavigationIcon.filter => 'line.3.horizontal.decrease',
      IosGlassNavigationIcon.trash => 'trash',
      IosGlassNavigationIcon.reply => 'arrowshape.turn.up.left',
      IosGlassNavigationIcon.back => 'chevron.backward',
      IosGlassNavigationIcon.close => 'xmark',
      IosGlassNavigationIcon.check => 'checkmark',
      IosGlassNavigationIcon.camera => 'camera',
      IosGlassNavigationIcon.photoLibrary => 'photo.on.rectangle',
      IosGlassNavigationIcon.palette => 'paintpalette',
      IosGlassNavigationIcon.droplet => 'drop',
      IosGlassNavigationIcon.emoji => 'face.smiling',
      IosGlassNavigationIcon.person => 'person',
      IosGlassNavigationIcon.frame => 'crop',
      IosGlassNavigationIcon.rotateCamera =>
        'arrow.triangle.2.circlepath.camera',
      IosGlassNavigationIcon.shutter => 'circle',
      IosGlassNavigationIcon.colorSwatch => 'circle.fill',
      IosGlassNavigationIcon.sun => 'sun.max',
      IosGlassNavigationIcon.moon => 'moon',
      IosGlassNavigationIcon.systemAppearance => 'circle.lefthalf.filled',
    };
    return IosNavigationAction(
      label: widget.label ?? widget.semanticLabel,
      symbol: widget.label == null ? symbol : null,
      selected: widget.isSelected,
      onPressed: widget.isBusy ? null : widget.onPressed,
    );
  }
  if (widget is IconButton) {
    final icon = widget.icon is Icon ? (widget.icon as Icon).icon : null;
    final symbol = icon == BuzzIcons.x
        ? 'xmark'
        : icon == BuzzIcons.chevronLeft || icon == BuzzIcons.arrowLeft
        ? 'chevron.backward'
        : icon == BuzzIcons.users
        ? 'person.2'
        : 'ellipsis';
    return IosNavigationAction(
      label: widget.tooltip ?? 'Action',
      symbol: symbol,
      onPressed: widget.onPressed,
    );
  }
  if (widget is ButtonStyleButton && widget.child is Text) {
    return IosNavigationAction(
      label: (widget.child as Text).data ?? '',
      onPressed: widget.onPressed,
    );
  }
  return null;
}
