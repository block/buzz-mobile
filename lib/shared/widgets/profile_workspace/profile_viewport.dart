part of '../profile_workspace.dart';

// Only the presented route follows the live Flutter surface. All routes below
// it (including Search and its nested navigator) retain window constraints.
class _ProfileViewport extends StatelessWidget {
  const _ProfileViewport({required this.child});
  final Widget child;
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
          child: _WorkspaceSize(size: null, child: child),
        );
      },
    ),
  );
}
