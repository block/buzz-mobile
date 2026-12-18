import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:nostr/nostr.dart' as nostr;
import 'package:buzz/shared/drafts/compose_drafts_provider.dart';
import 'package:buzz/shared/drafts/draft_attachments.dart';
import 'package:buzz/shared/theme/buzz_icons.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:hooks_riverpod/misc.dart' show Override;
import 'package:buzz/features/channels/channel.dart';
import 'package:buzz/features/channels/channel_history_adapter.dart';
import 'package:buzz/features/channels/channel_messages_provider.dart';
import 'package:buzz/features/forum/forum_channel_posts.dart';
import 'package:buzz/features/forum/forum_models.dart';
import 'package:buzz/features/forum/forum_post_card.dart';
import 'package:buzz/features/forum/forum_posts_view.dart';
import 'package:buzz/features/forum/forum_provider.dart';
import 'package:buzz/features/forum/forum_thread_page.dart';
import 'package:buzz/main.dart' show channelHistoryBinding;
import 'package:buzz/features/profile/profile_provider.dart';
import 'package:buzz/shared/mentions/agent_identity_provider.dart';
import 'package:buzz/shared/profile/user_cache_provider.dart';
import 'package:buzz/shared/profile/user_profile.dart';
import 'package:buzz/shared/channels/channel_history_source.dart';
import 'package:buzz/shared/channels/message_edit_rules.dart';
import 'package:buzz/shared/channels/saved_message_store.dart';
import 'package:buzz/shared/crypto/event_signing.dart';
import 'package:buzz/shared/relay/relay.dart';
import 'package:buzz/shared/relay/relay_author_provider.dart';
import 'package:buzz/shared/relay/relay_query_response.dart';
import 'package:buzz/shared/theme/theme.dart';
import 'package:buzz/shared/widgets/avatar_image.dart';
import 'package:buzz/shared/widgets/buzz_loading_indicator.dart';
import 'package:shared_preferences/shared_preferences.dart';

part 'forum_channel_retry_journeys.dart';
part 'forum_deleted_edit_journeys.dart';
part 'forum_edit_record_journeys.dart';
part 'forum_list_journeys.dart';
part 'forum_list_status_room_journeys.dart';
part 'forum_missed_deletion_journeys.dart';
part 'forum_reply_draft.dart';
part 'forum_stored_edit_journeys.dart';
part 'forum_test_support.dart';
part 'forum_thread_journeys.dart';
part 'forum_unavailable_text_journeys.dart';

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
    final retry = find.byKey(const ValueKey('load-error-retry'));

    /// Expects a failed load to show Retry after two pumps. With
    /// [retriesFirst], waits up to 90 seconds instead: the thread has a retry
    /// policy of its own, which the scope's "no retry" does not replace, so
    /// it retries an ordinary error as the app does before it shows Retry.
    Future<void> showRetry(
      WidgetTester tester, {
      required bool retriesFirst,
    }) async {
      await tester.pump();
      await tester.pump();
      for (
        var second = 0;
        retriesFirst && second < 90 && retry.evaluate().isEmpty;
        second++
      ) {
        await tester.pump(const Duration(seconds: 1));
      }
      expect(retry, findsOneWidget);
    }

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
        // Only the thread retries an ordinary error before it shows Retry.
        final retriesFirst =
            surface is ForumThreadPage && error is! RelayException;
        testWidgets('$name Retry after a $kind loads once', (tester) async {
          final session = _CountingForumSession(error);
          await tester.pumpWidget(_buildLiveForum(session, surface));
          await showRetry(tester, retriesFirst: retriesFirst);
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
          await showRetry(tester, retriesFirst: retriesFirst);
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

  _forumChannelRetryJourneys();
  _forumListJourneys();
  _forumMissedDeletionJourneys();
  _forumStoredEditJourneys();
  _forumDeletedEditJourneys();
  _forumEditRecordJourneys();
  _forumRecordedDeletionJourneys();
  _forumUnavailableTextJourneys();
  _forumThreadJourneys();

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

  // Last: its large-text journey loads the app's font, which stays loaded
  // for the tests that run after it.
  _forumListStatusRoomJourneys();
}
