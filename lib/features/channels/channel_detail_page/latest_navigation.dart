part of '../channel_detail_page.dart';

// A touch stops animateTo before Flutter knows whether it will become a
// drag. Defer catch-up until release, when the list can check follow state.
class _LatestTouch {
  final _pointers = <int>{};
  bool _pending = false;

  bool deferWhileTouched() {
    if (_pointers.isEmpty) return false;
    _pending = true;
    return true;
  }

  Widget listen({required VoidCallback realign, required Widget child}) {
    void release(PointerEvent event) {
      _pointers.remove(event.pointer);
      if (_pointers.isNotEmpty || !_pending) return;
      _pending = false;
      realign();
    }

    return Listener(
      onPointerDown: (event) => _pointers.add(event.pointer),
      onPointerUp: release,
      onPointerCancel: release,
      child: KeyboardDismissOnDrag(child: child),
    );
  }
}

void Function({String? targetMessageId, bool afterArrival}) _useScrollToLatest(
  BuildContext context, {
  required ItemScrollController itemScrollController,
  required ObjectRef<bool> isAutoScrolling,
  required bool trackCenter,
  required _LatestTouch touch,
  required int? Function(String?) reversedIndexOf,
  required double Function({double? inset}) latestAlignment,
  required double Function() timelineBottomInset,
  required bool Function() mayFollowLatest,
  required VoidCallback onStart,
  required ValueChanged<int> onArrived,
}) {
  final reduceMotion = trackCenter && reduceMotionOf(context);
  final latestNavigationRequest = useState(0);
  final latestNavigationTargetId = useRef<String?>(null);

  Future<void> performLatestNavigation({double? arrivalInset}) async {
    if (!context.mounted || !itemScrollController.isAttached) {
      isAutoScrolling.value = false;
      return;
    }
    try {
      // A link or drag can take priority while an arrival waits for layout.
      if (arrivalInset != null &&
          (!mayFollowLatest() || (trackCenter && touch.deferWhileTouched()))) {
        return;
      }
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
        await itemScrollController.scrollTo(
          index: targetIndex,
          alignment: latestAlignment(inset: arrivalInset),
          duration: jumpToLatestScrollDuration,
          curve: jumpToLatestScrollCurve,
        );
        if (trackCenter && touch.deferWhileTouched()) return;
        // The animation targets a pixel offset. A burst or resize can move the
        // leading edge again while the same row stays in the center.
        if (context.mounted &&
            itemScrollController.isAttached &&
            itemScrollController.isAtStart == false &&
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
    if (!itemScrollController.isAttached || isAutoScrolling.value) return;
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

VoidCallback _useLatestRealignment(
  BuildContext context,
  ItemScrollController itemScrollController, {
  required bool Function() canRealign,
  required bool Function() latestIsAtBoundary,
}) {
  final queued = useRef(false);
  return () {
    if (queued.value || !canRealign()) return;
    queued.value = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      queued.value = false;
      if (!context.mounted ||
          !itemScrollController.isAttached ||
          !canRealign() ||
          (itemScrollController.isAtStart ?? latestIsAtBoundary())) {
        return;
      }
      // Keep up with resizes without restarting a smooth scroll each time.
      itemScrollController.jumpToStart();
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  };
}
