import 'dart:async';

import 'package:buzz/features/channels/channel.dart';
import 'package:buzz/features/channels/channel_detail_page.dart';
import 'package:buzz/features/forum/forum_post_card.dart';
import 'package:buzz/main.dart' show channelHistoryBinding;
import 'package:buzz/shared/relay/relay.dart';
import 'package:buzz/shared/theme/theme.dart';
import 'package:buzz/shared/widgets/buzz_loading_indicator.dart';
import 'package:buzz/shared/widgets/ios_navigation_bar.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:nostr/nostr.dart' as nostr;
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers/fake_relay.dart';

// Exercises the channel page's iOS layout after a connection has been in
// progress for more than two seconds. The tests run the app's forum and
// channel message providers with a fake relay, mock preferences and a fixed
// resumed app lifecycle.

const _channelId = '11111111-2222-4333-8444-555555555555';
const _baseTime = 1700000000;
final _alice = nostr.Keys('a' * 64);

final _skeleton = find.byKey(const Key('forum-connection-skeleton'));
final _retry = find.byKey(const ValueKey('load-error-retry'));
const _failed = 'Failed to load posts';

/// The indicator the forum's list shows over its posts while it is loading.
final _loadingMore = find.descendant(
  of: find.byKey(const ValueKey('forum-list-status')),
  matching: find.byType(BuzzLoadingIndicator),
);

/// The two requests a forum's list rests on: its forum-post read, and the
/// channel's live subscription.
bool _forumSources(Map<String, dynamic> filter) =>
    ((filter['#h'] as List?)?.contains(_channelId) ?? false) &&
    (_forumPostRead(filter) || filter['since'] is int || filter['limit'] == 0);

/// The forum's own read of its forum posts (kind 45001).
bool _forumPostRead(Map<String, dynamic> filter) {
  final kinds = filter['kinds'] as List? ?? const [];
  return kinds.length == 1 && kinds.single == EventKind.forumPost;
}

NostrEvent _post(FakeRelay relay, int kind, String text, int createdAt) =>
    relay.sign(
      kind: kind,
      content: text,
      createdAt: _baseTime + createdAt,
      author: _alice,
      tags: [
        ['h', _channelId],
      ],
    );

/// A relay with the forum channel and [posts], and the app's user a member.
FakeRelay _relayWithForum(List<NostrEvent> Function(FakeRelay relay) posts) {
  final relay = FakeRelay();
  relay.seed([
    relay.sign(
      kind: 39002,
      createdAt: _baseTime,
      tags: [
        ['d', _channelId],
        ['p', relay.pubkey],
        ['p', _alice.public],
      ],
    ),
    relay.sign(
      kind: 39000,
      createdAt: _baseTime,
      tags: [
        ['d', _channelId],
        ['name', 'ideas'],
        ['t', 'forum'],
        ['public'],
      ],
    ),
    ...posts(relay),
  ]);
  return relay;
}

/// Mounts the channel page for the forum, as it shows on iOS, where the app
/// bar's title mark can be read.
Future<void> _openForum(WidgetTester tester, FakeRelay relay) async {
  debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
  addTearDown(() => debugDefaultTargetPlatformOverride = null);
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  await tester.pumpWidget(
    ProviderScope(
      retry: relayProviderRetry,
      overrides: [
        ...relay.overrides,
        ...channelHistoryBinding,
        savedPrefsProvider.overrideWithValue(prefs),
        appLifecycleProvider.overrideWith(_Resumed.new),
      ],
      child: MaterialApp(
        theme: AppTheme.light(),
        home: ChannelDetailPage(
          channel: Channel(
            id: _channelId,
            name: 'ideas',
            channelType: 'forum',
            visibility: 'open',
            description: 'Ideas',
            createdBy: 'abc123',
            createdAt: DateTime(2025),
            memberCount: 2,
            isMember: true,
          ),
        ),
      ),
    ),
  );
  await _elapse(tester, const Duration(milliseconds: 500));
}

Future<void> _elapse(WidgetTester tester, Duration time) async {
  await tester.pump();
  await tester.pump(time);
  await tester.pump();
}

/// Loses the connection and keeps the next one from authenticating until the
/// returned completer completes, then waits past the skeleton's two seconds.
Future<Completer<void>> _reconnectPastDebounce(
  WidgetTester tester,
  FakeRelay relay,
) async {
  final authenticated = relay.holdAuth();
  relay.drop();
  await _elapse(tester, const Duration(seconds: 3));
  final container = ProviderScope.containerOf(
    tester.element(find.byType(ChannelDetailPage)),
  );
  expect(
    container.read(relaySessionProvider).status,
    SessionStatus.reconnecting,
  );
  return authenticated;
}

/// Whether the app bar marks the title as refreshing.
bool _titleRefreshing(WidgetTester tester) => tester
    .widget<IosNavigationBar>(find.byType(IosNavigationBar))
    .titleRefreshing;

/// Releases the relay's authentication hold and pumps the widget through the
/// reconnect.
Future<void> _connect(
  WidgetTester tester,
  Completer<void> authenticated,
) async {
  authenticated.complete();
  await _elapse(tester, const Duration(seconds: 2));
  await _elapse(tester, const Duration(seconds: 10));
}

/// Unmounts the page, which stops the retries of its providers.
Future<void> _close(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump();
  debugDefaultTargetPlatformOverride = null;
}

void main() {
  testWidgets('a forum with nothing to show yet is under the skeleton past '
      'two seconds of connecting, then shows its posts', (tester) async {
    final relay = _relayWithForum(
      (relay) => [_post(relay, EventKind.streamMessage, 'Desktop post', 20)],
    );
    final authenticated = relay.holdAuth();
    await _openForum(tester, relay);
    expect(_skeleton, findsNothing);

    await _elapse(tester, const Duration(seconds: 3));
    expect(_skeleton, findsOneWidget);
    expect(find.byType(ForumPostCard), findsNothing);
    expect(_titleRefreshing(tester), isFalse);

    await _connect(tester, authenticated);
    expect(_skeleton, findsNothing);
    expect(find.widgetWithText(ForumPostCard, 'Desktop post'), findsOneWidget);
    await _close(tester);
  });

  testWidgets('a desktop post stays on screen, with the title marked, while '
      'the forum-post read has failed and the connection returns', (
    tester,
  ) async {
    final relay = _relayWithForum(
      (relay) => [_post(relay, EventKind.streamMessage, 'Desktop post', 20)],
    );
    final readsAgain = relay.refuseReqs(
      _forumPostRead,
      'error: could not connect to the database',
    );
    await _openForum(tester, relay);
    final card = find.widgetWithText(ForumPostCard, 'Desktop post');
    expect(card, findsOneWidget);
    expect(find.text('Couldn’t load all posts'), findsOneWidget);
    expect(_titleRefreshing(tester), isFalse);

    final authenticated = await _reconnectPastDebounce(tester, relay);
    expect(card, findsOneWidget);
    expect(_skeleton, findsNothing);
    expect(_titleRefreshing(tester), isTrue);

    // The forum-post read runs again when the connection is back.
    readsAgain();
    relay.seed([_post(relay, EventKind.forumPost, 'Forum post', 30)]);
    await _connect(tester, authenticated);
    expect(card, findsOneWidget);
    expect(find.widgetWithText(ForumPostCard, 'Forum post'), findsOneWidget);
    expect(find.text('Couldn’t load all posts'), findsNothing);
    expect(_titleRefreshing(tester), isFalse);
    await _close(tester);
  });

  testWidgets('a desktop post stays on screen, with the title marked, while '
      'the forum-post read is unanswered and the session reconnects', (
    tester,
  ) async {
    final relay = _relayWithForum(
      (relay) => [
        _post(relay, EventKind.streamMessage, 'Desktop post', 20),
        _post(relay, EventKind.forumPost, 'Forum post', 30),
      ],
    );
    // The relay admits the forum-post read and sends it nothing, not even
    // the end of its stored events.
    relay.stallReplay(_forumPostRead, after: 0);
    await _openForum(tester, relay);
    final card = find.widgetWithText(ForumPostCard, 'Desktop post');
    expect(card, findsOneWidget);
    expect(find.widgetWithText(ForumPostCard, 'Forum post'), findsNothing);
    expect(_loadingMore, findsOneWidget);
    expect(_titleRefreshing(tester), isFalse);

    // A forced reconnect replaces the socket and fails no read, where a lost
    // connection fails every read in flight. The forum-post read is still
    // waiting for its answer, so the forum is loading with a post to show.
    final authenticated = relay.holdAuth();
    unawaited(relay.session.reconnect());
    await _elapse(tester, const Duration(seconds: 3));
    expect(relay.session.state.status, SessionStatus.reconnecting);
    expect(authenticated.isCompleted, isFalse);
    expect(card, findsOneWidget);
    expect(_loadingMore, findsOneWidget);
    expect(_skeleton, findsNothing);
    expect(_titleRefreshing(tester), isTrue);
    await _close(tester);
  });

  testWidgets('a refusal of the channel stays on screen, with the title '
      'marked, while the connection returns; Retry then loads the posts', (
    tester,
  ) async {
    final relay = _relayWithForum(
      (relay) => [_post(relay, EventKind.streamMessage, 'Desktop post', 20)],
    );
    final admit = relay.refuseReqs(
      _forumSources,
      'restricted: not a channel member',
    );
    await _openForum(tester, relay);
    expect(find.text(_failed), findsOneWidget);
    expect(find.byType(ForumPostCard), findsNothing);

    final authenticated = await _reconnectPastDebounce(tester, relay);
    expect(find.text(_failed), findsOneWidget);
    expect(_skeleton, findsNothing);
    expect(_titleRefreshing(tester), isTrue);

    // The reader is let in again. The refusal stands until Retry.
    admit();
    await _connect(tester, authenticated);
    expect(find.text(_failed), findsOneWidget);
    expect(find.byType(ForumPostCard), findsNothing);

    await tester.tap(_retry);
    await _elapse(tester, const Duration(seconds: 2));
    expect(find.text(_failed), findsNothing);
    expect(find.widgetWithText(ForumPostCard, 'Desktop post'), findsOneWidget);
    await _close(tester);
  });

  testWidgets('a failed forum-post read stays on screen with Retry, with the '
      'title marked, while the connection returns; Retry then reads again', (
    tester,
  ) async {
    final relay = _relayWithForum((relay) => const []);
    final readsAgain = relay.refuseReqs(
      _forumPostRead,
      'error: could not connect to the database',
    );
    await _openForum(tester, relay);
    expect(find.text(_failed), findsOneWidget);
    expect(_retry, findsOneWidget);

    final authenticated = await _reconnectPastDebounce(tester, relay);
    expect(find.byType(ForumPostCard), findsNothing);
    expect(find.text(_failed), findsOneWidget);
    expect(_retry, findsOneWidget);
    expect(_skeleton, findsNothing);
    expect(_titleRefreshing(tester), isTrue);

    // Retry starts a read, which waits for the connection: the forum is
    // loading with nothing to show, so the skeleton stands in for it.
    readsAgain();
    relay.seed([_post(relay, EventKind.forumPost, 'Forum post', 30)]);
    await tester.tap(_retry);
    await _elapse(tester, const Duration(milliseconds: 100));
    expect(find.text(_failed), findsNothing);
    expect(_skeleton, findsOneWidget);
    expect(_titleRefreshing(tester), isFalse);

    await _connect(tester, authenticated);
    expect(_skeleton, findsNothing);
    expect(find.widgetWithText(ForumPostCard, 'Forum post'), findsOneWidget);
    await _close(tester);
  });
}

class _Resumed extends AppLifecycleNotifier {
  @override
  AppLifecycleState build() => AppLifecycleState.resumed;
}
