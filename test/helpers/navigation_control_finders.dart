import 'package:buzz/shared/widgets/ios_glass_navigation_button.dart';
import 'package:buzz/shared/widgets/navigation_button_group.dart';
import 'package:flutter_test/flutter_test.dart';

/// Presses the header's native icon control named [label] as UIKit would,
/// whether it stands alone or shares a pill with its neighbour.
void pressNativeNavigationControl(WidgetTester tester, String label) {
  final grouped = find
      .byWidgetPredicate(
        (w) =>
            w is NavigationButtonGroup &&
            w.items.any((item) => item.semanticLabel == label),
      )
      .hitTestable();
  if (grouped.evaluate().isNotEmpty) {
    tester
        .widget<NavigationButtonGroup>(grouped.first)
        .items
        .firstWhere((item) => item.semanticLabel == label)
        .onPressed!();
    return;
  }
  tester
      .widget<IosGlassNavigationButton>(
        find
            .byWidgetPredicate(
              (w) => w is IosGlassNavigationButton && w.semanticLabel == label,
            )
            .hitTestable()
            .first,
      )
      .onPressed!();
}
