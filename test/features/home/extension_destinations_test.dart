import 'package:buzz/features/agents/agents_page.dart';
import 'package:buzz/features/channels/channel.dart';
import 'package:buzz/features/channels/channels_provider.dart';
import 'package:buzz/features/home/home_page.dart';
import 'package:buzz/features/home/messages_navigation_bar.dart';
import 'package:buzz/features/activity/inbox_unread_provider.dart';
import 'package:buzz/shared/extensions/extension_destination_button.dart';
import 'package:buzz/shared/extensions/extension_registry.dart';
import 'package:buzz/shared/me/default_agent.dart';
import 'package:buzz/shared/relay/relay.dart';
import 'package:buzz/shared/theme/theme.dart';
import 'package:buzz_extension_api/buzz_extension_api.dart';
import 'package:flutter/material.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:nostr/nostr.dart' as nostr;
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers/fake_relay.dart';
import '../../helpers/widget_helpers.dart';

const _counterId = 'extension-destination-example.counter-counter';
const _tally = 'example.counter';
const _bonus = 'example.bonus';

void main() {
  testWidgets('extension destinations join the tab bar only when compiled in', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    tester.view.physicalSize = const Size(402, 874);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    // With no extensions, the tab bar is exactly the Home and Messages tabs.
    await tester.pumpWidget(await _home(const []));
    await tester.pumpAndSettle();
    expect(find.byType(ExtensionDestinationButton), findsNothing);
    expect(find.bySemanticsIdentifier(RegExp('^extension-')), findsNothing);
    expect(
      tester
          .widget<Center>(
            find
                .ancestor(
                  of: find.byType(MessagesNavigationBar),
                  matching: find.byType(Center),
                )
                .first,
          )
          .child,
      isA<MessagesNavigationBar>(),
    );
    await tester.pumpWidget(const SizedBox.shrink());

    await tester.pumpWidget(await _home(const [_CounterExtension()]));
    await tester.pumpAndSettle();
    final entry = find.bySemanticsIdentifier(_counterId);
    expect(entry, findsOneWidget);
    expect(tester.getSemantics(entry).label, 'Counter');
    expect(
      find.ancestor(
        of: find.byType(ExtensionDestinationButton),
        matching: find.byType(Row),
      ),
      findsWidgets,
    );

    // Signed out of every community, the host refuses to read for anyone.
    await tester.tap(entry);
    await tester.pumpAndSettle();
    expect(find.text('Counter'), findsWidgets);
    expect(find.text('Acting as null'), findsOneWidget);
    expect(find.textContaining('No active identity'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.byType(MessagesNavigationBar), findsOneWidget);
    semantics.dispose();
  });

  testWidgets('an extension reads and publishes as the active identity', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    final relay = FakeRelay();
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    relay.seed([
      relay.sign(
        kind: 1,
        content: 'from another member',
        createdAt: now - 60,
        tags: [
          ['t', _tally],
        ],
      ),
      // Only the second filter matches this one.
      relay.sign(
        kind: 7,
        createdAt: now - 50,
        tags: [
          ['t', _bonus],
        ],
      ),
      // Both filters match this one; it still counts once.
      relay.sign(
        kind: 7,
        createdAt: now - 40,
        tags: [
          ['t', _tally],
          ['t', _bonus],
        ],
      ),
    ]);
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    await tester.pumpWidget(
      WidgetHelpers.testable(
        overrides: [
          ...relay.overrides,
          savedPrefsProvider.overrideWithValue(prefs),
          appLifecycleProvider.overrideWith(_Resumed.new),
          buzzExtensionsProvider.overrideWithValue(const [_CounterExtension()]),
        ],
        child: Consumer(
          builder: (context, ref, _) => Center(
            child: Row(
              children: [
                for (final destination in ref.watch(
                  extensionDestinationsProvider,
                ))
                  ExtensionDestinationButton(destination: destination),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.bySemanticsIdentifier(_counterId));
    await tester.pumpAndSettle();
    expect(find.text('Acting as ${relay.pubkey}'), findsOneWidget);
    expect(find.text('Count: 3'), findsOneWidget);
    expect(find.text('from another member'), findsOneWidget);
    // Stored events end once, after both filters' stored events arrived.
    expect(find.text('Stored: 3 (1 signal)'), findsOneWidget);
    // Omitted filter fields stay off the wire, and tag letters gain `#`.
    expect(
      relay.reqs.map((req) => req.skip(2).toList()),
      contains(
        equals([
          {
            '#t': [_tally],
          },
        ]),
      ),
    );

    await tester.tap(find.text('Add'));
    await tester.pumpAndSettle();
    final mine = relay.published.single;
    expect(mine.pubkey, relay.pubkey);
    expect(mine.content, 'tap');
    expect(mine.tags, [
      ['t', _tally],
    ]);
    expect(find.text('Published ${mine.id}'), findsOneWidget);
    // The relay's echo of our own event arrives once, live.
    expect(find.text('Count: 4'), findsOneWidget);

    relay.rejectNext('blocked: not allowed');
    await tester.tap(find.text('Add'));
    await tester.pumpAndSettle();
    expect(find.text('Rejected: blocked: not allowed'), findsOneWidget);
    expect(find.text('Count: 4'), findsOneWidget);

    // A session rebuilt for the same identity drops its REQs. The stream
    // reopens on the new one without repeating what it already showed.
    ProviderScope.containerOf(
      tester.element(find.text('Add')),
    ).invalidate(relaySessionProvider);
    await tester.pumpAndSettle();
    expect(find.text('Count: 4'), findsOneWidget);
    expect(find.text('Stored: 3 (1 signal)'), findsOneWidget);
    relay.deliver(
      relay.sign(
        kind: 7,
        content: 'from a third member',
        createdAt: now,
        tags: [
          ['t', _tally],
        ],
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Count: 5'), findsOneWidget);

    // Leaving the destination cancels the stream, which closes its REQs.
    expect(relay.liveFilters.where(_tallies), hasLength(1));
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(relay.liveFilters.where(_tallies), isEmpty);

    // Switching identity ends the stream, so nothing read for the previous
    // identity reaches the extension under the new one.
    await tester.tap(find.bySemanticsIdentifier(_counterId));
    await tester.pumpAndSettle();
    expect(find.text('Count: 5'), findsOneWidget);
    final other = nostr.Keys.generate();
    ProviderScope.containerOf(tester.element(find.text('Add')))
        .read(relayConfigProvider.notifier)
        .update(baseUrl: 'https://relay.test', nsec: other.nsec);
    await tester.pumpAndSettle();
    expect(find.text('Acting as ${other.public}'), findsOneWidget);
    expect(find.text('Subscription ended'), findsOneWidget);
    semantics.dispose();
  });
}

bool _tallies(List<Map<String, dynamic>> filters) =>
    filters.any((filter) => filter['#t'] is List && filter['#t'][0] == _tally);

Future<Widget> _home(List<BuzzExtension> extensions) async {
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  return ProviderScope(
    overrides: [
      savedPrefsProvider.overrideWithValue(prefs),
      buzzExtensionsProvider.overrideWithValue(extensions),
      inboxHasUnreadProvider.overrideWithValue(false),
      defaultAgentProvider.overrideWith((ref) => Stream.value(null)),
      channelsProvider.overrideWith(_Channels.new),
      appLifecycleProvider.overrideWith(_Resumed.new),
    ],
    child: MaterialApp(
      theme: AppTheme.light(),
      home: HomePage(
        onAgents: showAgents,
        openBestieConversation: (_, _, _) async {},
        settingsPageBuilder: (_) => const SizedBox.shrink(),
      ),
    ),
  );
}

/// A fictional extension: a shared tally anyone in the community can add to.
class _CounterExtension extends BuzzExtension {
  const _CounterExtension();

  @override
  String get id => 'example.counter';

  @override
  List<ExtensionDestination> destinations(ExtensionHost host) => [
    ExtensionDestination(
      id: 'counter',
      label: 'Counter',
      icon: Icons.exposure_plus_1,
      builder: (_) => _CounterPage(host: host),
    ),
  ];
}

class _CounterPage extends HookWidget {
  const _CounterPage({required this.host});

  final ExtensionHost host;

  @override
  Widget build(BuildContext context) {
    final events = useState(const <ExtensionEvent>[]);
    final status = useState('');
    final stored = useState<int?>(null);
    final signals = useState(0);
    useEffect(() {
      final subscription = host
          .subscribe(
            const [
              // Any kind: a tally may come from any client.
              ExtensionFilter(
                tags: {
                  't': [_tally],
                },
              ),
              ExtensionFilter(
                kinds: [7],
                tags: {
                  't': [_bonus],
                },
              ),
            ],
            onStoredEventsDelivered: () {
              stored.value = events.value.length;
              signals.value++;
            },
          )
          .listen(
            (event) => events.value = [...events.value, event],
            onError: (Object error) => status.value = '$error',
            onDone: () => status.value = status.value.isEmpty
                ? 'Subscription ended'
                : '${status.value}; subscription ended',
          );
      return subscription.cancel;
    }, [host]);
    Future<void> add() async {
      try {
        final event = await host.publish(
          const ExtensionUnsignedEvent(
            kind: 1,
            tags: [
              ['t', _tally],
            ],
            content: 'tap',
          ),
        );
        status.value = 'Published ${event.id}';
      } on ExtensionPublishRejected catch (rejection) {
        status.value = 'Rejected: ${rejection.message}';
      } catch (error) {
        status.value = '$error';
      }
    }

    return Column(
      children: [
        Text('Acting as ${host.identity?.pubkey}'),
        Text('Count: ${events.value.length}'),
        if (stored.value != null)
          Text('Stored: ${stored.value} (${signals.value} signal)'),
        for (final event
            in events.value
                .where((event) => event.content.isNotEmpty)
                .take(1)) ...[
          host.widgets.avatar(event.pubkey),
          host.widgets.displayName(event.pubkey),
          host.widgets.markdown(event.content),
        ],
        TextButton(onPressed: add, child: const Text('Add')),
        Text(status.value),
      ],
    );
  }
}

class _Channels extends ChannelsNotifier {
  @override
  Future<List<Channel>> build() async => [
    Channel(
      id: 'channel',
      name: 'General',
      description: '',
      createdBy: 'owner',
      createdAt: DateTime(2026),
      memberCount: 1,
      visibility: 'open',
      channelType: 'stream',
      isMember: true,
    ),
  ];
}

class _Resumed extends AppLifecycleNotifier {
  @override
  AppLifecycleState build() => AppLifecycleState.resumed;
}
