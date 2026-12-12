import 'package:buzz/shared/theme/buzz_icons.dart';
import 'package:buzz/shared/theme/theme.dart';
import 'package:buzz/shared/widgets/buzz_navigation_metrics.dart';
import 'package:buzz/shared/widgets/frosted_app_bar.dart';
import 'package:buzz/shared/widgets/ios_glass_navigation_button.dart';
import 'package:buzz/shared/widgets/navigation_button_group.dart';
import 'package:buzz/shared/widgets/navigation_icon_button.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

NavigationIconButton _icon(String label, [VoidCallback? onPressed]) =>
    NavigationIconButton(
      icon: IosGlassNavigationIcon.search,
      materialIcon: BuzzIcons.search,
      semanticLabel: label,
      onPressed: onPressed ?? () {},
    );

void main() {
  group('joinNavigationButtons', () {
    test('joins neighbouring icon buttons and drops the spacer', () {
      final joined = joinNavigationButtons([
        _icon('Filter'),
        const SizedBox(width: Grid.xs),
        _icon('Search'),
      ]);
      expect(joined, hasLength(1));
      final group = joined.single as NavigationButtonGroup;
      expect(group.items.map((item) => item.semanticLabel), [
        'Filter',
        'Search',
      ]);
    });

    test('leaves a lone icon button and anything else on its own', () {
      const avatar = SizedBox.square(dimension: 44, child: Placeholder());
      final joined = joinNavigationButtons([
        _icon('Search'),
        const SizedBox(width: Grid.xs),
        _icon('Inbox'),
        const SizedBox(width: Grid.xs),
        avatar,
      ]);
      expect(joined, hasLength(3));
      expect(joined[0], isA<NavigationButtonGroup>());
      expect(joined[1], isA<SizedBox>());
      expect(joined[2], same(avatar));
      final single = _icon('Search');
      expect(joinNavigationButtons([single]), [single]);
    });

    test('a button between two others breaks the run', () {
      final joined = joinNavigationButtons([
        _icon('A'),
        const SizedBox(width: Grid.xs),
        TextButton(onPressed: () {}, child: const Text('Done')),
        const SizedBox(width: Grid.xs),
        _icon('B'),
      ]);
      expect(joined.whereType<NavigationButtonGroup>(), isEmpty);
      expect(joined, hasLength(5));
    });
  });

  testWidgets(
    'Android header draws neighbouring icons as one pill of round-button '
    'height, each half its own button',
    (tester) async {
      final semantics = tester.ensureSemantics();
      final pressed = <String>[];
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: Stack(
            children: [
              FrostedAppBar(
                title: const Text('Messages'),
                actions: [
                  _icon('Messages options', () => pressed.add('options')),
                  const SizedBox(width: Grid.xs),
                  _icon('Search', () => pressed.add('search')),
                ],
              ),
            ],
          ),
        ),
      );
      final pill = find.byType(NavigationButtonGroup);
      expect(pill, findsOneWidget);
      expect(
        tester.getSize(pill),
        const Size(
          2 * androidNavigationActionSize,
          androidNavigationActionSize,
        ),
      );
      await tester.tap(find.byTooltip('Messages options'));
      await tester.tap(find.byTooltip('Search'));
      expect(pressed, ['options', 'search']);
      // Still two separate buttons to a screen reader.
      for (final label in ['Messages options', 'Search']) {
        expect(
          tester.getSemantics(find.byTooltip(label)),
          isSemantics(tooltip: label, isButton: true),
        );
      }
      semantics.dispose();
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );
}
