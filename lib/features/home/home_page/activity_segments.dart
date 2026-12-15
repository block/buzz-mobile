part of '../home_page.dart';

class _ActivitySegments extends StatelessWidget {
  const _ActivitySegments({required this.progress, required this.onChanged});
  final Animation<double> progress;
  final ValueChanged<MobileTab> onChanged;

  @override
  Widget build(BuildContext context) {
    final ios = defaultTargetPlatform == TargetPlatform.iOS;
    final style = ios
        ? FilterChipBar.iosLabelStyle
        : context.textTheme.titleSmall!.copyWith(
            fontWeight: FontWeight.w600,
            fontSize: 16,
          );
    const labels = ['Summary', 'All Activity'];
    final direction = Directionality.of(context);
    final widths = [
      for (final label in labels)
        (TextPainter(
          text: TextSpan(text: label, style: style),
          textDirection: direction,
          textScaler: MediaQuery.textScalerOf(context),
        )..layout()).width,
    ];
    return LayoutBuilder(
      key: const ValueKey('inbox-tabs'),
      builder: (context, bounds) => AnimatedBuilder(
        animation: progress,
        builder: (context, _) {
          final t = progress.value;
          const gap = Grid.sm;
          const arrow = Grid.twelve + Grid.half;
          final available = math.max(0.0, bounds.maxWidth - gap);
          final summary = math.min(widths.first, available / 2);
          final activity = math.min(widths.last + arrow, available - summary);
          final width = summary * (1 - t) + activity * t;
          Widget tab(int index, MobileTab target) {
            final amount = index == 0 ? 1 - t : t;
            final color = Color.lerp(
              ios
                  ? FilterChipBar.inactiveLabelColor(context)
                  : context.colors.onSurfaceVariant,
              context.colors.onSurface,
              amount,
            )!;
            return SizedBox(
              width: (index == 0 ? summary : activity) + gap / 2,
              child: Semantics(
                selected: amount > .5,
                button: true,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => onChanged(target),
                  child: SizedBox(
                    height: 48,
                    child: Padding(
                      padding: EdgeInsetsDirectional.only(
                        start: index == 1 ? gap / 2 : 0,
                        end: index == 0 ? gap / 2 : 0,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.max,
                        children: [
                          Flexible(
                            child: Text(
                              labels[index],
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: style.copyWith(color: color),
                            ),
                          ),
                          // Reserve the arrow's full width so the label stays fixed.
                          if (index == 1 && t > 0) ...[
                            const SizedBox(width: Grid.half),
                            Transform.scale(
                              scale: t,
                              child: Icon(
                                BuzzIcons.chevronDown,
                                key: const ValueKey('activity-filter-chevron'),
                                size: Grid.twelve,
                                color: color,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            );
          }

          return Stack(
            children: [
              Row(
                children: [tab(0, MobileTab.home), tab(1, MobileTab.activity)],
              ),
              PositionedDirectional(
                bottom: 0,
                start: (summary + gap) * t,
                width: width,
                height: 2,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: context.colors.onSurface,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _InboxPager extends StatelessWidget {
  const _InboxPager({
    required this.progress,
    required this.activity,
    required this.enabled,
    required this.prepare,
    required this.select,
    required this.children,
  });
  final AnimationController progress;
  final bool activity, enabled;
  final VoidCallback prepare;
  final ValueChanged<bool> select;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, bounds) {
      final sign = Directionality.of(context) == TextDirection.ltr ? 1.0 : -1.0;
      // Let row and card read actions win
      // horizontal drags before the pager handles unclaimed space.
      return GestureDetector(
        behavior: HitTestBehavior.translucent,
        dragStartBehavior: DragStartBehavior.down,
        excludeFromSemantics: true,
        onHorizontalDragStart: enabled
            ? (_) {
                progress.stop();
                prepare();
              }
            : null,
        onHorizontalDragUpdate: enabled
            ? (details) {
                progress.value -= sign * details.delta.dx / bounds.maxWidth;
              }
            : null,
        onHorizontalDragCancel: enabled
            ? () {
                if (!progress.isAnimating &&
                    progress.value != (activity ? 1 : 0)) {
                  select(activity);
                }
              }
            : null,
        onHorizontalDragEnd: enabled
            ? (details) {
                final velocity = sign * details.velocity.pixelsPerSecond.dx;
                final threshold = math.min(.25, 64 / bounds.maxWidth);
                final crossed = activity
                    ? progress.value <= 1 - threshold
                    : progress.value >= threshold;
                select(
                  velocity.abs() > 400 ? velocity < 0 : crossed != activity,
                );
              }
            : null,
        child: ClipRect(
          child: Stack(
            fit: StackFit.expand,
            children: [
              for (int i = 0; i < 2; i++)
                AnimatedBuilder(
                  animation: progress,
                  child: InboxPageOffset(
                    progress: progress,
                    index: i,
                    child: children[i],
                  ),
                  builder: (context, child) {
                    final dx = i - progress.value;
                    return Offstage(
                      offstage: dx.abs() >= 1,
                      // Keep the visible tab labels tappable during a slide.
                      child: FractionalTranslation(
                        translation: Offset(sign * dx, 0),
                        child: ClipRect(child: child),
                      ),
                    );
                  },
                ),
            ],
          ),
        ),
      );
    },
  );
}
