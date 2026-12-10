part of '../channel_detail_page_test.dart';

void hiddenTabTests() {
  testWidgets('a chat hidden behind another tab drops its huddle watch', (
    tester,
  ) async {
    final pane = ConversationPaneController();
    addTearDown(pane.dispose);
    final tabShown = ValueNotifier(true);
    addTearDown(tabShown.dispose);
    await tester.pumpWidget(
      _buildTestable(
        messages: const [],
        home: ValueListenableBuilder(
          valueListenable: tabShown,
          builder: (_, shown, _) => DuoToolbarScope(
            strip: null,
            active: shown,
            child: AdaptiveConversationDestination(
              controller: pane,
              child: const SizedBox.shrink(),
            ),
          ),
        ),
      ),
    );
    pane.open(_channelId, (_) => ChannelDetailPage(channel: _testChannel));
    await tester.pumpAndSettle();
    final container = ProviderScope.containerOf(
      tester.element(find.byType(ChannelDetailPage)),
    );
    expect(container.exists(huddleLifecycleProvider(_channelId)), isTrue);
    tabShown.value = false;
    await tester.pumpAndSettle();
    expect(find.byType(ChannelDetailPage, skipOffstage: false), findsOneWidget);
    expect(container.exists(huddleLifecycleProvider(_channelId)), isFalse);
    tabShown.value = true;
    await tester.pumpAndSettle();
    expect(container.exists(huddleLifecycleProvider(_channelId)), isTrue);
  });
}
