import 'package:duo_kit/duo_kit.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../../../shared/identity_names/identity_names_provider.dart';
import '../../../shared/relay/relay_provider.dart';
import '../../../shared/theme/buzz_icons.dart';
import '../../../shared/theme/theme.dart';
import '../../../shared/widgets/adaptive_conversation_pane.dart';
import '../../../shared/widgets/android_page_header.dart';
import '../../../shared/widgets/bottom_up_page_route.dart';
import '../../../shared/widgets/buzz_navigation_metrics.dart';
import '../../../shared/widgets/buzz_search_field.dart';
import '../../../shared/widgets/concentric_sheet_surface.dart';
import '../../../shared/widgets/duo_toolbar.dart';
import '../../../shared/widgets/frosted_app_bar.dart';
import '../../../shared/widgets/ios_glass_navigation_button.dart';
import '../../../shared/widgets/ios_navigation_bar.dart';
import '../../../shared/widgets/navigation_backdrop.dart';
import '../../../shared/widgets/profile_workspace.dart';
import '../channel.dart';
import '../channels_page/filters.dart';
import '../dm_channel_labels.dart';
import '../open_conversation.dart';

typedef SectionChatRowBuilder =
    Widget Function(Channel channel, [VoidCallback? onTap]);

/// The inventory owns membership, ordering and row state. Keep its open route
/// subscribed even when the preview shrinks enough to remove the See all row.
typedef SectionChatContent = ({
  List<Channel> channels,
  SectionChatRowBuilder buildRow,
  ConversationTarget Function(Channel) conversationFor,
  String title,
});

class SectionShowMore extends StatelessWidget {
  const SectionShowMore({
    super.key,
    this.liveContent,
    this.leadingInset,
    this.horizontalInset = Grid.gutter,
    required this.title,
    required this.channels,
    required this.conversationFor,
    required this.buildRow,
    this.rowInset = 0,
    this.onOptions,
  });

  /// Long-press the preview row to edit this section’s settings.
  final void Function(BuildContext)? onOptions;
  final SectionChatContent Function(WidgetRef)? liveContent;
  final double? leadingInset;
  final double horizontalInset;
  final double rowInset;
  final SectionChatRowBuilder buildRow;
  final String title;
  final List<Channel> channels;
  final ConversationTarget Function(Channel) conversationFor;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    label: 'See all $title',
    child: InkWell(
      onLongPress: onOptions == null ? null : () => onOptions!(context),
      onTap: () async {
        final options = context
            .getInheritedWidgetOfExactType<MessagesSectionOptions>();
        await Navigator.of(context, rootNavigator: true).push<void>(
          _SectionChatsRoute(
            presentingRoute: ModalRoute.of(context),
            builder: (routeContext) {
              Widget pageFor(SectionChatContent content) => _SectionChatsPage(
                title: content.title,
                channels: content.channels,
                buildRow: content.buildRow,
                rowInset: rowInset,
                conversationFor: content.conversationFor,
              );
              final live = liveContent;
              final page = live == null
                  ? pageFor((
                      title: title,
                      channels: channels,
                      buildRow: buildRow,
                      conversationFor: conversationFor,
                    ))
                  : Consumer(builder: (_, ref, _) => pageFor(live(ref)));
              final list = options == null
                  ? page
                  : MessagesSectionOptions(child: page);
              return AdaptiveConversationDestination(
                requireFoldForSplit: true,
                preferredListWidth: 375,
                listToolbarSlots: 1,
                child: list,
              );
            },
          ),
        );
      },
      child: Padding(
        padding: EdgeInsets.only(
          left: leadingInset ?? horizontalInset,
          right: horizontalInset,
          top: Grid.inventoryRowInset,
          bottom: Grid.inventoryRowInset,
        ),
        child: Row(
          children: [
            Icon(
              BuzzIcons.arrowRight,
              size: Grid.inventoryIconSize,
              color: context.colors.onSurfaceVariant,
            ),
            const SizedBox(width: Grid.inventoryLabelGap),
            ExcludeSemantics(
              child: Text(
                'See all',
                style: navigationChatTitleTextStyle.copyWith(
                  color: context.colors.onSurfaceVariant,
                ),
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

class _SectionChatsRoute extends MaterialPageRoute<void> {
  _SectionChatsRoute({required super.builder, required this.presentingRoute})
    : super(allowSnapshotting: false);

  final ModalRoute<dynamic>? presentingRoute;

  @override
  TickerFuture didPush() {
    final push = super.didPush();
    final presenting = presentingRoute;
    if (defaultTargetPlatform == TargetPlatform.iOS && presenting != null) {
      // Messages loses route currency before the slide covers its controls.
      // Release even when Back interrupts the push.
      push.whenCompleteOrCancel(
        BottomUpPageRoute.retainControlsForSheet(presenting),
      );
    }
    return push;
  }

  // Messages suppresses native controls while its secondary animation runs.
  // Slide only the incoming list so Messages can restore them at pop start.
  @override
  bool canTransitionFrom(TransitionRoute<dynamic> previousRoute) =>
      defaultTargetPlatform != TargetPlatform.iOS &&
      super.canTransitionFrom(previousRoute);

  @override
  bool canTransitionTo(TransitionRoute<dynamic> nextRoute) => false;
}

class _SectionChatsPage extends HookConsumerWidget {
  const _SectionChatsPage({
    required this.title,
    required this.channels,
    required this.buildRow,
    required this.rowInset,
    required this.conversationFor,
  });
  final SectionChatRowBuilder buildRow;
  final double rowInset;
  final ConversationTarget Function(Channel) conversationFor;
  final String title;
  final List<Channel> channels;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final editing = useState(false);
    final focus = useFocusNode();
    useEffect(() {
      void activate() {
        if (focus.hasFocus) editing.value = true;
      }

      focus.addListener(activate);
      return () => focus.removeListener(activate);
    }, [focus]);
    final controller = useTextEditingController();
    final query = useListenableSelector(
      controller,
      () => controller.text.trim().toLowerCase(),
    );
    final names = ref.watch(identityNameSourcesProvider);
    final viewer = ref.watch(myPubkeyProvider);
    final matches = useMemoized(
      () => query.isEmpty
          ? channels
          : channels
                .where(
                  (c) => resolveDmChannelDisplayLabel(
                    c,
                    names: names,
                    currentPubkey: viewer,
                  ).toLowerCase().contains(query),
                )
                .toList(),
      [channels, names, viewer, query],
    );
    final ios = defaultTargetPlatform == TargetPlatform.iOS;
    final android = defaultTargetPlatform == TargetPlatform.android;
    final toolbar = DuoToolbarScope.maybeOf(context);
    final strip = toolbar == null
        ? FoldGeometry.of(context).strip
        : toolbar.strip;
    // The same iOS 26 availability check gates integrated toolbar search
    // and the system scroll edge. Keep the Flutter field on older systems.
    final nativeSearch =
        ios && IosNavigationMetrics.of(context).systemScrollEdge;
    final nativeChannel = useState<MethodChannel?>(null);
    useEffect(() {
      final channel = nativeChannel.value;
      channel?.setMethodCallHandler((call) async {
        if (call.method == 'query') controller.text = call.arguments as String;
      });
      return () => channel?.setMethodCallHandler(null);
    }, [nativeChannel.value]);
    final duo = ios && strip != null;
    final duoScroll = useScrollController();
    void cancel() {
      if (duo && duoScroll.hasClients) duoScroll.jumpTo(0);
      focus.unfocus();
      controller.clear();
      editing.value = false;
    }

    final duration = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : const Duration(milliseconds: 240);
    final transition = useAnimationController(duration: duration);
    useEffect(() {
      if (android) return null;
      transition.animateTo(
        editing.value ? 1 : 0,
        duration: duration,
        curve: Curves.easeInOutCubic,
      );
      return null;
    }, [editing.value, duration, android]);
    final progress = useAnimation(transition);
    final windowSize = ProfileWorkspace.windowSizeOf(context);
    final fieldHeight = buzzSearchPageFieldHeight(
      context,
      minimum: ios ? buzzNavigationActionSize : Grid.xl,
    );
    final bottom = MediaQuery.paddingOf(
      context,
    ).bottom.clamp(Grid.xs, double.infinity);
    final keyboard = ios && nativeSearch
        ? MediaQuery.viewInsetsOf(context).bottom
        : 0.0;
    final clearance = bottom + fieldHeight + Grid.gutter;
    final row = ios
        ? IosNavigationMetrics.of(context).portraitHeaderFor(windowSize)
        : null;
    final portrait = row != null;
    final fullHeight = frostedAppBarHeight(
      context,
      alignWithStatusRegion: portrait,
    );
    final detailOpen =
        ConversationPaneScope.maybeOf(context)?.selectedId != null;
    final backButton = IosGlassNavigationButton(
      icon: IosGlassNavigationIcon.back,
      semanticLabel: 'Back',
      height: fieldHeight,
      onPressed: () => Navigator.of(context, rootNavigator: true).pop(),
    );
    final offset = useValueNotifier(0.0);
    final field = BuzzSearchField.page(
      context,
      height: fieldHeight,
      glassBackground: ios,
      controller: controller,
      focusNode: focus,
      onChanged: (_) {},
      onSubmitted: (_) {},
    );
    final search = Padding(
      padding: EdgeInsets.symmetric(
        horizontal: Grid.gutter,
        vertical: ios ? 0 : Grid.xxs,
      ),
      child: Row(
        children: [
          Expanded(
            key: const ValueKey('section-search'),
            child: SizedBox(
              height: fieldHeight,
              child: ios
                  ? ConcentricSheetSurface(
                      enabled: true,
                      usesGlass: true,
                      capsule: true,
                      providesSheetSurface: false,
                      minimumRadius: fieldHeight / 2,
                      contentClipRadius: fieldHeight / 2,
                      padding: EdgeInsets.zero,
                      child: field,
                    )
                  : field,
            ),
          ),
          if (android)
            androidSearchAction(
              context,
              visible: editing.value,
              tooltip: 'Cancel search',
              onPressed: cancel,
            )
          else if (progress > 0)
            ClipRect(
              child: Align(
                widthFactor: progress,
                child: Opacity(
                  opacity: progress,
                  child: IgnorePointer(
                    ignoring: !editing.value,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const SizedBox(width: Grid.xxs),
                        if (ios)
                          IosGlassNavigationButton(
                            icon: IosGlassNavigationIcon.close,
                            semanticLabel: 'Cancel search',
                            width: fieldHeight,
                            height: fieldHeight,
                            controlSize: fieldHeight,
                            onPressed: cancel,
                          )
                        else
                          IconButton(
                            tooltip: 'Cancel search',
                            icon: const Icon(Icons.close),
                            onPressed: cancel,
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
    final rows = matches.isEmpty
        ? const SliverFillRemaining(
            hasScrollBody: false,
            child: Center(child: Text('No results')),
          )
        : SliverPadding(
            padding: EdgeInsets.only(
              left: rowInset,
              right: rowInset,
              bottom: ios ? clearance + keyboard : 0,
            ),
            sliver: SliverList.builder(
              itemCount: matches.length,
              itemBuilder: (context, i) {
                final channel = matches[i];
                return buildRow(
                  channel,
                  () => openConversation(context, conversationFor(channel)),
                );
              },
            ),
          );
    final list = CustomScrollView(
      controller: duo ? duoScroll : null,
      key: duo
          ? null
          : PageStorageKey(editing.value ? 'section-search' : 'section-browse'),
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      slivers: [
        if (ios) SliverToBoxAdapter(child: SizedBox(height: fullHeight)),
        rows,
      ],
    );
    return PopScope<void>(
      canPop: ios || detailOpen || !editing.value,
      onPopInvokedWithResult: (popped, _) {
        if (!ios && !popped && !detailOpen) cancel();
      },
      child: DuoToolbarPortal(
        strip: ios ? strip : null,
        active:
            (toolbar?.active ?? true) &&
            (ModalRoute.isCurrentOf(context) ?? true),
        actions: [
          IosNavigationAction(
            label: 'Back',
            symbol: 'chevron.backward',
            onPressed: () => Navigator.of(context, rootNavigator: true).pop(),
          ),
        ],
        child: IosNavigationScrollScope(
          offset: offset,
          child: NotificationListener<ScrollNotification>(
            onNotification: (event) {
              if (event.depth == 0 && event.metrics.axis == Axis.vertical) {
                offset.value = event.metrics.pixels;
              }
              return false;
            },
            child: Scaffold(
              resizeToAvoidBottomInset: !(ios && nativeSearch),
              body: Stack(
                children: [
                  Padding(
                    padding: toolbar?.contentInsets ?? EdgeInsets.zero,
                    child: SafeArea(
                      top: !ios,
                      bottom: !ios,
                      child: Column(
                        children: [
                          if (!ios)
                            AnimatedSize(
                              alignment: Alignment.topCenter,
                              duration: MediaQuery.disableAnimationsOf(context)
                                  ? Duration.zero
                                  : const Duration(milliseconds: 200),
                              curve: Curves.easeOutCubic,
                              child: editing.value
                                  ? const SizedBox.shrink()
                                  : SizedBox(
                                      height: kToolbarHeight,
                                      child: android
                                          ? androidPageHeader(
                                              context,
                                              title: title,
                                              leading: IconButton(
                                                tooltip:
                                                    MaterialLocalizations.of(
                                                      context,
                                                    ).backButtonTooltip,
                                                style:
                                                    androidNavigationButtonStyle(
                                                      context,
                                                    ),
                                                icon: const BackButtonIcon(),
                                                onPressed: () =>
                                                    Navigator.maybePop(context),
                                              ),
                                            )
                                          : AppBar(
                                              primary: false,
                                              title: Text(title),
                                              leading: Center(
                                                child: IconButton(
                                                  tooltip:
                                                      MaterialLocalizations.of(
                                                        context,
                                                      ).backButtonTooltip,
                                                  style:
                                                      androidNavigationButtonStyle(
                                                        context,
                                                      ),
                                                  icon: const BackButtonIcon(),
                                                  onPressed: () =>
                                                      Navigator.maybePop(
                                                        context,
                                                      ),
                                                ),
                                              ),
                                            ),
                                    ),
                            ),
                          if (!ios) search,
                          Expanded(child: list),
                        ],
                      ),
                    ),
                  ),
                  if (ios) ...[
                    Positioned(
                      left: 0,
                      right: 0,
                      bottom: keyboard,
                      height: clearance,
                      child: IgnorePointer(
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              begin: Alignment.topCenter,
                              end: Alignment.bottomCenter,
                              colors: [
                                context.colors.surface.withValues(alpha: 0),
                                context.colors.surface.withValues(alpha: 0.85),
                                context.colors.surface,
                              ],
                              stops: const [0, 0.45, 1],
                            ),
                          ),
                        ),
                      ),
                    ),
                    if (nativeSearch)
                      Positioned.fill(
                        child: Padding(
                          padding: toolbar?.contentInsets ?? EdgeInsets.zero,
                          child: _ToolbarRegion(
                            height: clearance,
                            keyboard: keyboard,
                            child: UiKitView(
                              viewType: IosNavigationBar.viewType,
                              creationParamsCodec: const StandardMessageCodec(),
                              creationParams: {
                                'sectionSearch': controller.text,
                              },
                              onPlatformViewCreated: (id) {
                                if (!context.mounted) return;
                                nativeChannel.value = MethodChannel(
                                  'buzz/section_search/$id',
                                );
                              },
                            ),
                          ),
                        ),
                      )
                    else
                      Positioned(
                        left: toolbar?.contentInsets.left ?? 0,
                        right: toolbar?.contentInsets.right ?? 0,
                        bottom: bottom,
                        child: search,
                      ),
                  ],
                  if (ios) ...[
                    if (duo)
                      NavigationBackdrop(
                        fade: true,
                        suppressNativeView: true,
                        fadeFrom: fullHeight - Grid.xs,
                        child: SizedBox(
                          height: fullHeight,
                          width: double.infinity,
                        ),
                      ),
                    FrostedAppBar(
                      nativeTitle: title,
                      nativeLargeTitleWithActions: portrait,
                      nativeTitleInsets: portrait
                          ? const EdgeInsets.symmetric(
                              horizontal:
                                  iosGlassNavigationButtonWidth + Grid.xxs,
                            )
                          : EdgeInsets.zero,
                      alignWithStatusRegion: portrait,
                      leading: portrait ? backButton : null,
                      leadingInlineTitleOnDuo: true,
                      horizontalInset: duo
                          ? MessagesSectionOptions.leadingInset(context) +
                                rowInset
                          : null,
                      nativePaneSoftEdge: true,
                      seeThrough: duo,
                      automaticallyImplyLeading: false,
                      alwaysFrosted: true,
                      nativeActions: const [],
                      nativeLeading: portrait || strip != null
                          ? null
                          : IosNavigationAction(
                              label: 'Back',
                              symbol: 'chevron.backward',
                              onPressed: () => Navigator.pop(context),
                            ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// Keep the native controller pane-sized for UIKit layout, but let Flutter
// handle rows above its toolbar.
class _ToolbarRegion extends SingleChildRenderObjectWidget {
  const _ToolbarRegion({
    required this.height,
    required this.keyboard,
    required super.child,
  });
  final double height;
  final double keyboard;

  @override
  _ToolbarBox createRenderObject(BuildContext context) =>
      _ToolbarBox(height, keyboard);

  @override
  void updateRenderObject(BuildContext context, _ToolbarBox renderObject) {
    renderObject
      ..height = height
      ..keyboard = keyboard;
  }
}

class _ToolbarBox extends RenderProxyBox {
  _ToolbarBox(this.height, this.keyboard);
  double height;
  double keyboard;

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) =>
      position.dy >= size.height - keyboard - height &&
      super.hitTest(result, position: position);
}
