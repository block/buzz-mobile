import 'package:flutter/widgets.dart';
import 'package:flutter_hooks/flutter_hooks.dart';

/// The list owns each departure so offscreen items settle too. Selecting
/// an item again drops its clock without completing the removal.
Map<String, AnimationController> useUnreadExits(
  BuildContext context, {
  required Object visit,
  required Iterable<String> leaving,
  required bool reduce,
  required ValueChanged<String> onComplete,
}) {
  final exits = useMemoized(() => <String, AnimationController>{}, [visit]);
  final complete = useRef(onComplete)..value = onComplete;
  useEffect(
    () => () {
      for (final controller in exits.values) {
        controller.dispose();
      }
      exits.clear();
    },
    [exits],
  );
  useEffect(() {
    final ids = leaving.toSet();
    for (final id in exits.keys.toList()) {
      if (!ids.contains(id)) exits.remove(id)?.dispose();
    }
    for (final id in ids) {
      if (exits.containsKey(id)) continue;
      final controller = AnimationController(
        vsync: Navigator.of(context),
        duration: Duration(milliseconds: reduce ? 500 : 800),
        animationBehavior: AnimationBehavior.preserve,
      );
      exits[id] = controller;
      controller.forward().then((_) {
        if (controller.isCompleted && exits[id] == controller) {
          complete.value(id);
        }
      });
    }
    return null;
  }, [exits, ...leaving]);
  return exits;
}

/// Hold for 500 ms, then fade the row while the following rows slide up.
class UnreadExit extends StatelessWidget {
  const UnreadExit({super.key, required this.animation, required this.child});
  final Animation<double> animation;
  final Widget child;

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: animation,
    child: child,
    builder: (_, child) {
      final t = const Interval(500 / 800, 1).transform(animation.value);
      return ClipRect(
        clipBehavior: t == 0 ? Clip.none : Clip.hardEdge,
        child: Align(
          alignment: Alignment.topCenter,
          heightFactor: 1 - Curves.easeOutCubic.transform(t),
          child: Opacity(
            opacity: 1 - const Interval(0, .6).transform(t),
            child: child,
          ),
        ),
      );
    },
  );
}
