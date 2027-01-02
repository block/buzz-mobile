part of '../search_page.dart';

class _SearchLayout extends HookWidget {
  const _SearchLayout({
    required this.softEdge,
    required this.showFilters,
    required this.embedded,
    required this.hasStrip,
    required this.phoneTab,
    required this.contentInsets,
    required this.topInset,
    required this.fieldPadding,
    required this.fieldHeight,
    required this.field,
    required this.filters,
    required this.body,
  });

  final bool softEdge, showFilters, embedded, hasStrip, phoneTab;
  final EdgeInsets contentInsets, fieldPadding;
  final double topInset, fieldHeight;
  final Widget field, filters, body;

  @override
  Widget build(BuildContext context) {
    final offset = useValueNotifier(0.0);
    // The filter viewport spans the rail. Only the result slivers are inset.
    final results = Padding(
      padding: phoneTab && showFilters ? EdgeInsets.zero : contentInsets,
      child: body,
    );
    final baseHeight = topInset + fieldPadding.vertical + fieldHeight;
    return TweenAnimationBuilder<double>(
      tween: Tween(end: showFilters ? 1.0 : 0.0),
      duration: reduceMotionOf(context)
          ? Duration.zero
          : const Duration(milliseconds: 120),
      curve: Curves.easeOut,
      builder: (context, progress, _) {
        final scrollContent = phoneTab
            ? _HeaderInset(
                height: softEdge ? baseHeight : 0,
                filters: Offstage(
                  offstage: progress == 0,
                  child: IgnorePointer(
                    ignoring: !showFilters,
                    child: ClipRect(
                      child: Align(
                        alignment: Alignment.bottomCenter,
                        heightFactor: progress,
                        child: Opacity(opacity: progress, child: filters),
                      ),
                    ),
                  ),
                ),
                child: results,
              )
            : results;
        final controls = Padding(
          padding: EdgeInsets.only(
            top: topInset,
            left: contentInsets.left,
            right: contentInsets.right,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(padding: fieldPadding, child: field),
              if (!phoneTab) filters,
              if (!phoneTab) const SizedBox(height: Grid.xxs),
            ],
          ),
        );
        if (!softEdge) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              NavigationBackdrop(
                active: hasStrip && !embedded,
                suppressNativeView: !hasStrip || embedded,
                child: controls,
              ),
              Expanded(child: TopEdgeFade(child: scrollContent)),
            ],
          );
        }

        // Reserve space inside the scrollable. The viewport itself extends
        // behind UIKit so its soft edge samples the rows as they roll under.
        void sync(ScrollMetrics metrics, int depth) {
          if (depth == 0 && metrics.axis == Axis.vertical) {
            offset.value = metrics.pixels;
          }
        }

        return IosNavigationScrollScope(
          offset: offset,
          child: Stack(
            children: [
              Positioned.fill(
                child: NotificationListener<ScrollMetricsNotification>(
                  onNotification: (n) {
                    sync(n.metrics, n.depth);
                    return false;
                  },
                  child: NotificationListener<ScrollNotification>(
                    onNotification: (n) {
                      sync(n.metrics, n.depth);
                      return false;
                    },
                    child: scrollContent,
                  ),
                ),
              ),
              Positioned(
                left: 0,
                right: 0,
                top: 0,
                child: Listener(
                  behavior: HitTestBehavior.opaque,
                  child: NavigationBackdrop(
                    prefersSoftTopEdge: true,
                    child: controls,
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _HeaderInset extends InheritedWidget {
  const _HeaderInset({
    required this.height,
    required this.filters,
    required super.child,
  });
  final double height;
  final Widget filters;
  @override
  bool updateShouldNotify(_HeaderInset oldWidget) =>
      height != oldWidget.height || filters != oldWidget.filters;
}

class _HeaderSpace extends StatelessWidget {
  const _HeaderSpace();
  @override
  Widget build(BuildContext context) {
    final header = context.dependOnInheritedWidgetOfExactType<_HeaderInset>();
    if (header == null) return const SizedBox.shrink();
    return Padding(
      padding: EdgeInsets.only(top: header.height),
      child: header.filters,
    );
  }
}

/// Fade scrolling labels only in the outer gutter. At either end the resting
/// chip is fully inside the opaque region.
class _FilterEdges extends StatelessWidget {
  const _FilterEdges({required this.child});
  final Widget child;
  @override
  Widget build(BuildContext context) => ShaderMask(
    blendMode: BlendMode.dstIn,
    shaderCallback: (bounds) {
      final edge = (Grid.xs / bounds.width).clamp(0.0, .5);
      return LinearGradient(
        colors: const [
          Colors.transparent,
          Colors.white,
          Colors.white,
          Colors.transparent,
        ],
        stops: [0, edge, 1 - edge, 1],
      ).createShader(bounds);
    },
    child: child,
  );
}
