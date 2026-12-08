import 'package:flutter/material.dart';

import '../theme/theme.dart';

/// A header's centered title with an optional second line, as one tap
/// target: the conversation header pattern, such as "Thread" over the
/// channel it belongs to. It stays clearly apart from the back button and
/// trailing actions, so tapping it never reads as going back.
class HeaderTitleButton extends StatelessWidget {
  const HeaderTitleButton({
    required this.title,
    required this.onTap,
    required this.tooltip,
    this.subtitle,
    this.titleKey,
    this.subtitleKey,
    super.key,
  });

  final String title;
  final String? subtitle;

  /// What a tap does, such as "Open channel"; also its accessible hint.
  final String tooltip;
  final VoidCallback? onTap;
  final Key? titleKey;
  final Key? subtitleKey;

  @override
  Widget build(BuildContext context) {
    final subtitle = this.subtitle;
    final hasSubtitle = subtitle != null && subtitle.isNotEmpty;
    final titleStyle = context.textTheme.titleSmall?.copyWith(
      color: context.colors.onSurface,
      fontWeight: FontWeight.w600,
    );
    final subtitleStyle = context.textTheme.bodySmall?.copyWith(
      color: context.colors.onSurfaceVariant,
    );
    return Semantics(
      button: onTap != null,
      label: hasSubtitle ? '$title, $subtitle' : title,
      hint: onTap == null ? null : tooltip,
      excludeSemantics: true,
      child: Tooltip(
        message: tooltip,
        excludeFromSemantics: true,
        // Its own transparent Material, so the pressed fill paints right
        // under the title instead of behind the header's frosted glass.
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            borderRadius: BorderRadius.circular(Radii.md),
            splashFactory: NoSplash.splashFactory,
            highlightColor: context.buzz.affordanceSubtleHover,
            onTap: onTap,
            child: ConstrainedBox(
              constraints: const BoxConstraints(
                minHeight: kMinInteractiveDimension,
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: Grid.xxs),
                // At large text sizes a header can't fit both lines; the title
                // stays and the second line steps aside, still spoken above.
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    final scaler = MediaQuery.textScalerOf(context);
                    double lineHeight(TextStyle? style) =>
                        scaler.scale(style?.fontSize ?? 14) *
                        (style?.height ?? 1.2);
                    final showSubtitle =
                        hasSubtitle &&
                        lineHeight(titleStyle) + lineHeight(subtitleStyle) <=
                            constraints.maxHeight;
                    return Column(
                      mainAxisSize: MainAxisSize.min,
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Text(
                          title,
                          key: titleKey,
                          textAlign: TextAlign.center,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: titleStyle,
                        ),
                        if (showSubtitle)
                          Text(
                            subtitle,
                            key: subtitleKey,
                            textAlign: TextAlign.center,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: subtitleStyle,
                          ),
                      ],
                    );
                  },
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
