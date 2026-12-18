import 'package:buzz/shared/theme/expressive.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:buzz/shared/theme/app_colors.dart';
import 'package:buzz/shared/theme/app_theme.dart';
import 'package:buzz/shared/theme/buzz_tokens.dart';

void main() {
  testWidgets('Android basic dialogs use the Material scrim and surface', (
    tester,
  ) async {
    for (final theme in [AppTheme.light(), AppTheme.dark()]) {
      await tester.pumpWidget(
        MaterialApp(
          theme: theme,
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () => showDialog<void>(
                context: context,
                builder: (context) => AlertDialog(
                  title: const Text('Title'),
                  content: const Text('Body'),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(context),
                      child: const Text('Cancel'),
                    ),
                  ],
                ),
              ),
              child: const Text('Open'),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      final material = tester.widget<Material>(
        find
            .descendant(
              of: find.byType(Dialog),
              matching: find.byType(Material),
            )
            .first,
      );
      expect(material.color, theme.colorScheme.surfaceContainerHigh);
      expect(
        (material.shape! as RoundedRectangleBorder).borderRadius,
        BorderRadius.circular(28),
      );
      expect(
        ModalRoute.of(tester.element(find.text('Title')))!.barrierColor,
        theme.colorScheme.scrim.withValues(alpha: .32),
      );
      expect(
        DefaultTextStyle.of(tester.element(find.text('Title'))).style.fontSize,
        24,
      );
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(find.byType(Dialog), findsNothing);
    }
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  test('disables Material touch ripples in every app theme', () {
    expect(AppTheme.light().splashFactory, NoSplash.splashFactory);
    expect(AppTheme.dark().splashFactory, NoSplash.splashFactory);
  });

  test('uses Inter and the shared elevated popover treatment', () {
    final theme = AppTheme.light();
    final popupTheme = theme.popupMenuTheme;
    final shape = popupTheme.shape! as RoundedRectangleBorder;
    final side = shape.side;
    final tokens = theme.extension<BuzzTokens>()!;

    expect(popupTheme.textStyle?.fontFamily, 'Inter');
    expect(popupTheme.elevation, expressiveAndroid ? 3 : 8);
    expect(
      popupTheme.shadowColor,
      theme.colorScheme.shadow.withValues(alpha: 0.18),
    );
    expect(
      shape.borderRadius,
      BorderRadius.circular(expressiveAndroid ? 24 : Radii.popover),
    );
    expect(popupTheme.color, tokens.surfacePopover);
    if (expressiveAndroid) {
      expect(side, BorderSide.none);
    } else {
      expect(side.color, tokens.borderStandard);
      expect(side.width, 1);
    }
  });

  test('MenuAnchor menus take the popup surface in light and dark', () {
    for (final theme in [AppTheme.light(), AppTheme.dark()]) {
      final style = theme.menuTheme.style!;
      final tokens = theme.extension<BuzzTokens>()!;

      expect(style.backgroundColor?.resolve({}), tokens.surfacePopover);
      expect(style.shadowColor?.resolve({}), theme.popupMenuTheme.shadowColor);
      expect(style.elevation?.resolve({}), theme.popupMenuTheme.elevation);
    }
  });

  test('keeps inactive Huddle controls distinct in dark mode', () {
    final colors = AppTheme.dark().extension<AppColors>()!;

    expect(colors.huddleControlSurface, isNot(colors.huddleDrawerSurface));
    expect(
      (colors.huddleControlSurface.computeLuminance() -
              colors.huddleDrawerSurface.computeLuminance())
          .abs(),
      greaterThan(0.02),
    );
  });
}
