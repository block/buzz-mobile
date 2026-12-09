import 'package:flutter/widgets.dart';

import '../theme/theme.dart';

/// Tells a section whether it leads its list, directly under the list's
/// header controls. A leading section's label sits the controls' own gap
/// below them; the rest keep the wider gap that separates sections.
class LeadingSection extends InheritedWidget {
  const LeadingSection({
    super.key,
    required this.leading,
    required super.child,
  });

  final bool leading;

  static bool leads(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<LeadingSection>()?.leading ==
      true;

  /// Space above a section's label.
  static double topInset(BuildContext context) =>
      leads(context) ? Grid.xxs : Grid.inventorySectionTopInset;

  @override
  bool updateShouldNotify(LeadingSection oldWidget) =>
      leading != oldWidget.leading;
}
