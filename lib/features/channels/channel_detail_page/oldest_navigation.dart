part of '../channel_detail_page.dart';

Map<String, int> _timelineSlotIndexes(
  List<List<MainTimelineEntry>> displayEntries,
) => {
  for (var i = 0; i < displayEntries.length; i++)
    displayEntries[i].first.message.id: i,
};

int? _reversedTimelineIndexOf(
  List<List<MainTimelineEntry>> displayEntries,
  String? messageId,
) {
  if (messageId == null) return null;
  final chronologicalIndex = displayEntries.indexWhere(
    (group) => group.any((entry) => entry.message.id == messageId),
  );
  return chronologicalIndex < 0
      ? null
      : displayEntries.length - 1 - chronologicalIndex;
}

// Each provider page is bounded; a gesture must also bound its page count.
const _oldestNavigationPageLimit = 3;

// Owns pagination for one status-bar gesture without changing list layout.
void _useChannelScrollToOldest(
  BuildContext context, {
  required ChannelMessagesNotifier notifier,
  required ItemScrollController itemScrollController,
  required int displayCount,
  required bool relayHistoryReady,
  required ValueNotifier<bool> isLoadingOlder,
  required ObjectRef<bool> navigatingOldest,
  required ObjectRef<bool> olderFetchPaused,
  required ObjectRef<int> oldestNavigationGeneration,
  required VoidCallback onStart,
}) {
  final currentDisplayCount = useRef(displayCount);
  currentDisplayCount.value = displayCount;
  Future<void> navigateToOldest() async {
    if (navigatingOldest.value ||
        !itemScrollController.isAttached ||
        displayCount == 0) {
      return;
    }
    navigatingOldest.value = true;
    olderFetchPaused.value = false;
    final generation = ++oldestNavigationGeneration.value;
    bool isCurrent() =>
        navigatingOldest.value &&
        oldestNavigationGeneration.value == generation;
    var ownsFetch = false;
    var pagesFetched = 0;
    onStart();
    try {
      // Wait for an already-running edge fetch before owning pagination.
      while (isLoadingOlder.value && context.mounted && isCurrent()) {
        await WidgetsBinding.instance.endOfFrame;
      }
      while (relayHistoryReady &&
          context.mounted &&
          isCurrent() &&
          !notifier.reachedOldest &&
          pagesFetched < _oldestNavigationPageLimit) {
        isLoadingOlder.value = true;
        ownsFetch = true;
        pagesFetched++;
        final loaded = await notifier.fetchOlder();
        if (!context.mounted) return;
        isLoadingOlder.value = false;
        ownsFetch = false;
        if (!loaded) {
          olderFetchPaused.value = !notifier.reachedOldest;
          break;
        }
        await WidgetsBinding.instance.endOfFrame;
      }
      if (!context.mounted ||
          !isCurrent() ||
          !itemScrollController.isAttached) {
        return;
      }
      // Landing at the loaded edge must not trigger automatic extra pages.
      // The next status-bar tap or manual scroll resumes pagination.
      if (pagesFetched == _oldestNavigationPageLimit &&
          !notifier.reachedOldest) {
        olderFetchPaused.value = true;
      }
      final index = currentDisplayCount.value - 1;
      if (index < 0) return;
      if (MediaQuery.disableAnimationsOf(context)) {
        itemScrollController.jumpTo(index: index);
      } else {
        await itemScrollController.scrollTo(
          index: index,
          duration: const Duration(milliseconds: 300),
          curve: Curves.easeOutCubic,
        );
      }
    } finally {
      if (oldestNavigationGeneration.value == generation) {
        navigatingOldest.value = false;
      }
      if (context.mounted && ownsFetch) isLoadingOlder.value = false;
    }
  }

  useIosScrollToTop(context, () => unawaited(navigateToOldest()));
}
