import 'package:buzz/shared/theme/expressive.dart';
import 'package:buzz/shared/widgets/expressive_list.dart';
import 'package:buzz/shared/widgets/profile_workspace.dart';

import '../../shared/verified_profiles/verified_profile_directory.dart';
import '../../shared/widgets/top_edge_fade.dart';

import 'dart:async';
import 'dart:io' show Platform;

import 'package:buzz/shared/widgets/feedback_snackbar.dart';
import 'package:buzz/shared/widgets/adaptive_conversation_pane.dart';

import '../../shared/widgets/duo_toolbar.dart';
import '../../shared/widgets/navigation_backdrop.dart';
import '../../shared/widgets/ios_navigation_bar.dart';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:buzz/shared/theme/buzz_icons.dart';

import '../../shared/identity_archives/identity_archives.dart';
import '../../shared/identity_names/identity_names_provider.dart';
import '../../shared/mentions/agent_identity_provider.dart';
import '../../shared/mentions/mention_tags.dart';
import '../../shared/theme/theme.dart';
import '../../shared/widgets/activity_avatar.dart';
import '../../shared/widgets/avatar_image.dart';
import '../../shared/widgets/reduce_motion.dart';
import '../../shared/widgets/buzz_loading_indicator.dart';
import '../../shared/widgets/buzz_search_field.dart';
import '../../shared/widgets/filter_chip_bar.dart';
import '../../shared/widgets/top_level_page_header.dart';
import '../../shared/widgets/concentric_sheet_surface.dart';
import '../../shared/widgets/ios_glass_navigation_button.dart';
import '../../shared/utils/inbox_timestamp.dart';
import '../../shared/widgets/activity_badge.dart';
import '../../shared/widgets/activity_row_header.dart';
import '../../shared/hosted/organization_environment.dart';
import '../../shared/hosted/hosted_environment.dart';
import '../../shared/relay/relay.dart' show relaySessionProvider, SessionStatus;
import '../../shared/relay/relay_provider.dart' show relayConfigProvider;
import '../../shared/utils/string_utils.dart' show unknownIdentityLabel;
import '../channels/channel.dart';
import '../channels/channel_detail_page.dart';
import '../channels/open_conversation.dart';
import '../channels/channel_identity_names_provider.dart';
import '../channels/channel_link_navigation.dart';
import '../channels/channel_management_provider.dart';
import '../channels/channels_provider.dart';
import '../channels/message_content.dart';
import '../channels/message_content/preview_text.dart'
    show messagePreviewIdentityKeys;
import '../channels/date_formatters.dart';
import '../forum/forum_thread_page.dart';
import '../profile/profile_provider.dart';
import '../../shared/profile/user_cache_provider.dart';
import '../../shared/profile/user_profile.dart';
import '../../shared/profile/verified_profile_owner.dart';
import '../../shared/relay/thread_reference.dart';
import 'recent_searches_provider.dart';
import 'search_provider.dart';

import '../../shared/agents/owned_agent_directory.dart';
import 'name_match.dart';
import '../../shared/me/me_sync.dart';

part 'search_page/channel_section.dart';
part 'search_page/ranked_sections.dart';
part 'search_page/directory.dart';
part 'search_page/agent_owner_badge.dart';
part 'search_page/centred_above_keyboard.dart';
part 'search_page/message_tile.dart';
part 'search_page/native_field.dart';
part 'search_page/scroll_edge.dart';

enum _SearchFilter { all, messages, channels, people, agents, chats }

class SearchPage extends HookConsumerWidget {
  const SearchPage({this.tabReselection, this.embedded = false, super.key});

  final bool embedded;

  /// Notifies this page when its already-selected tab is tapped again.
  final ValueListenable<int>? tabReselection;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final source = ref.watch(searchProvider);
    final searchState = source.copyWith(
      userResults: ref.watch(_searchDirectory),
    );
    final currentPubkey = ref
        .watch(profileProvider)
        .whenData((value) => value?.pubkey)
        .value;
    final activeFilter = useState(_SearchFilter.all);
    final textController = useTextEditingController(text: searchState.query);
    final focusNode = useFocusNode();
    final nativeIos = defaultTargetPlatform == TargetPlatform.iOS;
    final glassField = nativeIos && !embedded;
    final searchSurfaceColor =
        lightHeaderFill(context) ?? navigationSearchSurface(context);
    final searchPrimaryColor = navigationPrimaryForeground(context);
    final toolbar = DuoToolbarScope.maybeOf(context);
    final hasStrip = toolbar?.strip != null;
    final phoneTab = nativeIos && embedded;
    final useNativeField = phoneTab && Platform.isIOS;
    final nativeField = useMemoized(_NativeFieldController.new);
    final upwardTravel = useRef(0.0);
    final sections = _sections(ref, searchState);
    final pending =
        searchState.query.isNotEmpty &&
        (searchState.isLoading || _waitingForAgents(ref));
    // Render each pill with its section. Append later matches so they
    // never move an existing control under a finger.
    final matches = {
      _SearchFilter.all,
      if (searchState.messageResults.isNotEmpty) _SearchFilter.messages,
      if (sections.channels.isNotEmpty) _SearchFilter.channels,
      if (sections.people.isNotEmpty) _SearchFilter.people,
      if (sections.agents.isNotEmpty) _SearchFilter.agents,
      if (sections.chats.isNotEmpty) _SearchFilter.chats,
      if (pending) activeFilter.value,
    };
    final available = useMemoized(() => <_SearchFilter>{}, [searchState.query])
      ..retainAll(matches)
      ..addAll(matches);
    final showFilters = available.length > 1;
    final selected = available.contains(activeFilter.value)
        ? activeFilter.value
        : _SearchFilter.all;
    // A pending source can still restore the selected category.
    if (!pending && selected != activeFilter.value) {
      final missing = activeFilter.value;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (context.mounted &&
            activeFilter.value == missing &&
            identical(ref.read(searchProvider), source)) {
          activeFilter.value = _SearchFilter.all;
        }
      });
    }
    final stripInsets = phoneTab && showFilters
        ? toolbar?.contentInsets ?? EdgeInsets.zero
        : EdgeInsets.zero;
    final androidPhoneTab =
        embedded &&
        defaultTargetPlatform == TargetPlatform.android &&
        !hasStrip &&
        MediaQuery.sizeOf(context).shortestSide < 600;
    const controlSize = 44.0;
    final fieldHeight = buzzSearchPageFieldHeight(
      context,
      minimum: phoneTab ? controlSize : Grid.xl,
    );
    final portraitInsets = phoneTab && !hasStrip
        ? duoPortraitSearchInsets(context, fieldHeight)
        : null;
    // UISearchBar in minimal style insets its visible field by eight
    // points on each side. Keep the Duo camera and rail offsets intact.
    final barInset = useNativeField ? Grid.xxs : 0.0;
    final filtersHeight = (phoneTab && hasStrip) || androidPhoneTab
        ? topLevelFilterRowHeight(context)
        : FilterChipBar.slidingFilterHeight(context) + Grid.half * 2;

    void activateSearch() {
      if (useNativeField) {
        nativeField.focus();
      } else {
        focusNode.requestFocus();
      }
    }

    void submit(String value) {
      final query = value.trim();
      if (query.isNotEmpty) {
        ref.read(searchProvider.notifier).submitPending(query);
        ref.read(recentSearchesProvider.notifier).record(query);
      }
    }

    // Opening search as its own route means the user wants to type, so raise
    // the keyboard right away instead of waiting for a tap on the field.
    useEffect(() {
      if (embedded) return null;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (context.mounted) focusNode.requestFocus();
      });
      return null;
    }, const []);

    useEffect(() {
      final reselection = tabReselection;
      if (reselection == null) return null;
      void reactivateSearch() {
        if (useNativeField) return nativeField.focus();
        focusNode.requestFocus();
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (context.mounted) focusNode.requestFocus();
        });
        WidgetsBinding.instance.ensureVisualUpdate();
      }

      reselection.addListener(reactivateSearch);
      return () => reselection.removeListener(reactivateSearch);
    }, [tabReselection, focusNode]);

    void closeSearch() {
      focusNode.unfocus();
      Navigator.of(context).pop();
    }

    void runRecentSearch(String query) {
      textController.value = TextEditingValue(
        text: query,
        selection: TextSelection.collapsed(offset: query.length),
      );
      if (useNativeField) {
        nativeField.focus(query);
      } else {
        activateSearch();
      }
      ref.read(recentSearchesProvider.notifier).record(query);
      ref.read(searchProvider.notifier).search(query);
    }

    final compactDuo = hasStrip && isCompactDuoWindow(context);
    final expandedIos =
        nativeIos &&
        usesConversationPanes(
          context,
          strip: toolbar?.strip,
          windowSize: ProfileWorkspace.windowSizeOf(context),
        );
    return DuoToolbarPortal(
      strip: toolbar?.strip,
      active:
          !embedded &&
          (toolbar?.active ?? true) &&
          (ModalRoute.isCurrentOf(context) ?? true),
      actions: [
        IosNavigationAction(
          label: 'Close search',
          symbol: 'xmark',
          onPressed: closeSearch,
        ),
      ],
      child: Scaffold(
        backgroundColor: context.colors.surface,
        resizeToAvoidBottomInset: false,
        body: SafeArea(
          left: !hasStrip,
          right: !hasStrip,
          top: !hasStrip && portraitInsets == null,
          bottom: false,
          child: _SearchLayout(
            softEdge: phoneTab && !MediaQuery.highContrastOf(context),
            showFilters: showFilters,
            embedded: embedded,
            hasStrip: hasStrip,
            phoneTab: phoneTab,
            contentInsets: toolbar?.contentInsets ?? EdgeInsets.zero,
            topInset: hasStrip ? MediaQuery.paddingOf(context).top : 0,
            fieldPadding:
                portraitInsets?.copyWith(
                  left: portraitInsets.left - barInset,
                  right: portraitInsets.right - barInset,
                ) ??
                EdgeInsets.fromLTRB(
                  Grid.gutter - barInset,
                  phoneTab && hasStrip
                      ? duoSearchFieldTop(context, fieldHeight)
                      : phoneTab
                      ? (kToolbarHeight - controlSize) / 2
                      : expandedIos
                      ? Grid.twelve
                      : compactDuo
                      ? Grid.xs
                      : Grid.half,
                  Grid.gutter - barInset,
                  androidPhoneTab
                      ? phoneFilterTopGap +
                            Grid.half -
                            (expressiveAndroid ? Grid.xxs : 0)
                      : phoneTab && hasStrip
                      ? phoneFilterTopGap
                      : phoneTab
                      ? Grid.xs
                      : Grid.xxs,
                ),
            fieldHeight: fieldHeight,
            field: Row(
              children: [
                if (!embedded && !hasStrip) ...[
                  if (nativeIos)
                    IosGlassNavigationButton(
                      key: const Key('search-close'),
                      icon: IosGlassNavigationIcon.close,
                      semanticLabel: 'Close search',
                      onPressed: closeSearch,
                      controlSize: 48,
                      foregroundColor: searchPrimaryColor,
                    )
                  else
                    SizedBox.square(
                      key: const Key('search-close'),
                      dimension: 48,
                      child: IconButton(
                        tooltip: 'Close search',
                        onPressed: closeSearch,
                        style: IconButton.styleFrom(
                          side: context.navigationControlStroke,
                          backgroundColor: searchSurfaceColor,
                          foregroundColor: searchPrimaryColor,
                        ),
                        icon: const Icon(
                          BuzzIcons.x,
                          size: buzzSearchControlIconSize,
                        ),
                      ),
                    ),
                  const SizedBox(width: Grid.xxs),
                ],
                Expanded(
                  child: SizedBox(
                    key: const Key('search-field-container'),
                    height: fieldHeight,
                    child: useNativeField
                        ? _NativeField(
                            controller: nativeField,
                            initialText: textController.text,
                            onChanged: (value) {
                              textController.text = value;
                              ref.read(searchProvider.notifier).search(value);
                            },
                            onSubmitted: submit,
                          )
                        : ConcentricSheetSurface(
                            enabled: glassField,
                            usesGlass: true,
                            providesSheetSurface: false,
                            padding: EdgeInsets.zero,
                            color: searchSurfaceColor,
                            minimumRadius: fieldHeight / 2,
                            contentClipRadius: fieldHeight / 2,
                            child: BuzzSearchField.page(
                              context,
                              embedded: embedded,
                              height: fieldHeight,
                              controller: textController,
                              focusNode: focusNode,
                              onChanged: (value) => ref
                                  .read(searchProvider.notifier)
                                  .search(value),
                              onSubmitted: submit,
                            ),
                          ),
                  ),
                ),
                if (embedded && defaultTargetPlatform == TargetPlatform.android)
                  ListenableBuilder(
                    listenable: Listenable.merge([focusNode, textController]),
                    builder: (context, _) {
                      final hasQuery = textController.text.isNotEmpty;
                      final visible = hasQuery || focusNode.hasFocus;
                      return androidSearchAction(
                        context,
                        visible: visible,
                        tooltip: hasQuery ? 'Clear search' : 'Dismiss keyboard',
                        onPressed: () {
                          if (!hasQuery) {
                            focusNode.unfocus();
                            return;
                          }
                          textController.clear();
                          ref.read(searchProvider.notifier).clear();
                          activateSearch();
                        },
                      );
                    },
                  ),
              ],
            ),
            filters: SizedBox(
              key: const ValueKey('search-header-filters'),
              width: double.infinity,
              height: !phoneTab && !showFilters ? 0 : filtersHeight,
              child: !phoneTab && !showFilters
                  ? null
                  : _FilterEdges(
                      child: FilterChipBar<_SearchFilter>(
                        sliding: true,
                        slidingInsets: stripInsets,
                        barVerticalPadding: Grid.half,
                        selected: selected,
                        onSelected: (filter) {
                          if (activeFilter.value == filter) return;
                          unawaited(HapticFeedback.selectionClick());
                          activeFilter.value = filter;
                        },
                        items: [
                          for (final filter in available)
                            FilterChipItem(id: filter, label: filter.label),
                        ],
                      ),
                    ),
            ),

            body: NotificationListener<ScrollNotification>(
              onNotification: (event) {
                if (event.depth != 0 || event.metrics.axis != Axis.vertical) {
                  return false;
                }
                if (event is ScrollStartNotification) {
                  upwardTravel.value = 0;
                  if (!phoneTab &&
                      event.dragDetails != null &&
                      focusNode.hasFocus) {
                    focusNode.unfocus();
                  }
                  return false;
                }
                // A finger moving up reveals later results. Ignore momentum,
                // keyboard inset changes and pulls back toward the top.
                if (!phoneTab || upwardTravel.value >= Grid.twelve) {
                  return false;
                }
                final drag = switch (event) {
                  ScrollUpdateNotification() => event.dragDetails,
                  OverscrollNotification() => event.dragDetails,
                  _ => null,
                };
                if (drag == null) return false;
                final dy = drag.delta.dy;
                upwardTravel.value = dy < 0 ? upwardTravel.value - dy : 0;
                if (upwardTravel.value >= Grid.twelve) {
                  if (useNativeField) {
                    nativeField.dismiss();
                  } else if (focusNode.hasFocus) {
                    focusNode.unfocus();
                  }
                }
                return false;
              },
              child: _SearchBody(
                phoneTab: phoneTab,
                stripInsets: stripInsets,
                state: pending && !searchState.isLoading
                    ? searchState.copyWith(isLoading: true)
                    : searchState,
                filter: selected,
                sections: sections,
                currentPubkey: currentPubkey,
                onRecentSearchSelected: runRecentSearch,
                onResultOpened: nativeField.dismiss,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _SearchBody extends HookConsumerWidget {
  final SearchState state;
  final _SearchFilter filter;
  final _Sections sections;
  final String? currentPubkey;
  final ValueChanged<String> onRecentSearchSelected;

  final VoidCallback onResultOpened;
  final bool phoneTab;
  final EdgeInsets stripInsets;
  const _SearchBody({
    required this.stripInsets,
    required this.phoneTab,
    required this.onResultOpened,
    required this.state,
    required this.filter,
    required this.sections,
    required this.currentPubkey,
    required this.onRecentSearchSelected,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final frozen = useMemoized(() => <_SearchFilter>[], [state.query, filter]);
    if (state.query.isEmpty) {
      final recentSearches = ref.watch(recentSearchesProvider);
      if (recentSearches.isNotEmpty) {
        return _RecentSearches(
          phoneTab: phoneTab,
          searches: recentSearches,
          onSelected: onRecentSearchSelected,
          onClear: ref.read(recentSearchesProvider.notifier).clear,
        );
      }

      return _CentredAboveKeyboard(
        child: Padding(
          key: const Key('search-empty-state'),
          padding: const EdgeInsets.symmetric(
            horizontal: Grid.gutter,
            vertical: Grid.xs,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: Grid.xxl,
                height: Grid.xxl,
                decoration: BoxDecoration(
                  color: context.controlSurface,
                  shape: BoxShape.circle,
                ),
                child: const Icon(BuzzIcons.search, size: 40),
              ),
              const SizedBox(height: Grid.gutter),
              Text(
                'Search messages, channels, and people',
                textAlign: TextAlign.center,
                style: context.textTheme.bodyMedium?.copyWith(
                  color: context.colors.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      );
    }

    final (:channels, :chats, :people, :agents) = sections;
    final showChats =
        filter == _SearchFilter.all || filter == _SearchFilter.chats;
    final showChannels =
        filter == _SearchFilter.all || filter == _SearchFilter.channels;
    final showPeople =
        filter == _SearchFilter.all || filter == _SearchFilter.people;
    final showMessages =
        filter == _SearchFilter.all || filter == _SearchFilter.messages;
    final showAgents =
        filter == _SearchFilter.all || filter == _SearchFilter.agents;
    // Only the active tab's results count, so a tab with none of its own
    // says so rather than showing a blank list.
    final hasAnyResults =
        (showChannels && channels.isNotEmpty) ||
        (showChats && chats.isNotEmpty) ||
        (showPeople && people.isNotEmpty) ||
        (showAgents && agents.isNotEmpty) ||
        (showMessages && state.messageResults.isNotEmpty);
    void recordResultSelection() {
      onResultOpened();
      ref.read(recentSearchesProvider.notifier).record(state.query);
    }

    // A failed directory means unjoined open channels may be missing, so the
    // page must not claim there are no results.
    final peopleFailed = showPeople && state.peopleSearchFailed;
    final peopleNotice = _SearchFailed(
      key: const Key('search-people-failed'),
      message: "People search couldn't finish.",
      retryLabel: 'Retry people',
      onRetry: ref.read(searchProvider.notifier).retryPeople,
    );
    final channelsFailed = showChannels && state.channelSearchFailed;
    final channelsNotice = _SearchFailed(
      key: const Key('search-channels-failed'),
      message: "Open channel search couldn't finish.",
      retryLabel: 'Retry channels',
      onRetry: ref.read(searchProvider.notifier).retryChannels,
    );
    final messagesFailed =
        showMessages && state.messageSearchFailure != MessageSearchFailure.none;
    final messagesNotice = _SearchFailed(
      key: const Key('search-messages-failed'),
      message:
          state.messageSearchFailure == MessageSearchFailure.retryUnavailable
          ? 'Try again in a moment or after reconnecting.'
          : "Message search couldn't finish.",
      retryLabel: 'Retry messages',
      onRetry: ref.read(searchProvider.notifier).retryMessages,
    );

    if (!state.isLoading &&
        !hasAnyResults &&
        (channelsFailed || messagesFailed || peopleFailed)) {
      return _CentredAboveKeyboard(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (peopleFailed) peopleNotice,
            if (channelsFailed) channelsNotice,
            if (messagesFailed) messagesNotice,
          ],
        ),
      );
    }

    if (!state.isLoading && !hasAnyResults) {
      // The query is quoted in full, so the message wraps inside the page
      // gutters, and scrolls when a paste or a large text size makes it
      // taller than the space above the keyboard.
      return _CentredAboveKeyboard(
        key: const Key('search-no-results-state'),
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: Grid.gutter,
            vertical: Grid.xs,
          ),
          child: Text(
            "No results for '${state.query}'",
            textAlign: TextAlign.center,
            style: context.textTheme.bodyMedium?.copyWith(
              color: context.colors.onSurfaceVariant,
            ),
          ),
        ),
      );
    }

    final ranked = _rankedSections(
      ref,
      state,
      filter,
      channels,
      chats,
      people,
      agents,
      currentPubkey,
      recordResultSelection,
      frozen,
    );
    return NotificationListener<ScrollStartNotification>(
      onNotification: (event) {
        if (event.depth == 0 &&
            event.dragDetails != null &&
            event.metrics.axis == Axis.vertical) {
          for (final kind in ranked.keys) {
            if (!frozen.contains(kind)) frozen.add(kind);
          }
        }
        return false;
      },
      child: CustomScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        key: const Key('search-results-list'),
        slivers: [
          const SliverToBoxAdapter(child: _HeaderSpace()),
          SliverPadding(
            padding: EdgeInsets.only(
              left: stripInsets.left,
              right: stripInsets.right,
              bottom:
                  Grid.xl +
                  MediaQuery.paddingOf(context).bottom +
                  MediaQuery.viewInsetsOf(context).bottom,
            ),
            sliver: SliverMainAxisGroup(
              slivers: [
                ...ranked.values,
                if (peopleFailed) SliverToBoxAdapter(child: peopleNotice),
                if (channelsFailed) SliverToBoxAdapter(child: channelsNotice),
                if (messagesFailed) SliverToBoxAdapter(child: messagesNotice),
                if (state.isLoading)
                  const SliverToBoxAdapter(
                    child: Padding(
                      padding: EdgeInsets.all(Grid.sm),
                      child: Center(
                        child: BuzzLoadingIndicator(
                          size: 36,
                          semanticLabel: 'Loading more search results',
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Tells the user one part of the search failed, with a button to retry it.
class _SearchFailed extends StatelessWidget {
  final String message;
  final String retryLabel;
  final VoidCallback onRetry;

  const _SearchFailed({
    super.key,
    required this.message,
    required this.retryLabel,
    required this.onRetry,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: Grid.gutter,
        vertical: Grid.xs,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Semantics(
            liveRegion: true,
            child: Text(
              message,
              textAlign: TextAlign.center,
              style: context.textTheme.bodyMedium?.copyWith(
                color: context.colors.onSurfaceVariant,
              ),
            ),
          ),
          TextButton(onPressed: onRetry, child: Text(retryLabel)),
        ],
      ),
    );
  }
}

class _RecentSearches extends StatelessWidget {
  final List<String> searches;
  final ValueChanged<String> onSelected;
  final VoidCallback onClear;

  final bool phoneTab;
  const _RecentSearches({
    required this.phoneTab,
    required this.searches,
    required this.onSelected,
    required this.onClear,
  });

  @override
  Widget build(BuildContext context) {
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      key: const Key('recent-searches-list'),
      padding: EdgeInsets.only(
        bottom:
            Grid.xl +
            MediaQuery.paddingOf(context).bottom +
            MediaQuery.viewInsetsOf(context).bottom,
      ),
      children: [
        const _HeaderSpace(),
        Padding(
          padding: EdgeInsets.fromLTRB(
            Grid.gutter,
            phoneTab ? 0 : Grid.xs,
            Grid.xxs,
            Grid.half,
          ),
          child: Row(
            children: [
              Expanded(
                child: Semantics(
                  headingLevel: 2,
                  child: Text(
                    'Recently searched',
                    key: const Key('recent-searches-heading'),
                    style: navigationBucketHeadingStyle(context),
                  ),
                ),
              ),
              TextButton(
                key: const Key('clear-recent-searches'),
                onPressed: onClear,
                child: Text(
                  'Clear',
                  style: navigationSectionTextStyle.copyWith(
                    color: context.colors.primary,
                  ),
                ),
              ),
            ],
          ),
        ),
        for (var index = 0; index < searches.length; index++)
          _resultRow(
            context,
            index,
            searches.length,
            InkWell(
              key: ValueKey('recent-search-$index'),
              onTap: () => onSelected(searches[index]),
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: Grid.xl),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: Grid.gutter,
                    vertical: Grid.twelve,
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          searches[index],
                          style: activityUsernameTextStyle.copyWith(
                            color: context.colors.onSurface,
                          ),
                        ),
                      ),
                      Icon(
                        BuzzIcons.chevronRight,
                        size: 16,
                        color: context.colors.onSurfaceVariant,
                      ),
                    ],
                  ),
                ),
              ),
            ),
            hasLeading: false,
          ),
      ],
    );
  }
}

// ListTile's default baseline spacing varies with subtitle presence. Lay out
// the text as one block so the tallest content sets the row height.
Widget _searchTile({
  required Key key,
  required Widget leading,
  required Widget title,
  Widget? subtitle,
  required VoidCallback onTap,
}) {
  final ownerBadge = leading is _AgentOwnerBadge;
  final tile = ListTile(
    key: key,
    contentPadding: const EdgeInsets.symmetric(horizontal: Grid.gutter),
    minVerticalPadding: Grid.twelve,
    minTileHeight: activityAvatarSize + 2 * Grid.twelve,
    titleAlignment: ListTileTitleAlignment.center,
    horizontalTitleGap: Grid.xs,
    minLeadingWidth: activityAvatarSize,
    leading: ownerBadge
        ? const SizedBox.square(dimension: activityAvatarSize)
        : leading,
    title: subtitle == null
        ? title
        : Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [title, subtitle],
          ),
    onTap: onTap,
  );
  if (!ownerBadge) return tile;
  // The avatar plus its ring exceeds ListTile's leading height limit.
  // Give the artwork the full row height while the tile owns taps and text.
  return Stack(
    children: [
      tile,
      PositionedDirectional(
        start: Grid.gutter,
        top: 0,
        bottom: 0,
        child: IgnorePointer(child: Center(child: leading)),
      ),
    ],
  );
}

Widget _resultRow(
  BuildContext context,
  int index,
  int count,
  Widget child, {
  bool hasLeading = true,
}) {
  // Expressive lists already separate their cards with a gap.
  if (expressiveAndroid) return segmentedRow(context, index, count, child);
  final inset = index > 0 && hasLeading;
  return Column(
    children: [
      Divider(
        key: index == 0
            ? const Key('search-section-divider')
            : const Key('search-result-divider'),
        height: 1,
        thickness: 0,
        indent: inset
            ? Grid.gutter + activityAvatarSize + Grid.xs
            : Grid.gutter,
        endIndent: Grid.gutter,
        color: context.colors.outlineVariant,
      ),
      child,
    ],
  );
}

bool _hideSearchKeys(WidgetRef ref) {
  final relay = Uri.parse(
    ref.watch(relayConfigProvider.select((c) => c.baseUrl)),
  );
  return OrganizationEnvironment.protects(relay) ||
      HostedEnvironment.requiresAuth(relay.host);
}

String _searchName(String name, String key, bool hideKeys) =>
    hideKeys && name == shortPubkey(key) ? unknownIdentityLabel : name;

class _PeopleSection extends ConsumerWidget {
  final List<DirectoryUser> users;
  final VoidCallback onResultSelected;

  final bool isAgents;
  final String? viewer;
  const _PeopleSection({
    super.key,
    this.isAgents = false,
    this.viewer,
    required this.users,
    required this.onResultSelected,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final hideKeys = _hideSearchKeys(ref);

    final profiles = {
      for (final user in users)
        user.pubkey: ref.watch(
          userCacheProvider.select((cache) => cache[user.pubkey.toLowerCase()]),
        ),
    };
    final agents = {
      if (isAgents)
        for (final user in users) user.pubkey,
    };
    final directory = isAgents
        ? ref.watch(agentOwnersProvider).asData?.value
        : null;
    final owners = {
      if (isAgents)
        for (final user in users)
          user.pubkey:
              directory?[user.pubkey.toLowerCase()] ??
              ref.watch(verifiedProfileOwnerProvider(user.pubkey)) ??
              user.agentOwnerPubkey,
    };
    final ownerNames = isAgents
        ? watchIdentityNames(ref, owners.values.whereType<String>())
        : null;
    final fullNames = {
      for (final owner in owners.values.whereType<String>())
        owner: ref.watch(
          verifiedProfilesProvider.select((all) => all[owner]?.fullName),
        ),
    };
    String ownership(String key) {
      final owner = owners[key];
      if (owner == null) return 'Agent';
      if (owner == viewer?.toLowerCase()) return 'Your agent';
      if (!ownerNames!.hasName(owner) && fullNames[owner] == null) {
        return 'Agent';
      }
      return '${fullNames[owner] ?? ownerNames.labelFor(owner)}’s agent';
    }

    final verifiedPeople = {
      for (final user in users)
        if (!agents.contains(user.pubkey))
          user.pubkey: ref.watch(
            verifiedProfilesProvider.select(
              (all) => all[user.pubkey.toLowerCase()],
            ),
          ),
    };
    // The shown results are the comparison context.
    final names = watchIdentityNames(
      ref,
      [for (final user in users) user.pubkey],
      agentPubkeys: agents,
      fallbackNames: {for (final user in users) user.pubkey: user.label},
    );
    return SliverList.builder(
      itemCount: users.length + 1,
      itemBuilder: (context, index) {
        if (index == 0) {
          return _SectionLabel(label: isAgents ? 'Agents' : 'People');
        }
        final user = users[index - 1];
        final verified = verifiedPeople[user.pubkey];
        final name = _searchName(
          verified?.fullName ?? names.labelFor(user.pubkey),
          user.pubkey,
          hideKeys,
        );
        final handle = user.nip05Handle?.trim();
        final detail = isAgents
            ? ownership(user.pubkey)
            : verified != null
            ? '@${verified.username}'
            : hideKeys
            ? (handle ?? '')
            : user.secondaryLabel;
        final avatar = ActivityAvatar(
          key: ValueKey('search-person-leading-${user.pubkey}'),
          imageUrl: user.avatarUrl,
          pubkey: user.pubkey,
          profile: profiles[user.pubkey],
          fallbackInitial: user.initial,
          isAgent: agents.contains(user.pubkey),
        );
        final owner = owners[user.pubkey];
        return _resultRow(
          context,
          index - 1,
          users.length,
          _searchTile(
            key: ValueKey('search-person-row-${user.pubkey}'),
            leading: owner == null
                ? avatar
                : _AgentOwnerBadge(
                    agent: user.pubkey,
                    owner: owner,
                    isViewer: owner == viewer?.toLowerCase(),
                    ownerName:
                        fullNames[owner] ??
                        (ownerNames!.hasName(owner)
                            ? ownerNames.labelFor(owner)
                            : null),
                    child: avatar,
                  ),
            title: Text(
              name,
              key: ValueKey('search-person-title-${user.pubkey}'),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: activityUsernameTextStyle,
            ),
            subtitle: detail.isEmpty || (!isAgents && detail == name)
                ? null
                : Text(
                    detail,
                    key: isAgents
                        ? ValueKey('search-agent-owner-${user.pubkey}')
                        : null,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: chatBodyTextStyle.copyWith(
                      color: context.colors.onSurfaceVariant,
                    ),
                  ),
            onTap: () async {
              onResultSelected();
              final channel = await ref
                  .read(channelActionsProvider)
                  .openDm(pubkeys: [user.pubkey], waitForChannelList: false);
              if (!context.mounted) return;
              await openConversation(
                context,
                ConversationTarget(
                  channel: channel,
                  placement: ChannelRoutePlacement.ordinary,
                ),
              );
            },
          ),
        );
      },
    );
  }
}

class _MessagesSection extends HookConsumerWidget {
  final List<SearchHit> hits;
  final String? currentPubkey;
  final VoidCallback onResultSelected;

  const _MessagesSection({
    required this.hits,
    required this.currentPubkey,
    required this.onResultSelected,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final profiles = ref.watch(userCacheProvider);
    final channels = ref.watch(channelsProvider).asData?.value ?? [];

    // Preload author profiles.
    final preloadPubkeys = {
      for (final hit in hits) hit.pubkey.toLowerCase(),
      for (final hit in hits) ...mentionedPubkeysFromTags(hit.tags),
    }.toList()..sort();
    final preloadPubkeysKey = preloadPubkeys.join('\u0000');
    useEffect(() {
      ref.read(userCacheProvider.notifier).preload(preloadPubkeys);
      return null;
    }, [preloadPubkeysKey]);

    return SliverList.builder(
      itemCount: hits.length + 1,
      itemBuilder: (context, index) {
        if (index == 0) return const _SectionLabel(label: 'Messages');
        final hit = hits[index - 1];
        return _resultRow(
          context,
          index - 1,
          hits.length,
          _MessageTile(
            hit: hit,
            authorProfile: profiles[hit.pubkey.toLowerCase()],
            userCache: profiles,
            channel: channels.where((c) => c.id == hit.channelId).firstOrNull,
            currentPubkey: currentPubkey,
            onResultSelected: onResultSelected,
          ),
        );
      },
    );
  }
}

extension on _SearchFilter {
  String get label => switch (this) {
    _SearchFilter.all => 'All',
    _SearchFilter.messages => 'Messages',
    _SearchFilter.channels => 'Channels',
    _SearchFilter.people => 'People',
    _SearchFilter.agents => 'Agents',
    _SearchFilter.chats => 'Chats',
  };
}

/// Let the destination resolve placement once, including on a fresh launch.
Future<void> _openSearchChannel(
  BuildContext context,
  Channel channel, {
  String? messageId,
  String? threadRootId,
}) async {
  try {
    if (!context.mounted) return;
    await openConversation(
      context,
      ConversationTarget(
        channel: channel,
        messageId: messageId,
        threadRootId: threadRootId,
        // A channel result's unread anchor reads at once, as on main.
        awaitsWindow: messageId != null,
      ),
    );
  } catch (_) {
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showFeedbackSnackBar(
      const SnackBar(content: Text('Couldn’t open conversation')),
      kind: ToastKind.error,
    );
  }
}
