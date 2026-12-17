part of '../profile_workspace.dart';

// Only the presented route follows the live Flutter surface. All routes below
// it (including Search and its nested navigator) retain window constraints.
class _ProfileViewport<T> extends StatefulWidget {
  const _ProfileViewport({required this.child});
  final Widget child;
  @override
  State<_ProfileViewport<T>> createState() => _ProfileViewportState<T>();
}

class _ProfileViewportState<T> extends State<_ProfileViewport<T>> {
  final _navigator = GlobalKey<NavigatorState>();

  @override
  Widget build(BuildContext context) => MediaQuery.fromView(
    view: View.of(context),
    child: Builder(
      builder: (context) {
        final size = MediaQuery.sizeOf(context);
        return _SizedViewport(
          size: Size(
            size.width,
            (size.height - ProfileSheetBottomInset.of(context)).clamp(
              0.0,
              size.height,
            ),
          ),
          child: _WorkspaceSize(
            size: size,
            profile: true,
            child: NavigatorPopHandler<Object?>(
              onPopWithResult: (result) => _navigator.currentState?.pop(result),
              child: Navigator(
                key: _navigator,
                onGenerateRoute: (_) => _ProfileContentRoute<T>(
                  pageBuilder: (_, _, _) => widget.child,
                  close: (result) => Navigator.of(context).pop<T>(result),
                ),
              ),
            ),
          ),
        );
      },
    ),
  );
}

// Keep menus on the live surface. Popping the profile itself still returns
// its result to the presenting route, which owns the UIKit session.
class _ProfileContentRoute<T> extends PageRouteBuilder<T> {
  _ProfileContentRoute({required super.pageBuilder, required this.close})
    : super(
        transitionDuration: Duration.zero,
        reverseTransitionDuration: Duration.zero,
      );
  final ValueChanged<T?> close;

  @override
  // ignore: must_call_super
  bool didPop(T? result) {
    if (willHandlePopInternally) return super.didPop(result);
    close(result);
    return false;
  }
}
