import 'package:flutter/material.dart';
import '../theme/theme.dart';

class ActivityRowHeader extends StatelessWidget {
  const ActivityRowHeader({
    super.key,
    required this.senderLabel,
    required this.destination,
    required this.destinationSemantics,
    required this.timestamp,
    required this.labelFill,
    required this.labelColor,
    required this.authorKey,
    required this.destinationKey,
    required this.timestampKey,
    this.trailing,
  });
  final String senderLabel, destination, destinationSemantics, timestamp;
  final Color labelFill, labelColor;
  final Key authorKey, destinationKey, timestampKey;
  final Widget? trailing;
  @override
  Widget build(BuildContext context) => Row(
    children: [
      Expanded(
        child: LayoutBuilder(
          builder: (context, bounds) => Row(
            children: [
              ConstrainedBox(
                constraints: BoxConstraints(maxWidth: bounds.maxWidth * .6),
                child: Text(
                  senderLabel,
                  key: authorKey,
                  style: activityUsernameTextStyle.copyWith(
                    color: context.colors.onSurface,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              const SizedBox(width: Grid.xxs),
              Flexible(
                child: ActivityContextBadge(
                  badgeKey: destinationKey,
                  label: destination,
                  semantics: destinationSemantics,
                  fill: labelFill,
                  color: labelColor,
                ),
              ),
            ],
          ),
        ),
      ),
      const SizedBox(width: Grid.twelve),
      ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: MediaQuery.sizeOf(context).width * .32,
        ),
        child: Text(
          timestamp,
          key: timestampKey,
          style: activityTimestampTextStyle.copyWith(
            color: context.colors.onSurfaceVariant,
          ),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
      ),
      if (trailing != null) ...[const SizedBox(width: Grid.xxs), trailing!],
    ],
  );
}

class ActivityContextBadge extends StatelessWidget {
  const ActivityContextBadge({
    super.key,
    required this.badgeKey,
    required this.label,
    required this.fill,
    required this.color,
    this.semantics,
  });
  final Key badgeKey;
  final String label;
  final String? semantics;
  final Color fill, color;

  @override
  Widget build(BuildContext context) => Container(
    key: badgeKey,
    padding: const EdgeInsets.symmetric(
      horizontal: Grid.half + Grid.quarter,
      vertical: Grid.quarter / 2,
    ),
    decoration: BoxDecoration(
      color: fill,
      borderRadius: BorderRadius.circular(Grid.half),
    ),
    child: Text(
      label,
      semanticsLabel: semantics,
      style: activityContextTextStyle.copyWith(color: color),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    ),
  );
}
