part of '../catch_up_page.dart';

/// The space a swiped card left above the card that followed it.
class _SwipeGap {
  const _SwipeGap({required this.below, required this.height});
  final String below;
  final double height;
}

/// Closes [gap] above [child], so the cards below a removed card slide up.
class _SwipeGapAbove extends HookWidget {
  const _SwipeGapAbove({
    required super.key,
    required this.gap,
    required this.onClosed,
    required this.child,
  });
  final _SwipeGap? gap;
  final ValueChanged<_SwipeGap> onClosed;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final closing = useAnimationController(
      duration: const Duration(milliseconds: 220),
      initialValue: 1,
    );
    final started = useRef<_SwipeGap?>(null);
    final gap = this.gap;
    if (gap != null && !identical(gap, started.value)) {
      started.value = gap;
      if (reduceMotionOf(context)) {
        closing.value = 1;
        onClosed(gap);
      } else {
        // Open in this build, so no frame shows the cards already moved up.
        closing.value = 0;
        unawaited(
          closing.forward().orCancel.then(
            (_) => onClosed(gap),
            onError: (Object _) {},
          ),
        );
      }
    }
    return AnimatedBuilder(
      animation: closing,
      child: child,
      builder: (context, child) => Padding(
        padding: EdgeInsets.only(
          top: gap == null
              ? 0
              : gap.height *
                    (1 - Curves.easeInOutCubic.transform(closing.value)),
        ),
        child: child,
      ),
    );
  }
}
