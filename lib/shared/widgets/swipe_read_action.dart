import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hooks/flutter_hooks.dart';

import '../theme/buzz_icons.dart';
import '../theme/theme.dart';

const _actionInset = Grid.half;
const _labelMinWidth = Grid.xxl;
const double _iconSize = 18;
const _labelRevealWidth = _labelMinWidth + (_actionInset * 2);
const _restingRevealWidth = 132.0;
const _commitThreshold = 0.58;

/// The row whose swipe is in progress or resting open. Starting a swipe
/// closes any other, so one row stays open at a time.
final _openRow = ValueNotifier<Object?>(null);

/// Swipe a conversation row toward the leading edge to toggle its read
/// state. A short swipe rests open on the action; a long or fast swipe
/// commits it. Tap and long-press stay with [child], so the swipe has one
/// clear, easily undone outcome.
///
/// [child] must paint its own opaque background so the action stays hidden
/// until revealed.
class SwipeReadAction extends HookWidget {
  const SwipeReadAction({
    required this.isRead,
    required this.onMarkRead,
    required this.onMarkUnread,
    required this.child,
    this.actionKey,
    this.backgroundKey,
    super.key,
  });

  /// Whether the row already reads as read; the swipe then marks it unread.
  final bool isRead;
  final VoidCallback onMarkRead;
  final VoidCallback onMarkUnread;
  final Widget child;
  final Key? actionKey;
  final Key? backgroundKey;

  @override
  Widget build(BuildContext context) {
    final revealAmount = useState(0.0);
    final isDragging = useState(false);
    final labelHapticFired = useRef(false);

    final reducedMotion = MediaQuery.disableAnimationsOf(context);
    final swipeDirection = Directionality.of(context) == TextDirection.ltr
        ? 1.0
        : -1.0;
    void closeActions() => revealAmount.value = 0;
    final row = useMemoized(Object.new);
    useEffect(() {
      void closeIfOther() {
        if (_openRow.value != row) closeActions();
      }

      _openRow.addListener(closeIfOther);
      return () {
        _openRow.removeListener(closeIfOther);
        if (_openRow.value == row) _openRow.value = null;
      };
    }, const []);
    void toggleReadState() {
      closeActions();
      isRead ? onMarkUnread() : onMarkRead();
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final actionExtent = constraints.maxWidth;
        final revealedWidth = revealAmount.value
            .clamp(0, actionExtent)
            .toDouble();
        final actionColor = isRead
            ? context.colors.primary
            : context.appColors.success;
        final actionLabel = isRead ? 'Mark unread' : 'Mark as read';
        // Assistive tech reaches the swipe as an action on the row.
        return Semantics(
          customSemanticsActions: {
            CustomSemanticsAction(label: actionLabel): toggleReadState,
          },
          child: ClipRect(
            child: Stack(
              children: [
                if (revealedWidth > 0)
                  PositionedDirectional(
                    top: 0,
                    end: 0,
                    bottom: 0,
                    width: revealedWidth,
                    child: Padding(
                      key: backgroundKey,
                      padding: const EdgeInsets.all(_actionInset),
                      child: _SwipeActionButton(
                        key: actionKey,
                        color: actionColor,
                        foregroundColor: contrastForeground(actionColor),
                        icon: isRead ? BuzzIcons.mail : BuzzIcons.mailOpen,
                        label: actionLabel,
                        onTap: toggleReadState,
                      ),
                    ),
                  ),
                AnimatedSlide(
                  offset: Offset(
                    -swipeDirection * revealAmount.value / constraints.maxWidth,
                    0,
                  ),
                  duration: reducedMotion || isDragging.value
                      ? Duration.zero
                      : const Duration(milliseconds: 160),
                  curve: Curves.easeOutCubic,
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onHorizontalDragStart: (_) {
                      _openRow.value = row;
                      isDragging.value = true;
                      labelHapticFired.value = false;
                    },
                    // A swipe another row has since taken over does nothing.
                    onHorizontalDragUpdate: (details) {
                      if (_openRow.value != row) return;
                      isDragging.value = true;
                      final previous = revealAmount.value;
                      final next =
                          (previous - (details.delta.dx * swipeDirection))
                              .clamp(0, actionExtent)
                              .toDouble();
                      if (!labelHapticFired.value &&
                          previous < _labelRevealWidth &&
                          next >= _labelRevealWidth) {
                        labelHapticFired.value = true;
                        unawaited(HapticFeedback.selectionClick());
                      }
                      revealAmount.value = next;
                    },
                    onHorizontalDragEnd: (details) {
                      isDragging.value = false;
                      if (_openRow.value != row) return;
                      final velocity = details.primaryVelocity ?? 0;
                      final shouldCommit =
                          (velocity * swipeDirection) < -900 ||
                          revealAmount.value >= actionExtent * _commitThreshold;
                      if (shouldCommit) {
                        toggleReadState();
                      } else {
                        revealAmount.value =
                            (velocity * swipeDirection) < -200 ||
                                revealAmount.value >= _restingRevealWidth / 2
                            ? _restingRevealWidth
                            : 0;
                      }
                    },
                    onHorizontalDragCancel: () {
                      isDragging.value = false;
                      if (_openRow.value == row) _openRow.value = null;
                    },
                    child: child,
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _SwipeActionButton extends StatelessWidget {
  final Color color;
  final Color foregroundColor;
  final IconData icon;
  final String label;
  final VoidCallback onTap;

  const _SwipeActionButton({
    super.key,
    required this.color,
    required this.foregroundColor,
    required this.icon,
    required this.label,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) => Material(
    color: color,
    borderRadius: BorderRadius.circular(Radii.full),
    clipBehavior: Clip.antiAlias,
    child: InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(Radii.full),
      child: Semantics(
        button: true,
        label: label,
        child: LayoutBuilder(
          builder: (context, constraints) {
            if (constraints.maxWidth < Grid.lg) {
              return const SizedBox.shrink();
            }
            // The label is one line under the icon; a short row or a large
            // text size drops it rather than overflowing.
            final labelStyle = context.textTheme.labelSmall?.copyWith(
              color: foregroundColor,
              fontWeight: FontWeight.w600,
            );
            final labelHeight =
                MediaQuery.textScalerOf(
                  context,
                ).scale(labelStyle?.fontSize ?? 11) *
                (labelStyle?.height ?? 1.5);
            final showLabel =
                constraints.maxWidth >= _labelMinWidth &&
                _iconSize + Grid.quarter + labelHeight <= constraints.maxHeight;
            return Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(icon, size: _iconSize, color: foregroundColor),
                if (showLabel) ...[
                  const SizedBox(height: Grid.quarter),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: Grid.xxs),
                    child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                      style: labelStyle,
                    ),
                  ),
                ],
              ],
            );
          },
        ),
      ),
    ),
  );
}
