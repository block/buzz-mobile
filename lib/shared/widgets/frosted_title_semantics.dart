part of 'frosted_app_bar.dart';

Widget _pageHeading({required Widget child}) =>
    Semantics(namesRoute: true, header: true, headingLevel: 1, child: child);

// UIKit already supplies its title's header trait. When a Flutter bar has
// only a native title (e.g. Settings on Android), supply the heading too.
// Keep buttons and platform views in their own accessibility nodes.
Widget _namedBar(Widget bar, String? title, {bool native = false}) {
  if (title == null || title.isEmpty) return bar;
  return Semantics(
    namesRoute: true,
    label: title,
    header: native ? null : true,
    headingLevel: native ? null : 1,
    explicitChildNodes: true,
    child: bar,
  );
}
