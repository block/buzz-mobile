import 'dart:async';

import 'package:flutter/material.dart';
import 'package:nostr/nostr.dart' as nostr;
import 'package:buzz/shared/drafts/compose_drafts_provider.dart';
import 'package:buzz/shared/drafts/draft_attachments.dart';
import 'package:buzz/shared/theme/buzz_icons.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:hooks_riverpod/misc.dart' show Override;
import 'package:buzz/features/channels/channel.dart';
import 'package:buzz/features/forum/forum_models.dart';
import 'package:buzz/features/forum/forum_post_card.dart';
import 'package:buzz/features/forum/forum_posts_view.dart';
import 'package:buzz/features/forum/forum_provider.dart';
import 'package:buzz/features/forum/forum_thread_page.dart';
import 'package:buzz/features/profile/profile_provider.dart';
import 'package:buzz/shared/mentions/agent_identity_provider.dart';
import 'package:buzz/shared/profile/user_cache_provider.dart';
import 'package:buzz/shared/profile/user_profile.dart';
import 'package:buzz/shared/relay/relay.dart';
import 'package:buzz/shared/theme/theme.dart';
import 'package:buzz/shared/widgets/avatar_image.dart';
import 'package:buzz/shared/widgets/buzz_loading_indicator.dart';
import 'package:shared_preferences/shared_preferences.dart';

part 'forum_reply_draft.dart';

const _channelId = 'forum-channel';

final _forumChannel = Channel(
  id: _channelId,
  name: 'design-forum',
  channelType: 'forum',
  visibility: 'open',
  description: '',
  createdBy: 'abc123',
  createdAt: DateTime(2025),
  memberCount: 5,
  isMember: true,
);

ForumPost _makePost({
  String eventId = 'post1',
  String pubkey = 'alice',
  String content = 'Hello forum',
  int createdAt = 1000,
  List<List<String>> tags = const [
    ['h', 'forum-channel'],
  ],
  ForumThreadSummary? threadSummary,
}) => ForumPost(
  eventId: eventId,
  pubkey: pubkey,
  content: content,
  kind: 45001,
  createdAt: createdAt,
  channelId: _channelId,
  tags: tags,
  threadSummary: threadSummary,
);

const _aliceProfile = UserProfile(pubkey: 'alice', displayName: 'Alice');

void _setSurfaceSize(WidgetTester tester, Size size) {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = size;
}

Widget _buildPostCard({
  required ForumPost post,
  String? currentPubkey = 'self',
  Map<String, UserProfile> users = const {},
  VoidCallback? onTap,
  void Function(String)? onDelete,
  TextScaler textScaler = TextScaler.noScaling,
  Set<String> knownAgentPubkeys = const {},
  UserCacheNotifier Function()? cache,
}) {
  return ProviderScope(
    overrides: [
      userCacheProvider.overrideWith(
        cache ?? () => _FakeUserCacheNotifier(users),
      ),
      knownAgentPubkeysProvider.overrideWithValue(knownAgentPubkeys),
    ],
    child: MaterialApp(
      theme: AppTheme.light(),
      home: Builder(
        builder: (context) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: textScaler),
          child: Scaffold(
            body: ForumPostCard(
              post: post,
              currentPubkey: currentPubkey,
              onTap: onTap ?? () {},
              onDelete: onDelete,
            ),
          ),
        ),
      ),
    ),
  );
}

Widget _buildPostsView({
  required ForumPostsResponse postsResponse,
  Channel? channel,
  double? headerHeight,
  _ReplySession? session,
  Map<String, UserProfile> users = const {},
}) {
  final ch = channel ?? _forumChannel;
  return ProviderScope(
    overrides: [
      userCacheProvider.overrideWith(() => _FakeUserCacheNotifier(users)),
      profileProvider.overrideWith(() => _FakeProfileNotifier()),
      savedPrefsProvider.overrideWithValue(_testPrefs),
      if (session != null) ...session.overrides,
      forumPostsProvider(ch.id).overrideWith((ref) async => postsResponse),
      forumMessagesProvider(
        ch.id,
      ).overrideWith((ref) async => const ForumMessages([])),
      relayClientProvider.overrideWithValue(
        RelayClient(baseUrl: 'http://localhost:3000'),
      ),
    ],
    child: MaterialApp(
      theme: AppTheme.light(),
      home: Scaffold(
        body: ForumPostsView(
          channel: ch,
          currentPubkey: 'self',
          headerHeight: headerHeight,
        ),
      ),
    ),
  );
}

/// Shared mock prefs for the compose bar's draft store. Initialized in
/// [main].
late SharedPreferences _testPrefs;

Widget _buildThreadPage({
  required ForumThreadResponse threadResponse,
  _ReplySession? session,
  String postEventId = 'post1',
  String? currentPubkey = 'self',
  bool isMember = true,
  bool isArchived = false,
  Map<String, UserProfile> users = const {},
  Set<String> knownAgentPubkeys = const {},
  Set<String> channelBotPubkeys = const {},
  TextScaler textScaler = TextScaler.noScaling,
  UserCacheNotifier Function()? cache,
}) {
  return ProviderScope(
    overrides: [
      userCacheProvider.overrideWith(
        cache ?? () => _FakeUserCacheNotifier(users),
      ),
      knownAgentPubkeysProvider.overrideWithValue(knownAgentPubkeys),
      channelBotPubkeysProvider(
        _channelId,
      ).overrideWith((ref) async => channelBotPubkeys),
      profileProvider.overrideWith(() => _FakeProfileNotifier()),
      if (session != null) ...session.overrides,
      forumThreadProvider((
        channelId: _channelId,
        eventId: postEventId,
      )).overrideWith((ref) async => threadResponse),
      savedPrefsProvider.overrideWithValue(_testPrefs),
      relayClientProvider.overrideWithValue(
        RelayClient(baseUrl: 'http://localhost:3000'),
      ),
    ],
    child: MaterialApp(
      theme: AppTheme.light(),
      home: Builder(
        builder: (context) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: textScaler),
          child: ForumThreadPage(
            channelId: _channelId,
            postEventId: postEventId,
            currentPubkey: currentPubkey,
            isMember: isMember,
            isArchived: isArchived,
          ),
        ),
      ),
    ),
  );
}

class _CountingForumSession extends RelaySessionNotifier {
  _CountingForumSession(this.error);

  Object? error;
  int fetchCount = 0;
  Completer<void>? park;

  /// Forum-surface attempts only: the posts list (45001) or thread replies
  /// (`#e`), excluding shared sub-providers such as profiles and emoji.
  int forumAttempts = 0;

  final List<NostrFilter> profileFilters = [];

  int profileRequestsFor(String pubkey) => profileFilters
      .where((filter) => filter.authors?.contains(pubkey) ?? false)
      .length;

  @override
  SessionState build() => const SessionState(status: SessionStatus.connected);

  @override
  Future<List<NostrEvent>> fetchHistory(
    NostrFilter filter, {
    Duration timeout = const Duration(seconds: 8),
  }) async {
    fetchCount++;
    if (filter.kinds.contains(0)) profileFilters.add(filter);
    if (filter.ids == null &&
        (filter.kinds.contains(45001) || filter.tags.containsKey('#e'))) {
      forumAttempts++;
      if (park case final park?) await park.future;
    }
    if (error case final error?) throw error;
    return const [];
  }
}

Widget _buildLiveForum(
  RelaySessionNotifier session,
  Widget child, {
  // Isolate the timers from Riverpod's own error retry.
  Duration? Function(int retryCount, Object error) retry = _noRetry,
  List<Override> overrides = const [],
}) => ProviderScope(
  retry: retry,
  overrides: [
    ...overrides,
    relaySessionProvider.overrideWith(() => session),
    userCacheProvider.overrideWith(() => _FakeUserCacheNotifier(const {})),
    knownAgentPubkeysProvider.overrideWithValue(const {}),
    profileProvider.overrideWith(() => _FakeProfileNotifier()),
    savedPrefsProvider.overrideWithValue(_testPrefs),
    relayClientProvider.overrideWithValue(
      RelayClient(baseUrl: 'http://localhost:3000'),
    ),
  ],
  child: MaterialApp(
    theme: AppTheme.light(),
    home: Scaffold(body: child),
  ),
);

Duration? _noRetry(int retryCount, Object error) => null;

const _desktopMessage = 9;
const _agentMessage = 40002;

NostrEvent _listEvent(
  String content, {
  required int kind,
  required int createdAt,
  String pubkey = 'alice',
}) => NostrEvent(
  id: 'id of $content',
  pubkey: pubkey,
  createdAt: createdAt,
  kind: kind,
  tags: const [
    ['h', _channelId],
  ],
  content: content,
  sig: '',
);

/// A relay whose forum-post read answers [forumPosts], and whose desktop and
/// agent query waits for the test to answer it.
class _ForumListSession extends RelaySessionNotifier {
  _ForumListSession({this.forumPosts = const []});

  final List<NostrEvent> forumPosts;

  /// What the forum-post read fails with, when set.
  Object? forumPostsError;

  /// What the forum-post read waits for before it finishes, when set.
  Completer<void>? forumPostsHeld;

  /// The desktop and agent queries the list sent, oldest first.
  final messageQueries = <Completer<List<NostrEvent>>>[];

  /// What the WebSocket read that follows a failed query fails with.
  Object fallbackError = RelayClosedException(
    RelayCall.history,
    'error: could not connect to the database',
  );

  int forumPostReads = 0;
  int fallbackReads = 0;

  /// The key the app signs with, and so the person using it.
  final keys = nostr.Keys.generate();

  /// The events the app published to the relay, oldest first.
  final published = <NostrEvent>[];

  @override
  SessionState build() => const SessionState(status: SessionStatus.connected);

  @override
  Future<NostrEvent> publish(
    NostrEvent event, {
    Duration timeout = const Duration(seconds: 8),
    Future<bool> Function()? mayPublish,
  }) async {
    published.add(event);
    return event;
  }

  @override
  Future<List<NostrEvent>> queryRelay(
    List<NostrFilter> filters, {
    Duration timeout = const Duration(seconds: 8),
  }) {
    if (!filters.single.kinds.contains(_desktopMessage)) {
      return Future.value(const []);
    }
    final query = Completer<List<NostrEvent>>();
    messageQueries.add(query);
    return query.future;
  }

  @override
  Future<List<NostrEvent>> fetchHistory(
    NostrFilter filter, {
    Duration timeout = const Duration(seconds: 8),
  }) async {
    if (filter.kinds.contains(EventKind.forumPost)) {
      forumPostReads++;
      await forumPostsHeld?.future;
      if (forumPostsError case final error?) throw error;
      return forumPosts;
    }
    if (filter.kinds.contains(_desktopMessage)) {
      fallbackReads++;
      throw fallbackError;
    }
    return const [];
  }
}

/// The relay's HTTP query endpoint failing in a way that starts the fallback.
final _bridgeDown = RelayQueryException(
  500,
  '{"error":"internal server error"}',
);

/// The forum list over [session], with the app's provider retry policy
/// unless [retry] replaces it. Building it with [open] false and then true
/// leaves the forum and returns.
Widget _buildForumList(
  _ForumListSession session, {
  bool open = true,
  Duration? Function(int retryCount, Object error) retry = relayProviderRetry,
}) => _buildLiveForum(
  session,
  open
      ? ForumPostsView(
          channel: _forumChannel,
          currentPubkey: session.keys.public,
        )
      : const SizedBox(),
  retry: retry,
  overrides: [
    relayConfigProvider.overrideWithBuild(
      (_, _) => RelayConfig(
        baseUrl: 'https://relay.example',
        nsec: session.keys.nsec,
      ),
    ),
  ],
);

/// Signs another account in on the same relay while the forum list stays on
/// screen.
void _switchAccount(WidgetTester tester) {
  ProviderScope.containerOf(tester.element(find.byType(ForumPostsView)))
      .read(relayConfigProvider.notifier)
      .update(
        baseUrl: 'https://relay.example',
        nsec: nostr.Keys.generate().nsec,
      );
}

/// The posts the list shows, top to bottom.
List<String> _shownPosts(WidgetTester tester) => [
  for (final card in tester.widgetList<ForumPostCard>(
    find.byType(ForumPostCard),
  ))
    card.post.content,
];

/// Lets answered reads, and reads that a tap or the timer started, reach the
/// screen. The clock moves a tick because a read started outside a frame can
/// wait for a zero-length timer.
Future<void> _settle(WidgetTester tester) async {
  await tester.pump(const Duration(milliseconds: 1));
  await tester.pump();
}

/// Lets [seconds] pass one second at a time, so the screen follows each
/// timer before the next one fires.
Future<void> _elapse(WidgetTester tester, {required int seconds}) async {
  for (var second = 0; second < seconds; second++) {
    await tester.pump(const Duration(seconds: 1));
  }
  await _settle(tester);
}

/// Unmounts the list once the live subscriptions its post cards opened have
/// stopped waiting for the relay to confirm them.
Future<void> _unmount(WidgetTester tester) async {
  await tester.pump(const Duration(seconds: 1));
  await tester.pumpWidget(const SizedBox());
}

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    _testPrefs = await SharedPreferences.getInstance();
  });

  test('cancels a captured forum delivery after the community changes', () {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    container
        .read(relayConfigProvider.notifier)
        .update(baseUrl: 'https://first.example');
    final delivery = ForumEventDelivery.capture(container);

    container
        .read(relayConfigProvider.notifier)
        .update(baseUrl: 'https://second.example');

    expect(
      delivery.createPost(channelId: _channelId, content: 'Queued post'),
      throwsA(
        isA<StateError>().having(
          (error) => error.message,
          'message',
          contains('active community changed'),
        ),
      ),
    );
  });

  group('forum polling after a relay deadline', () {
    final deadline = RelayException(503, '{"error":"query timed out"}');
    final surfaces = {
      'posts view (15s)': (
        ForumPostsView(channel: _forumChannel, currentPubkey: 'self'),
        const Duration(seconds: 15),
      ),
      'thread page (10s)': (
        const ForumThreadPage(
          channelId: _channelId,
          postEventId: 'post1',
          currentPubkey: 'self',
          isMember: true,
          isArchived: false,
        ),
        const Duration(seconds: 10),
      ),
    };
    for (final MapEntry(key: name, value: (surface, interval))
        in surfaces.entries) {
      testWidgets('$name pauses on a deadline', (tester) async {
        final session = _CountingForumSession(deadline);
        await tester.pumpWidget(_buildLiveForum(session, surface));
        await tester.pump();
        final settled = session.fetchCount;
        expect(session.forumAttempts, 1);
        for (var tick = 0; tick < 4; tick++) {
          await tester.pump(interval);
        }
        expect(session.fetchCount, settled);
        await tester.pumpWidget(const SizedBox());
      });

      testWidgets('$name keeps polling after an ordinary error', (
        tester,
      ) async {
        final session = _CountingForumSession(Exception('reset'));
        await tester.pumpWidget(_buildLiveForum(session, surface));
        await tester.pump();
        final settled = session.fetchCount;
        await tester.pump(interval);
        await tester.pump();
        expect(session.fetchCount, greaterThan(settled));
        await tester.pumpWidget(const SizedBox());
      });

      for (final (kind, error) in [
        ('deadline', deadline as Object),
        ('ordinary error', Exception('reset') as Object),
      ]) {
        testWidgets('$name Retry after a $kind loads once', (tester) async {
          final session = _CountingForumSession(error);
          await tester.pumpWidget(_buildLiveForum(session, surface));
          await tester.pump();
          await tester.pump();
          final retry = find.byKey(const ValueKey('load-error-retry'));
          expect(retry, findsOneWidget);
          final before = session.forumAttempts;
          session.error = null;
          await tester.tap(retry);
          await tester.pump();
          await tester.pump();
          expect(session.forumAttempts, before + 1);
          // The post list settles empty; the thread page has no fake post,
          // so it settles on not-found again (the count shows the reload).
          if (surface is ForumPostsView) expect(retry, findsNothing);
          await tester.pumpWidget(const SizedBox());
        });

        testWidgets('$name hides Retry while a $kind retry is pending', (
          tester,
        ) async {
          final session = _CountingForumSession(error);
          await tester.pumpWidget(_buildLiveForum(session, surface));
          await tester.pump();
          await tester.pump();
          final retry = find.byKey(const ValueKey('load-error-retry'));
          expect(retry, findsOneWidget);
          final before = session.forumAttempts;
          final park = session.park = Completer<void>();
          await tester.tap(retry);
          await tester.pump();
          await tester.pump();
          expect(retry, findsNothing);
          expect(session.forumAttempts, before + 1);
          // The replacement fails the same way and settles on Retry again.
          park.complete();
          await tester.pump();
          await tester.pump();
          expect(retry, findsOneWidget);
          expect(session.forumAttempts, before + 1);
          await tester.pumpWidget(const SizedBox());
        });
      }

      testWidgets('$name shows no Retry while loading', (tester) async {
        final session = _CountingForumSession(deadline)
          ..park = Completer<void>();
        await tester.pumpWidget(_buildLiveForum(session, surface));
        await tester.pump();
        expect(session.forumAttempts, 1);
        expect(find.byKey(const ValueKey('load-error-retry')), findsNothing);
        session.park!.complete();
        await tester.pump();
        await tester.pump();
        expect(find.byKey(const ValueKey('load-error-retry')), findsOneWidget);
        await tester.pumpWidget(const SizedBox());
      });

      testWidgets('$name reopening retries a deadline', (tester) async {
        final session = _CountingForumSession(deadline);
        await tester.pumpWidget(_buildLiveForum(session, surface));
        await tester.pump();
        expect(session.forumAttempts, 1);
        await tester.pumpWidget(_buildLiveForum(session, const SizedBox()));
        await tester.pumpWidget(_buildLiveForum(session, surface));
        await tester.pump();
        await tester.pump();
        expect(session.forumAttempts, 2);
        for (var tick = 0; tick < 4; tick++) {
          await tester.pump(interval);
        }
        expect(session.forumAttempts, 2);
        await tester.pumpWidget(const SizedBox());
      });
    }
  });

  group('forum list with desktop and agent posts', () {
    const messagesFailed = 'Couldn’t load desktop and agent posts';
    final retryMessages = find.widgetWithText(TextButton, 'Retry');
    final messagesLoading = find.byWidgetPredicate(
      (widget) =>
          widget is BuzzLoadingIndicator &&
          widget.semanticLabel == 'Loading desktop and agent posts',
    );
    final mobilePost = _listEvent(
      'Mobile post',
      kind: EventKind.forumPost,
      createdAt: 200,
    );

    testWidgets('shows mobile posts while the desktop and agent read is '
        'pending, then its failure, then its posts after Retry', (
      tester,
    ) async {
      final session = _ForumListSession(forumPosts: [mobilePost]);
      await tester.pumpWidget(_buildForumList(session));
      await _settle(tester);

      // The mobile post shows before the desktop and agent query answers.
      expect(_shownPosts(tester), ['Mobile post']);
      expect(messagesLoading, findsOneWidget);
      expect(session.messageQueries, hasLength(1));

      // The timer reads the forum posts again and leaves the pending query
      // alone.
      await tester.pump(const Duration(seconds: 15));
      await _settle(tester);
      expect(session.forumPostReads, 2);
      expect(session.messageQueries, hasLength(1));

      // The query fails, and so does the WebSocket read that follows it.
      session.messageQueries.last.completeError(_bridgeDown);
      await _settle(tester);
      expect(session.fallbackReads, 1);
      expect(find.text(messagesFailed), findsOneWidget);
      expect(messagesLoading, findsNothing);
      expect(_shownPosts(tester), ['Mobile post']);
      // The failure stays until Retry or the timer; it is not retried at once.
      await tester.pump(const Duration(seconds: 1));
      expect(session.messageQueries, hasLength(1));
      expect(find.text(messagesFailed), findsOneWidget);

      await tester.tap(retryMessages);
      await _settle(tester);
      expect(session.messageQueries, hasLength(2));
      expect(find.text(messagesFailed), findsNothing);
      expect(messagesLoading, findsOneWidget);

      session.messageQueries.last.complete([
        _listEvent('Agent post', kind: _agentMessage, createdAt: 100),
        _listEvent('Desktop post', kind: _desktopMessage, createdAt: 300),
      ]);
      await _settle(tester);
      expect(find.text(messagesFailed), findsNothing);
      expect(messagesLoading, findsNothing);
      expect(_shownPosts(tester), [
        'Desktop post',
        'Mobile post',
        'Agent post',
      ]);
      await _unmount(tester);
    });

    testWidgets('shows the failure, not an empty forum, when there are no '
        'mobile posts', (tester) async {
      final session = _ForumListSession();
      await tester.pumpWidget(_buildForumList(session));
      await _settle(tester);

      // The forum is not empty until the desktop and agent read says so too.
      expect(find.text('No posts yet'), findsNothing);

      session.messageQueries.last.completeError(_bridgeDown);
      await _settle(tester);
      expect(find.text(messagesFailed), findsOneWidget);
      expect(find.text('No posts yet'), findsNothing);

      await tester.tap(find.byKey(const ValueKey('load-error-retry')));
      await _settle(tester);
      expect(session.messageQueries, hasLength(2));
      // A read that finds no desktop or agent posts is not a failure.
      session.messageQueries.last.complete(const []);
      await _settle(tester);
      expect(find.text(messagesFailed), findsNothing);
      expect(find.text('No posts yet'), findsOneWidget);
      await _unmount(tester);
    });

    testWidgets('keeps the desktop and agent posts that loaded beside the '
        'error when a later read of them fails', (tester) async {
      final session = _ForumListSession(forumPosts: [mobilePost]);
      await tester.pumpWidget(_buildForumList(session));
      await _settle(tester);
      session.messageQueries.last.complete([
        _listEvent('Desktop post', kind: _desktopMessage, createdAt: 300),
        _listEvent('Agent post', kind: _agentMessage, createdAt: 100),
      ]);
      await _settle(tester);

      // The next read on the timer fails.
      await tester.pump(const Duration(seconds: 15));
      await _settle(tester);
      session.messageQueries.last.completeError(_bridgeDown);
      await _settle(tester);

      expect(session.messageQueries, hasLength(2));
      expect(_shownPosts(tester), [
        'Desktop post',
        'Mobile post',
        'Agent post',
      ]);
      expect(find.text(messagesFailed), findsOneWidget);
      expect(retryMessages, findsOneWidget);
      await _unmount(tester);
    });

    testWidgets('after the desktop and agent read is refused access, hides '
        'the posts and stops the timer until reopening or Retry succeeds', (
      tester,
    ) async {
      final desktopPost = _listEvent(
        'Desktop post',
        kind: _desktopMessage,
        createdAt: 300,
      );
      final session = _ForumListSession(forumPosts: [mobilePost]);
      final readFailed = session.fallbackError;
      await tester.pumpWidget(_buildForumList(session));
      await _settle(tester);
      session.messageQueries.last.complete([desktopPost]);
      await _settle(tester);
      expect(_shownPosts(tester), ['Desktop post', 'Mobile post']);

      // The next read on the timer is refused access to the channel.
      session.fallbackError = RelayClosedException(
        RelayCall.history,
        'restricted: not a channel member',
      );
      await tester.pump(const Duration(seconds: 15));
      await _settle(tester);
      session.messageQueries.last.completeError(_bridgeDown);
      await _settle(tester);
      expect(_shownPosts(tester), isEmpty);
      expect(find.text('Failed to load posts'), findsOneWidget);

      // The timer sends neither read after a refusal.
      for (var tick = 0; tick < 2; tick++) {
        await tester.pump(const Duration(seconds: 15));
        await _settle(tester);
      }
      expect(session.forumPostReads, 2);
      expect(session.messageQueries, hasLength(2));
      expect(find.text('Failed to load posts'), findsOneWidget);

      // Reopening the forum reads both again. The posts from before the
      // refusal stay hidden while that is pending, and when it fails for
      // another reason.
      session.fallbackError = readFailed;
      await tester.pumpWidget(_buildForumList(session, open: false));
      await tester.pumpWidget(_buildForumList(session));
      await _settle(tester);
      expect(session.forumPostReads, 3);
      expect(session.messageQueries, hasLength(3));
      expect(_shownPosts(tester), isEmpty);
      session.messageQueries.last.completeError(_bridgeDown);
      await _settle(tester);
      expect(_shownPosts(tester), isEmpty);
      expect(find.text('Failed to load posts'), findsOneWidget);
      expect(find.text(messagesFailed), findsNothing);

      // Retry reads both again, and a read that succeeds shows the posts.
      await tester.tap(find.byKey(const ValueKey('load-error-retry')));
      await _settle(tester);
      expect(session.forumPostReads, 4);
      expect(session.messageQueries, hasLength(4));
      session.messageQueries.last.complete([desktopPost]);
      await _settle(tester);
      expect(_shownPosts(tester), ['Desktop post', 'Mobile post']);
      await _unmount(tester);
    });

    testWidgets('after the forum-post read is refused access, hides the '
        'posts and reads again only on reopening or Retry, until a Retry '
        'succeeds', (tester) async {
      final desktopPost = _listEvent(
        'Desktop post',
        kind: _desktopMessage,
        createdAt: 300,
      );
      final session = _ForumListSession(forumPosts: [mobilePost]);
      // The app's own retry policy for failed reads applies throughout.
      Widget list({bool open = true}) => _buildForumList(session, open: open);
      await tester.pumpWidget(list());
      await _settle(tester);
      session.messageQueries.last.complete([desktopPost]);
      await _settle(tester);
      expect(_shownPosts(tester), ['Desktop post', 'Mobile post']);

      // On the next timer read the relay refuses the forum-post read, and
      // answers the desktop and agent query with no posts.
      session.forumPostsError = RelayClosedException(
        RelayCall.history,
        'restricted: not a channel member',
      );
      await tester.pump(const Duration(seconds: 15));
      await _settle(tester);
      session.messageQueries.last.complete(const []);
      await _settle(tester);
      expect(_shownPosts(tester), isEmpty);
      expect(find.text('Failed to load posts'), findsOneWidget);

      // Nothing reads again on its own: not the retry policy, which repeats
      // an ordinary failure for most of a minute, and not the timer.
      await _elapse(tester, seconds: 90);
      expect(session.forumPostReads, 2);
      expect(session.messageQueries, hasLength(2));
      expect(_shownPosts(tester), isEmpty);
      expect(find.text('Failed to load posts'), findsOneWidget);

      // Reopening the forum reads both again, and is refused again.
      await tester.pumpWidget(list(open: false));
      await tester.pumpWidget(list());
      await _settle(tester);
      session.messageQueries.last.complete(const []);
      await _settle(tester);
      expect(session.forumPostReads, 3);
      expect(session.messageQueries, hasLength(3));
      expect(_shownPosts(tester), isEmpty);
      expect(find.text('Failed to load posts'), findsOneWidget);

      // Retry reads both again, and the forum-post read times out. With the
      // refusal standing that is one request: the failure is back at once,
      // and neither read is sent again through the time the retry policy
      // would repeat a failed read, or by the timer.
      session.forumPostsError = RelayTimeoutException(
        RelayCall.history,
        'Relay history request timed out',
      );
      final forumPostsHeld = session.forumPostsHeld = Completer<void>();
      await tester.tap(find.byKey(const ValueKey('load-error-retry')));
      await _settle(tester);
      session.messageQueries.last.complete(const []);
      await _settle(tester);
      // The list shows loading while the refused read is pending.
      expect(find.byType(BuzzLoadingIndicator), findsOneWidget);
      expect(find.text('Failed to load posts'), findsNothing);
      forumPostsHeld.complete();
      session.forumPostsHeld = null;
      await _settle(tester);
      for (var checked = 0; checked < 3; checked++) {
        expect(session.forumPostReads, 4);
        expect(session.messageQueries, hasLength(4));
        expect(_shownPosts(tester), isEmpty);
        expect(find.text('Failed to load posts'), findsOneWidget);
        expect(find.byKey(const ValueKey('load-error-retry')), findsOneWidget);
        await _elapse(tester, seconds: 30);
      }

      // With access back, Retry reads both again and shows the posts.
      session.forumPostsError = null;
      await tester.tap(find.byKey(const ValueKey('load-error-retry')));
      await _settle(tester);
      expect(session.forumPostReads, 5);
      expect(session.messageQueries, hasLength(5));
      session.messageQueries.last.complete([desktopPost]);
      await _settle(tester);
      expect(_shownPosts(tester), ['Desktop post', 'Mobile post']);

      // The timer reads both again.
      await _elapse(tester, seconds: 15);
      expect(session.forumPostReads, greaterThan(5));
      expect(session.messageQueries.length, greaterThan(5));
      session.messageQueries.last.complete([desktopPost]);

      // With no refusal standing, a timeout is an ordinary failure again:
      // the forum-post read is repeated.
      session.forumPostsError = RelayTimeoutException(
        RelayCall.history,
        'Relay history request timed out',
      );
      await _elapse(tester, seconds: 15);
      session.messageQueries.last.complete([desktopPost]);
      final readsAfterTimeout = session.forumPostReads;
      await _elapse(tester, seconds: 10);
      expect(session.forumPostReads, greaterThan(readsAfterTimeout));
      await _unmount(tester);
    });

    testWidgets('after another account signs in on the same relay, shows '
        'none of the posts the earlier account loaded', (tester) async {
      final desktopPost = _listEvent(
        'Desktop post',
        kind: _desktopMessage,
        createdAt: 300,
      );
      final session = _ForumListSession(forumPosts: [mobilePost]);
      await tester.pumpWidget(_buildForumList(session));
      await _settle(tester);
      session.messageQueries.last.complete([desktopPost]);
      await _settle(tester);
      expect(_shownPosts(tester), ['Desktop post', 'Mobile post']);

      // Both reads start again for the new account. Nothing the earlier
      // account loaded shows while they are pending.
      final forumPostsHeld = session.forumPostsHeld = Completer<void>();
      _switchAccount(tester);
      await _settle(tester);
      expect(session.forumPostReads, 2);
      expect(session.messageQueries, hasLength(2));
      expect(_shownPosts(tester), isEmpty);
      expect(find.byType(BuzzLoadingIndicator), findsOneWidget);

      // The new account's desktop and agent read fails. The earlier
      // account's desktop post is not shown in its place.
      forumPostsHeld.complete();
      session.forumPostsHeld = null;
      session.messageQueries.last.completeError(_bridgeDown);
      await _settle(tester);
      expect(_shownPosts(tester), ['Mobile post']);
      expect(find.text(messagesFailed), findsOneWidget);

      // The timer reads again, and the new account's own posts show.
      await _elapse(tester, seconds: 15);
      session.messageQueries.last.complete([desktopPost]);
      await _settle(tester);
      expect(_shownPosts(tester), ['Desktop post', 'Mobile post']);

      // They stay on screen through the new account's later reads, pending
      // or failed, as posts do when no account changed.
      final laterReadHeld = session.forumPostsHeld = Completer<void>();
      await _elapse(tester, seconds: 15);
      expect(_shownPosts(tester), ['Desktop post', 'Mobile post']);
      session.messageQueries.last.completeError(_bridgeDown);
      await _settle(tester);
      expect(_shownPosts(tester), ['Desktop post', 'Mobile post']);
      expect(find.text(messagesFailed), findsOneWidget);
      laterReadHeld.complete();
      await _unmount(tester);
    });

    testWidgets('after another account signs in on the same relay, a failed '
        'read is not treated as the earlier account\'s refusal of access', (
      tester,
    ) async {
      final session = _ForumListSession(forumPosts: [mobilePost])
        ..forumPostsError = RelayClosedException(
          RelayCall.history,
          'restricted: not a channel member',
        );
      await tester.pumpWidget(_buildForumList(session));
      await _settle(tester);
      session.messageQueries.last.complete(const []);
      await _settle(tester);
      expect(find.text('Failed to load posts'), findsOneWidget);
      // The refusal stops the timer for the account that was refused.
      await _elapse(tester, seconds: 30);
      expect(session.forumPostReads, 1);
      expect(session.messageQueries, hasLength(1));

      // The new account's forum-post read times out. That is an ordinary
      // failure: the retry policy repeats the read, and the timer keeps
      // sending the desktop and agent read.
      session.forumPostsError = RelayTimeoutException(
        RelayCall.history,
        'Relay history request timed out',
      );
      _switchAccount(tester);
      await _settle(tester);
      expect(session.forumPostReads, 2);
      expect(session.messageQueries, hasLength(2));
      session.messageQueries.last.complete(const []);
      await _elapse(tester, seconds: 30);
      expect(session.forumPostReads, greaterThan(2));
      expect(session.messageQueries.length, greaterThan(2));
      session.messageQueries.last.complete(const []);
      await _unmount(tester);
    });

    testWidgets('a forum-post read that answers after a newer read was '
        'refused access does not end the refusal', (tester) async {
      final session = _ForumListSession(forumPosts: [mobilePost]);
      await tester.pumpWidget(_buildForumList(session));
      await _settle(tester);
      session.messageQueries.last.complete(const []);
      await _settle(tester);
      expect(_shownPosts(tester), ['Mobile post']);

      // The read the timer starts gets no answer yet.
      final olderRead = session.forumPostsHeld = Completer<void>();
      await _elapse(tester, seconds: 15);
      session.messageQueries.last.complete(const []);
      expect(session.forumPostReads, 2);

      // The next timer read starts while that one is waiting, and is
      // refused.
      session.forumPostsHeld = null;
      session.forumPostsError = RelayClosedException(
        RelayCall.history,
        'restricted: not a channel member',
      );
      await _elapse(tester, seconds: 15);
      session.messageQueries.last.complete(const []);
      await _settle(tester);
      expect(session.forumPostReads, 3);
      expect(find.text('Failed to load posts'), findsOneWidget);

      // The older read now answers with posts. Its answer is not used.
      session.forumPostsError = null;
      olderRead.complete();
      await _settle(tester);
      expect(_shownPosts(tester), isEmpty);
      expect(find.text('Failed to load posts'), findsOneWidget);

      // The refusal still stands, so a Retry that times out is one request.
      session.forumPostsError = RelayTimeoutException(
        RelayCall.history,
        'Relay history request timed out',
      );
      await tester.tap(find.byKey(const ValueKey('load-error-retry')));
      await _settle(tester);
      session.messageQueries.last.complete(const []);
      await _settle(tester);
      for (var checked = 0; checked < 3; checked++) {
        expect(session.forumPostReads, 4);
        expect(session.messageQueries, hasLength(4));
        expect(find.text('Failed to load posts'), findsOneWidget);
        expect(find.byKey(const ValueKey('load-error-retry')), findsOneWidget);
        await _elapse(tester, seconds: 30);
      }
      await _unmount(tester);
    });

    testWidgets('a forum-post read that is refused access after a newer '
        'read succeeded does not start a refusal', (tester) async {
      final session = _ForumListSession(forumPosts: [mobilePost]);
      await tester.pumpWidget(_buildForumList(session));
      await _settle(tester);
      session.messageQueries.last.complete(const []);
      await _settle(tester);

      // The read the timer starts gets no answer yet, and the next timer
      // read succeeds while it is waiting.
      final olderRead = session.forumPostsHeld = Completer<void>();
      await _elapse(tester, seconds: 15);
      session.messageQueries.last.complete(const []);
      session.forumPostsHeld = null;
      await _elapse(tester, seconds: 15);
      session.messageQueries.last.complete(const []);
      await _settle(tester);
      expect(session.forumPostReads, 3);

      // The older read is now refused. Its answer is not used.
      session.forumPostsError = RelayClosedException(
        RelayCall.history,
        'restricted: not a channel member',
      );
      olderRead.complete();
      await _settle(tester);
      expect(_shownPosts(tester), ['Mobile post']);

      // With no refusal standing, a timeout is an ordinary failure: the
      // forum-post read is repeated.
      session.forumPostsError = RelayTimeoutException(
        RelayCall.history,
        'Relay history request timed out',
      );
      await _elapse(tester, seconds: 15);
      session.messageQueries.last.complete(const []);
      final readsAfterTimeout = session.forumPostReads;
      await _elapse(tester, seconds: 10);
      expect(session.forumPostReads, greaterThan(readsAfterTimeout));
      await _unmount(tester);
    });

    testWidgets('after another account signs in, a forum-post read that '
        'answers after a newer read failed does not bring back the earlier '
        'account\'s refusal', (tester) async {
      final session = _ForumListSession(forumPosts: [mobilePost])
        ..forumPostsError = RelayClosedException(
          RelayCall.history,
          'restricted: not a channel member',
        );
      await tester.pumpWidget(_buildForumList(session, retry: _noRetry));
      await _settle(tester);
      session.messageQueries.last.complete(const []);
      await _settle(tester);
      expect(find.text('Failed to load posts'), findsOneWidget);

      // The new account's first read gets no answer yet.
      final olderRead = session.forumPostsHeld = Completer<void>();
      session.forumPostsError = null;
      _switchAccount(tester);
      await _settle(tester);
      session.messageQueries.last.complete(const []);
      expect(session.forumPostReads, 2);

      // The timer starts a newer read, which times out.
      session.forumPostsHeld = null;
      session.forumPostsError = RelayTimeoutException(
        RelayCall.history,
        'Relay history request timed out',
      );
      await _elapse(tester, seconds: 15);
      session.messageQueries.last.complete(const []);
      await _settle(tester);
      expect(session.forumPostReads, 3);

      // The older read answers with posts. Its answer is not used.
      session.forumPostsError = null;
      olderRead.complete();
      await _settle(tester);
      expect(_shownPosts(tester), isEmpty);

      // The next timer read times out as well. Both timeouts are ordinary
      // failures, so the timer keeps reading, and a read that succeeds
      // shows the posts.
      session.forumPostsError = RelayTimeoutException(
        RelayCall.history,
        'Relay history request timed out',
      );
      await _elapse(tester, seconds: 15);
      session.messageQueries.last.complete(const []);
      await _settle(tester);
      expect(session.forumPostReads, 4);
      session.forumPostsError = null;
      await _elapse(tester, seconds: 15);
      session.messageQueries.last.complete(const []);
      await _settle(tester);
      expect(session.forumPostReads, 5);
      expect(_shownPosts(tester), ['Mobile post']);
      await _unmount(tester);
    });

    testWidgets('after another account signs in, a desktop and agent read '
        'that answers after a newer read failed does not bring back the '
        'earlier account\'s refusal', (tester) async {
      final session = _ForumListSession(forumPosts: [mobilePost]);
      final readFailed = session.fallbackError;
      session.fallbackError = RelayClosedException(
        RelayCall.history,
        'restricted: not a channel member',
      );
      await tester.pumpWidget(_buildForumList(session));
      await _settle(tester);
      session.messageQueries.last.completeError(_bridgeDown);
      await _settle(tester);
      expect(find.text('Failed to load posts'), findsOneWidget);

      // The new account's first desktop and agent read gets no answer yet.
      session.fallbackError = readFailed;
      _switchAccount(tester);
      await _settle(tester);
      final olderRead = session.messageQueries.last;

      // A newer read starts, as it does after a post is deleted, and fails.
      ProviderScope.containerOf(
        tester.element(find.byType(ForumPostsView)),
      ).invalidate(forumMessagesProvider(_channelId));
      await _settle(tester);
      expect(session.messageQueries, hasLength(3));
      session.messageQueries.last.completeError(_bridgeDown);
      await _settle(tester);
      expect(_shownPosts(tester), ['Mobile post']);
      expect(find.text(messagesFailed), findsOneWidget);

      // The older read answers. Its answer is not used: when the timer read
      // fails too, the posts stay on screen with the failure beside them.
      olderRead.complete(const []);
      await _settle(tester);
      await _elapse(tester, seconds: 15);
      expect(session.messageQueries, hasLength(4));
      session.messageQueries.last.completeError(_bridgeDown);
      await _settle(tester);
      expect(_shownPosts(tester), ['Mobile post']);
      expect(find.text(messagesFailed), findsOneWidget);
      await _unmount(tester);
    });

    testWidgets('after another account signs in and is refused the '
        'forum-post read, keeps that refusal through a later failed read', (
      tester,
    ) async {
      final session = _ForumListSession(forumPosts: [mobilePost]);
      await tester.pumpWidget(_buildForumList(session));
      await _settle(tester);
      session.messageQueries.last.complete(const []);
      await _settle(tester);
      expect(_shownPosts(tester), ['Mobile post']);

      session.forumPostsError = RelayClosedException(
        RelayCall.history,
        'restricted: not a channel member',
      );
      _switchAccount(tester);
      await _settle(tester);
      session.messageQueries.last.complete(const []);
      await _settle(tester);
      expect(_shownPosts(tester), isEmpty);
      expect(find.text('Failed to load posts'), findsOneWidget);

      // Retry: the forum-post read waits long enough for the timer to
      // fire, and then times out. The timer sends neither read meanwhile.
      final retryHeld = session.forumPostsHeld = Completer<void>();
      session.forumPostsError = RelayTimeoutException(
        RelayCall.history,
        'Relay history request timed out',
      );
      await tester.tap(find.byKey(const ValueKey('load-error-retry')));
      await _settle(tester);
      session.messageQueries.last.complete(const []);
      await _elapse(tester, seconds: 20);
      expect(session.forumPostReads, 3);
      expect(session.messageQueries, hasLength(3));
      expect(find.byType(BuzzLoadingIndicator), findsOneWidget);

      retryHeld.complete();
      session.forumPostsHeld = null;
      await _elapse(tester, seconds: 30);
      expect(session.forumPostReads, 3);
      expect(session.messageQueries, hasLength(3));
      expect(_shownPosts(tester), isEmpty);
      expect(find.text('Failed to load posts'), findsOneWidget);
      await _unmount(tester);
    });

    testWidgets('after another account signs in and is refused the desktop '
        'and agent read, keeps that refusal through a later failed read', (
      tester,
    ) async {
      final session = _ForumListSession(forumPosts: [mobilePost]);
      final readFailed = session.fallbackError;
      await tester.pumpWidget(_buildForumList(session));
      await _settle(tester);
      session.messageQueries.last.complete(const []);
      await _settle(tester);
      expect(_shownPosts(tester), ['Mobile post']);

      session.fallbackError = RelayClosedException(
        RelayCall.history,
        'restricted: not a channel member',
      );
      _switchAccount(tester);
      await _settle(tester);
      session.messageQueries.last.completeError(_bridgeDown);
      await _settle(tester);
      expect(_shownPosts(tester), isEmpty);
      expect(find.text('Failed to load posts'), findsOneWidget);

      // Retry: the desktop and agent read fails another way. The list stays
      // hidden, and the timer sends neither read.
      session.fallbackError = readFailed;
      await tester.tap(find.byKey(const ValueKey('load-error-retry')));
      await _settle(tester);
      session.messageQueries.last.completeError(_bridgeDown);
      await _elapse(tester, seconds: 30);
      expect(session.forumPostReads, 3);
      expect(session.messageQueries, hasLength(3));
      expect(_shownPosts(tester), isEmpty);
      expect(find.text('Failed to load posts'), findsOneWidget);
      await _unmount(tester);
    });

    testWidgets('stops reading desktop and agent posts on the timer after a '
        'relay deadline, until the forum is reopened or Retry', (tester) async {
      final deadline = RelayQueryException(503, '{"error":"query timed out"}');
      final session = _ForumListSession(forumPosts: [mobilePost]);
      await tester.pumpWidget(_buildForumList(session));
      await _settle(tester);

      session.messageQueries.last.completeError(deadline);
      await _settle(tester);
      expect(find.text(messagesFailed), findsOneWidget);
      expect(_shownPosts(tester), ['Mobile post']);

      for (var tick = 0; tick < 2; tick++) {
        await tester.pump(const Duration(seconds: 15));
        await _settle(tester);
      }
      // The forum-post read is not paused by the other read's deadline.
      expect(session.forumPostReads, 3);
      expect(session.messageQueries, hasLength(1));
      expect(session.fallbackReads, 0);

      await tester.pumpWidget(_buildForumList(session, open: false));
      await tester.pumpWidget(_buildForumList(session));
      await _settle(tester);
      expect(session.messageQueries, hasLength(2));

      session.messageQueries.last.completeError(deadline);
      await _settle(tester);
      await tester.tap(retryMessages);
      await _settle(tester);
      expect(session.messageQueries, hasLength(3));
      await _unmount(tester);
    });

    testWidgets('pull to refresh reads both kinds of post again', (
      tester,
    ) async {
      final session = _ForumListSession(forumPosts: [mobilePost]);
      await tester.pumpWidget(_buildForumList(session));
      await _settle(tester);
      session.messageQueries.last.complete(const []);
      await _settle(tester);

      await tester.timedDrag(
        find.byType(ListView),
        const Offset(0, 320),
        const Duration(milliseconds: 500),
      );
      await tester.pump(const Duration(milliseconds: 300));
      await _settle(tester);
      expect(session.forumPostReads, 2);
      expect(session.messageQueries, hasLength(2));

      session.messageQueries.last.complete([
        _listEvent('Desktop post', kind: _desktopMessage, createdAt: 300),
      ]);
      await _settle(tester);
      expect(_shownPosts(tester), ['Desktop post', 'Mobile post']);
      await _unmount(tester);
    });

    testWidgets('reads the desktop and agent posts again after one is '
        'deleted', (tester) async {
      final session = _ForumListSession();
      await tester.pumpWidget(_buildForumList(session));
      await _settle(tester);
      session.messageQueries.last.complete([
        _listEvent(
          'Desktop post',
          kind: _desktopMessage,
          createdAt: 100,
          pubkey: session.keys.public,
        ),
      ]);
      await _settle(tester);

      await tester.longPress(find.byType(ForumPostCard));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete post'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
      await tester.pumpAndSettle();

      // The deletion reached the relay, signed by the post's author.
      final deletion = session.published.single;
      expect(deletion.kind, EventKind.deletion);
      expect(deletion.pubkey, session.keys.public);
      expect(deletion.tags, [
        ['h', _channelId],
        ['e', 'id of Desktop post'],
      ]);
      // The list then reads the desktop and agent posts again.
      expect(session.messageQueries, hasLength(2));
      session.messageQueries.last.complete(const []);
      await _settle(tester);
      expect(find.text('No posts yet'), findsOneWidget);
      await _unmount(tester);
    });
  });

  group('ForumPostCard', () {
    testWidgets('renders author name and content', (tester) async {
      await tester.pumpWidget(
        _buildPostCard(
          post: _makePost(),
          users: const {'alice': _aliceProfile},
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Alice'), findsOneWidget);
      expect(find.text('Hello forum'), findsOneWidget);
    });

    testWidgets('an author only a background read cached gets its verified '
        'name', (tester) async {
      final cache = _SeenUsers(const {'alice': _aliceProfile}, {'alice'});
      await tester.pumpWidget(
        _buildPostCard(post: _makePost(), cache: () => cache),
      );
      await tester.pumpAndSettle();

      expect(find.text('Alice'), findsOneWidget);
      expect(cache.seen, {'alice'});
    });

    testWidgets('asks once for a referenced key that has no profile', (
      tester,
    ) async {
      final mary = 'b' * 64;
      final session = _CountingForumSession(null);
      final post = _makePost(
        content: 'Thanks @Mary',
        tags: [
          ['h', _channelId],
          ['mention', mary],
        ],
      );
      Widget card(bool mounted) => ProviderScope(
        overrides: [
          relaySessionProvider.overrideWith(() => session),
          knownAgentPubkeysProvider.overrideWithValue(const {}),
          savedPrefsProvider.overrideWithValue(_testPrefs),
        ],
        child: MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: mounted
                ? ForumPostCard(post: post, currentPubkey: 'self', onTap: () {})
                : const SizedBox(),
          ),
        ),
      );

      // The relay answers with no profile for Mary; remounting the card
      // must not ask again.
      for (final mounted in [true, false, true]) {
        await tester.pumpWidget(card(mounted));
        await tester.pump(const Duration(milliseconds: 100));
        await tester.pump();
      }

      await tester.pumpWidget(card(false));
      await tester.pump(const Duration(seconds: 1));

      expect(session.profileRequestsFor(mary), 1);
    });

    testWidgets('shows compact npub when no profile', (tester) async {
      await tester.pumpWidget(
        _buildPostCard(
          post: _makePost(
            pubkey:
                'abcdef0000000000000000000000000000000000000000000000000000000000',
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('npub140x\u2026etzk'), findsOneWidget);
    });

    testWidgets('uses directory classification for uncached author avatar', (
      tester,
    ) async {
      await tester.pumpWidget(
        _buildPostCard(
          post: _makePost(pubkey: 'directory-agent'),
          knownAgentPubkeys: const {'directory-agent'},
        ),
      );
      await tester.pumpAndSettle();

      expect(
        tester.widget<AvatarImage>(find.byType(AvatarImage)).isAgent,
        isTrue,
      );
    });

    testWidgets('keeps human author avatar circular', (tester) async {
      await tester.pumpWidget(
        _buildPostCard(
          post: _makePost(),
          users: const {'alice': _aliceProfile},
        ),
      );
      await tester.pumpAndSettle();

      expect(
        tester.widget<AvatarImage>(find.byType(AvatarImage)).isAgent,
        isFalse,
      );
    });

    testWidgets(
      'constrains an older timestamp at large accessible text sizes',
      (tester) async {
        _setSurfaceSize(tester, const Size(240, 600));
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        await tester.pumpWidget(
          _buildPostCard(
            post: _makePost(
              createdAt:
                  DateTime.utc(2025, 12, 31, 12).millisecondsSinceEpoch ~/ 1000,
            ),
            users: const {
              'alice': UserProfile(
                pubkey: 'alice',
                displayName: 'A very long display name',
              ),
            },
            textScaler: const TextScaler.linear(2),
          ),
        );
        await tester.pumpAndSettle();

        final timestamp = tester.widget<Text>(find.text('12/31/2025'));
        expect(timestamp.maxLines, 1);
        expect(timestamp.overflow, TextOverflow.ellipsis);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('gives the author unused timestamp width', (tester) async {
      _setSurfaceSize(tester, const Size(320, 600));
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      final createdAt = DateTime.now().millisecondsSinceEpoch ~/ 1000 - 120;
      const displayName = 'A moderately long forum author name';

      await tester.pumpWidget(
        _buildPostCard(
          post: _makePost(createdAt: createdAt),
          users: const {
            'alice': UserProfile(pubkey: 'alice', displayName: displayName),
          },
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.getSize(find.text(displayName)).width, greaterThan(150));
      expect(find.text('2m ago'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('truncates long content', (tester) async {
      final longContent = 'A' * 300;
      await tester.pumpWidget(
        _buildPostCard(post: _makePost(content: longContent)),
      );
      await tester.pumpAndSettle();

      // Should show 200 chars + "..."
      expect(find.textContaining('${'A' * 200}...'), findsOneWidget);
    });

    testWidgets('shows reply count with correct pluralization', (tester) async {
      await tester.pumpWidget(
        _buildPostCard(
          post: _makePost(
            threadSummary: const ForumThreadSummary(
              replyCount: 1,
              descendantCount: 1,
              participants: [],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('1 reply'), findsOneWidget);

      await tester.pumpWidget(
        _buildPostCard(
          post: _makePost(
            threadSummary: const ForumThreadSummary(
              replyCount: 5,
              descendantCount: 5,
              participants: [],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('5 replies'), findsOneWidget);
    });

    testWidgets('hides thread summary when reply count is 0', (tester) async {
      await tester.pumpWidget(
        _buildPostCard(
          post: _makePost(
            threadSummary: const ForumThreadSummary(
              replyCount: 0,
              descendantCount: 0,
              participants: [],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('0 replies'), findsNothing);
    });

    testWidgets('calls onTap when tapped', (tester) async {
      var tapped = false;
      await tester.pumpWidget(
        _buildPostCard(post: _makePost(), onTap: () => tapped = true),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byType(ForumPostCard));
      expect(tapped, isTrue);
    });

    testWidgets('keeps media previews non-interactive in the post list', (
      tester,
    ) async {
      var tapped = false;
      const imageUrl = 'https://example.com/media/card.png';

      await tester.pumpWidget(
        _buildPostCard(
          post: _makePost(
            content: '![image]($imageUrl)',
            tags: const [
              ['h', _channelId],
              [
                'imeta',
                'url https://example.com/media/card.png',
                'm image/png',
              ],
            ],
          ),
          onTap: () => tapped = true,
        ),
      );
      await tester.pumpAndSettle();

      final preview = find.byKey(
        const ValueKey(
          'message-media-image-preview:https://example.com/media/card.png',
        ),
      );

      await tester.tapAt(tester.getCenter(preview));
      await tester.pumpAndSettle();

      expect(tapped, isTrue);
      expect(
        find.byKey(const ValueKey('message-media-image-viewer')),
        findsNothing,
      );
    });

    testWidgets('long press and Post actions open the action sheet', (
      tester,
    ) async {
      await tester.pumpWidget(_buildPostCard(post: _makePost()));
      await tester.pumpAndSettle();

      await tester.longPress(find.byType(ForumPostCard));
      await tester.pumpAndSettle();

      expect(find.text('Copy text'), findsOneWidget);

      await tester.tapAt(Offset.zero);
      await tester.pumpAndSettle();
      expect(find.text('Copy text'), findsNothing);

      await tester.tap(find.byTooltip('Post actions'));
      await tester.pumpAndSettle();
      expect(find.text('Copy text'), findsOneWidget);
    });

    testWidgets('holding Post actions opens the action sheet', (tester) async {
      await tester.pumpWidget(_buildPostCard(post: _makePost()));
      await tester.pumpAndSettle();

      await tester.longPress(find.byTooltip('Post actions'));
      await tester.pumpAndSettle();

      expect(find.text('Copy text'), findsOneWidget);
    });

    testWidgets('long press shows Delete only for own posts', (tester) async {
      // Own post — Delete should appear.
      await tester.pumpWidget(
        _buildPostCard(
          post: _makePost(pubkey: 'self'),
          currentPubkey: 'self',
          onDelete: (_) {},
        ),
      );
      await tester.pumpAndSettle();

      await tester.longPress(find.byType(ForumPostCard));
      await tester.pumpAndSettle();
      expect(find.text('Delete post'), findsOneWidget);

      // Dismiss sheet.
      await tester.tapAt(Offset.zero);
      await tester.pumpAndSettle();

      // Other's post — Delete should NOT appear.
      await tester.pumpWidget(
        _buildPostCard(
          post: _makePost(pubkey: 'other'),
          currentPubkey: 'self',
          onDelete: (_) {},
        ),
      );
      await tester.pumpAndSettle();

      await tester.longPress(find.byType(ForumPostCard));
      await tester.pumpAndSettle();
      expect(find.text('Delete post'), findsNothing);
    });

    testWidgets('delete confirmation dialog triggers onDelete', (tester) async {
      String? deletedId;
      await tester.pumpWidget(
        _buildPostCard(
          post: _makePost(pubkey: 'self', eventId: 'evt-to-delete'),
          currentPubkey: 'self',
          onDelete: (id) => deletedId = id,
        ),
      );
      await tester.pumpAndSettle();

      // Long press → action sheet.
      await tester.longPress(find.byType(ForumPostCard));
      await tester.pumpAndSettle();

      // Tap Delete post.
      await tester.tap(find.text('Delete post'));
      await tester.pumpAndSettle();

      // Confirmation dialog appears.
      expect(find.text('This cannot be undone.'), findsOneWidget);

      // Tap Delete button.
      await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
      await tester.pumpAndSettle();

      expect(deletedId, 'evt-to-delete');
    });
  });

  group('ForumPostsView', () {
    testWidgets('shows empty state for members', (tester) async {
      await tester.pumpWidget(
        _buildPostsView(postsResponse: const ForumPostsResponse(posts: [])),
      );
      await tester.pumpAndSettle();

      expect(find.text('No posts yet'), findsOneWidget);
      expect(
        find.text('Start a discussion by creating the first post.'),
        findsOneWidget,
      );
    });

    testWidgets('shows empty state for non-members', (tester) async {
      await tester.pumpWidget(
        _buildPostsView(
          postsResponse: const ForumPostsResponse(posts: []),
          channel: Channel(
            id: _channelId,
            name: 'design-forum',
            channelType: 'forum',
            visibility: 'open',
            description: '',
            createdBy: 'abc123',
            createdAt: DateTime(2025),
            memberCount: 5,
            isMember: false,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Join this forum to create posts.'), findsOneWidget);
    });

    testWidgets('shows FAB for members', (tester) async {
      await tester.pumpWidget(
        _buildPostsView(postsResponse: const ForumPostsResponse(posts: [])),
      );
      await tester.pumpAndSettle();

      expect(find.byType(FloatingActionButton), findsOneWidget);
      expect(find.byTooltip('New post'), findsOneWidget);
    });

    testWidgets('hides FAB for non-members', (tester) async {
      await tester.pumpWidget(
        _buildPostsView(
          postsResponse: const ForumPostsResponse(posts: []),
          channel: Channel(
            id: _channelId,
            name: 'design-forum',
            channelType: 'forum',
            visibility: 'open',
            description: '',
            createdBy: 'abc123',
            createdAt: DateTime(2025),
            memberCount: 5,
            isMember: false,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(FloatingActionButton), findsNothing);
    });

    testWidgets('renders post list', (tester) async {
      await tester.pumpWidget(
        _buildPostsView(
          headerHeight: 56,
          postsResponse: ForumPostsResponse(
            posts: [
              _makePost(content: 'First post'),
              _makePost(eventId: 'post2', content: 'Second post'),
            ],
          ),
          users: const {'alice': _aliceProfile},
        ),
      );
      await tester.pumpAndSettle();

      final first = find.byType(ForumPostCard).first;
      final list = find.byType(ListView).first;
      expect(tester.getTopLeft(first).dy - tester.getTopLeft(list).dy, 56.0);
      expect(find.text('First post'), findsOneWidget);
      expect(find.text('Second post'), findsOneWidget);
    });
  });

  group('ForumThreadPage', () {
    AvatarImage avatarIn(WidgetTester tester, Key key) =>
        tester.widget<AvatarImage>(
          find.descendant(
            of: find.byKey(key),
            matching: find.byType(AvatarImage),
          ),
        );

    testWidgets(
      'uses directory classification for an uncached original author',
      (tester) async {
        await tester.pumpWidget(
          _buildThreadPage(
            threadResponse: ForumThreadResponse(
              post: _makePost(pubkey: 'directory-agent'),
              replies: const [],
              totalReplies: 0,
            ),
            knownAgentPubkeys: const {'directory-agent'},
          ),
        );
        await tester.pumpAndSettle();

        expect(
          avatarIn(
            tester,
            const ValueKey('forum-original-avatar-post1'),
          ).isAgent,
          isTrue,
        );
      },
    );

    testWidgets('marks bot-role and profile-owned reply authors as agents', (
      tester,
    ) async {
      ThreadReply reply(String id, String pubkey) => ThreadReply(
        eventId: id,
        pubkey: pubkey,
        content: 'Automated reply',
        kind: 45003,
        createdAt: 2000,
        channelId: _channelId,
        tags: const [
          ['h', _channelId],
        ],
        depth: 1,
      );
      await tester.pumpWidget(
        _buildThreadPage(
          threadResponse: ForumThreadResponse(
            post: _makePost(pubkey: 'owned-agent'),
            replies: [
              reply('bot-reply', 'channel-bot'),
              reply('owned-reply', 'owned-agent'),
              reply('human-reply', 'alice'),
            ],
            totalReplies: 3,
          ),
          users: const {
            'alice': _aliceProfile,
            'owned-agent': UserProfile(
              pubkey: 'owned-agent',
              displayName: 'Helper',
              ownerPubkey: 'alice',
            ),
          },
          channelBotPubkeys: const {'channel-bot'},
        ),
      );
      await tester.pumpAndSettle();

      bool isAgent(String key) => avatarIn(tester, ValueKey(key)).isAgent;
      expect(isAgent('forum-reply-avatar-bot-reply'), isTrue);
      // Known as an agent only through its profile's owner.
      expect(isAgent('forum-reply-avatar-owned-reply'), isTrue);
      expect(isAgent('forum-original-avatar-post1'), isTrue);
      expect(isAgent('forum-reply-avatar-human-reply'), isFalse);
    });

    testWidgets('the post and reply authors only a background read cached '
        'get their verified names', (tester) async {
      final cache = _SeenUsers(
        const {
          'alice': _aliceProfile,
          'bob': UserProfile(pubkey: 'bob', displayName: 'Bob'),
        },
        {'alice', 'bob'},
      );
      await tester.pumpWidget(
        _buildThreadPage(
          threadResponse: ForumThreadResponse(
            post: _makePost(),
            replies: const [
              ThreadReply(
                eventId: 'bob-reply',
                pubkey: 'bob',
                content: 'A reply',
                kind: 45003,
                createdAt: 2000,
                channelId: _channelId,
                tags: [
                  ['h', _channelId],
                ],
                depth: 1,
              ),
            ],
            totalReplies: 1,
          ),
          cache: () => cache,
        ),
      );
      await tester.pumpAndSettle();

      expect(cache.seen, {'alice', 'bob'});
    });

    testWidgets(
      'reply draft keeps its style and retries only on the original post',
      _replyDraft,
    );

    testWidgets('shows original post and replies header', (tester) async {
      await tester.pumpWidget(
        _buildThreadPage(
          threadResponse: ForumThreadResponse(
            post: _makePost(content: 'Thread root'),
            replies: const [],
            totalReplies: 0,
          ),
          users: const {'alice': _aliceProfile},
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Thread'), findsOneWidget); // App bar title
      expect(find.text('0 replies'), findsOneWidget);
      expect(
        find.text('No replies yet. Be the first to respond.'),
        findsOneWidget,
      );
    });

    testWidgets('shows reply count with replies', (tester) async {
      await tester.pumpWidget(
        _buildThreadPage(
          threadResponse: ForumThreadResponse(
            post: _makePost(),
            replies: [
              const ThreadReply(
                eventId: 'r1',
                pubkey: 'bob',
                content: 'Great post!',
                kind: 45003,
                createdAt: 2000,
                channelId: _channelId,
                tags: [
                  ['h', _channelId],
                ],
                depth: 1,
              ),
            ],
            totalReplies: 1,
          ),
          users: const {
            'alice': _aliceProfile,
            'bob': UserProfile(pubkey: 'bob', displayName: 'Bob'),
          },
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('1 reply'), findsOneWidget);
      expect(find.text('Bob'), findsOneWidget);

      await tester.tap(find.byTooltip('Reply actions'));
      await tester.pumpAndSettle();
      expect(find.text('Copy text'), findsOneWidget);
    });

    testWidgets('constrains post and reply timestamps at large text sizes', (
      tester,
    ) async {
      final oldTimestamp =
          DateTime.utc(2025, 12, 31, 12).millisecondsSinceEpoch ~/ 1000;

      await tester.pumpWidget(
        _buildThreadPage(
          threadResponse: ForumThreadResponse(
            post: _makePost(createdAt: oldTimestamp),
            replies: [
              ThreadReply(
                eventId: 'old-reply',
                pubkey: 'bob',
                content: 'An older reply',
                kind: 45003,
                createdAt: oldTimestamp,
                channelId: _channelId,
                tags: const [
                  ['h', _channelId],
                ],
                depth: 1,
              ),
            ],
            totalReplies: 1,
          ),
          users: const {
            'alice': _aliceProfile,
            'bob': UserProfile(
              pubkey: 'bob',
              displayName: 'A very long reply author name',
            ),
          },
          textScaler: const TextScaler.linear(2),
        ),
      );
      await tester.pumpAndSettle();

      final timestamps = tester.widgetList<Text>(find.text('12/31/2025'));
      expect(timestamps, hasLength(2));
      for (final timestamp in timestamps) {
        expect(timestamp.maxLines, 1);
        expect(timestamp.overflow, TextOverflow.ellipsis);
      }
      expect(tester.takeException(), isNull);
    });

    testWidgets('gives thread authors unused timestamp width', (tester) async {
      _setSurfaceSize(tester, const Size(320, 800));
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      final createdAt = DateTime.now().millisecondsSinceEpoch ~/ 1000 - 120;
      const postAuthor = 'A moderately long original author';
      const replyAuthor = 'A moderately long reply author';

      await tester.pumpWidget(
        _buildThreadPage(
          threadResponse: ForumThreadResponse(
            post: _makePost(createdAt: createdAt),
            replies: [
              ThreadReply(
                eventId: 'reply',
                pubkey: 'bob',
                content: 'A reply',
                kind: 45003,
                createdAt: createdAt,
                channelId: _channelId,
                tags: const [
                  ['h', _channelId],
                ],
                depth: 1,
              ),
            ],
            totalReplies: 1,
          ),
          users: const {
            'alice': UserProfile(pubkey: 'alice', displayName: postAuthor),
            'bob': UserProfile(pubkey: 'bob', displayName: replyAuthor),
          },
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.getSize(find.text(postAuthor)).width, greaterThan(150));
      expect(tester.getSize(find.text(replyAuthor)).width, greaterThan(140));
      expect(find.text('2m ago'), findsNWidgets(2));
      expect(tester.takeException(), isNull);
    });

    testWidgets('shows compose bar for members', (tester) async {
      await tester.pumpWidget(
        _buildThreadPage(
          threadResponse: ForumThreadResponse(
            post: _makePost(),
            replies: const [],
            totalReplies: 0,
          ),
          isMember: true,
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Reply to this post\u2026'), findsOneWidget);
    });

    testWidgets('renders media previews for forum posts', (tester) async {
      const imageUrl = 'https://example.com/media/forum.png';

      await tester.pumpWidget(
        _buildThreadPage(
          threadResponse: ForumThreadResponse(
            post: _makePost(
              content: '![image]($imageUrl)',
              tags: const [
                ['h', _channelId],
                [
                  'imeta',
                  'url https://example.com/media/forum.png',
                  'm image/png',
                ],
              ],
            ),
            replies: const [],
            totalReplies: 0,
          ),
          users: const {'alice': _aliceProfile},
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(
          const ValueKey(
            'message-media-image-preview:https://example.com/media/forum.png',
          ),
        ),
        findsOneWidget,
      );
    });

    testWidgets('keeps tall forum image previews bounded inline', (
      tester,
    ) async {
      _setSurfaceSize(tester, const Size(400, 800));
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      const imageUrl = 'https://example.com/media/forum-tall.png';

      await tester.pumpWidget(
        _buildThreadPage(
          threadResponse: ForumThreadResponse(
            post: _makePost(
              content: '![image]($imageUrl)',
              tags: const [
                ['h', _channelId],
                [
                  'imeta',
                  'url https://example.com/media/forum-tall.png',
                  'm image/png',
                  'dim 1200x2400',
                ],
              ],
            ),
            replies: const [],
            totalReplies: 0,
          ),
          users: const {'alice': _aliceProfile},
        ),
      );
      await tester.pumpAndSettle();

      final preview = find.byKey(
        const ValueKey(
          'message-media-image-preview:https://example.com/media/forum-tall.png',
        ),
      );
      final size = tester.getSize(preview);

      expect(size.height, closeTo(240, 0.1));
      expect(size.width, closeTo(120, 0.1));
    });

    testWidgets('hides compose bar for non-members', (tester) async {
      await tester.pumpWidget(
        _buildThreadPage(
          threadResponse: ForumThreadResponse(
            post: _makePost(),
            replies: const [],
            totalReplies: 0,
          ),
          isMember: false,
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Reply to this post\u2026'), findsNothing);
    });

    testWidgets('shows 3-dot in app bar for own post', (tester) async {
      await tester.pumpWidget(
        _buildThreadPage(
          threadResponse: ForumThreadResponse(
            post: _makePost(pubkey: 'self'),
            replies: const [],
            totalReplies: 0,
          ),
          currentPubkey: 'self',
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byTooltip('Post actions'), findsOneWidget);
    });

    testWidgets('hides 3-dot in app bar for others post', (tester) async {
      await tester.pumpWidget(
        _buildThreadPage(
          threadResponse: ForumThreadResponse(
            post: _makePost(pubkey: 'alice'),
            replies: const [],
            totalReplies: 0,
          ),
          currentPubkey: 'self',
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byTooltip('Post actions'), findsNothing);
    });
  });
}

class _FakeUserCacheNotifier extends UserCacheNotifier {
  final Map<String, UserProfile> _users;
  _FakeUserCacheNotifier(this._users);

  @override
  Map<String, UserProfile> build() => _users;

  @override
  UserProfile? get(String pubkey) => _users[pubkey.toLowerCase()];
}

/// A cache whose [untracked] names only a background read stored, so
/// whoever shows one tracks its verified name ([seen]).
class _SeenUsers extends _FakeUserCacheNotifier {
  _SeenUsers(super.users, this.untracked);

  final Set<String> untracked;
  final seen = <String>{};

  @override
  bool needsSeenTracking(String pubkey) =>
      untracked.contains(pubkey) && !seen.contains(pubkey);

  @override
  void trackSeen(Iterable<String> pubkeys) => seen.addAll(pubkeys);
}

class _FakeProfileNotifier extends ProfileNotifier {
  @override
  Future<UserProfile?> build() async =>
      const UserProfile(pubkey: 'self', displayName: 'Self');
}
