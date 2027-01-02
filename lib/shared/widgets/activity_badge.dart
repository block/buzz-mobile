import 'package:flutter/material.dart';
import '../theme/theme.dart';
import 'avatar_shape.dart';

class ActivityBadge extends StatelessWidget {
  const ActivityBadge({
    super.key,
    required this.child,
    required this.icon,
    required this.isAgent,
    required this.background,
    required this.fill,
    required this.badgeKey,
    this.contained = false,
  });
  final Widget child, icon;
  final bool isAgent, contained;
  final Color background, fill;
  final Key badgeKey;
  @override
  Widget build(BuildContext context) {
    final shape = avatarShape(isAgent: isAgent);
    return Stack(
      clipBehavior: Clip.none,
      children: [
        child,
        PositionedDirectional(
          end: contained ? 0 : -Grid.xxs - activityBadgeGap,
          bottom: contained ? 0 : -Grid.xxs - activityBadgeGap,
          child: ExcludeSemantics(
            child: DecoratedBox(
              decoration: ShapeDecoration(shape: shape, color: background),
              child: Padding(
                padding: const EdgeInsets.all(activityBadgeGap),
                child: Container(
                  key: badgeKey,
                  width: activityBadgeSize,
                  height: activityBadgeSize,
                  decoration: ShapeDecoration(shape: shape, color: fill),
                  child: icon,
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
