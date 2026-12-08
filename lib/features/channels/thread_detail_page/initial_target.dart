part of '../thread_detail_page.dart';

// Android draws the keyboard over a fixed-height list. A linked row can be
// inside the list's viewport but underneath the composer once the IME settles.
void _useKeepLinkedReplyVisible({
  required bool enabled,
  required int? target,
  required double height,
  required double bottomInset,
  required ValueListenable<double>? dockGrowth,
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
      // A growing composer publishes its height, and [bottomInset], when done.
      if (cancelled ||
          !context.mounted ||
          !controller.isAttached ||
          (dockGrowth?.value ?? 0) != 0) {
        return;
      }
      // A reader who scrolled keeps their place from then on.
      if (userScrolled.value) {
        placed.value = true;
        return;
      }
      final position = positions.itemPositions.value
          .where((p) => p.index == target)
          .firstOrNull;
      final top = _threadHeaderHeight(context);
      final bottom = height - bottomInset - Grid.xs;
      placed.value = true;
      // Moving a row that cannot fit between the header and the composer
      // would show only its edge, and would put its neighbours where they
      // are read without being seen.
      if (position == null ||
          position.itemTrailingEdge * height <= bottom ||
          (position.itemTrailingEdge - position.itemLeadingEdge) * height >
              height - bottomInset - top) {
        return;
      }
      // Move the row the least: its bottom just above the composer.
      final rowHeight =
          (position.itemTrailingEdge - position.itemLeadingEdge) * height;
      final rowTop = bottom - rowHeight > top ? bottom - rowHeight : top;
      controller.jumpTo(
        index: target,
        alignment: (rowTop / height).clamp(0.0, 1.0),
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
