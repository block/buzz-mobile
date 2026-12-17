part of '../profile_workspace.dart';

class _WorkspaceSize extends InheritedWidget {
  const _WorkspaceSize({required this.size, required super.child});
  final Size? size;
  @override
  bool updateShouldNotify(_WorkspaceSize oldWidget) => size != oldWidget.size;
}
