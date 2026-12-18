import 'package:buzz/shared/theme/theme.dart';
import 'package:buzz/shared/widgets/frosted_app_bar.dart';
import 'package:buzz/shared/widgets/frosted_scaffold.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

void main() {
  testWidgets(
    'reduced motion keeps both pages still and announces the destination',
    (tester) async {
      final dispatcher = tester.platformDispatcher;
      addTearDown(dispatcher.clearAccessibilityFeaturesTestValue);
      final navigator = GlobalKey<NavigatorState>();
      const home = ValueKey('home');
      const detail = ValueKey('detail');
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            navigatorKey: navigator,
            theme: AppTheme.light(),
            home: const Scaffold(key: home),
          ),
        ),
      );
      final apple =
          Theme.of(tester.element(find.byKey(home))).platform ==
          TargetPlatform.iOS;
      dispatcher.accessibilityFeaturesTestValue = apple
          ? const FakeAccessibilityFeatures(reduceMotion: true)
          : const FakeAccessibilityFeatures(disableAnimations: true);
      await tester.pump();
      navigator.currentState!.push(
        MaterialPageRoute<void>(
          builder: (_) => FrostedScaffold(
            appBar: FrostedAppBar(
              useNativeNavigation: false,
              title: apple ? const Text('Settings') : null,
              nativeTitle: 'Settings',
            ),
            body: const SizedBox.expand(key: detail),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 8));
      expect(tester.getTopLeft(find.byKey(detail)).dx, 0);
      expect(tester.getTopLeft(find.byKey(home)).dx, 0);
      await tester.pumpAndSettle();
      final title = tester.getSemantics(find.bySemanticsLabel('Settings'));
      expect(title.headingLevel, 1);
      expect(title.flagsCollection.namesRoute, isTrue);
      if (apple) {
        await tester.flingFrom(
          const Offset(1, 300),
          const Offset(700, 0),
          1500,
        );
      } else {
        await tester.binding.handlePopRoute();
      }
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 8));
      expect(tester.getTopLeft(find.byKey(home)).dx, 0);
      await tester.pumpAndSettle();
      expect(find.byKey(home), findsOneWidget);
      expect(find.byKey(detail), findsNothing);
    },
    variant: TargetPlatformVariant({
      TargetPlatform.iOS,
      TargetPlatform.android,
    }),
  );
}
