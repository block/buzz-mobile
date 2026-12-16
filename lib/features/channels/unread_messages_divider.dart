import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import '../../shared/theme/theme.dart';

/// Marks where unread messages began when the conversation opened.
class UnreadMessagesDivider extends StatelessWidget {
  const UnreadMessagesDivider({super.key, this.layout});

  final UnreadDividerLayout? layout;

  @override
  Widget build(BuildContext context) {
    final accent = ChatColors.of(context).outgoing;
    // Chat fills can be too light or dark to use as text on the timeline.
    final labelColor = Color.lerp(accent, context.colors.onSurface, .5);
    final divider = Padding(
      padding: const EdgeInsets.symmetric(vertical: Grid.xs),
      child: LayoutBuilder(
        builder: (context, constraints) => Row(
          children: [
            Expanded(child: Divider(color: accent, thickness: 1)),
            const SizedBox(width: Grid.xs),
            ConstrainedBox(
              constraints: BoxConstraints(maxWidth: constraints.maxWidth * .6),
              child: Text(
                'New',
                textAlign: TextAlign.end,
                style: context.textTheme.labelMedium?.copyWith(
                  color: labelColor,
                ),
              ),
            ),
          ],
        ),
      ),
    );
    final measurement = layout;
    return measurement == null
        ? divider
        : _MeasureUnreadDivider(layout: measurement, child: divider);
  }
}

/// The measured height can be read by the dwell callback without rebuilding
/// the list from layout. Both copies during a list transition have the same
/// divider constraints.
class UnreadDividerLayout {
  double _height = 0;

  double viewportFraction(double viewportHeight) => _height / viewportHeight;
}

class _MeasureUnreadDivider extends SingleChildRenderObjectWidget {
  const _MeasureUnreadDivider({required this.layout, required super.child});

  final UnreadDividerLayout layout;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderUnreadDivider(layout);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderUnreadDivider renderObject,
  ) {
    renderObject.measurement = layout;
    if (renderObject.hasSize) layout._height = renderObject.size.height;
  }
}

class _RenderUnreadDivider extends RenderProxyBox {
  _RenderUnreadDivider(this.measurement);

  UnreadDividerLayout measurement;

  @override
  void performLayout() {
    super.performLayout();
    measurement._height = size.height;
  }
}
