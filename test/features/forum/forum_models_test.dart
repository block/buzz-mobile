import 'package:flutter_test/flutter_test.dart';
import 'package:buzz/features/forum/forum_models.dart';

Map<String, dynamic> _postJson({
  String eventId = 'evt1',
  String pubkey = 'alice',
  String content = 'Hello world',
  int kind = 45001,
  int createdAt = 1000,
  String channelId = 'ch1',
  List<List<String>>? tags,
  Map<String, dynamic>? threadSummary,
}) => {
  'event_id': eventId,
  'pubkey': pubkey,
  'content': content,
  'kind': kind,
  'created_at': createdAt,
  'channel_id': channelId,
  'tags':
      tags ??
      [
        ['h', channelId],
      ],
  ...?threadSummary != null ? {'thread_summary': threadSummary} : null,
};

Map<String, dynamic> _replyJson({
  String eventId = 'reply1',
  String pubkey = 'bob',
  String content = 'Nice post',
  int kind = 45003,
  int createdAt = 2000,
  String channelId = 'ch1',
  String? parentEventId = 'evt1',
  String? rootEventId = 'evt1',
  int depth = 1,
}) => {
  'event_id': eventId,
  'pubkey': pubkey,
  'content': content,
  'kind': kind,
  'created_at': createdAt,
  'channel_id': channelId,
  'tags': [
    ['h', channelId],
  ],
  'parent_event_id': parentEventId,
  'root_event_id': rootEventId,
  'depth': depth,
};

Map<String, dynamic> _summaryJson({
  int replyCount = 3,
  int descendantCount = 5,
  int? lastReplyAt = 3000,
  List<String> participants = const ['bob', 'carol'],
}) => {
  'reply_count': replyCount,
  'descendant_count': descendantCount,
  'last_reply_at': lastReplyAt,
  'participants': participants,
};

/// A valid event id, so a reply's `e` tag naming it is read as its parent.
String _id(int n) => n.toRadixString(16).padLeft(64, '0');

ForumPost _post(
  int n, {
  int kind = 45001,
  int createdAt = 1000,
  String content = 'Hello world',
  int? replyTo,
}) => ForumPost(
  eventId: _id(n),
  pubkey: 'alice',
  content: content,
  kind: kind,
  createdAt: createdAt,
  channelId: 'ch1',
  tags: [
    ['h', 'ch1'],
    if (replyTo != null) ['e', _id(replyTo), '', 'reply'],
  ],
);

List<String> _ids(List<ForumPost> posts) => [
  for (final post in posts) post.eventId,
];

void main() {
  group('ForumPostsResponse.newest', () {
    test('keeps the newest posts of every source, with posts of one second '
        'in id order', () {
      final merged = ForumPostsResponse.newest([
        // Forty forum and forty desktop posts, alternating in time.
        for (var i = 0; i < 40; i++) ...[
          _post(100 + i, createdAt: 1000 + 2 * i),
          _post(200 + i, kind: 9, createdAt: 1001 + 2 * i),
        ],
        // Three newer posts created in the same second.
        _post(303, kind: 40002, createdAt: 9000),
        _post(301, createdAt: 9000),
        _post(302, kind: 9, createdAt: 9000),
      ], limit: 50);

      final expected = [
        _id(301),
        _id(302),
        _id(303),
        // The newest forty-seven of the alternating posts.
        for (var i = 39; i >= 17; i--) ...[_id(200 + i), _id(100 + i)],
        _id(200 + 16),
      ];
      expect(expected, hasLength(50));
      expect(_ids(merged.posts), expected);
    });

    test('shows a post once when two sources have it, and no reply', () {
      final merged = ForumPostsResponse.newest([
        _post(1, createdAt: 100),
        _post(2, kind: 9, createdAt: 200),
        _post(1, createdAt: 100),
        _post(3, kind: 9, createdAt: 300, replyTo: 1),
        _post(4, kind: 40002, createdAt: 400, replyTo: 2),
      ], limit: 50);

      expect(_ids(merged.posts), [_id(2), _id(1)]);
    });
  });

  group('ForumPost.keepUnchanged', () {
    test('is the earlier list when new objects show the same posts', () {
      final earlier = [_post(2, createdAt: 200), _post(1, createdAt: 100)];

      final kept = ForumPost.keepUnchanged(earlier, [
        _post(2, createdAt: 200),
        _post(1, createdAt: 100),
      ]);

      expect(kept, same(earlier));
    });

    test('keeps the object of each post that shows the same beside a post '
        'that changed and a post that is new', () {
      final earlier = [_post(2, createdAt: 200), _post(1, createdAt: 100)];
      final edited = _post(2, createdAt: 200, content: 'Edited');
      final added = _post(3, createdAt: 300);

      final kept = ForumPost.keepUnchanged(earlier, [
        added,
        edited,
        _post(1, createdAt: 100),
      ]);

      expect(kept, [same(added), same(edited), same(earlier[1])]);
    });

    test('is a new list of the same objects when the order changed', () {
      final earlier = [_post(2, createdAt: 200), _post(1, createdAt: 100)];

      final kept = ForumPost.keepUnchanged(earlier, [
        _post(1, createdAt: 100),
        _post(2, createdAt: 200),
      ]);

      expect(kept, isNot(same(earlier)));
      expect(kept, [same(earlier[1]), same(earlier[0])]);
    });

    test('takes the new object when the reply summary changed', () {
      ForumPost withReplies(int count) => ForumPost(
        eventId: _id(1),
        pubkey: 'alice',
        content: 'Hello world',
        kind: 45001,
        createdAt: 100,
        channelId: 'ch1',
        tags: const [],
        threadSummary: ForumThreadSummary(
          replyCount: count,
          descendantCount: count,
          participants: const ['bob'],
        ),
      );
      final earlier = [withReplies(1)];

      expect(ForumPost.keepUnchanged(earlier, [withReplies(1)]), same(earlier));
      final next = withReplies(2);
      expect(ForumPost.keepUnchanged(earlier, [next]), [same(next)]);
    });
  });

  group('ForumPost.fromJson', () {
    test('parses complete post with thread summary', () {
      final json = _postJson(
        threadSummary: _summaryJson(),
        tags: [
          ['h', 'ch1'],
          ['p', 'bob'],
        ],
      );
      final post = ForumPost.fromJson(json);

      expect(post.eventId, 'evt1');
      expect(post.pubkey, 'alice');
      expect(post.content, 'Hello world');
      expect(post.kind, 45001);
      expect(post.createdAt, 1000);
      expect(post.channelId, 'ch1');
      expect(post.tags, hasLength(2));
      expect(post.threadSummary, isNotNull);
      expect(post.threadSummary!.replyCount, 3);
      expect(post.threadSummary!.descendantCount, 5);
      expect(post.threadSummary!.lastReplyAt, 3000);
      expect(post.threadSummary!.participants, ['bob', 'carol']);
    });

    test('parses post without thread summary', () {
      final post = ForumPost.fromJson(_postJson());
      expect(post.threadSummary, isNull);
    });

    test('extracts mentioned and referenced keys', () {
      final bob = 'b' * 64;
      final carol = 'c' * 64;
      final dave = 'd' * 64;
      final cases = <(List<List<String>>, List<String>)>[
        ([], []),
        (
          [
            ['p', bob],
            ['p', carol],
          ],
          [bob, carol],
        ),
        // A two-field mention tag is a reference the composer writes for a
        // non-member; a three-field one is agent display metadata.
        (
          [
            ['p', bob],
            ['mention', carol],
            ['mention', dave, 'agent'],
          ],
          [bob, carol],
        ),
        (
          [
            ['p'],
            ['p', 'not-a-key'],
            ['p', bob],
          ],
          [bob],
        ),
      ];
      for (final (tags, expected) in cases) {
        final json = _postJson(
          tags: [
            ['h', 'ch1'],
            ...tags,
          ],
        );
        expect(ForumPost.fromJson(json).mentionPubkeys, expected);
        final reply = _replyJson()..['tags'] = json['tags'];
        expect(ThreadReply.fromJson(reply).mentionPubkeys, expected);
      }
    });
  });

  group('ForumThreadSummary.fromJson', () {
    test('parses all fields', () {
      final summary = ForumThreadSummary.fromJson(_summaryJson());
      expect(summary.replyCount, 3);
      expect(summary.descendantCount, 5);
      expect(summary.lastReplyAt, 3000);
      expect(summary.participants, ['bob', 'carol']);
    });

    test('defaults missing fields', () {
      final summary = ForumThreadSummary.fromJson(const <String, dynamic>{});
      expect(summary.replyCount, 0);
      expect(summary.descendantCount, 0);
      expect(summary.lastReplyAt, isNull);
      expect(summary.participants, isEmpty);
    });
  });

  group('ThreadReply.fromJson', () {
    test('parses a full reply', () {
      final reply = ThreadReply.fromJson(_replyJson());
      expect(reply.eventId, 'reply1');
      expect(reply.pubkey, 'bob');
      expect(reply.content, 'Nice post');
      expect(reply.kind, 45003);
      expect(reply.parentEventId, 'evt1');
      expect(reply.rootEventId, 'evt1');
      expect(reply.depth, 1);
    });

    test('defaults depth to 0 when missing', () {
      final json = _replyJson();
      json.remove('depth');
      final reply = ThreadReply.fromJson(json);
      expect(reply.depth, 0);
    });

    test('handles null parent and root', () {
      final reply = ThreadReply.fromJson(
        _replyJson(parentEventId: null, rootEventId: null),
      );
      expect(reply.parentEventId, isNull);
      expect(reply.rootEventId, isNull);
    });
  });

  group('ForumPostsResponse.fromJson', () {
    test('parses paginated response', () {
      final response = ForumPostsResponse.fromJson({
        'messages': [_postJson(), _postJson(eventId: 'evt2')],
        'next_cursor': 900,
      });
      expect(response.posts, hasLength(2));
      expect(response.nextCursor, 900);
    });

    test('handles empty messages', () {
      final response = ForumPostsResponse.fromJson({
        'messages': <dynamic>[],
        'next_cursor': null,
      });
      expect(response.posts, isEmpty);
      expect(response.nextCursor, isNull);
    });

    test('handles missing messages key', () {
      final response = ForumPostsResponse.fromJson(const <String, dynamic>{});
      expect(response.posts, isEmpty);
    });
  });

  group('ForumThreadResponse.fromJson', () {
    test('parses thread with root and replies', () {
      final response = ForumThreadResponse.fromJson({
        'root': _postJson(),
        'replies': [_replyJson(), _replyJson(eventId: 'reply2')],
        'total_replies': 2,
        'next_cursor': 'abc',
      });
      expect(response.post.eventId, 'evt1');
      expect(response.replies, hasLength(2));
      expect(response.totalReplies, 2);
      expect(response.nextCursor, 'abc');
    });

    test('handles empty replies', () {
      final response = ForumThreadResponse.fromJson({
        'root': _postJson(),
        'replies': <dynamic>[],
        'total_replies': 0,
      });
      expect(response.replies, isEmpty);
      expect(response.totalReplies, 0);
      expect(response.nextCursor, isNull);
    });
  });

  group('formatRelativeTime', () {
    int now() => DateTime.now().millisecondsSinceEpoch ~/ 1000;

    test('returns just now for < 60s', () {
      expect(formatRelativeTime(now() - 30), 'just now');
    });

    test('returns minutes format', () {
      expect(formatRelativeTime(now() - 120), '2m ago');
    });

    test('returns hours format', () {
      expect(formatRelativeTime(now() - 7200), '2h ago');
    });

    test('returns days format', () {
      expect(formatRelativeTime(now() - 172800), '2d ago');
    });

    test('returns date format for > 7 days', () {
      final ts = now() - (8 * 86400);
      final result = formatRelativeTime(ts);
      // Should be M/D/YYYY format.
      expect(result, matches(RegExp(r'^\d{1,2}/\d{1,2}/\d{4}$')));
    });
  });
}
