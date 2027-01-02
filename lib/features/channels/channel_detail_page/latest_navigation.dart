part of '../channel_detail_page.dart';

void Function({String? targetMessageId, bool afterArrival}) _useScrollToLatest(
  BuildContext context, {
  required ItemScrollController itemScrollController,
  required ObjectRef<bool> isAutoScrolling,
  required bool trackCenter,
  required int? Function(String?) reversedIndexOf,
  required double Function({double? inset}) latestAlignment,
  required double Function() timelineBottomInset,
  required bool Function() mayFollowLatest,
  required VoidCallback onStart,
  required ValueChanged<int> onArrived,
}) {
  final reduceMotion = trackCenter && reduceMotionOf(context);
  final arrivedDuringScroll = useRef(false);
  final latestNavigationRequest = useState(0);
  final latestNavigationTargetId = useRef<String?>(null);

  Future<void> performLatestNavigation({double? arrivalInset}) async {
    if (!context.mounted || !itemScrollController.isAttached) {
      isAutoScrolling.value = false;
      return;
    }
    try {
      // A link or drag can take priority while an arrival waits for layout.
      if (arrivalInset != null && !mayFollowLatest()) return;
      final targetIndex = reversedIndexOf(latestNavigationTargetId.value) ?? 0;
      if (latestNavigationTargetId.value != null) {
        if (targetIndex == 0) return itemScrollController.jumpToStart();
        itemScrollController.jumpTo(
          index: targetIndex,
          alignment: latestAlignment(),
        );
        return;
      }
      if (reduceMotion && arrivalInset != null) {
        itemScrollController.jumpToStart();
      } else {
        arrivedDuringScroll.value = false;
        await itemScrollController.scrollTo(
          index: targetIndex,
          alignment: latestAlignment(inset: arrivalInset),
          duration: jumpToLatestScrollDuration,
          curve: jumpToLatestScrollCurve,
        );
        // The animation targets a pixel offset. A burst can move the
        // leading edge again while the same row stays in the center.
        if (context.mounted &&
            itemScrollController.isAttached &&
            arrivedDuringScroll.value &&
            mayFollowLatest()) {
          itemScrollController.jumpToStart();
        }
      }
      if (context.mounted) onArrived(targetIndex);
    } finally {
      isAutoScrolling.value = false;
    }
  }

  final latestNavigation = useRef(performLatestNavigation);
  latestNavigation.value = performLatestNavigation;

  void scrollToLatest({String? targetMessageId, bool afterArrival = false}) {
    if (!itemScrollController.isAttached) return;
    if (isAutoScrolling.value) {
      if (trackCenter && afterArrival) arrivedDuringScroll.value = true;
      return;
    }
    isAutoScrolling.value = true;
    onStart();
    latestNavigationTargetId.value = targetMessageId;
    if (afterArrival && targetMessageId == null) {
      // Sample the padding used for layout, then let the list report its
      // positions and viewport height before computing the alignment.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!context.mounted) return;
        final inset = timelineBottomInset();
        scheduleMicrotask(() async {
          if (!context.mounted) return;
          final updated = timelineBottomInset();
          // The iOS dock can publish a settled height later in the same
          // frame. Give the list one layout with that padding.
          if (updated != inset) {
            await WidgetsBinding.instance.endOfFrame;
            if (!context.mounted) return;
          }
          await latestNavigation.value(arrivalInset: updated);
        });
      });
      WidgetsBinding.instance.ensureVisualUpdate();
    } else {
      latestNavigationRequest.value += 1;
    }
  }

  useEffect(() {
    if (latestNavigationRequest.value == 0) return null;
    var cancelled = false;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (cancelled) return;
      unawaited(performLatestNavigation());
    });
    return () => cancelled = true;
  }, [latestNavigationRequest.value]);

  return scrollToLatest;
}
