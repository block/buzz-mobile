import 'package:buzz/shared/theme/theme.dart';
import 'package:buzz/shared/widgets/frosted_app_bar.dart';
import 'package:buzz/shared/widgets/navigation_backdrop.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

void main() {
  testWidgets(
    'custom iOS header keeps controls over a decorative native edge',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      var taps = 0;
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            theme: AppTheme.light(),
            home: Stack(
              children: [
                FrostedAppBar(
                  useNativeNavigation: false,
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
      final native = find.byType(UiKitView);
      final view = tester.widget<UiKitView>(native);
      expect(view.creationParams, containsPair('backdropOnly', true));
      expect(view.creationParams, containsPair('alwaysFrosted', true));
      expect(
        find.ancestor(of: native, matching: find.byType(ExcludeSemantics)),
        findsWidgets,
      );
      expect(
        find.ancestor(of: native, matching: find.byType(IgnorePointer)),
        findsWidgets,
      );
      expect(find.text('Messages'), findsOneWidget);
      expect(find.text('Filters'), findsOneWidget);
      await tester.tap(find.text('Search'));
      expect(taps, 1);
      expect(find.byType(BackdropFilter), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      debugDefaultTargetPlatformOverride = null;
    },
  );

  testWidgets(
    'Android headers paint a solid page surface without a divider and keep controls tappable',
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

  testWidgets('Android scrim stays opaque over a transparent gradient page', (
    tester,
  ) async {
    final theme = AppTheme.light();
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          theme: theme,
          home: Scaffold(
            backgroundColor: Colors.transparent,
            body: Stack(
              children: [
                FrostedAppBar(
                  automaticallyImplyLeading: false,
                  alwaysFrosted: true,
                  title: const Text('Messages'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    final surface = tester.widget<ColoredBox>(
      find
          .descendant(
            of: find.byType(NavigationBackdrop),
            matching: find.byType(ColoredBox),
          )
          .first,
    );
    expect(surface.color.a, 1);
    expect(surface.color, theme.colorScheme.surface);
  });
}
