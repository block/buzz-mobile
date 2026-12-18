part of '../channel_detail_page.dart';

/// Older pages fetched without user input, while every loaded event is a
/// hidden membership notice or the loaded rows fit the viewport. Past this,
/// the list offers a button instead.
const _maxAutoOlderPages = 5;

/// A loaded page can hold only hidden self-joins and leaves, leaving no row to
/// scroll for older history. While nothing renders ([noRows]) but hidden
/// notices are [loaded] and older history remains, pages older history
/// automatically, at most [_maxAutoOlderPages] times. Returns what to show in
/// place of the empty list: a loading indicator, or a button that resumes
/// paging after the cap or a failed fetch. Null otherwise.
Widget? _useHiddenHistoryPaging({
  required BuildContext context,
  required bool noRows,
  required bool relayHistoryReady,
  required List<TimelineMessage> loaded,
  required ChannelMessagesNotifier notifier,
  required ValueNotifier<bool> isLoadingOlder,
  required ObjectRef<bool> olderFetchPaused,
}) {
  final active =
      relayHistoryReady &&
      noRows &&
      !notifier.reachedOldest &&
      loaded.any(isHiddenMembershipNotice);
  final autoPages = useRef(0);
  final resume = useState(0);
  if (!active) autoPages.value = 0;
  final capped = autoPages.value >= _maxAutoOlderPages;
  useEffect(() {
    if (!active || capped || isLoadingOlder.value || olderFetchPaused.value) {
      return null;
    }
    var cancelled = false;
    // After this build: fetching updates providers and this widget's state.
    unawaited(
      Future<void>(() {
        if (cancelled || !context.mounted) return;
        autoPages.value++;
        _fetchOlderPage(context, notifier, isLoadingOlder, olderFetchPaused);
      }),
    );
    return () => cancelled = true;
  }, [active, loaded.length, isLoadingOlder.value, resume.value]);

  if (!active) return null;
  if (isLoadingOlder.value || (!capped && !olderFetchPaused.value)) {
    return const Center(
      child: BuzzLoadingIndicator(
        size: 24,
        semanticLabel: 'Loading older messages',
      ),
    );
  }
  return _LoadEarlierButton(
    onPressed: () {
      autoPages.value = 0;
      olderFetchPaused.value = false;
      resume.value++;
    },
  );
}

/// Keeps the [hiddenHistory] spinner or button above [child], so another
/// empty-state widget doesn't hide the way to older history.
Widget _aboveHiddenHistory(Widget? hiddenHistory, Widget child) =>
    hiddenHistory == null
    ? child
    : Column(mainAxisSize: MainAxisSize.min, children: [hiddenHistory, child]);

const _olderPageLoader = Padding(
  padding: EdgeInsets.symmetric(vertical: Grid.xs),
  child: Center(
    child: BuzzLoadingIndicator(
      size: 24,
      semanticLabel: 'Loading older messages',
    ),
  ),
);

/// Resumes paging older history when automatic paging stopped.
class _LoadEarlierButton extends StatelessWidget {
  const _LoadEarlierButton({required this.onPressed});

  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => Center(
    child: TextButton(
      onPressed: onPressed,
      child: const Text('Load earlier messages'),
    ),
  );
}

/// Whether the oldest loaded row is wholly on screen, leaving nothing to
/// scroll toward older history. A deep-link target above unloaded history
/// can be held on screen while newer rows run below it; older pages land
/// below it, so the rows only fit when the newest row is on screen too.
bool _historyFits(
  Iterable<ItemPosition> positions,
  List<List<MainTimelineEntry>> rows,
  ChannelMessagesNotifier notifier,
) =>
    // A reconnect's re-read refuses older pages until it lands.
    !notifier.isCatchingUp &&
    positions.any(
      (position) =>
          position.index == rows.length - 1 && position.itemTrailingEdge <= 1,
    ) &&
    (!notifier.isDetachedTarget(rows.first.first.message.id) ||
        positions.any((position) => position.index == 0));

bool _atLatest(Iterable<ItemPosition> positions, double boundary) => positions
    .any((p) => p.index == 0 && (p.itemLeadingEdge - boundary).abs() < 0.01);

bool _newestRowVisible(Iterable<ItemPosition> positions, double bottom) =>
    positions.any(
      (p) =>
          p.index == 0 && p.itemLeadingEdge < 1 && p.itemTrailingEdge > bottom,
    );

/// Paging intent outlives the placement anchor and the drag itself. A page
/// containing only hidden rows can finish after the gesture ends.
class _HistoryPaging {
  int pages = 0;
  final paused = ObjectRef(false);
  List<String>? _searchIds;
  bool scrollingOlder = false;
  bool olderDemand = false;
  bool manualFill = false;

  void drag(ScrollDirection direction, bool searchRoute) {
    scrollingOlder = direction == ScrollDirection.reverse;
    // Reversing stops notice release but lets an older action finish
    // through hidden pages without granting it a fresh budget.
    if (searchRoute && !scrollingOlder) return;
    olderDemand = scrollingOlder;
    pages = 0;
    paused.value = false;
    _searchIds = null;
  }

  Future<bool> searchPage(
    ChannelMessagesNotifier notifier,
    Map<String, int> before,
  ) async {
    final ids = await notifier.fetchSearchPage();
    if (ids == null) return false;
    if (pages > 0 && !notifier.reachedOldest) {
      _searchIds = ids.where((id) => !before.containsKey(id)).toList();
    }
    return true;
  }

  // Check only this page on the first rebuild following its completion.
  // Live arrivals elsewhere in the list never count as older history.
  bool takeHiddenPage(Map<String, int> displayed) {
    final ids = _searchIds;
    _searchIds = null;
    return ids != null && !ids.any(displayed.containsKey);
  }

  void loadEarlier() {
    pages = 0;
    olderDemand = true;
    manualFill = true;
  }
}

/// A drag can page near the older edge. Without a drag, fill a viewport
/// that cannot scroll or supply context for a Search hit at that edge.
/// Both count toward the same budget, reset by a scroll gesture.
({bool fetch, bool offerLoadEarlier, bool searchContext}) _viewportFill({
  required Iterable<ItemPosition> positions,
  required List<List<MainTimelineEntry>> rows,
  required ChannelMessagesNotifier notifier,
  required int? searchAnchor,
  required bool searchRoute,
  required double height,
  required double header,
  required double bottom,
  required bool scrolled,
  required bool busy,
  required _HistoryPaging paging,
  required bool paused,
}) {
  // Releasing the placement anchor (e.g. Jump to Latest) does not request
  // older history. Until an older drag, both ends must clear the padding.
  // Allow half a logical pixel of rounding in reported item positions.
  final fits = searchRoute && !scrolled && !paging.manualFill
      ? !notifier.isCatchingUp &&
            height > header + bottom &&
            positions.any(
              (p) => p.index == 0 && p.itemLeadingEdge * height >= bottom - 0.5,
            ) &&
            positions.any(
              (p) =>
                  p.index == rows.length - 1 &&
                  p.itemTrailingEdge * height <= height - header + 0.5,
            )
      : _historyFits(positions, rows, notifier);
  // A page can split a second in ID order while rows display by milliseconds.
  // Let a placed Search hit fill the same edge a drag would, once. A normal
  // viewport fill already spent that page. Detached hits have no nearby cursor.
  final nearEdge =
      rows.isNotEmpty && positions.any((p) => p.index >= rows.length - 3);
  final search =
      searchAnchor != null &&
      paging.pages == 0 &&
      nearEdge &&
      !notifier.hasPendingSearchContext &&
      !notifier.windowRefreshDue &&
      !notifier.isDetachedTarget(rows.first.first.message.id) &&
      positions.any((p) => p.index == searchAnchor);
  final stopped = paused || paging.pages >= _maxAutoOlderPages;
  return (
    fetch:
        nearEdge &&
        !notifier.reachedOldest &&
        !stopped &&
        (scrolled || (!busy && (fits || search))),
    searchContext: search && !fits && !scrolled,
    // A failed or capped fetch still offers the ordinary edge retry.
    offerLoadEarlier:
        stopped &&
        !busy &&
        !notifier.reachedOldest &&
        _historyFits(positions, rows, notifier),
  );
}

/// Fetches one older page. A failed or thrown fetch is recorded as a pause,
/// which an explicit request or a scroll clears.
void _fetchOlderPage(
  BuildContext context,
  ChannelMessagesNotifier notifier,
  ValueNotifier<bool> isLoadingOlder,
  ObjectRef<bool> olderFetchPaused, {
  Future<bool> Function()? searchPage,
  ObjectRef<VoidCallback?>? continueFill,
  VoidCallback? onDone,
}) {
  olderFetchPaused.value = false;
  isLoadingOlder.value = true;
  (searchPage?.call() ?? notifier.fetchOlder())
      .then(
        (loaded) => olderFetchPaused.value = !loaded && !notifier.reachedOldest,
        onError: (Object _) => olderFetchPaused.value = true,
      )
      .whenComplete(() async {
        // Keep the loader slot until the new positions are available. Dropping
        // it between hidden pages can clamp the retry button under the header.
        if (continueFill != null && !olderFetchPaused.value) {
          await WidgetsBinding.instance.endOfFrame;
        }
        if (!context.mounted) return;
        isLoadingOlder.value = false;
        if (continueFill != null) {
          continueFill.value?.call();
        } else {
          onDone?.call();
        }
      });
}

VoidCallback _watchHistoryPositions(
  ItemPositionsListener listener,
  ValueListenable<double>? dock,
  ObjectRef<VoidCallback?> checkOlderPages,
  void Function(VoidCallback checkAfterLayout) check,
) {
  var disposed = false;
  void checkAfterLayout() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!disposed) check(checkAfterLayout);
    });
  }

  void onPositionsChanged() => check(checkAfterLayout);
  checkOlderPages.value = onPositionsChanged;
  listener.itemPositions.addListener(onPositionsChanged);
  dock?.addListener(checkAfterLayout);
  checkAfterLayout();
  return () {
    // A replacement effect may already own checkOlderPages.
    disposed = true;
    listener.itemPositions.removeListener(onPositionsChanged);
    dock?.removeListener(checkAfterLayout);
  };
}

Iterable<TimelineMessage> _visibleHistory(
  Iterable<ItemPosition> positions,
  List<List<MainTimelineEntry>> rows,
  double bottom,
  double header,
  double height,
) sync* {
  if (height <= 0) return;
  final top = 1 - header / height;
  if (top <= bottom) return;
  for (final position in positions) {
    if (position.index >= rows.length ||
        position.itemLeadingEdge >= top ||
        position.itemTrailingEdge <= bottom) {
      continue;
    }
    // Only membership notices share a row. None can trigger notice recovery.
    yield rows[rows.length - 1 - position.index].first.message;
  }
}
