import 'package:buzz/shared/theme/theme.dart';
import 'package:buzz/shared/widgets/swipe_read_action.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  // The revealed label must fit the row it sits in: a 44dp Messages row, an
  // Activity-sized row, and larger text, without overflowing.
  for (final (rowHeight, textScale, labelShown) in [
    (44.0, 1.0, true),
    (44.0, 1.5, false),
    (72.0, 1.0, true),
    (72.0, 1.5, true),
  ]) {
    testWidgets('swipe label in a ${rowHeight}dp row at ${textScale}x text', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: TextScaler.linear(textScale)),
            child: child!,
          ),
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 360,
                height: rowHeight,
                child: SwipeReadAction(
                  isRead: false,
                  onMarkRead: () {},
                  onMarkUnread: () {},
                  child: const SizedBox.expand(
                    child: ColoredBox(color: Colors.white),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      final gesture = await tester.startGesture(
        tester.getCenter(find.byType(SwipeReadAction)),
      );
      for (var step = 1; step <= 12; step++) {
        await gesture.moveBy(
          const Offset(-10, 0),
          timeStamp: Duration(milliseconds: step * 50),
        );
        await tester.pump();
      }
      expect(tester.takeException(), isNull);
      expect(
        find.text('Mark as read'),
        labelShown ? findsOneWidget : findsNothing,
      );
      await gesture.up();
      await tester.pumpAndSettle();
    });
  }

  testWidgets('swiping a row closes the one already open', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: Column(
            children: [
              for (final id in ['first', 'second'])
                SizedBox(
                  width: 360,
                  height: 44,
                  child: SwipeReadAction(
                    key: ValueKey(id),
                    actionKey: ValueKey('$id-action'),
                    isRead: false,
                    onMarkRead: () {},
                    onMarkUnread: () {},
                    child: const SizedBox.expand(
                      child: ColoredBox(color: Colors.white),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
    // A short, slow swipe rests open on the action.
    Future<void> openRow(String id) async {
      final gesture = await tester.startGesture(
        tester.getCenter(find.byKey(ValueKey(id))),
      );
      for (var step = 1; step <= 10; step++) {
        await gesture.moveBy(
          const Offset(-10, 0),
          timeStamp: Duration(milliseconds: step * 50),
        );
        await tester.pump();
      }
      await gesture.up(timeStamp: const Duration(milliseconds: 1000));
      await tester.pumpAndSettle();
    }

    await openRow('first');
    expect(find.byKey(const ValueKey('first-action')), findsOneWidget);
    await openRow('second');
    expect(find.byKey(const ValueKey('second-action')), findsOneWidget);
    expect(find.byKey(const ValueKey('first-action')), findsNothing);
  });

  testWidgets('a swipe another row took over neither reopens nor commits', (
    tester,
  ) async {
    final marked = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: Column(
            children: [
              for (final id in ['first', 'second'])
                SizedBox(
                  width: 360,
                  height: 44,
                  child: SwipeReadAction(
                    key: ValueKey(id),
                    actionKey: ValueKey('$id-action'),
                    isRead: false,
                    onMarkRead: () => marked.add(id),
                    onMarkUnread: () {},
                    child: const SizedBox.expand(
                      child: ColoredBox(color: Colors.white),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
    Future<TestGesture> startSwipe(String id, int pointer) async {
      final gesture = await tester.startGesture(
        tester.getCenter(find.byKey(ValueKey(id))),
        pointer: pointer,
      );
      for (var step = 1; step <= 8; step++) {
        await gesture.moveBy(const Offset(-10, 0));
        await tester.pump();
      }
      return gesture;
    }

    final first = await startSwipe('first', 1);
    final second = await startSwipe('second', 2);
    // The first finger carries on far past the commit point and lets go.
    for (var step = 1; step <= 30; step++) {
      await first.moveBy(const Offset(-10, 0));
      await tester.pump();
    }
    await first.up();
    await tester.pumpAndSettle();
    expect(marked, isEmpty);
    expect(find.byKey(const ValueKey('first-action')), findsNothing);
    await second.up();
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('second-action')), findsOneWidget);
    expect(marked, isEmpty);
  });
}
