part of 'frosted_app_bar.dart';

Widget _pageHeading({required Widget child}) =>
    Semantics(namesRoute: true, header: true, headingLevel: 1, child: child);

// Some Flutter bars (e.g. Settings on Android) only supply a native title.
// Name the route without merging its buttons into the heading.
Widget _namedBar(Widget bar, String? title) {
  if (title == null || title.isEmpty) return bar;
  return Semantics(
    namesRoute: true,
    label: title,
    header: true,
    headingLevel: 1,
    explicitChildNodes: true,
    child: bar,
  );
}
