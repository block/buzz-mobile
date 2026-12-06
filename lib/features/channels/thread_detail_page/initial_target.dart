part of '../thread_detail_page.dart';

// Android draws the keyboard over a fixed-height list. A linked row can be
// inside the list's viewport but underneath the composer once the IME settles.
void _useKeepLinkedReplyVisible({
  required bool enabled,
  required int? target,
  required double height,
  required double bottomInset,
  required ItemScrollController controller,
  required ItemPositionsListener positions,
  required ObjectRef<bool> userScrolled,
}) {
  final context = useContext();
  final placed = useRef(false);
  useEffect(() {
    if (placed.value || !enabled || target == null || height <= 0) return null;
    var cancelled = false;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (cancelled ||
          !context.mounted ||
          userScrolled.value ||
          !controller.isAttached) {
        return;
      }
      final position = positions.itemPositions.value
          .where((p) => p.index == target)
          .firstOrNull;
      final bottom = height - bottomInset - Grid.xs;
      placed.value = true;
      if (position != null && position.itemTrailingEdge * height <= bottom) {
        return;
      }
      final top = _threadHeaderHeight(context);
      controller.jumpTo(
        index: target,
        alignment: (top / height).clamp(0.0, 1.0),
      );
    });
    return () => cancelled = true;
  }, [enabled, target, height, bottomInset]);
}

void _useInitialTargetReady(
  BuildContext context,
  int? targetIndex,
  ItemPositionsListener itemPositionsListener,
  ValueNotifier<bool> initialTargetReadyForHighlight,
  ValueNotifier<bool> initialViewportReady,
) {
  useEffect(() {
    if (targetIndex == null || initialTargetReadyForHighlight.value) {
      return null;
    }
    var completionScheduled = false;
    void markReadyAfterTargetLayout() {
      if (completionScheduled ||
          !itemPositionsListener.itemPositions.value.any(
            (position) => position.index == targetIndex,
          )) {
        return;
      }
      completionScheduled = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!context.mounted) return;
        initialTargetReadyForHighlight.value = true;
        initialViewportReady.value = true;
      });
    }

    itemPositionsListener.itemPositions.addListener(markReadyAfterTargetLayout);
    markReadyAfterTargetLayout();
    return () => itemPositionsListener.itemPositions.removeListener(
      markReadyAfterTargetLayout,
    );
  }, [targetIndex, initialTargetReadyForHighlight.value]);
}
