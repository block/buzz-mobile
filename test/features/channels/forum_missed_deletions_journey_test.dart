import 'dart:async';

import 'package:buzz/features/channels/channel.dart';
import 'package:buzz/features/channels/channel_detail_page.dart';
import 'package:buzz/features/channels/channel_messages_provider.dart';
import 'package:buzz/features/forum/forum_post_card.dart';
import 'package:buzz/main.dart' show channelHistoryBinding;
import 'package:buzz/shared/relay/relay.dart';
import 'package:buzz/shared/theme/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:nostr/nostr.dart' as nostr;
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers/fake_relay.dart';

// A post deleted while the channel's live subscription was interrupted.
// The channel's next read leaves the post out and sends no deletion event,
// so the forum asks the relay once, on the re-establishment of the
// interrupted channel subscription, for the deletions of the posts it keeps.
//
// The tests mount the channel page for a forum over the app's own session,
// channel and forum providers. Only the relay is a fake.

const _channelId = '11111111-2222-4333-8444-555555555555';
const _baseTime = 1700000000;
const _failed = 'Failed to load posts';
final _alice = nostr.Keys('a' * 64);
final _admin = nostr.Keys('b' * 64);

/// The forum's one request for the deletions of the posts it keeps.
bool _deletionLookup(Map<String, dynamic> filter) {
  final kinds = filter['kinds'] as List? ?? const [];
  return filter.containsKey('#e') &&
      kinds.length == 2 &&
      kinds.contains(EventKind.deletion) &&
      kinds.contains(EventKind.nip29DeleteEvent);
}

/// The channel's live subscription.
bool _channelLive(Map<String, dynamic> filter) =>
    ((filter['#h'] as List?)?.contains(_channelId) ?? false) &&
    filter['limit'] == 200 &&
    ((filter['kinds'] as List?)?.contains(EventKind.streamMessage) ?? false);

/// The forum's own read of its forum posts (kind 45001).
bool _forumPostRead(Map<String, dynamic> filter) {
  final kinds = filter['kinds'] as List? ?? const [];
  return kinds.length == 1 && kinds.single == EventKind.forumPost;
}

/// The filters of the requests the relay received that [match] accepts.
List<Map<String, dynamic>> _requests(
  FakeRelay relay,
  bool Function(Map<String, dynamic> filter) match,
) => [
  for (final req in relay.reqs)
    for (final filter in req.skip(2).cast<Map<String, dynamic>>())
      if (match(filter)) filter,
];

List<Map<String, dynamic>> _lookups(FakeRelay relay) =>
    _requests(relay, _deletionLookup);

bool _channelIsLive(FakeRelay relay) =>
    relay.liveFilters.any((filters) => filters.any(_channelLive));

/// A desktop post of the forum, [createdAt] seconds after [_baseTime].
NostrEvent _post(
  FakeRelay relay,
  String text,
  int createdAt, {
  int kind = EventKind.streamMessage,
}) => relay.sign(
  kind: kind,
  content: text,
  createdAt: _baseTime + createdAt,
  author: _alice,
  tags: [
    ['h', _channelId],
  ],
);

/// A post published now, which the channel's live subscription delivers.
NostrEvent _livePost(FakeRelay relay, String text) => relay.sign(
  kind: EventKind.streamMessage,
  content: text,
  createdAt: DateTime.now().millisecondsSinceEpoch ~/ 1000 + 5,
  author: _alice,
  tags: [
    ['h', _channelId],
  ],
);

/// The deletion events the relay stores for a deleted post.
final _deletions =
    <String, NostrEvent Function(FakeRelay relay, NostrEvent post)>{
      'its author\'s kind 5': (relay, post) => relay.sign(
        kind: EventKind.deletion,
        createdAt: _baseTime + 900,
        author: _alice,
        tags: [
          ['e', post.id],
          ['h', _channelId],
        ],
      ),
      'an admin\'s kind 9005': (relay, post) => relay.sign(
        kind: EventKind.nip29DeleteEvent,
        createdAt: _baseTime + 900,
        author: _admin,
        tags: [
          ['e', post.id],
          ['h', _channelId],
        ],
      ),
      'a kind 5 with no channel tag': (relay, post) => relay.sign(
        kind: EventKind.deletion,
        createdAt: _baseTime + 900,
        author: _alice,
        tags: [
          ['e', post.id],
        ],
      ),
    };

/// Deletes [post] on the relay with its author's kind 5, unseen by the app.
void _deleteUnseen(FakeRelay relay, NostrEvent post) =>
    relay.deleteUnseen(post, _deletions.values.first(relay, post));

/// A relay with the forum channel and [posts], and the app's user a member.
/// It leaves a deletion lookup past the fourth unanswered, so a loop of
/// them fails the test.
FakeRelay _relayWithForum(List<NostrEvent> Function(FakeRelay relay) posts) {
  final relay = FakeRelay()
    ..capReqs(_deletionLookup, max: 4, name: 'deletion lookup');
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

/// Mounts the channel page for the forum.
Future<void> _openForum(WidgetTester tester, FakeRelay relay) async {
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
  await _elapse(tester, seconds: 1);
}

/// Lets [seconds] pass one second at a time, so the screen follows each
/// timer before the next one fires.
Future<void> _elapse(WidgetTester tester, {required int seconds}) async {
  for (var second = 0; second < seconds; second++) {
    await tester.pump(const Duration(seconds: 1));
  }
  await tester.pump();
  await tester.pump();
}

/// Loses the connection, runs [whileGone] before the next one authenticates,
/// and waits for the channel to read again.
Future<void> _reconnect(
  WidgetTester tester,
  FakeRelay relay, {
  void Function()? whileGone,
}) async {
  final authenticated = relay.holdAuth();
  relay.drop();
  await _elapse(tester, seconds: 3);
  expect(relay.session.state.status, SessionStatus.reconnecting);
  whileGone?.call();
  authenticated.complete();
  await _elapse(tester, seconds: 3);
  expect(relay.session.state.status, SessionStatus.connected);
}

/// Puts an opaque route over the forum, and waits for the forum under it
/// to stop listening: that takes a frame more than the route's transition.
Future<NavigatorState> _cover(WidgetTester tester) async {
  final navigator = Navigator.of(
    tester.element(find.byType(ChannelDetailPage)),
  );
  unawaited(
    navigator.push(
      MaterialPageRoute<void>(
        builder: (_) => const Scaffold(body: Text('Covering route')),
      ),
    ),
  );
  await _elapse(tester, seconds: 2);
  expect(find.text('Covering route'), findsOneWidget);
  return navigator;
}

/// The posts the list shows, top to bottom.
List<String> _shownPosts(WidgetTester tester) => [
  for (final card in tester.widgetList<ForumPostCard>(
    find.byType(ForumPostCard),
  ))
    card.post.content,
];

/// Unmounts the page, which stops the retries of its providers.
Future<void> _close(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump();
}

void main() {
  for (final MapEntry(key: shape, value: deletion) in _deletions.entries) {
    testWidgets('a post deleted while the connection was lost goes once the '
        'relay answers the lookup with $shape', (tester) async {
      late final NostrEvent deleted;
      late final NostrEvent other;
      final relay = _relayWithForum(
        (relay) => [
          deleted = _post(relay, 'Deleted in the gap', 20),
          other = _post(relay, 'Still there', 10),
        ],
      );
      await _openForum(tester, relay);
      expect(_shownPosts(tester), ['Deleted in the gap', 'Still there']);
      // Opening the forum interrupts no subscription.
      expect(_lookups(relay), isEmpty);

      await _reconnect(
        tester,
        relay,
        whileGone: () => relay.deleteUnseen(deleted, deletion(relay, deleted)),
      );
      expect(_shownPosts(tester), ['Still there']);
      // One request, for deletion events only, of the posts kept, in the
      // channel.
      expect(_lookups(relay), [
        {
          'kinds': [EventKind.deletion, EventKind.nip29DeleteEvent],
          '#e': [deleted.id, other.id],
          '#h': [_channelId],
          'limit': 1000,
        },
      ]);

      // The channel then publishes the window it read, without the post.
      relay.deliver(_livePost(relay, 'Live post'));
      await _elapse(tester, seconds: 20);
      expect(_shownPosts(tester), ['Live post', 'Still there']);
      expect(_lookups(relay), hasLength(1));
      await _close(tester);
    });
  }

  testWidgets('a kept post older than the channel\'s page stays when the '
      'lookup does not name it, and a second interruption sends its own '
      'lookup', (tester) async {
    late final NostrEvent old;
    late final NostrEvent first;
    late final NostrEvent second;
    final relay = _relayWithForum(
      (relay) => [
        first = _post(relay, 'Deleted in the first gap', 30),
        second = _post(relay, 'Deleted in the second gap', 20),
        old = _post(relay, 'Older than the page', 10),
      ],
    );
    await _openForum(tester, relay);
    expect(_shownPosts(tester), hasLength(3));

    await _reconnect(
      tester,
      relay,
      whileGone: () {
        _deleteUnseen(relay, first);
        // Fifty newer rows that are no posts fill the channel's page.
        relay.seed([
          for (var row = 0; row < 50; row++)
            _post(relay, 'Row $row', 100 + row, kind: 40008),
        ]);
      },
    );
    relay.deliver(_livePost(relay, 'Live post'));
    await _elapse(tester, seconds: 2);
    final channel = ProviderScope.containerOf(
      tester.element(find.byType(ChannelDetailPage)),
    ).read(channelMessagesProvider(_channelId)).value!;
    expect(channel.map((event) => event.id), isNot(contains(old.id)));
    expect(_shownPosts(tester), [
      'Live post',
      'Deleted in the second gap',
      'Older than the page',
    ]);
    expect(_lookups(relay), hasLength(1));

    // Each re-establishment of the interrupted subscription sends one
    // lookup, for the posts kept then.
    await _reconnect(
      tester,
      relay,
      whileGone: () => relay.deleteUnseen(
        second,
        _deletions['an admin\'s kind 9005']!(relay, second),
      ),
    );
    expect(_shownPosts(tester), ['Live post', 'Older than the page']);
    expect(_lookups(relay), hasLength(2));
    expect(_lookups(relay).last['#e'], isNot(contains(first.id)));
    expect(_lookups(relay).last['#e'], contains(old.id));
    await _elapse(tester, seconds: 20);
    expect(_lookups(relay), hasLength(2));
    await _close(tester);
  });

  testWidgets('a post deleted while the relay had closed the channel\'s '
      'live subscription goes once the session\'s retry of it is answered '
      'on the same connection, with one lookup', (tester) async {
    const busy = 'error: relay busy';
    late final NostrEvent deleted;
    late final NostrEvent other;
    final relay = _relayWithForum(
      (relay) => [
        deleted = _post(relay, 'Deleted in the gap', 20),
        other = _post(relay, 'Still there', 10),
      ],
    );
    await _openForum(tester, relay);
    expect(_shownPosts(tester), ['Deleted in the gap', 'Still there']);
    expect(_requests(relay, _channelLive), hasLength(1));

    // The relay closes the subscription for a reason that may pass, and
    // closes the session's first retry of it too. The post is deleted
    // meanwhile.
    relay
      ..refuseReq(_channelLive, busy)
      ..closeLive(_channelLive, busy);
    _deleteUnseen(relay, deleted);
    await _elapse(tester, seconds: 2);
    expect(_requests(relay, _channelLive), hasLength(2));
    expect(_channelIsLive(relay), isFalse);
    // Neither the close nor a retry that failed re-establishes anything.
    expect(_lookups(relay), isEmpty);
    expect(_shownPosts(tester), ['Deleted in the gap', 'Still there']);

    // The next retry is answered, with no event: the deletion is older
    // than the subscription.
    await _elapse(tester, seconds: 3);
    expect(_requests(relay, _channelLive), hasLength(3));
    expect(_channelIsLive(relay), isTrue);
    expect(_shownPosts(tester), ['Still there']);
    expect(_lookups(relay), [
      {
        'kinds': [EventKind.deletion, EventKind.nip29DeleteEvent],
        '#e': [deleted.id, other.id],
        '#h': [_channelId],
        'limit': 1000,
      },
    ]);

    // The session sent the same subscription again on the one connection:
    // the channel did not subscribe or read again.
    expect(relay.sockets, hasLength(1));
    expect({
      for (final req in relay.reqs)
        if (req.skip(2).cast<Map<String, dynamic>>().any(_channelLive)) req[1],
    }, hasLength(1));

    relay.deliver(_livePost(relay, 'Live post'));
    await _elapse(tester, seconds: 20);
    expect(_shownPosts(tester), ['Live post', 'Still there']);
    expect(_lookups(relay), hasLength(1));
    await _close(tester);
  });

  testWidgets('a post deleted after the channel subscribed again on a new '
      'connection, and before the relay answered that subscription, goes '
      'once the relay answers it, with one lookup', (tester) async {
    const busy = 'error: relay busy';
    late final NostrEvent deleted;
    late final NostrEvent other;
    final relay = _relayWithForum(
      (relay) => [
        deleted = _post(relay, 'Deleted before the answer', 20),
        other = _post(relay, 'Still there', 10),
      ],
    );
    await _openForum(tester, relay);
    expect(_shownPosts(tester), ['Deleted before the answer', 'Still there']);

    // On the next connection the relay closes every request for the
    // channel's live events for a reason that may pass. The session returns
    // the channel's subscription all the same, and the channel reads its
    // history, which still has the post.
    final admit = relay.refuseReqs(_channelLive, busy);
    await _reconnect(tester, relay);
    expect(relay.sockets, hasLength(2));
    expect(_channelIsLive(relay), isFalse);
    expect(
      ProviderScope.containerOf(
        tester.element(find.byType(ChannelDetailPage)),
      ).read(channelMessagesProvider(_channelId).notifier).isCatchingUp,
      isFalse,
    );
    // A subscription the relay has not answered re-establishes nothing.
    expect(_lookups(relay), isEmpty);

    // The post is deleted now: after that read, and before any answer.
    _deleteUnseen(relay, deleted);
    await _elapse(tester, seconds: 20);
    expect(_lookups(relay), isEmpty);
    expect(_shownPosts(tester), ['Deleted before the answer', 'Still there']);

    // The relay answers the session's next retry, with no event: the
    // deletion is older than the subscription. No read follows.
    final reads = relay.queries.length;
    admit();
    await _elapse(tester, seconds: 35);
    expect(_channelIsLive(relay), isTrue);
    expect(_shownPosts(tester), ['Still there']);
    expect(_lookups(relay), [
      {
        'kinds': [EventKind.deletion, EventKind.nip29DeleteEvent],
        '#e': [deleted.id, other.id],
        '#h': [_channelId],
        'limit': 1000,
      },
    ]);
    expect(relay.sockets, hasLength(2));
    expect(relay.queries, hasLength(reads));

    relay.deliver(_livePost(relay, 'Live post'));
    await _elapse(tester, seconds: 20);
    expect(_shownPosts(tester), ['Live post', 'Still there']);
    expect(_lookups(relay), hasLength(1));
    await _close(tester);
  });

  testWidgets('a post deleted while the relay had closed the channel\'s '
      'live subscription goes when Retry replaced that subscription before '
      'the relay answered, once the relay answers the replacement, with one '
      'lookup', (tester) async {
    const busy = 'error: relay busy';
    final retry = find.widgetWithText(TextButton, 'Retry');
    late final NostrEvent deleted;
    late final NostrEvent other;
    final relay = _relayWithForum(
      (relay) => [
        deleted = _post(relay, 'Deleted in the gap', 20),
        other = _post(relay, 'Still there', 10),
      ],
    );
    await _openForum(tester, relay);
    expect(_shownPosts(tester), ['Deleted in the gap', 'Still there']);

    // The channel's read of its history runs out of time on the next
    // connection, which leaves Retry on screen. The relay answers the
    // channel's subscription there, and the forum sends that reconnect's
    // lookup.
    relay.failQuery(
      (filter) =>
          filter['top_level'] == true &&
          ((filter['#h'] as List?)?.contains(_channelId) ?? false),
      body: '{"error":"query timed out"}',
    );
    await _reconnect(tester, relay);
    expect(retry, findsOneWidget);
    expect(_channelIsLive(relay), isTrue);
    expect(_shownPosts(tester), ['Deleted in the gap', 'Still there']);
    final lookupsBefore = _lookups(relay).length;
    expect(lookupsBefore, 1);
    List<Map<String, dynamic>> lookups() =>
        _lookups(relay).skip(lookupsBefore).toList();

    // The relay closes the subscription for a reason that may pass, and
    // closes the session's first retry of it too. The post is deleted
    // meanwhile.
    relay
      ..refuseReq(_channelLive, busy)
      ..closeLive(_channelLive, busy);
    _deleteUnseen(relay, deleted);
    await _elapse(tester, seconds: 2);
    expect(_channelIsLive(relay), isFalse);
    expect(lookups(), isEmpty);

    // Retry reads the history again, which closes that subscription and
    // makes another on the same connection. The relay holds back its
    // answer to the new one. The read leaves the post out and sends no
    // deletion event, so the card stays.
    final liveRequests = _requests(relay, _channelLive).length;
    final admitted = relay.holdReq();
    await tester.tap(retry);
    await _elapse(tester, seconds: 2);
    expect(retry, findsNothing);
    expect(_requests(relay, _channelLive), hasLength(liveRequests + 1));
    expect(_channelIsLive(relay), isFalse);
    expect(_shownPosts(tester), ['Deleted in the gap', 'Still there']);
    // A subscription the relay has not answered re-establishes nothing.
    expect(lookups(), isEmpty);

    admitted.complete();
    await _elapse(tester, seconds: 2);
    expect(_channelIsLive(relay), isTrue);
    expect(_shownPosts(tester), ['Still there']);
    expect(lookups(), [
      {
        'kinds': [EventKind.deletion, EventKind.nip29DeleteEvent],
        '#e': [deleted.id, other.id],
        '#h': [_channelId],
        'limit': 1000,
      },
    ]);
    expect(relay.sockets, hasLength(2));

    relay.deliver(_livePost(relay, 'Live post'));
    await _elapse(tester, seconds: 20);
    expect(_shownPosts(tester), ['Live post', 'Still there']);
    expect(lookups(), hasLength(1));
    await _close(tester);
  });

  group('a lookup that names no deletion removes no card:', () {
    // What the relay does with the lookup. The channel's read leaves the
    // post out in every case.
    final answers = <String, void Function(FakeRelay relay, NostrEvent post)>{
      'an empty answer': (relay, post) => relay.stored.remove(post),
      'a failure': (relay, post) {
        _deleteUnseen(relay, post);
        relay.refuseReq(
          _deletionLookup,
          'error: could not connect to the database',
        );
      },
      'a refusal': (relay, post) {
        _deleteUnseen(relay, post);
        relay.refuseReq(_deletionLookup, 'restricted: not a channel member');
      },
      'an answer that stops before its end': (relay, post) {
        _deleteUnseen(relay, post);
        relay.seed([_deletions['an admin\'s kind 9005']!(relay, post)]);
        // One deletion arrives. The other does not, and neither does the
        // end of stored events.
        relay.stallReplay(_deletionLookup, after: 1);
      },
    };
    for (final MapEntry(key: name, value: answer) in answers.entries) {
      testWidgets(name, (tester) async {
        late final NostrEvent leftOut;
        final relay = _relayWithForum(
          (relay) => [
            leftOut = _post(relay, 'Left out of the next read', 20),
            _post(relay, 'Still there', 10),
          ],
        );
        await _openForum(tester, relay);

        await _reconnect(
          tester,
          relay,
          whileGone: () => answer(relay, leftOut),
        );
        relay.deliver(_livePost(relay, 'Live post'));
        // Past the lookup's eight seconds, and a turn of the forum's timer.
        await _elapse(tester, seconds: 20);
        final channel = ProviderScope.containerOf(
          tester.element(find.byType(ChannelDetailPage)),
        ).read(channelMessagesProvider(_channelId)).value!;
        expect(channel.map((event) => event.id), isNot(contains(leftOut.id)));
        expect(_shownPosts(tester), [
          'Live post',
          'Left out of the next read',
          'Still there',
        ]);
        // The lookup is not sent again, and its refusal is not the forum's.
        expect(_lookups(relay), hasLength(1));
        expect(find.text(_failed), findsNothing);
        await _close(tester);
      });
    }
  });

  testWidgets('opening, the timer and pull to refresh send no lookup, a '
      'reconnect once the covered forum has stopped listening sends none '
      'until the route is gone, and the one lookup names the fifty posts '
      'kept', (tester) async {
    late final List<NostrEvent> posts;
    final relay = _relayWithForum(
      (relay) => posts = [
        for (var n = 0; n < 50; n++) _post(relay, 'Post $n', 100 + n),
      ],
    );
    await _openForum(tester, relay);
    // Three more arrive live, so the forum has seen more than it keeps.
    final live = [for (var n = 0; n < 3; n++) _livePost(relay, 'Live post $n')];
    live.forEach(relay.deliver);
    // Four turns of the forum's timer.
    await _elapse(tester, seconds: 61);
    final reads = _requests(relay, _forumPostRead).length;
    expect(reads, greaterThanOrEqualTo(5));
    await tester.fling(
      find.byType(ForumPostCard).first,
      const Offset(0, 300),
      1000,
    );
    await tester.pumpAndSettle();
    expect(_requests(relay, _forumPostRead), hasLength(reads + 1));
    expect(_lookups(relay), isEmpty);

    final navigator = await _cover(tester);
    await _reconnect(tester, relay);
    await _elapse(tester, seconds: 20);
    expect(_lookups(relay), isEmpty);

    navigator.pop();
    await _elapse(tester, seconds: 3);
    expect(_lookups(relay), hasLength(1));
    final asked = (_lookups(relay).single['#e'] as List).cast<String>();
    expect(asked, hasLength(50));
    expect(asked.toSet(), {
      for (final post in live) post.id,
      for (final post in posts.skip(3)) post.id,
    });
    await _elapse(tester, seconds: 60);
    expect(_lookups(relay), hasLength(1));
    await _close(tester);
  });

  testWidgets('a forum that keeps no desktop or agent post sends no lookup', (
    tester,
  ) async {
    final relay = _relayWithForum(
      (relay) => [_post(relay, 'Forum post', 10, kind: EventKind.forumPost)],
    );
    await _openForum(tester, relay);
    expect(_shownPosts(tester), ['Forum post']);

    await _reconnect(tester, relay);
    await _elapse(tester, seconds: 20);
    expect(_shownPosts(tester), ['Forum post']);
    expect(_lookups(relay), isEmpty);
    await _close(tester);
  });

  group('once the forum under a covering route has stopped listening,', () {
    Future<void> invalidate(WidgetTester tester, FakeRelay relay) async =>
        ProviderScope.containerOf(
          tester.element(find.byType(ChannelDetailPage, skipOffstage: false)),
        ).invalidate(channelMessagesProvider(_channelId));
    Future<void> nothing(WidgetTester tester, FakeRelay relay) async {}

    // How long the route covers the forum before and after [then] happens
    // under it, whether the channel closes its live subscription meanwhile,
    // and the lookups sent once the route is gone.
    final cases =
        <
          String,
          ({
            int before,
            Future<void> Function(WidgetTester, FakeRelay) then,
            int after,
            bool closesLive,
            int lookups,
          })
        >{
          'returning just before the channel closes its live subscription '
              'sends no lookup': (
            before: 27,
            then: nothing,
            after: 0,
            closesLive: false,
            lookups: 0,
          ),
          'returning just after it sends one': (
            before: 31,
            then: nothing,
            after: 0,
            closesLive: true,
            lookups: 1,
          ),
          'a reconnect after it sends one, not two': (
            before: 31,
            then: _reconnect,
            after: 5,
            closesLive: true,
            lookups: 1,
          ),
          'a reload asked for after it, which rebuilds the channel without '
              'resuming it, sends one': (
            before: 31,
            then: invalidate,
            after: 5,
            closesLive: true,
            lookups: 1,
          ),
          'a reconnect before it sends one': (
            before: 5,
            then: _reconnect,
            after: 5,
            closesLive: false,
            lookups: 1,
          ),
        };
    for (final MapEntry(key: name, value: gap) in cases.entries) {
      testWidgets(name, (tester) async {
        late final NostrEvent deleted;
        final relay = _relayWithForum(
          (relay) => [
            deleted = _post(relay, 'Deleted under the route', 20),
            _post(relay, 'Still there', 10),
          ],
        );
        await _openForum(tester, relay);
        expect(_channelIsLive(relay), isTrue);

        final navigator = await _cover(tester);
        await _elapse(tester, seconds: gap.before);
        // The forum reads the count of re-establishments through the
        // channel's history, and that keeps no live subscription open.
        expect(_channelIsLive(relay), !gap.closesLive);
        if (gap.lookups > 0) _deleteUnseen(relay, deleted);
        await gap.then(tester, relay);
        await _elapse(tester, seconds: gap.after);
        expect(_lookups(relay), isEmpty);

        navigator.pop();
        await _elapse(tester, seconds: 3);
        expect(_channelIsLive(relay), isTrue);
        expect(_lookups(relay), hasLength(gap.lookups));
        expect(_shownPosts(tester), [
          if (gap.lookups == 0) 'Deleted under the route',
          'Still there',
        ]);
        await _elapse(tester, seconds: 20);
        expect(_lookups(relay), hasLength(gap.lookups));
        await _close(tester);
      });
    }
  });

  testWidgets('the lookup takes one card away and leaves the others where '
      'they are', (tester) async {
    late final NostrEvent deleted;
    final relay = _relayWithForum(
      (relay) => [
        _post(relay, 'First', 30),
        _post(relay, 'Second', 20),
        deleted = _post(relay, 'Deleted in the gap', 10),
      ],
    );
    await _openForum(tester, relay);
    Finder card(String text) => find.widgetWithText(ForumPostCard, text);
    final kept = ['First', 'Second'];
    final elements = [for (final text in kept) tester.element(card(text))];
    final places = [for (final text in kept) tester.getRect(card(text))];

    final builds = <String, int>{};
    final previous = debugOnRebuildDirtyWidget;
    debugOnRebuildDirtyWidget = (element, _) {
      if (element.widget case ForumPostCard(:final post)) {
        builds.update(post.content, (count) => count + 1, ifAbsent: () => 1);
      }
    };
    addTearDown(() => debugOnRebuildDirtyWidget = previous);

    await _reconnect(
      tester,
      relay,
      whileGone: () => _deleteUnseen(relay, deleted),
    );
    await _elapse(tester, seconds: 20);
    debugOnRebuildDirtyWidget = previous;
    expect(_shownPosts(tester), kept);
    // The same cards, in the same places, each built once for the list
    // that no longer has the deleted post.
    expect([for (final text in kept) tester.element(card(text))], elements);
    expect([for (final text in kept) tester.getRect(card(text))], places);
    expect(builds, {'First': 1, 'Second': 1});
    await _close(tester);
  });
}

class _Resumed extends AppLifecycleNotifier {
  @override
  AppLifecycleState build() => AppLifecycleState.resumed;
}
