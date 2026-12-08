import 'package:buzz/shared/theme/theme.dart';
import 'package:buzz/shared/widgets/frosted_app_bar.dart';
import 'package:buzz/shared/widgets/frosted_scaffold.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

void main() {
  testWidgets(
    'portrait header keeps its title on the screen midpoint and filters full width',
    (tester) async {
      tester.view.physicalSize = const Size(669, 951);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      var viewportHeight = 951.0;
      late StateSetter resizeViewport;
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            theme: AppTheme.light(),
            home: StatefulBuilder(
              builder: (context, setState) {
                resizeViewport = setState;
                return MediaQuery(
                  data: MediaQueryData(
                    size: Size(669, viewportHeight),
                    padding: const EdgeInsets.only(top: 82),
                  ),
                  child: FrostedScaffold(
                    appBar: const FrostedAppBar(
                      title: Text('Messages'),
                      centerTitle: true,
                      alignWithStatusRegion: true,
                      actions: [
                        SizedBox(key: Key('action'), width: 44, height: 44),
                      ],
                      bottomHeight: 48,
                      bottom: SizedBox(key: Key('filters'), height: 48),
                    ),
                    body: ListView(children: const [SizedBox(height: 2000)]),
                  ),
                );
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final title = find.text('Messages');
      final action = find.byKey(const Key('action'));
      final header = tester.getCenter(title);
      final actionTop = tester.getTopLeft(action).dy;
      expect(header.dx, 334.5);
      expect(tester.getRect(action).right, lessThanOrEqualTo(669));
      expect(tester.getSize(find.byKey(const Key('filters'))).width, 669);
      // The title stays on the midpoint, clear of the status bar, while the
      // list scrolls beneath it and when a keyboard or pane resizes the view.
      expect(tester.getTopLeft(title).dy, greaterThanOrEqualTo(82));
      await tester.drag(find.byType(ListView), const Offset(0, -250));
      await tester.pumpAndSettle();
      expect(tester.getCenter(title), header);
      resizeViewport(() => viewportHeight = 600);
      await tester.pump();
      expect(tester.getCenter(title), header);
      expect(tester.getTopLeft(action).dy, actionTop);
      expect(tester.takeException(), isNull);
    },
  );
}
