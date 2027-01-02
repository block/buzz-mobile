part of '../compose_bar.dart';

typedef _AttachmentPreviews = ({
  List<_PendingAttachment> items,
  bool hasDraftAttachments,
  bool Function(int) takeEntrance,
  bool reducedMotion,
  ValueChanged<int> remove,
  int? exiting,
  Animation<double> exit,
});

_AttachmentPreviews _usePreviews(
  _DraftAttachments draft,
  ObjectRef<int> revision,
  bool reducedMotion,
) {
  final exit = useAnimationController(
    duration: const Duration(milliseconds: 280),
    keys: [draft],
  );
  final outgoing = useState<({int index, _PendingAttachment item})?>(null);

  void remove(int id) {
    final index = draft.value.indexWhere((item) => item.id == id);
    if (index < 0 || !draft.current) return;
    // Only the visual copy lingers. Send and draft persistence see the
    // removal immediately, even while the remaining previews slide over.
    final item = draft.value[index];
    // A covered tab can pause the exit indefinitely. Never retain a live
    // GIF provider or audio player for the preview animation.
    if (!reducedMotion &&
        item.gif == null &&
        item.kind != DraftAttachmentKind.voiceNote) {
      outgoing.value = (index: index, item: item);
      exit.forward(from: 0).then((_) => outgoing.value = null);
    }
    _removePendingAttachment(draft, revision, id);
  }

  final pending = reducedMotion || !exit.isAnimating ? null : outgoing.value;
  final items = pending == null
      ? draft.value
      : (List.of(draft.value)
          ..insert(math.min(pending.index, draft.value.length), pending.item));
  return (
    items: items,
    hasDraftAttachments: draft.value.isNotEmpty,
    reducedMotion: reducedMotion,
    takeEntrance: draft.takeEntrance,
    remove: remove,
    exiting: pending?.item.id,
    exit: exit,
  );
}

class _AttachmentMotion extends HookWidget {
  const _AttachmentMotion({
    super.key,
    required this.id,
    required this.previews,
    required this.trailingGap,
    required this.child,
  });

  final int id;
  final _AttachmentPreviews previews;
  final bool trailingGap;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final reducedMotion = previews.reducedMotion;
    final enter = useMemoized(
      () => previews.takeEntrance(id) && !reducedMotion,
    );
    final controller = useAnimationController(
      duration: const Duration(milliseconds: 200),
      initialValue: enter ? 0 : 1,
    );
    useEffect(() {
      if (reducedMotion) {
        controller.value = 1;
      } else if (enter) {
        controller.forward();
      }
      return null;
    }, [reducedMotion]);
    final exiting = previews.exiting == id;
    final progress = exiting
        ? ReverseAnimation(
            previews.exit.drive(
              CurveTween(curve: const Interval(0, .55, curve: Curves.easeIn)),
            ),
          )
        : controller.drive(CurveTween(curve: Curves.easeOutCubic));
    final tile = Padding(
      padding: EdgeInsetsDirectional.only(end: trailingGap ? Grid.half : 0),
      child: FadeTransition(
        opacity: progress,
        child: ScaleTransition(
          scale: progress.drive(Tween(begin: 0.86, end: 1.0)),
          child: child,
        ),
      ),
    );

    return ExcludeSemantics(
      excluding: exiting,
      child: IgnorePointer(
        ignoring: exiting,
        child: SizeTransition(
          axis: Axis.horizontal,
          alignment: AlignmentDirectional.centerStart,
          sizeFactor: !exiting
              ? const AlwaysStoppedAnimation(1.0)
              : ReverseAnimation(
                  previews.exit.drive(
                    CurveTween(
                      curve: const Interval(.5, 1, curve: Curves.easeOutCubic),
                    ),
                  ),
                ),
          child: tile,
        ),
      ),
    );
  }
}
