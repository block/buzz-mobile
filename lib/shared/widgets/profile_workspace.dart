import 'package:flutter/widgets.dart';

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

  static Widget viewport(Widget child) => _ProfileViewport(child: child);

  // Pane-local MediaQuery sizes cannot identify the full workspace.
  static Size windowSizeOf(BuildContext context) {
    final held = heldSizeOf(context);
    if (held != null) return held;
    final view = View.of(context);
    return view.physicalSize / view.devicePixelRatio;
  }

  static Size? heldSizeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_WorkspaceSize>()?.size;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: _coveredWindow,
    child: child,
    builder: (context, window, child) => _WorkspaceSize(
      size: window?.media.size,
      child: MediaQuery(
        data: window?.media ?? MediaQuery.of(context),
        child: _SizedViewport(size: window?.size, child: child!),
      ),
    ),
  );
}
