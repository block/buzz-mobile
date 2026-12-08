import 'package:buzz/shared/theme/theme.dart';
import 'package:buzz/shared/widgets/frosted_app_bar.dart';
import 'package:buzz/shared/widgets/navigation_backdrop.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

void main() {
  testWidgets(
    'headers paint a solid page surface without a divider and keep controls tappable',
    (tester) async {
      var taps = 0;
      final theme = AppTheme.light();
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            theme: theme,
            home: Stack(
              children: [
                FrostedAppBar(
                  automaticallyImplyLeading: false,
                  alwaysFrosted: true,
                  title: const Text('Messages'),
                  actions: [
                    TextButton(
                      onPressed: () => taps++,
                      child: const Text('Search'),
                    ),
                  ],
                  bottomHeight: 40,
                  bottom: const Text('Filters'),
                ),
              ],
            ),
          ),
        ),
      );
      final backdrop = find.byType(NavigationBackdrop);
      final surface = tester.widget<ColoredBox>(
        find.descendant(of: backdrop, matching: find.byType(ColoredBox)).first,
      );
      expect(surface.color, theme.scaffoldBackgroundColor);
      expect(find.byType(BackdropFilter), findsNothing);
      expect(find.byType(UiKitView), findsNothing);
      expect(find.byType(Divider), findsNothing);
      expect(find.text('Messages'), findsOneWidget);
      expect(find.text('Filters'), findsOneWidget);
      await tester.tap(find.text('Search'));
      expect(taps, 1);
      expect(tester.takeException(), isNull);
    },
  );
}
