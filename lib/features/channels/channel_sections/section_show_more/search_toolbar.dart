part of '../section_show_more.dart';

// Read keyboard animation frames here, keeping the list and its delegate
// stable. The fallback field already gets a resized Scaffold.
class _SectionViewport extends StatelessWidget {
  const _SectionViewport({
    required this.clearance,
    required this.native,
    required this.child,
  });
  final double clearance;
  final bool native;
  final Widget child;

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.only(
      bottom:
          clearance + (native ? MediaQuery.viewInsetsOf(context).bottom : 0),
    ),
    child: child,
  );
}

class _NativeToolbar extends StatelessWidget {
  const _NativeToolbar({required this.height, required this.child});
  final double height;
  final Widget child;

  @override
  Widget build(BuildContext context) => _ToolbarRegion(
    height: height,
    keyboard: MediaQuery.viewInsetsOf(context).bottom,
    child: child,
  );
}

// Keep the native controller pane-sized for UIKit layout, but let Flutter
// handle rows above its toolbar.
class _ToolbarRegion extends SingleChildRenderObjectWidget {
  const _ToolbarRegion({
    required this.height,
    required this.keyboard,
    required super.child,
  });
  final double height;
  final double keyboard;

  @override
  _ToolbarBox createRenderObject(BuildContext context) =>
      _ToolbarBox(height, keyboard);

  @override
  void updateRenderObject(BuildContext context, _ToolbarBox renderObject) {
    renderObject
      ..height = height
      ..keyboard = keyboard;
  }
}

class _ToolbarBox extends RenderProxyBox {
  _ToolbarBox(this.height, this.keyboard);
  double height;
  double keyboard;

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) =>
      position.dy >= size.height - keyboard - height &&
      super.hitTest(result, position: position);
}
