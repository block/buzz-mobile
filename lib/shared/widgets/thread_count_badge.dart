import 'package:flutter/material.dart';

import '../theme/theme.dart';

class ThreadCountBadge extends StatelessWidget {
  const ThreadCountBadge({super.key, required this.count});
  final int count;

  @override
  Widget build(BuildContext context) {
    final label = MaterialLocalizations.of(context).formatDecimal(count);
    return Container(
      constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: ShapeDecoration(
        shape: const StadiumBorder(),
        color: context.colors.primary,
      ),
      child: Center(
        widthFactor: 1,
        heightFactor: 1,
        child: Text(
          label,
          maxLines: 1,
          semanticsLabel: '$label unread ${count == 1 ? 'thread' : 'threads'}',
          style: navigationChatTitleTextStyle.copyWith(
            color: context.colors.onPrimary,
            fontSize: 13,
            height: 1,
            fontWeight: FontWeight.w600,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
      ),
    );
  }
}

/// Aligns trailing status indicators on the inventory column.
class InventoryStatusSlot extends StatelessWidget {
  const InventoryStatusSlot({
    super.key,
    required this.child,
    this.trailingInset = 0,
  });
  final Widget child;
  final double trailingInset;

  @override
  Widget build(BuildContext context) => ConstrainedBox(
    constraints: BoxConstraints(
      // The existing status axis is one gutter, one half-step, and half
      // an inventory icon from the row edge.
      minWidth:
          2 * (Grid.gutter + Grid.half - trailingInset) +
          Grid.inventoryIconSize,
    ),
    child: Center(widthFactor: 1, child: child),
  );
}
