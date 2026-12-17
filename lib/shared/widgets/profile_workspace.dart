import 'package:flutter/widgets.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

import 'profile_sheet_bottom_inset.dart';

part 'profile_workspace/workspace_size.dart';
part 'profile_workspace/sized_viewport.dart';
part 'profile_workspace/profile_viewport.dart';

// UIKit lends the single Flutter view to a narrow form sheet. Keep the
// covered workspace and its keyboard shortcuts at the original window size
// until the surface has returned, including the first frame after a swipe.
final _coveredWindow =
    ValueNotifier<({int id, MediaQueryData media, Size size})?>(null);

class ProfileWorkspace extends StatelessWidget {
  const ProfileWorkspace({required this.child, super.key});
  final Widget child;

  static void hold(int id, BuildContext root) {
    _coveredWindow.value = (
      id: id,
      media: root.getInheritedWidgetOfExactType<MediaQuery>()!.data,
      size: root.size!,
    );
  }

  static void release(int id) {
    if (_coveredWindow.value?.id == id) _coveredWindow.value = null;
  }

  static Widget viewport<T>(Widget child) => _ProfileViewport<T>(child: child);

  static bool inViewport(BuildContext context) =>
      context.getInheritedWidgetOfExactType<_WorkspaceSize>()?.profile ?? false;

  // Pane-local MediaQuery sizes cannot identify the full workspace.
  static Size windowSizeOf(BuildContext context) {
    final held = context
        .dependOnInheritedWidgetOfExactType<_WorkspaceSize>()
        ?.size;
    if (held != null) return held;
    final view = View.of(context);
    return view.physicalSize / view.devicePixelRatio;
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: _coveredWindow,
    child: child,
    builder: (context, window, child) => _WorkspaceSize(
      size: window?.media.size ?? MediaQuery.sizeOf(context),
      child: MediaQuery(
        data: window?.media ?? MediaQuery.of(context),
        child: _SizedViewport(size: window?.size, child: child!),
      ),
    ),
  );
}
