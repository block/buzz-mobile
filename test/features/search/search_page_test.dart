import 'package:buzz/shared/widgets/duo_toolbar.dart';
import 'package:duo_kit/duo_kit.dart';
import 'package:buzz/shared/agents/owned_agent_directory.dart';
import 'package:buzz/shared/verified_profiles/verified_profile.dart';
import 'package:buzz/shared/verified_profiles/verified_profile_directory.dart';
import 'package:buzz/shared/hosted/organization_environment.dart';
import 'package:buzz/shared/hosted/hosted_environment.dart';
import 'package:buzz/shared/utils/string_utils.dart' show shortPubkey;
import 'package:buzz/shared/widgets/adaptive_conversation_pane.dart';
import 'package:buzz/shared/widgets/ios_navigation_bar.dart';
import 'package:buzz/shared/widgets/frosted_scaffold.dart';
import 'package:buzz/shared/widgets/frosted_app_bar.dart';
import 'package:buzz/shared/identity_archives/identity_archives.dart';
import 'package:buzz/shared/widgets/buzz_agent_icon.dart';
import 'package:buzz/features/channels/channel.dart';
import 'package:buzz/features/channels/channel_detail_page.dart';
import 'package:buzz/features/channels/channel_management_provider.dart';
import 'package:buzz/features/channels/compose_bar.dart';
import 'package:buzz/features/channels/channels_provider.dart';
import 'package:buzz/features/channels/message_content.dart';
import 'package:buzz/shared/widgets/avatar_image.dart';
import 'package:buzz/features/profile/profile_provider.dart';
import 'package:buzz/shared/profile/user_cache_provider.dart';
import 'package:buzz/shared/relay/relay.dart';
import 'package:buzz/shared/profile/user_profile.dart';
import 'package:buzz/features/search/recent_searches_provider.dart';
import 'package:buzz/features/search/search_page.dart';
import 'package:buzz/features/search/search_provider.dart';
import 'package:buzz/shared/theme/theme.dart';
import 'package:buzz/shared/mentions/agent_identity_provider.dart';
import 'package:buzz/shared/me/me_sync.dart';
import 'package:buzz/shared/widgets/concentric_sheet_surface.dart';
import 'package:buzz/shared/widgets/ios_glass_navigation_button.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers/widget_helpers.dart';

class _VerifiedPeople extends VerifiedProfilesNotifier {
  @override
  void track(Iterable<String> pubkeys) {}
  @override
  Map<String, VerifiedProfile> build() => {
    'a' * 64: const VerifiedProfile(
      displayName: 'rsmith',
      fullName: 'Robbie Smith',
      username: 'rsmith',
      issuerLabel: 'Example',
      verifiedAt: 1000,
      checked: true,
      multipleIssuers: false,
    ),
  };
}

void main() {
  SearchState mixedResults() => SearchState(
    query: 'Robbie',
    messageResults: [
      SearchHit(
        eventId: 'hit',
        content: 'Hello Robbie',
        kind: 9,
        pubkey: 'person',
        createdAt: 1735689600,
        score: 1,
      ),
    ],
    channelResults: [
      for (final solo in [false, true])
        Channel(
          id: solo ? 'chat' : 'channel',
          name: solo ? 'Robbie notes' : 'team-robbie',
          labels: solo ? const ['buzz.solo'] : const [],
          channelType: 'stream',
          visibility: 'private',
          description: '',
          createdBy: 'test',
          createdAt: DateTime(2025),
          memberCount: 2,
          isMember: true,
        ),
    ],
    userResults: const [DirectoryUser(pubkey: 'person', displayName: 'Robbie')],
  );

  for (final rail in [-76, 0, 76]) {
    testWidgets('Search filters span the screen and clear rail $rail', (
      tester,
    ) async {
      final width = rail == 0 ? 320.0 : 466.0;
      tester.view.physicalSize = Size(width, 678);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final left = rail < 0 ? 76.0 : 0.0;
      final right = rail > 0 ? 76.0 : 0.0;
      const page = SearchPage(embedded: true);
      await tester.pumpWidget(
        WidgetHelpers.testable(
          overrides: [
            searchProvider.overrideWith(
              () => _FakeSearchNotifier(mixedResults()),
            ),
            profileProvider.overrideWith(() => _FakeProfileNotifier()),
            channelsProvider.overrideWith(() => _FakeChannelsNotifier()),
          ],
          child: rail == 0
              ? page
              : DuoToolbarScope(
                  active: true,
                  contentInsets: EdgeInsets.only(left: left, right: right),
                  strip: FoldStrip(
                    side: rail < 0 ? FoldStripSide.left : FoldStripSide.right,
                    rect: Rect.fromLTWH(rail < 0 ? 0 : 390, 0, 76, 678),
                    topClearance: 100,
                    bottomClearance: 0,
                    isClearanceEstimated: false,
                  ),
                  child: page,
                ),
        ),
      );
      await tester.pumpAndSettle();
      final bar = find.byKey(const Key('search-header-filters'));
      final viewport = find.descendant(
        of: bar,
        matching: find.byType(SingleChildScrollView),
      );
      expect(tester.getRect(viewport).width, width);
      expect(
        tester.getTopLeft(find.byKey(const Key('filter-selection'))).dx,
        left + Grid.gutter,
      );
      final row = tester.getRect(
        find.byKey(const Key('search-person-row-person')),
      );
      expect(row.left, left);
      expect(row.right, width - right);
      await tester.drag(bar, const Offset(-550, 0));
      await tester.pumpAndSettle();
      final chats = find.descendant(of: bar, matching: find.text('Chats'));
      expect(
        tester.getTopRight(chats).dx,
        lessThanOrEqualTo(width - right - Grid.gutter),
      );
      expect(chats.hitTestable(), findsOneWidget);
    }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));
  }
  testWidgets('All ranks exact names first and Chats isolates Solo titles', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(900, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final state = mixedResults();
    final search = _FakeSearchNotifier(state);
    await tester.pumpWidget(
      WidgetHelpers.testable(
        overrides: [
          searchProvider.overrideWith(() => search),
          recentSearchesProvider.overrideWith(
            () => _FakeRecentSearchesNotifier(const []),
          ),
          profileProvider.overrideWith(() => _FakeProfileNotifier()),
          channelsProvider.overrideWith(() => _FakeChannelsNotifier()),
        ],
        child: const SearchPage(),
      ),
    );
    await tester.pumpAndSettle();
    double top(String key) =>
        tester.getTopLeft(find.byKey(Key('search-section-$key'))).dy;
    expect(top('people'), lessThan(top('chats')));
    expect(top('chats'), lessThan(top('channels')));
    expect(top('channels'), lessThan(top('messages')));
    await tester.tap(find.text('Chats').first);
    await tester.pumpAndSettle();
    expect(find.text('Robbie notes'), findsOneWidget);
    expect(find.text('team-robbie'), findsNothing);
    expect(find.byKey(const Key('search-section-people')), findsNothing);
    final bar = find.byKey(const Key('search-header-filters'));
    List<String?> labels() => tester
        .widgetList<Text>(find.descendant(of: bar, matching: find.byType(Text)))
        .map((text) => text.data)
        .toList();
    final before = labels();
    expect(before, containsAll(['Channels', 'People', 'Messages', 'Chats']));
    search.respond(
      SearchState(
        query: 'empty',
        isLoading: true,
        userResults: state.userResults,
      ),
    );
    await tester.pump();
    expect(labels(), ['All', 'People', 'Chats']);
    search.respond(
      SearchState(
        query: 'empty',
        isLoading: true,
        userResults: state.userResults,
        messageResults: state.messageResults,
      ),
    );
    await tester.pump();
    expect(labels(), ['All', 'People', 'Chats', 'Messages']);
    // A vanished category must not silently reselect itself on a later query.
    search.respond(const SearchState(query: 'empty'));
    await tester.pumpAndSettle();
    search.respond(state);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('search-section-people')), findsOneWidget);
    expect(find.text('Robbie notes'), findsOneWidget);
  });

  testWidgets('People and Agents filter separately with owner badges', (
    tester,
  ) async {
    final owner = 'a' * 64;
    final state = SearchState(
      query: 'test',
      userResults: const [
        DirectoryUser(pubkey: 'human', displayName: 'Human'),
        DirectoryUser(pubkey: 'private', displayName: 'Private', isAgent: true),
        DirectoryUser(pubkey: 'limited', displayName: 'Limited'),
        DirectoryUser(pubkey: 'unknown', displayName: 'Bot', isAgent: true),
      ],
    );
    await tester.pumpWidget(
      WidgetHelpers.testable(
        overrides: [
          ownedAgentDirectoryProvider.overrideWith(
            (ref) async => const [
              OwnedAgentDirectoryEntry(
                pubkey: 'mine',
                displayName: 'Test Scout',
              ),
            ],
          ),
          agentDirectoryProvider.overrideWith(
            (ref) async => const [
              AgentDirectoryEntry(
                pubkey: 'other',
                displayName: 'Test Helper',
                respondTo: 'anyone',
              ),
              AgentDirectoryEntry(pubkey: 'unknown', respondTo: 'anyone'),
              AgentDirectoryEntry(
                pubkey: 'limited',
                respondTo: 'allowlist',
                respondToAllowlist: ['test'],
              ),
            ],
          ),
          agentOwnersProvider.overrideWith((ref) async => {'other': owner}),
          verifiedProfilesProvider.overrideWith(_VerifiedPeople.new),
          searchProvider.overrideWith(() => _FakeSearchNotifier(state)),
          recentSearchesProvider.overrideWith(
            () => _FakeRecentSearchesNotifier(const []),
          ),
          profileProvider.overrideWith(() => _FakeProfileNotifier()),
          channelsProvider.overrideWith(() => _FakeChannelsNotifier()),
        ],
        child: const SearchPage(),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Private'), findsNothing);
    expect(find.text('Limited'), findsNothing);
    expect(find.text('Test Scout'), findsOneWidget);
    expect(find.text('Test Helper'), findsOneWidget);
    expect(find.text('Your agent'), findsOneWidget);
    expect(find.text('Robbie Smith’s agent'), findsOneWidget);
    for (final entry in {'mine': 'T', 'other': 'R'}.entries) {
      final badge = find.byKey(ValueKey('search-owner-avatar-${entry.key}'));
      final image = tester.widget<AvatarImage>(badge);
      expect(image.isAgent, isFalse);
      expect(image.radius, activityBadgeSize / 2);
      expect(
        find.descendant(of: badge, matching: find.text(entry.value)),
        findsOneWidget,
      );
      final agent = find.byKey(ValueKey('search-person-leading-${entry.key}'));
      final frame = tester.getRect(agent);
      final portrait = tester.getRect(badge);
      expect(portrait.right, frame.right + Grid.xxs);
      expect(portrait.bottom, frame.bottom + Grid.xxs);
      final row = tester.getRect(
        find.byKey(ValueKey('search-person-row-${entry.key}')),
      );
      expect(frame.center.dy, row.center.dy);
      expect(
        row.contains(portrait.inflate(activityBadgeGap).bottomRight),
        isTrue,
      );
      final subtitle = find.byKey(ValueKey('search-agent-owner-${entry.key}'));
      final title = find.byKey(ValueKey('search-person-title-${entry.key}'));
      expect(tester.getTopLeft(subtitle).dx, tester.getTopLeft(title).dx);
      expect(tester.widget<Text>(subtitle).maxLines, 1);
      expect(tester.widget<Text>(subtitle).overflow, TextOverflow.ellipsis);
    }
    for (final key in ['human', 'unknown']) {
      expect(find.byKey(ValueKey('search-owner-avatar-$key')), findsNothing);
    }
    expect(find.text('Agent'), findsOneWidget);
    expect(find.byKey(const Key('search-section-people')), findsOneWidget);
    expect(find.byKey(const Key('search-section-agents')), findsOneWidget);
    for (final label in ['Agents', 'People']) {
      final chip = find.descendant(
        of: find.byKey(const Key('search-header-filters')),
        matching: find.text(label),
      );
      await tester.ensureVisible(chip);
      await tester.tap(chip);
      await tester.pumpAndSettle();
      expect(
        find.text('Human'),
        label == 'People' ? findsOneWidget : findsNothing,
      );
      expect(
        find.text('Your agent'),
        label == 'Agents' ? findsOneWidget : findsNothing,
      );
    }
  });

  for (final query in ['Robbie', 'rsmith']) {
    testWidgets('People shows full name above username for $query', (
      tester,
    ) async {
      final key = 'a' * 64;
      final state = SearchState(
        query: query,
        channelResults: mixedResults().channelResults,
        userResults: [
          if (query != 'Robbie')
            DirectoryUser(pubkey: key, displayName: 'rsmith'),
        ],
        messageResults: const [],
      );
      await tester.pumpWidget(
        WidgetHelpers.testable(
          overrides: [
            verifiedProfilesProvider.overrideWith(_VerifiedPeople.new),
            searchProvider.overrideWith(() => _FakeSearchNotifier(state)),
            recentSearchesProvider.overrideWith(
              () => _FakeRecentSearchesNotifier(const []),
            ),
            profileProvider.overrideWith(() => _FakeProfileNotifier()),
            channelsProvider.overrideWith(() => _FakeChannelsNotifier()),
          ],
          child: const SearchPage(),
        ),
      );
      await tester.pumpAndSettle();
      if (query == 'Robbie') {
        expect(
          tester.getTopLeft(find.byKey(const Key('search-section-people'))).dy,
          lessThan(
            tester.getTopLeft(find.byKey(const Key('search-section-chats'))).dy,
          ),
        );
      }
      expect(
        tester.getCenter(find.text('Robbie Smith')).dy,
        lessThan(tester.getCenter(find.text('@rsmith')).dy),
      );
    });
  }

  testWidgets('expanded iOS Search keeps its header X below the top edge', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(951, 669);
    addTearDown(tester.view.reset);
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    await tester.pumpWidget(
      WidgetHelpers.testable(
        overrides: [
          searchProvider.overrideWith(
            () => _FakeSearchNotifier(const SearchState.initial()),
          ),
          recentSearchesProvider.overrideWith(
            () => _FakeRecentSearchesNotifier(const []),
          ),
          profileProvider.overrideWith(() => _FakeProfileNotifier()),
        ],
        child: const SearchPage(),
      ),
    );
    await tester.pumpAndSettle();
    final close = find.byKey(const Key('search-close'));
    final field = find.byKey(const Key('search-field-container'));
    expect(close, findsOneWidget);
    expect(tester.getRect(close).top, Grid.twelve);
    expect(tester.getRect(field).top, Grid.twelve);
    expect(tester.getRect(close).right, lessThan(tester.getRect(field).left));
    await tester.pumpWidget(const SizedBox());
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets(
    'Search Close survives result selection without overlapping detail actions',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(951, 669);
      tester.view.padding = const FakeViewPadding(right: 76);
      tester.view.viewPadding = tester.view.padding;
      addTearDown(tester.view.reset);
      final controller = ConversationPaneController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        WidgetHelpers.testable(
          overrides: [
            searchProvider.overrideWith(
              () => _FakeSearchNotifier(const SearchState.initial()),
            ),
            recentSearchesProvider.overrideWith(
              () => _FakeRecentSearchesNotifier(const []),
            ),
            profileProvider.overrideWith(() => _FakeProfileNotifier()),
          ],
          child: Builder(
            builder: (context) => TextButton(
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => AdaptiveConversationDestination(
                    controller: controller,
                    listToolbarSlots: 1,
                    child: const SearchPage(),
                  ),
                ),
              ),
              child: const Text('Open Search'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open Search'));
      await tester.pumpAndSettle();
      controller.open(
        'result',
        (_) => FrostedScaffold(
          appBar: FrostedAppBar(
            nativeTitle: 'Result',
            automaticallyImplyLeading: false,
            nativeActions: [
              IosNavigationAction(
                label: 'Result options',
                symbol: 'ellipsis',
                onPressed: () {},
              ),
            ],
          ),
          body: const Text('Selected result'),
        ),
      );
      await tester.pumpAndSettle();
      final close = find.byKey(const ValueKey('duo-toolbar-Close search'));
      final options = find.byKey(const ValueKey('duo-toolbar-Result options'));
      expect(close, findsOneWidget);
      expect(
        tester.getRect(close).bottom,
        lessThanOrEqualTo(tester.getRect(options).top),
      );
      tester
          .widget<IosNavigationBar>(
            find.descendant(of: close, matching: find.byType(IosNavigationBar)),
          )
          .leading!
          .onPressed!();
      await tester.pumpAndSettle();
      expect(find.text('Open Search'), findsOneWidget);
      expect(find.text('Selected result'), findsNothing);
      await tester.pumpWidget(const SizedBox());
      debugDefaultTargetPlatformOverride = null;
    },
  );

  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    for (final scale in [1.0, 2.0]) {
      testWidgets('search controls stay fixed on $platform at scale $scale', (
        tester,
      ) async {
        debugDefaultTargetPlatformOverride = platform;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        await tester.pumpWidget(
          WidgetHelpers.testable(
            overrides: [
              searchProvider.overrideWith(
                () => _FakeSearchNotifier(const SearchState.initial()),
              ),
              recentSearchesProvider.overrideWith(
                () => _FakeRecentSearchesNotifier(const []),
              ),
              profileProvider.overrideWith(() => _FakeProfileNotifier()),
            ],
            child: MediaQuery(
              data: MediaQueryData(
                textScaler: TextScaler.linear(scale),
                padding: const EdgeInsets.only(top: 59),
              ),
              child: const SearchPage(),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final field = find.byKey(const Key('search-field-container'));
        final filters = find.byKey(const Key('search-header-filters'));
        final close = find.byKey(const Key('search-close'));
        final fieldRect = tester.getRect(field);
        final filtersRect = tester.getRect(filters);
        expect(
          find.descendant(of: field, matching: find.text('Search')),
          findsOneWidget,
        );
        expect(find.text('Cancel'), findsNothing);
        expect(fieldRect.top, greaterThanOrEqualTo(59));
        expect(tester.getRect(close).right, lessThan(fieldRect.left));
        expect(tester.getSize(close), const Size(48, 48));
        expect(find.text('Agents'), findsNothing);
        final input = tester.element(find.byType(TextField));
        await tester.tap(find.byType(TextField));
        await tester.pumpAndSettle();
        expect(tester.getRect(field), fieldRect);
        expect(tester.getRect(filters), filtersRect);
        expect(tester.element(find.byType(TextField)), same(input));
        expect(
          tester.widget<TextField>(find.byType(TextField)).focusNode!.hasFocus,
          isTrue,
        );
        await tester.enterText(find.byType(TextField), 'design');
        expect(find.text('Channels'), findsNothing);
        await tester.pumpAndSettle();
        expect(tester.getRect(field), fieldRect);
        expect(tester.getRect(filters), filtersRect);
        expect(
          tester
              .widget<ConcentricSheetSurface>(
                find.byType(ConcentricSheetSurface),
              )
              .usesGlass,
          isTrue,
        );
        expect(
          find.byType(IosGlassNavigationButton),
          platform == TargetPlatform.iOS ? findsOneWidget : findsNothing,
        );
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
        debugDefaultTargetPlatformOverride = null;
      });
    }
  }

  testWidgets('a person result opens their DM without waiting on Solo', (
    tester,
  ) async {
    final dm = Channel(
      id: 'dm-maya',
      name: 'Maya',
      channelType: 'dm',
      visibility: 'private',
      description: '',
      memberCount: 2,
      createdBy: 'test',
      createdAt: DateTime(2025),
      isMember: true,
    );
    final opened = <List<String>>[];
    final waits = <bool>[];
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    await tester.pumpWidget(
      WidgetHelpers.testable(
        overrides: [
          searchProvider.overrideWith(
            () => _FakeSearchNotifier(
              const SearchState(
                query: 'maya',
                userResults: [
                  DirectoryUser(pubkey: 'maya', displayName: 'Maya'),
                ],
              ),
            ),
          ),
          recentSearchesProvider.overrideWith(
            () => _FakeRecentSearchesNotifier(const []),
          ),
          profileProvider.overrideWith(() => _FakeProfileNotifier()),
          channelsProvider.overrideWith(() => _FakeChannelsNotifier()),
          channelActionsProvider.overrideWith(
            (ref) => _FakeDmActions(dm, opened, waits),
          ),
          savedPrefsProvider.overrideWithValue(prefs),
          // Solo organization is still loading.
          meGroupsProvider.overrideWith((ref) => const Stream.empty()),
        ],
        child: const SearchPage(),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('search-person-row-maya')));
    await tester.pump();
    await tester.pump();

    expect(opened, [
      ['maya'],
    ]);
    // The page opens at once instead of waiting on the full channel list.
    expect(waits, [false]);
    final page = tester.widget<ChannelDetailPage>(
      find.byType(ChannelDetailPage),
    );
    expect(page.channel.id, dm.id);
    // The DM is usable at once, not a placement spinner.
    expect(find.byType(ComposeBar), findsOneWidget);
  });

  testWidgets('iOS sliding filter press selects Channels and filters results', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final state = SearchState(
      query: 'design',
      channelResults: [
        Channel(
          id: 'design',
          name: 'design',
          channelType: 'stream',
          visibility: 'open',
          description: 'Design discussion',
          memberCount: 4,
          createdBy: 'test',
          createdAt: DateTime(2025),
          isMember: true,
        ),
      ],
      userResults: const [DirectoryUser(pubkey: 'maya', displayName: 'Maya')],
    );
    await tester.pumpWidget(
      WidgetHelpers.testable(
        overrides: [
          searchProvider.overrideWith(() => _FakeSearchNotifier(state)),
          recentSearchesProvider.overrideWith(
            () => _FakeRecentSearchesNotifier(const []),
          ),
          profileProvider.overrideWith(() => _FakeProfileNotifier()),
          channelsProvider.overrideWith(() => _FakeChannelsNotifier()),
        ],
        child: const SearchPage(),
      ),
    );
    await tester.pumpAndSettle();
    final channel = find.byKey(const ValueKey('search-channel-row-design'));
    final person = find.byKey(const ValueKey('search-person-row-maya'));
    expect(channel, findsOneWidget);
    expect(person, findsOneWidget);
    expect(find.text('Agents'), findsNothing);
    expect(find.text('Chats'), findsNothing);
    expect(find.text('Messages'), findsNothing);
    final clicks = <Object?>[];
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'HapticFeedback.vibrate') clicks.add(call.arguments);
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    final pill = find.byKey(const ValueKey('filter-selection'));
    expect(
      tester.getRect(pill).contains(tester.getCenter(find.text('All'))),
      isTrue,
    );
    await tester.tap(find.text('Channels').first);
    await tester.pumpAndSettle();
    expect(
      tester
          .getRect(pill)
          .contains(tester.getCenter(find.text('Channels').first)),
      isTrue,
    );
    expect(channel, findsOneWidget);
    await tester.tap(find.text('Channels').first);
    await tester.pumpAndSettle();
    expect(clicks, ['HapticFeedbackType.selectionClick']);
    expect(person, findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('opening search focuses the field; X dismisses it', (
    tester,
  ) async {
    await tester.pumpWidget(
      WidgetHelpers.testable(
        overrides: [
          searchProvider.overrideWith(
            () => _FakeSearchNotifier(const SearchState.initial()),
          ),
          recentSearchesProvider.overrideWith(
            () => _FakeRecentSearchesNotifier(const []),
          ),
          profileProvider.overrideWith(() => _FakeProfileNotifier()),
        ],
        child: Builder(
          builder: (context) => TextButton(
            onPressed: () => Navigator.of(
              context,
            ).push(MaterialPageRoute<void>(builder: (_) => const SearchPage())),
            child: const Text('Open search'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open search'));
    await tester.pumpAndSettle();
    final field = tester.widget<TextField>(find.byType(TextField));
    expect(field.focusNode!.hasFocus, isTrue);
    expect(tester.testTextInput.isVisible, isTrue);
    await tester.enterText(find.byType(TextField), 'draft');
    await tester.tap(find.byTooltip('Close search'));
    await tester.pumpAndSettle();
    expect(find.byType(SearchPage), findsNothing);
    expect(find.text('Open search'), findsOneWidget);
  });

  testWidgets('Android Search centers the magnifier in a field-height square', (
    tester,
  ) async {
    await tester.pumpWidget(
      WidgetHelpers.testable(
        overrides: [
          searchProvider.overrideWith(
            () => _FakeSearchNotifier(const SearchState.initial()),
          ),
          recentSearchesProvider.overrideWith(
            () => _FakeRecentSearchesNotifier(const ['design']),
          ),
          profileProvider.overrideWith(() => _FakeProfileNotifier()),
        ],
        child: const SearchPage(embedded: true),
      ),
    );
    await tester.pumpAndSettle();
    final field = tester.getRect(
      find.byKey(const Key('search-field-container')),
    );
    final icon = tester.getCenter(find.byKey(const Key('search-moving-icon')));
    final slot = tester.getRect(find.byKey(const Key('search-leading-slot')));
    expect(slot.size, Size.square(field.height));
    expect(slot.left, field.left);
    expect(icon, slot.center);
    expect(icon.dy, field.center.dy);
    expect(tester.getCenter(find.text('Search').first).dy, closeTo(icon.dy, 2));
    expect(
      tester.getRect(find.text('Search').first).left,
      closeTo(slot.right, .01),
    );
    final input = find.byKey(const Key('search-field'));
    final box = find.byKey(const Key('search-field-container'));
    await tester.tap(input);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 110));
    expect(
      tester.getSize(box).width,
      inExclusiveRange(field.width - field.height, field.width),
    );
    await tester.pumpAndSettle();
    await tester.enterText(input, 'design');
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Clear search'));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(input).controller!.text, isEmpty);
    await tester.tap(find.byTooltip('Dismiss keyboard'));
    await tester.pumpAndSettle();
    expect(tester.getRect(box), field);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('iPhone Search aligns with the Messages toolbar and chips', (
    tester,
  ) async {
    final search = _FakeSearchNotifier(const SearchState.initial());
    await tester.pumpWidget(
      WidgetHelpers.testable(
        overrides: [
          searchProvider.overrideWith(() => search),
          recentSearchesProvider.overrideWith(
            () => _FakeRecentSearchesNotifier([
              'design',
              'travel',
              for (var i = 0; i < 15; i++) 'query $i',
            ]),
          ),
          profileProvider.overrideWith(() => _FakeProfileNotifier()),
        ],
        child: const SearchPage(embedded: true),
      ),
    );
    await tester.pumpAndSettle();
    final field = tester.getRect(
      find.byKey(const Key('search-field-container')),
    );
    final icon = tester.getCenter(find.byKey(const Key('search-moving-icon')));
    final filters = find.byKey(const Key('search-header-filters'));
    expect(filters, findsNothing);
    final surface = find.byType(IosNavigationBar);
    final initialSurface = tester.getRect(surface);
    final idle = tester.getTopLeft(find.text('Recently searched'));
    await tester.tap(find.byKey(const Key('search-field')));
    await tester.pump();
    await tester.pumpAndSettle();
    expect(filters, findsNothing);
    expect(tester.getTopLeft(find.text('Recently searched')), idle);
    for (final key in ['search-section-divider', 'search-result-divider']) {
      expect(
        tester.widget<Divider>(find.byKey(Key(key)).first).indent,
        Grid.gutter,
      );
    }
    final recent = find.byKey(const Key('recent-searches-heading'));

    expect(
      tester.getTopLeft(find.text('design')).dx,
      tester.getTopLeft(recent).dx,
    );
    expect(
      tester.widget<Text>(recent).style,
      navigationBucketHeadingStyle(tester.element(recent)),
    );
    expect(
      tester.widget<Text>(find.text('Clear')).style?.fontSize,
      navigationSectionTextStyle.fontSize,
    );
    expect(field.left, Grid.gutter);
    expect(field.height, 44);
    expect(icon, Offset(field.left + 22, field.center.dy));

    final focus = tester.widget<TextField>(find.byType(TextField)).focusNode!;
    expect(focus.hasFocus, isTrue);
    await tester.drag(
      find.byKey(const Key('recent-searches-list')),
      const Offset(0, 72),
    );
    await tester.pumpAndSettle();
    expect(focus.hasFocus, isTrue);
    expect(filters, findsNothing);
    expect(tester.getTopLeft(recent), idle);
    final list = find.byKey(const Key('recent-searches-list'));
    final depth = IosNavigationScrollScope.maybeOf(tester.element(list))!;
    expect(depth.value, 0);
    expect(tester.getTopLeft(list).dy, lessThanOrEqualTo(field.top));
    await tester.drag(list, const Offset(0, -72));
    await tester.pumpAndSettle();
    expect(focus.hasFocus, isFalse);
    expect(depth.value, greaterThan(0));
    expect(tester.getTopLeft(recent).dy, closeTo(idle.dy - depth.value, .01));
    expect(
      tester.getRect(find.byKey(const Key('search-field-container'))),
      field,
    );
    await tester.enterText(find.byType(TextField), 'design');
    await tester.pumpAndSettle();
    expect(filters, findsNothing);
    search.respond(
      const SearchState(
        query: 'design',
        isLoading: true,
        userResults: [DirectoryUser(pubkey: 'maya', displayName: 'Maya')],
      ),
    );
    await tester.pump();
    expect(find.text('Maya'), findsOneWidget);
    final start = tester.getTopLeft(
      find.byKey(const Key('search-section-divider')).first,
    );
    var previous = start.dy;
    var midway = start;
    for (var frame = 1; frame <= 20; frame++) {
      await tester.pump(const Duration(milliseconds: 6));
      final y = tester
          .getTopLeft(find.byKey(const Key('search-section-divider')).first)
          .dy;
      if (frame == 10) midway = Offset(start.dx, y);
      final edge = tester.getRect(surface);
      expect(edge.size, initialSurface.size);
      expect(edge, initialSurface);
      expect(y, greaterThanOrEqualTo(previous));
      expect(
        tester.getRect(find.byKey(const Key('search-field-container'))),
        field,
      );
      previous = y;
    }
    final end = tester.getTopLeft(
      find.byKey(const Key('search-section-divider')).first,
    );
    expect(end.dy, greaterThan(start.dy));
    expect(
      (midway.dy - start.dy) / (end.dy - start.dy),
      closeTo(Curves.easeOut.transform(.5), .01),
    );
    await tester.pump(const Duration(milliseconds: 50));
    expect(
      tester.getTopLeft(find.byKey(const Key('search-section-divider')).first),
      end,
    );
    expect(
      find.descendant(of: filters, matching: find.text('People')),
      findsOneWidget,
    );
    final chips = tester.getRect(
      find.byKey(const Key('search-header-filters')),
    );
    expect(chips.center.dy - field.center.dy, 66);
    search.respond(
      SearchState(
        query: 'design',
        userResults: [
          for (var i = 0; i < 8; i++)
            DirectoryUser(pubkey: 'user$i', displayName: 'Person $i'),
          for (var i = 0; i < 8; i++)
            DirectoryUser(
              pubkey: 'bot$i',
              displayName: 'Agent $i',
              isAgent: true,
            ),
        ],
      ),
    );
    await tester.pumpAndSettle();
    final results = find.byKey(const Key('search-results-list'));
    expect(focus.hasFocus, isTrue);
    await tester.drag(results, const Offset(0, -120));
    expect(focus.hasFocus, isFalse);
    await tester.pumpAndSettle();
    expect(tester.getBottomLeft(filters).dy, lessThan(field.bottom));
    expect(tester.getRect(surface), initialSurface);
    await tester.drag(results, const Offset(0, 200));
    await tester.pumpAndSettle();
    expect(tester.getRect(filters), chips);
    await tester.enterText(find.byType(TextField), 'designs');
    await tester.pumpAndSettle();
    expect(filters, findsNothing);
    await tester.enterText(find.byType(TextField), '');
    await tester.pumpAndSettle();
    expect(filters, findsNothing);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('reselecting Search restores input focus without moving tabs', (
    tester,
  ) async {
    final reselection = ValueNotifier(0);
    addTearDown(reselection.dispose);
    await tester.pumpWidget(
      WidgetHelpers.testable(
        overrides: [
          searchProvider.overrideWith(
            () => _FakeSearchNotifier(const SearchState.initial()),
          ),
          recentSearchesProvider.overrideWith(
            () => _FakeRecentSearchesNotifier(const []),
          ),
          profileProvider.overrideWith(() => _FakeProfileNotifier()),
        ],
        child: SearchPage(tabReselection: reselection),
      ),
    );
    await tester.pumpAndSettle();
    final filters = tester.getRect(
      find.byKey(const Key('search-header-filters')),
    );
    reselection.value++;
    await tester.pumpAndSettle();
    final focus = tester.widget<TextField>(find.byType(TextField)).focusNode!;
    expect(focus.hasFocus, isTrue);
    reselection.value++;
    focus.unfocus();
    await tester.pumpAndSettle();
    expect(focus.hasFocus, isTrue);
    expect(
      tester.getRect(find.byKey(const Key('search-header-filters'))),
      filters,
    );
  });

  testWidgets('only submitted queries are added to recent searches', (
    tester,
  ) async {
    await tester.pumpWidget(
      WidgetHelpers.testable(
        overrides: [
          searchProvider.overrideWith(
            () => _FakeSearchNotifier(const SearchState.initial()),
          ),
          recentSearchesProvider.overrideWith(
            () => _FakeRecentSearchesNotifier(const []),
          ),
          profileProvider.overrideWith(() => _FakeProfileNotifier()),
        ],
        child: const SearchPage(),
      ),
    );
    await tester.pumpAndSettle();

    final searchField = find.byKey(const Key('search-field'));
    await tester.tap(searchField);
    await tester.pumpAndSettle();
    await tester.enterText(searchField, 'draft');
    await tester.enterText(find.byKey(const Key('search-field')), '');
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('recent-searches-list')), findsNothing);

    await tester.tap(searchField);
    await tester.pumpAndSettle();
    await tester.enterText(searchField, 'design systems');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('search-close')), findsOneWidget);
    // Submission dismisses editing immediately. Reopen before clearing.
    await tester.tap(searchField);
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('search-field')), '');
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('recent-searches-list')), findsOneWidget);
    expect(find.text('design systems'), findsOneWidget);
  });

  testWidgets('recent searches can be rerun and cleared', (tester) async {
    await tester.pumpWidget(
      WidgetHelpers.testable(
        overrides: [
          searchProvider.overrideWith(
            () => _FakeSearchNotifier(const SearchState.initial()),
          ),
          recentSearchesProvider.overrideWith(
            () => _FakeRecentSearchesNotifier(const [
              'design systems',
              'launch plan',
            ]),
          ),
          profileProvider.overrideWith(() => _FakeProfileNotifier()),
        ],
        child: const SearchPage(),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('recent-searches-list')), findsOneWidget);
    expect(find.text('Recently searched'), findsOneWidget);
    expect(find.text('design systems'), findsOneWidget);
    expect(find.text('launch plan'), findsOneWidget);
    expect(
      tester.getSize(find.byKey(const ValueKey('recent-search-0'))).height,
      greaterThanOrEqualTo(Grid.xl),
    );
    expect(
      tester.getSize(find.byKey(const ValueKey('recent-search-1'))).height,
      greaterThanOrEqualTo(Grid.xl),
    );

    await tester.tap(find.byKey(const ValueKey('recent-search-1')));
    await tester.pumpAndSettle();

    final searchField = find.byKey(const Key('search-field'));
    final input = tester.widget<TextField>(searchField);
    expect(input.controller?.text, 'launch plan');
    expect(input.focusNode?.hasFocus, isTrue);
    expect(find.text("No results for 'launch plan'"), findsOneWidget);

    await tester.enterText(find.byKey(const Key('search-field')), '');
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('recent-search-0')), findsOneWidget);
    expect(find.text('launch plan'), findsOneWidget);

    await tester.tap(find.byKey(const Key('clear-recent-searches')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('recent-searches-list')), findsNothing);
    expect(
      find.descendant(
        of: find.byKey(const Key('search-empty-state')),
        matching: find.text('Search messages, channels, and people'),
      ),
      findsOneWidget,
    );
  });

  testWidgets('keeps recent searches scrollable above the keyboard', (
    tester,
  ) async {
    const keyboardInset = 300.0;
    const footerClearance = 102.0;

    await tester.pumpWidget(
      WidgetHelpers.testable(
        overrides: [
          searchProvider.overrideWith(
            () => _FakeSearchNotifier(const SearchState.initial()),
          ),
          recentSearchesProvider.overrideWith(
            () => _FakeRecentSearchesNotifier(const [
              'design systems',
              'launch plan',
            ]),
          ),
          profileProvider.overrideWith(() => _FakeProfileNotifier()),
        ],
        child: Builder(
          builder: (context) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              padding: const EdgeInsets.only(bottom: footerClearance),
              viewInsets: const EdgeInsets.only(bottom: keyboardInset),
            ),
            child: const SearchPage(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('search-field')));
    await tester.pumpAndSettle();

    final recentSearches = tester.widget<ListView>(
      find.byKey(const Key('recent-searches-list')),
    );
    final padding = recentSearches.padding! as EdgeInsets;

    expect(padding.bottom, Grid.xl + footerClearance + keyboardInset);
  });

  testWidgets('keeps search results scrollable above the keyboard', (
    tester,
  ) async {
    const keyboardInset = 300.0;
    const footerClearance = 102.0;
    final state = SearchState(
      query: 'general',
      channelResults: [
        Channel(
          id: 'general',
          name: 'general',
          channelType: 'stream',
          visibility: 'open',
          description: 'General discussion',
          createdBy: 'test',
          createdAt: DateTime(2025),
          memberCount: 1,
          isMember: true,
        ),
      ],
    );

    await tester.pumpWidget(
      WidgetHelpers.testable(
        overrides: [
          searchProvider.overrideWith(() => _FakeSearchNotifier(state)),
          recentSearchesProvider.overrideWith(
            () => _FakeRecentSearchesNotifier(const []),
          ),
          profileProvider.overrideWith(() => _FakeProfileNotifier()),
        ],
        child: Builder(
          builder: (context) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              padding: const EdgeInsets.only(bottom: footerClearance),
              viewInsets: const EdgeInsets.only(bottom: keyboardInset),
            ),
            child: const SearchPage(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final resultsPadding = tester.widget<SliverPadding>(
      find.descendant(
        of: find.byKey(const Key('search-results-list')),
        matching: find.byType(SliverPadding),
      ),
    );
    final padding = resultsPadding.padding as EdgeInsets;

    expect(padding.bottom, Grid.xl + footerClearance + keyboardInset);

    final focus = tester.widget<TextField>(find.byType(TextField)).focusNode!;
    expect(focus.hasFocus, isTrue);
    await tester.drag(
      find.byKey(const Key('search-results-list')),
      const Offset(0, -72),
    );
    await tester.pumpAndSettle();
    expect(focus.hasFocus, isFalse);
    expect(find.textContaining('general'), findsWidgets);
  });

  // The message quotes the query in full: one that fits a line in the test
  // font, a public key with no space to break at, and a paste taller than the
  // space above the keyboard.
  for (final (name, query) in [
    ('a short query', 'zz'),
    ('a long unbroken query', 'npub1${'q' * 57}'),
    ('a pasted unbroken query', 'x' * 900),
  ]) {
    testWidgets('keeps no-results feedback for $name inside the gutters and '
        'above the keyboard', (tester) async {
      const keyboardInset = 300.0;
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        WidgetHelpers.testable(
          overrides: [
            searchProvider.overrideWith(
              () => _FakeSearchNotifier(SearchState(query: query)),
            ),
            recentSearchesProvider.overrideWith(
              () => _FakeRecentSearchesNotifier(const []),
            ),
            profileProvider.overrideWith(() => _FakeProfileNotifier()),
          ],
          child: Builder(
            builder: (context) => MediaQuery(
              data: MediaQuery.of(context).copyWith(
                viewInsets: const EdgeInsets.only(bottom: keyboardInset),
              ),
              child: const SearchPage(),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final noResults = find.byKey(const Key('search-no-results-state'));
      final text = "No results for '$query'";
      final message = find.text(text);
      const width = 320.0;
      final keyboardTop =
          tester.view.physicalSize.height / tester.view.devicePixelRatio -
          keyboardInset;

      expect(noResults, findsOneWidget);
      final rect = tester.getRect(message);
      expect(rect.left, greaterThanOrEqualTo(Grid.gutter));
      expect(rect.right, lessThanOrEqualTo(width - Grid.gutter));
      expect(rect.center.dx, width / 2);

      // Every line is centred, the last and shortest included.
      final paragraph = tester.renderObject<RenderParagraph>(
        find.descendant(of: message, matching: find.byType(RichText)),
      );
      final lines = paragraph.getBoxesForSelection(
        TextSelection(baseOffset: 0, extentOffset: text.length),
      );
      expect(lines, isNotEmpty);
      for (final line in lines) {
        expect(
          (line.left + line.right) / 2,
          closeTo(paragraph.size.width / 2, 0.01),
        );
      }

      // No line is cut off: the text is laid out at its full height, and
      // what does not fit above the keyboard scrolls into view.
      expect(
        paragraph.size.height,
        paragraph.getMaxIntrinsicHeight(paragraph.size.width),
      );
      final space = Rect.fromLTRB(
        0,
        tester.getRect(noResults).top,
        width,
        keyboardTop,
      );
      if (rect.height < space.height) {
        expect(rect.center.dy, space.center.dy);
      } else {
        expect(rect.top, greaterThan(space.top));
        await tester.dragFrom(space.center, Offset(0, -rect.height));
        await tester.pumpAndSettle();
      }
      expect(tester.getRect(message).bottom, lessThan(keyboardTop));
      expect(tester.takeException(), isNull);
    });
  }

  // With the keyboard down, a paste too tall for the body scrolls clear of
  // the bottom safe area (a three-button navigation bar here), which the
  // page's SafeArea leaves to the body.
  testWidgets('scrolls a long no-results message clear of the bottom safe '
      'area with the keyboard down', (tester) async {
    const safeBottom = 48.0;
    final query = 'x' * 900;
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      WidgetHelpers.testable(
        overrides: [
          searchProvider.overrideWith(
            () => _FakeSearchNotifier(SearchState(query: query)),
          ),
          recentSearchesProvider.overrideWith(
            () => _FakeRecentSearchesNotifier(const []),
          ),
          profileProvider.overrideWith(() => _FakeProfileNotifier()),
        ],
        child: Builder(
          builder: (context) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              padding: const EdgeInsets.only(bottom: safeBottom),
              viewPadding: const EdgeInsets.only(bottom: safeBottom),
            ),
            child: const SearchPage(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final noResults = find.byKey(const Key('search-no-results-state'));
    final message = find.text("No results for '$query'");
    const safeTop = 640.0 - safeBottom;

    expect(noResults, findsOneWidget);
    final rect = tester.getRect(message);
    expect(rect.bottom, greaterThan(safeTop));

    // Start above the safe area: a drag inside the padding doesn't scroll.
    final stateTop = tester.getRect(noResults).top;
    await tester.dragFrom(
      Offset(180, (stateTop + safeTop) / 2),
      Offset(0, -rect.height),
    );
    await tester.pumpAndSettle();

    expect(tester.getRect(message).bottom, lessThanOrEqualTo(safeTop));
    expect(tester.takeException(), isNull);
  });

  // Search opens with the keyboard up. The prompt (the icon and the text
  // under it) and the failed channel search notice are centred in the body
  // the keyboard leaves visible, and scroll when a small screen and a large
  // text size leave them too little room.
  const failedSearch = SearchState(query: 'zz', channelSearchFailed: true);
  for (final (name, state, size, keyboardInset, scale) in [
    (
      'the prompt with the keyboard down',
      SearchState.initial(),
      Size(390, 844),
      0.0,
      1.0,
    ),
    (
      'the prompt with the keyboard up',
      SearchState.initial(),
      Size(390, 844),
      336.0,
      1.0,
    ),
    (
      'the prompt at a large text size on a small screen',
      SearchState.initial(),
      Size(320, 568),
      300.0,
      3.0,
    ),
    (
      'the failed channel search with the keyboard up',
      failedSearch,
      Size(390, 844),
      336.0,
      1.0,
    ),
    (
      'the failed channel search at a large text size on a small screen',
      failedSearch,
      Size(320, 568),
      300.0,
      2.0,
    ),
  ]) {
    testWidgets('centres $name above the keyboard', (tester) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        WidgetHelpers.testable(
          overrides: [
            searchProvider.overrideWith(() => _FakeSearchNotifier(state)),
            recentSearchesProvider.overrideWith(
              () => _FakeRecentSearchesNotifier(const []),
            ),
            profileProvider.overrideWith(() => _FakeProfileNotifier()),
          ],
          child: Builder(
            builder: (context) => MediaQuery(
              data: MediaQuery.of(context).copyWith(
                textScaler: TextScaler.linear(scale),
                viewInsets: EdgeInsets.only(bottom: keyboardInset),
              ),
              child: const SearchPage(),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // The first and last things each state shows.
      final Finder first;
      final Finder last;
      if (state.query.isEmpty) {
        final prompt = find.byKey(const Key('search-empty-state'));
        first = find.ancestor(
          of: find.descendant(of: prompt, matching: find.byType(Icon)),
          matching: find.byType(Container),
        );
        last = find.descendant(
          of: prompt,
          matching: find.text('Search messages, channels, and people'),
        );
      } else {
        first = find.text("Open channel search couldn't finish.");
        last = find.widgetWithText(TextButton, 'Retry channels');
      }
      expect(first, findsOneWidget);
      expect(last, findsOneWidget);

      // The body under the filter chips, down to the keyboard, or to the
      // bottom of the screen when the keyboard is down.
      final keyboardTop = size.height - keyboardInset;
      final filters = find.byKey(const ValueKey('search-header-filters'));
      final space = Rect.fromLTRB(
        0,
        tester.getRect(filters).bottom + Grid.xxs,
        size.width,
        keyboardTop,
      );

      final whole = tester.getRect(first).expandToInclude(tester.getRect(last));
      expect(whole.top, greaterThanOrEqualTo(space.top));
      if (whole.height < space.height) {
        expect(whole.bottom, lessThanOrEqualTo(keyboardTop));
        expect(whole.center.dy, closeTo(space.center.dy, 0.01));
        expect(whole.center.dx, closeTo(size.width / 2, 0.01));
      } else {
        // Too tall to fit: nothing is squeezed or cut off, and a drag brings
        // the end above the keyboard.
        expect(tester.getRect(last).bottom, greaterThan(keyboardTop));
        await tester.dragFrom(space.center, Offset(0, -whole.height));
        await tester.pumpAndSettle();
      }
      expect(tester.getRect(last).bottom, lessThanOrEqualTo(keyboardTop));
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
    'same-name people results get distinct labels',
    (tester) async {
      final first = 'a' * 64, second = 'b' * 64, archived = 'c' * 64;
      // Tall enough that every row is built.
      tester.view.physicalSize = const Size(800, 4000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final state = SearchState(
        query: 'scout',
        channelResults: const [],
        userResults: [
          DirectoryUser(pubkey: archived, displayName: 'Scout'),
          DirectoryUser(pubkey: first, displayName: 'Scout'),
          DirectoryUser(pubkey: second, displayName: 'Scout'),
          for (var i = 0; i < 8; i++)
            DirectoryUser(pubkey: '$i' * 64, displayName: 'Scout fan $i'),
        ],
        messageResults: const [],
      );
      await tester.pumpWidget(
        WidgetHelpers.testable(
          overrides: [
            relayConfigProvider.overrideWith(_SearchRelayConfig.new),
            searchProvider.overrideWith(() => _FakeSearchNotifier(state)),
            recentSearchesProvider.overrideWith(
              () => _FakeRecentSearchesNotifier(const []),
            ),
            profileProvider.overrideWith(() => _FakeProfileNotifier()),
            channelsProvider.overrideWith(() => _FakeChannelsNotifier()),
            userCacheProvider.overrideWith(
              () => _FakeUserCacheNotifier(
                UserProfile(pubkey: first, displayName: 'Scout'),
              ),
            ),
            identityArchivesProvider.overrideWith((ref) async => {archived}),
          ],
          child: const SearchPage(),
        ),
      );
      await tester.pumpAndSettle();

      String title(String pubkey) => tester
          .widget<Text>(find.byKey(ValueKey('search-person-title-$pubkey')))
          .data!;
      expect(
        find.text(shortPubkey(first)),
        HostedEnvironment.requiresAuth('search.example.org') ||
                OrganizationEnvironment.protects(
                  Uri.parse('https://search.example.org'),
                )
            ? findsNothing
            : findsOneWidget,
      );
      expect(title(first), isNot(title(second)));
      expect(title(first), isNot('Scout'));
      // An archived person is left out, and does not take a live person's
      // place among the eight rows shown.
      final rows = find.byWidgetPredicate(
        (widget) =>
            widget.key is ValueKey<String> &&
            (widget.key! as ValueKey<String>).value.startsWith(
              'search-person-row-',
            ),
      );
      expect(find.byKey(ValueKey('search-person-row-$archived')), findsNothing);
      expect(rows, findsNWidgets(searchPeopleShown));
      final dividers = find.byKey(const Key('search-result-divider'));
      if (defaultTargetPlatform == TargetPlatform.android) {
        expect(dividers, findsNothing);
      } else {
        final top = find.byKey(const Key('search-section-divider'));
        expect(tester.widget<Divider>(top).indent, Grid.gutter);
        expect(tester.getBottomLeft(top).dy, tester.getTopLeft(rows.first).dy);
        expect(dividers, findsNWidgets(searchPeopleShown - 1));
        final firstTitle = find.byKey(ValueKey('search-person-title-$first'));
        expect(
          tester.widget<Divider>(dividers.first).indent,
          tester.getTopLeft(firstTitle).dx,
        );
        expect(
          tester.getTopLeft(dividers.first).dy,
          tester.getBottomLeft(rows.first).dy,
        );
      }
      expect(find.byKey(ValueKey('search-person-row-${'5' * 64}')), findsOne);
      expect(
        find.byKey(ValueKey('search-person-row-${'6' * 64}')),
        findsNothing,
      );
    },
    variant: TargetPlatformVariant(<TargetPlatform>{
      TargetPlatform.android,
      TargetPlatform.iOS,
    }),
  );

  testWidgets('aligns result titles and uses the Activity message layout', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 1100);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    late _FakeRecentSearchesNotifier recentSearches;
    final createdAt = DateTime.now().millisecondsSinceEpoch ~/ 1000 - 120;
    final state = SearchState(
      query: 'design',
      channelResults: [
        Channel(
          id: 'design',
          name: 'design-systems-and-collaboration-' * 5,
          channelType: 'stream',
          visibility: 'open',
          description: 'Design discussion',
          createdBy: 'test',
          createdAt: DateTime(2025),
          memberCount: 4,
          isMember: true,
        ),
      ],
      userResults: const [
        DirectoryUser(
          pubkey: 'maya',
          displayName:
              'Maya Long Name With Enough Words To Wrap Onto More Than Two Lines In Search Results',
          nip05Handle: 'maya@example.com',
          isAgent: true,
        ),
      ],
      messageResults: [
        SearchHit(
          eventId: 'message-1',
          content: 'The latest design is ready',
          kind: 9,
          pubkey: 'alice',
          channelName: 'design',
          createdAt: createdAt,
          score: 1,
        ),
      ],
    );

    await tester.pumpWidget(
      WidgetHelpers.testable(
        overrides: [
          agentDirectoryProvider.overrideWith(
            (ref) async => const [
              AgentDirectoryEntry(pubkey: 'maya', respondTo: 'anyone'),
            ],
          ),
          searchProvider.overrideWith(() => _FakeSearchNotifier(state)),
          recentSearchesProvider.overrideWith(
            () => recentSearches = _FakeRecentSearchesNotifier(const []),
          ),
          profileProvider.overrideWith(() => _FakeProfileNotifier()),
          channelsProvider.overrideWith(() => _FakeChannelsNotifier()),
          userCacheProvider.overrideWith(
            () => _FakeUserCacheNotifier(
              const UserProfile(
                pubkey: 'alice',
                displayName: 'Alice',
                nip05Handle: 'alice@example.com',
              ),
            ),
          ),
        ],
        child: const SearchPage(),
      ),
    );
    await tester.pumpAndSettle();

    final channelIconBox = tester.widget<SizedBox>(
      find.byKey(const ValueKey('search-channel-leading-design')),
    );
    expect(channelIconBox.width, activityAvatarSize);
    final decoration =
        (channelIconBox.child! as DecoratedBox).decoration as BoxDecoration;
    expect(decoration.borderRadius, BorderRadius.circular(8));
    expect(
      decoration.color,
      tester.element(find.byWidget(channelIconBox)).controlSurface,
    );
    final channelTitle = tester.widget<Text>(
      find.byKey(const ValueKey('search-channel-title-design')),
    );
    final personTitle = tester.widget<Text>(
      find.byKey(const ValueKey('search-person-title-maya')),
    );
    expect(
      tester.getTopLeft(find.text('4 members')).dy,
      greaterThanOrEqualTo(
        tester.getBottomLeft(find.byWidget(channelTitle)).dy,
      ),
    );
    for (final title in [channelTitle, personTitle]) {
      final paragraph = tester.renderObject<RenderParagraph>(
        find.byWidget(title),
      );
      expect(paragraph.didExceedMaxLines, isTrue);
      expect(paragraph.maxLines, 2);
      expect(paragraph.overflow, TextOverflow.ellipsis);
      expect(title.style?.fontSize, activityUsernameTextStyle.fontSize);
      expect(title.style?.fontWeight, activityUsernameTextStyle.fontWeight);
      expect(title.style?.height, activityUsernameTextStyle.height);
    }
    for (final label in ['channels', 'agents', 'messages']) {
      final sectionLabel = tester.widget<Text>(
        find.byKey(ValueKey('search-section-$label')),
      );
      expect(
        sectionLabel.data,
        '${label[0].toUpperCase()}${label.substring(1)}',
      );
      expect(
        sectionLabel.style,
        navigationBucketHeadingStyle(
          tester.element(find.byWidget(sectionLabel)),
        ),
      );
    }
    for (final rowKey in [
      'search-channel-row-design',
      'search-person-row-maya',
      'search-message-row-message-1',
    ]) {
      final row = tester.widget<ListTile>(find.byKey(ValueKey(rowKey)));
      final bounds = tester.getRect(find.byWidget(row));
      final contents = tester
          .getRect(find.byWidget(row.leading!))
          .expandToInclude(tester.getRect(find.byWidget(row.title!)));
      expect(contents.top - bounds.top, closeTo(Grid.twelve, .01));
      expect(bounds.bottom - contents.bottom, closeTo(Grid.twelve, .01));
      expect(
        row.contentPadding,
        const EdgeInsets.symmetric(horizontal: Grid.gutter),
      );
    }
    for (final alignment in [
      ('channels', 'search-channel-leading-design'),
      ('agents', 'search-person-leading-maya'),
      ('messages', 'search-message-avatar-message-1'),
    ]) {
      expect(
        tester
            .getTopLeft(find.byKey(ValueKey('search-section-${alignment.$1}')))
            .dx,
        tester.getTopLeft(find.byKey(ValueKey(alignment.$2))).dx,
      );
    }

    final authorFinder = find.byKey(
      const ValueKey('search-message-author-message-1'),
    );
    final timestampFinder = find.byKey(
      const ValueKey('search-message-timestamp-message-1'),
    );
    final author = tester.widget<Text>(authorFinder);
    expect(author.style?.fontSize, activityUsernameTextStyle.fontSize);
    expect(find.text('alice@example.com'), findsNothing);
    expect(find.text('maya@example.com'), findsNothing);
    expect(find.text('Agent'), findsOneWidget);
    expect(
      tester.widget<Text>(timestampFinder).style?.fontSize,
      activityTimestampTextStyle.fontSize,
    );
    expect(find.byKey(const Key('search-result-divider')), findsNothing);
    final chip = find.byKey(const ValueKey('search-message-channel-message-1'));
    expect(
      find.descendant(of: chip, matching: find.text('#design')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('search-message-badge-message-1')),
      findsOneWidget,
    );
    final origin = tester.getTopLeft(authorFinder);
    for (final title in [channelTitle, personTitle]) {
      expect(tester.getTopLeft(find.byWidget(title)).dx, origin.dx);
    }
    for (final item in [timestampFinder, chip]) {
      expect(
        tester.getCenter(item).dy,
        closeTo(tester.getCenter(authorFinder).dy, 1),
      );
    }
    final body = find.byKey(const ValueKey('search-message-body-message-1'));
    expect(
      tester.widget<MessagePreview>(body).baseStyle?.fontSize,
      chatBodyTextStyle.fontSize,
    );
    expect(tester.getTopLeft(body).dx, origin.dx);
    expect(
      tester.getTopLeft(body).dy,
      greaterThan(tester.getBottomLeft(chip).dy),
    );
    for (final key in [
      'search-person-leading-maya',
      'search-message-avatar-message-1',
    ]) {
      final avatar = find.descendant(
        of: find.byKey(ValueKey(key)),
        matching: find.byType(AvatarImage),
      );
      final image = tester.widget<AvatarImage>(avatar);
      expect(image.radius, activityAvatarSize / 2);
      expect(image.isAgent, key == 'search-person-leading-maya');
      expect(image.backgroundColor, tester.element(avatar).controlSurface);
      final initial = image.fallback as Text;
      expect(initial.data, image.isAgent ? 'M' : 'A');
      expect(initial.style?.fontWeight, FontWeight.w600);
    }

    await tester.tap(
      find.byKey(const ValueKey('search-message-row-message-1')),
    );
    await tester.pump();
    expect(recentSearches.searches, const ['design']);
  });

  testWidgets('renders channel-role bots in message previews', (tester) async {
    final channel = Channel(
      id: 'channel-1',
      name: 'general',
      channelType: 'stream',
      visibility: 'open',
      description: '',
      createdBy: 'test',
      createdAt: DateTime(2025),
      memberCount: 2,
      isMember: true,
    );
    // Mention tags carry exact 64-hex keys; readers ignore anything else.
    final agentPubkey = 'a9' * 32;
    const cachedProfile = UserProfile(pubkey: 'author-pubkey');
    final state = SearchState(
      query: 'helper',
      messageResults: [
        SearchHit(
          eventId: 'message-1',
          content: 'Ask @Helper Bot to investigate',
          kind: 9,
          pubkey: 'author-pubkey',
          channelId: channel.id,
          channelName: channel.name,
          createdAt: 1,
          score: 1,
          tags: [
            ['p', agentPubkey],
          ],
        ),
      ],
    );

    await tester.pumpWidget(
      WidgetHelpers.testable(
        overrides: [
          searchProvider.overrideWith(() => _FakeSearchNotifier(state)),
          recentSearchesProvider.overrideWith(
            () => _FakeRecentSearchesNotifier(const []),
          ),
          profileProvider.overrideWith(() => _FakeProfileNotifier()),
          channelsProvider.overrideWith(() => _FakeChannelsNotifier([channel])),
          userCacheProvider.overrideWith(
            () => _FakeUserCacheNotifier(cachedProfile),
          ),
          knownAgentPubkeysProvider.overrideWith((ref) => const {}),
          channelBotPubkeysProvider(
            channel.id,
          ).overrideWith((ref) async => {agentPubkey, 'author-pubkey'}),
          agentDirectoryDisplayNamesProvider.overrideWith(
            (ref) => {agentPubkey: 'Helper Bot'},
          ),
        ],
        child: const SearchPage(),
      ),
    );
    await tester.pumpAndSettle();

    final content = tester.widget<MessagePreview>(
      find.byKey(const ValueKey('search-message-body-message-1')),
    );
    expect(
      tester
          .widget<AvatarImage>(
            find.descendant(
              of: find.byKey(const ValueKey('search-message-avatar-message-1')),
              matching: find.byType(AvatarImage),
            ),
          )
          .isAgent,
      isTrue,
    );
    expect(content.mentionNames, {agentPubkey: 'Helper Bot'});
    expect(content.agentMentionPubkeys, contains(agentPubkey));
    expect(find.byType(BuzzAgentIcon), findsOneWidget);
  });

  // A hit can come from a channel the loaded list lacks, such as an open
  // channel the user hasn't joined. It opens from the channel's own metadata
  // when the relay shares it, and otherwise says why it can't.
  for (final (name, shared, listFails, toast) in [
    ('opens its unlisted channel', true, false, null),
    (
      'explains a channel it cannot open',
      false,
      false,
      'Conversation not found here',
    ),
    // A failed channel list still leaves the channel's own metadata.
    ('opens its channel when the channel list failed', true, true, null),
    // A successful targeted read settles a miss even if the list failed.
    (
      'reports a missing channel when the channel list failed',
      false,
      true,
      'Conversation not found here',
    ),
  ]) {
    testWidgets('a message result $name', (tester) async {
      final relay = _ChannelMetadataRelaySession(
        shared
            ? {'treasury': _openChannelMetadata('treasury', 'treasury')}
            : {},
      );
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      await tester.pumpWidget(
        WidgetHelpers.testable(
          overrides: [
            searchProvider.overrideWith(
              () => _FakeSearchNotifier(
                const SearchState(
                  query: 'budget',
                  messageResults: [
                    SearchHit(
                      eventId: 'message-1',
                      content: 'The budget is ready',
                      kind: 9,
                      pubkey: 'alice',
                      channelId: 'treasury',
                      channelName: 'treasury',
                      createdAt: 1,
                      score: 1,
                    ),
                  ],
                ),
              ),
            ),
            recentSearchesProvider.overrideWith(
              () => _FakeRecentSearchesNotifier(const []),
            ),
            profileProvider.overrideWith(() => _FakeProfileNotifier()),
            channelsProvider.overrideWith(
              () => _FakeChannelsNotifier(const [], listFails),
            ),
            relaySessionProvider.overrideWith(() => relay),
            savedPrefsProvider.overrideWithValue(prefs),
            meGroupsProvider.overrideWith((ref) => const Stream.empty()),
          ],
          child: const SearchPage(),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('search-message-row-message-1')),
      );
      await tester.pump();
      await tester.pump();

      expect(relay.metadataLookups.first, 'treasury');
      if (toast == null) {
        final page = tester.widget<ChannelDetailPage>(
          find.byType(ChannelDetailPage),
        );
        expect(page.channel.id, 'treasury');
        expect(page.channel.isMember, isFalse);
        expect(page.initialMessageId, 'message-1');
        await tester.pumpAndSettle();
        Navigator.of(tester.element(find.byType(ChannelDetailPage))).pop();
        await tester.pumpAndSettle();
        relay.metas.clear();
        await tester.tap(
          find.byKey(const ValueKey('search-message-row-message-1')),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.text('Conversation not found here'), findsOneWidget);
      } else {
        expect(find.byType(ChannelDetailPage), findsNothing);
        expect(find.text(toast), findsOneWidget);
      }
    });
  }

  // A message hit opens at that message, and a thread reply in its thread.
  // A reply also sent to the channel stays in the channel, and forum
  // channels keep opening as before.
  for (final (name, kind, channelType, tags, messageId, threadRootId) in [
    (
      'a channel message at that message',
      9,
      'stream',
      <List<String>>[],
      'hit-1',
      null,
    ),
    (
      'a thread reply in its thread',
      9,
      'stream',
      [
        [
          'e',
          'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
          '',
          'root',
        ],
        [
          'e',
          'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
          '',
          'reply',
        ],
      ],
      'hit-1',
      'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
    ),
    (
      'a reply sent to the channel in the channel',
      9,
      'stream',
      [
        [
          'e',
          'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
          '',
          'root',
        ],
        [
          'e',
          'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
          '',
          'reply',
        ],
        ['broadcast', '1'],
      ],
      'hit-1',
      null,
    ),
    (
      'a forum comment in its forum',
      45003,
      'forum',
      <List<String>>[],
      null,
      null,
    ),
  ]) {
    for (final (wide, member) in [
      (false, true),
      (true, true),
      (false, false),
    ]) {
      testWidgets('opens $name (wide: $wide, member: $member)', (tester) async {
        if (wide) {
          tester.view.devicePixelRatio = 1;
          tester.view.physicalSize = const Size(951, 669);
          addTearDown(tester.view.reset);
        }
        final channel = Channel(
          id: 'ops',
          name: 'ops',
          channelType: channelType,
          visibility: 'open',
          description: '',
          createdBy: 'test',
          createdAt: DateTime(2025),
          memberCount: 1,
          isMember: member,
        );
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        await tester.pumpWidget(
          WidgetHelpers.testable(
            overrides: [
              searchProvider.overrideWith(
                () => _FakeSearchNotifier(
                  SearchState(
                    query: 'deploy',
                    channelResults: [channel],
                    messageResults: [
                      SearchHit(
                        eventId: 'hit-1',
                        content: 'Deploy is done',
                        kind: kind,
                        pubkey: 'alice',
                        channelId: 'ops',
                        channelName: 'ops',
                        createdAt: 1,
                        score: 1,
                        tags: tags,
                      ),
                    ],
                  ),
                ),
              ),
              recentSearchesProvider.overrideWith(
                () => _FakeRecentSearchesNotifier(const []),
              ),
              profileProvider.overrideWith(() => _FakeProfileNotifier()),
              channelsProvider.overrideWith(
                () => _FakeChannelsNotifier([channel]),
              ),
              relaySessionProvider.overrideWith(
                () => _ChannelMetadataRelaySession(const {}),
              ),
              savedPrefsProvider.overrideWithValue(prefs),
              meGroupsProvider.overrideWith((ref) => const Stream.empty()),
            ],
            child: wide
                ? const AdaptiveConversationDestination(child: SearchPage())
                : const SearchPage(),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('search-message-row-hit-1')),
        );
        await tester.pump();
        await tester.pump();

        final page = tester.widget<ChannelDetailPage>(
          find.byType(ChannelDetailPage),
        );
        expect(page.channel.id, 'ops');
        expect(page.initialMessageId, messageId);
        expect(page.initialThreadRootId, threadRootId);
        expect(page.targetsAwaitWindow, messageId != null);
        // A member's thread is the page itself. A non-member's opens over
        // the channel, which keeps Join beneath it.
        final threadBehavior = member
            ? InitialThreadRouteBehavior.inPlace
            : InitialThreadRouteBehavior.push;
        expect(page.initialThreadRouteBehavior, threadBehavior);
        if (wide) {
          // The pane rebuilds its detail after a new query unmounts the tile.
          ProviderScope.containerOf(
            tester.element(find.byType(SearchPage)),
          ).read(searchProvider.notifier).search('other');
          await tester.pump();
          expect(
            find.byKey(const ValueKey('search-message-row-hit-1')),
            findsNothing,
          );
          tester.view.physicalSize = const Size(1000, 700);
          await tester.pump();
          expect(
            tester
                .widget<ChannelDetailPage>(find.byType(ChannelDetailPage))
                .initialThreadRouteBehavior,
            threadBehavior,
          );
        }
        if (messageId != null && !wide && member) {
          // The channel result opens without a target, so its unread anchor
          // reads at once rather than after the window.
          await tester.pageBack();
          await tester.pumpAndSettle();
          await tester.tap(
            find.byKey(const ValueKey('search-channel-row-ops')),
          );
          await tester.pump();
          await tester.pump();
          final channelPage = tester.widget<ChannelDetailPage>(
            find.byType(ChannelDetailPage),
          );
          expect(channelPage.initialMessageId, isNull);
          expect(channelPage.targetsAwaitWindow, isFalse);
        }
        await tester.pumpWidget(const SizedBox.shrink());
      });
    }
  }

  testWidgets('does not label an unjoined channel as having zero members', (
    tester,
  ) async {
    final state = SearchState(
      query: 'community',
      channelResults: [
        Channel(
          id: 'community-help',
          name: 'community-help',
          channelType: 'stream',
          visibility: 'open',
          description: 'Help from the community',
          createdBy: 'test',
          createdAt: DateTime(2025),
          memberCount: 0,
        ),
      ],
    );

    await tester.pumpWidget(
      WidgetHelpers.testable(
        overrides: [
          searchProvider.overrideWith(() => _FakeSearchNotifier(state)),
          recentSearchesProvider.overrideWith(
            () => _FakeRecentSearchesNotifier(const []),
          ),
          profileProvider.overrideWith(() => _FakeProfileNotifier()),
        ],
        child: const SearchPage(),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Open'), findsNothing);
    expect(find.text('Not joined'), findsOneWidget);
    expect(find.text('0 members'), findsNothing);
  });
}

class _FakeSearchNotifier extends SearchNotifier {
  _FakeSearchNotifier(this.initialState);
  void respond(SearchState next) => state = next;

  final SearchState initialState;

  @override
  SearchState build() => initialState;

  @override
  void search(String query) {
    state = SearchState(query: query.trim());
  }

  @override
  void clear() {
    state = const SearchState.initial();
  }
}

class _FakeRecentSearchesNotifier extends RecentSearchesNotifier {
  _FakeRecentSearchesNotifier(this.initialSearches);

  final List<String> initialSearches;
  List<String> get searches => state;

  @override
  List<String> build() => initialSearches;

  @override
  void record(String query) {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return;
    state = [
      trimmed,
      ...state.where((item) => item.toLowerCase() != trimmed.toLowerCase()),
    ];
  }

  @override
  void clear() {
    state = const [];
  }
}

class _FakeProfileNotifier extends ProfileNotifier {
  @override
  Future<UserProfile?> build() async =>
      const UserProfile(pubkey: 'test', displayName: 'Test');
}

/// Answers kind:39000 lookups with [metas] and nothing else.
class _ChannelMetadataRelaySession extends RelaySessionNotifier {
  _ChannelMetadataRelaySession(this.metas);

  final Map<String, NostrEvent> metas;
  final metadataLookups = <String>[];

  @override
  SessionState build() => const SessionState(status: SessionStatus.connected);

  @override
  Future<List<NostrEvent>> queryRelay(
    List<NostrFilter> filters, {
    Duration timeout = const Duration(seconds: 8),
  }) async => [
    for (final filter in filters)
      ...await fetchHistory(filter, timeout: timeout),
  ];

  @override
  Future<List<NostrEvent>> fetchHistory(
    NostrFilter filter, {
    Duration timeout = const Duration(seconds: 8),
  }) async {
    if (!(filter.kinds.length == 1 && filter.kinds.single == 39000)) {
      return const [];
    }
    final ids = filter.tags['#d'] ?? const <String>[];
    metadataLookups.addAll(ids);
    return [for (final id in ids) ?metas[id]];
  }

  @override
  Future<void Function()> subscribe(
    NostrFilter filter,
    void Function(NostrEvent) onEvent, {
    void Function(String message)? onClosed,
  }) async => () {};

  @override
  Future<void Function()> subscribeWithStatus(
    NostrFilter filter,
    void Function(NostrEvent) onEvent, {
    void Function(String message)? onClosed,
    required void Function(RelaySubscriptionStatus status) onStatusChanged,
    bool resumeSince = true,
  }) async {
    onStatusChanged(RelaySubscriptionStatus.ready);
    return () {};
  }
}

NostrEvent _openChannelMetadata(String id, String name) => NostrEvent(
  id: 'meta-$id',
  pubkey: 'relay',
  createdAt: 2,
  kind: 39000,
  tags: [
    ['d', id],
    ['name', name],
    ['t', 'stream'],
    ['public'],
  ],
  content: '',
  sig: 'sig',
);

class _FakeChannelsNotifier extends ChannelsNotifier {
  _FakeChannelsNotifier([this.channels = const [], this.fails = false]);

  final List<Channel> channels;
  final bool fails;

  @override
  Future<List<Channel>> build() async =>
      fails ? throw StateError('channel list failed') : channels;
}

class _FakeDmActions implements ChannelActions {
  _FakeDmActions(this.dm, this.opened, this.waits);

  final Channel dm;
  final List<List<String>> opened;
  final List<bool> waits;

  @override
  Future<Channel> openDm({
    required List<String> pubkeys,
    bool waitForChannelList = true,
    bool includeHistory = false,
  }) async {
    opened.add(pubkeys);
    waits.add(waitForChannelList);
    return dm;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeUserCacheNotifier extends UserCacheNotifier {
  _FakeUserCacheNotifier(this.profile);

  final UserProfile profile;

  @override
  Map<String, UserProfile> build() => {profile.pubkey: profile};
}

class _SearchRelayConfig extends RelayConfigNotifier {
  @override
  RelayConfig build() =>
      const RelayConfig(baseUrl: 'https://search.example.org');
}
