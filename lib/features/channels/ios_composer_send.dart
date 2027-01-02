import 'package:flutter/material.dart';

import '../../shared/theme/theme.dart';
import '../../shared/widgets/ios_glass_navigation_button.dart';

const composerActionDuration = Duration(milliseconds: 160);
const composerActionCurve = Curves.easeOutCubic;
const composerActionExitCurve = Curves.linear;

Widget composerActionTransition(Widget child, Animation<double> animation) =>
    FadeTransition(
      opacity: animation,
      child: ScaleTransition(scale: animation, child: child),
    );

/// Preserve the native view when it moves between the editor and recorder.
class ComposerSendScope extends InheritedWidget {
  const ComposerSendScope({
    super.key,
    required this.buttonKey,
    required this.hasDraft,
    required this.emptyComposer,
    required super.child,
  });
  final GlobalKey buttonKey;
  final bool hasDraft;
  final WidgetBuilder emptyComposer;

  @override
  bool updateShouldNotify(ComposerSendScope oldWidget) =>
      buttonKey != oldWidget.buttonKey ||
      hasDraft != oldWidget.hasDraft ||
      emptyComposer != oldWidget.emptyComposer;
}

IosGlassNavigationButton iosComposerSend(
  BuildContext context, {
  required VoidCallback? onSend,
  bool isSending = false,
}) => IosGlassNavigationButton(
  icon: IosGlassNavigationIcon.send,
  semanticLabel: 'Send',
  width: 32,
  height: 32,
  controlSize: 32,
  iconSize: 24,
  backgroundColor: onSend != null
      ? ChatColors.of(context).outgoing
      : context.colors.surfaceContainerHighest,
  foregroundColor: onSend != null
      ? ChatColors.of(context).foreground
      : context.colors.onSurfaceVariant,
  isBusy: isSending,
  onPressed: onSend,
);

/// Move the whole group between editor and recorder so the switchers retain
/// their outgoing children and the mic starts at its actual current position.
Widget iosComposerActions(
  BuildContext context, {
  required bool reducedMotion,
  required Widget? microphone,
  required Widget? stop,
  required Widget? send,
  bool blockSend = false,
}) {
  final duration = reducedMotion ? Duration.zero : composerActionDuration;
  Widget action(Widget? child, {bool mic = false, bool blocked = false}) =>
      IgnorePointer(
        ignoring: child == null || blocked,
        child: ExcludeSemantics(
          excluding: child == null || blocked,
          child: AnimatedSwitcher(
            duration: duration,
            // Clear the old glyph before the incoming button fills its center.
            reverseDuration: mic && !reducedMotion
                ? const Duration(milliseconds: 48)
                : duration,
            switchInCurve: composerActionCurve,
            switchOutCurve: composerActionExitCurve,
            transitionBuilder: composerActionTransition,
            child:
                child ?? const SizedBox.shrink(key: ValueKey('empty-action')),
          ),
        ),
      );
  const step = 32 + Grid.xxs;
  final scope = context.dependOnInheritedWidgetOfExactType<ComposerSendScope>();
  final micBesideSend = stop == null ? send != null : scope?.hasDraft == true;
  return SizedBox(
    key: scope?.buttonKey,
    width: 32 + step,
    height: 32,
    child: Stack(
      alignment: Alignment.center,
      children: [
        AnimatedPositioned(
          right: micBesideSend ? step : 0,
          bottom: 0,
          duration: duration,
          curve: composerActionCurve,
          child: action(microphone, mic: true),
        ),
        Positioned(right: step, bottom: 0, child: action(stop)),
        Positioned(
          right: 0,
          bottom: 0,
          child: action(send, blocked: blockSend),
        ),
      ],
    ),
  );
}
