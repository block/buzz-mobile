part of '../thread_detail_page.dart';

FrostedAppBar _threadAppBar(
  BuildContext context,
  WidgetRef ref,
  Channel? channel,
  String? currentPubkey,
) {
  final channelDisplayName = channel == null
      ? ''
      : channel.isDm
      ? ref.watch(
          identityNameSourcesProvider.select(
            (names) => resolveDmChannelDisplayLabel(
              channel,
              currentPubkey: currentPubkey,
              names: names,
            ),
          ),
        )
      : channel.name;
  final usesNativeIosGlassBackButton =
      Navigator.canPop(context) &&
      Theme.of(context).platform == TargetPlatform.iOS;

  // The title is the way into the conversation; native iOS and Flutter chrome
  // share this one action.
  final openConversationFromTitle = channel == null
      ? null
      : () => unawaited(
          openConversation(
            context,
            ConversationTarget(channel: channel),
            usePane: false,
          ),
        );

  return FrostedAppBar(
    horizontalInset: Theme.of(context).platform == TargetPlatform.android
        ? Grid.gutter
        : Grid.xxs,
    bottomHeight: conversationNavigationBottomPadding(context),
    nativePaneSoftEdge: true,
    alignWithStatusRegion: true,
    alwaysFrosted: true,
    nativeViewSuppressed: messageActionBackdropActive,
    nativeTitle: 'Thread',
    nativeSubtitle: channelDisplayName,
    onNativeTitlePressed: openConversationFromTitle,
    leading: usesNativeIosGlassBackButton
        ? IosGlassNavigationButton(
            key: const ValueKey('thread-ios-glass-back'),
            icon: IosGlassNavigationIcon.back,
            semanticLabel: 'Back',
            onPressed: () => Navigator.of(context).maybePop(),
            width: iosGlassChannelHeaderLeadingWidth,
            buttonCenterX: iosGlassChannelHeaderButtonCenterX,
            nativeViewSuppressed: messageActionBackdropActive,
          )
        : null,
    iconColor: context.colors.primary,
    // "Thread" over the conversation it belongs to, centered and apart from
    // Back. Back returns to wherever the thread was opened from; the title
    // is the way into the conversation itself.
    centerTitle: true,
    title: ConstrainedBox(
      constraints: BoxConstraints(
        maxWidth: conversationTitleMaxWidth(MediaQuery.sizeOf(context).width),
      ),
      child: HeaderTitleButton(
        key: const ValueKey('thread-app-bar-title-button'),
        title: 'Thread',
        titleKey: const ValueKey('thread-app-bar-title'),
        subtitle: channelDisplayName,
        subtitleKey: const ValueKey('thread-app-bar-channel'),
        hint: channel?.isDm ?? false ? 'Open conversation' : 'Open channel',
        onTap: openConversationFromTitle,
      ),
    ),
  );
}

double _threadHeaderHeight(BuildContext context) => frostedAppBarHeight(
  context,
  bottomHeight: conversationNavigationBottomPadding(context),
  alignWithStatusRegion: true,
);
