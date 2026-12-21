import 'package:flutter/foundation.dart';

import '../../shared/mentions/mention_tags.dart';
import '../../shared/relay/channel_event_order.dart';
import '../../shared/relay/relay.dart';
import '../../shared/relay/thread_reference.dart';

/// A top-level forum post with an optional thread summary.
@immutable
class ForumPost {
  final String eventId;
  final String pubkey;
  final String content;
  final int kind;
  final int createdAt;
  final String channelId;
  final List<List<String>> tags;
  final ForumThreadSummary? threadSummary;

  /// Whether the text that applies to the post is not known, so [content]
  /// is empty and [tags] hold nothing. The list shows the post in its place
  /// and says its text is unavailable.
  final bool textUnavailable;

  const ForumPost({
    required this.eventId,
    required this.pubkey,
    required this.content,
    required this.kind,
    required this.createdAt,
    required this.channelId,
    required this.tags,
    this.threadSummary,
    this.textUnavailable = false,
  });

  factory ForumPost.fromJson(Map<String, dynamic> json) {
    final rawSummary = json['thread_summary'] as Map<String, dynamic>?;
    return ForumPost(
      eventId: json['event_id'] as String,
      pubkey: json['pubkey'] as String,
      content: json['content'] as String,
      kind: json['kind'] as int,
      createdAt: json['created_at'] as int,
      channelId: json['channel_id'] as String,
      tags: (json['tags'] as List<dynamic>)
          .map((t) => (t as List<dynamic>).map((e) => e as String).toList())
          .toList(),
      threadSummary: rawSummary != null
          ? ForumThreadSummary.fromJson(rawSummary)
          : null,
    );
  }

  /// Build a [ForumPost] from a raw Nostr event: a forum post (kind:45001),
  /// or a top-level desktop (kind:9) or agent (kind:40002) message.
  factory ForumPost.fromEvent(NostrEvent event) {
    return ForumPost(
      eventId: event.id,
      pubkey: event.pubkey,
      content: event.content,
      kind: event.kind,
      createdAt: event.createdAt,
      channelId: event.channelId ?? '',
      tags: event.tags,
    );
  }

  /// Keys the post mentions: `p` tags and `mention` references.
  List<String> get mentionPubkeys => mentionedPubkeysFromTags(tags).toList();

  /// Keys the post addresses with `p` tags, for eager profile preloads.
  /// `mention` references load through the rendered body instead, which
  /// backs off keys the relay said have no profile.
  List<String> get addressedPubkeys => readMentionTags(tags).mentions;

  /// [posts] newest first, and posts created in the same second by
  /// ascending id, which is the relay's order (NIP-CW: `created_at DESC,
  /// id ASC`).
  static List<ForumPost> newestFirst(Iterable<ForumPost> posts) =>
      posts.toList()..sort((a, b) {
        final newestFirst = b.createdAt.compareTo(a.createdAt);
        return newestFirst != 0 ? newestFirst : a.eventId.compareTo(b.eventId);
      });

  /// Returns posts in [next] order. Reuses a post from [previous] when its
  /// event ID, author, content, kind, timestamp, channel, tags, reply
  /// summary and whether its text is unavailable all match. Returns
  /// [previous] itself when every post matches and the order is unchanged.
  /// The forum view uses list identity to skip rebuilding cards after an
  /// unchanged refresh.
  static List<ForumPost> keepUnchanged(
    List<ForumPost> previous,
    List<ForumPost> next,
  ) {
    final previousById = {for (final post in previous) post.eventId: post};
    var unchanged = previous.length == next.length;
    final kept = <ForumPost>[];
    for (final (index, post) in next.indexed) {
      final earlier = previousById[post.eventId];
      final same = earlier != null && earlier._showsSameAs(post);
      kept.add(same ? earlier : post);
      unchanged = unchanged && same && identical(previous[index], earlier);
    }
    return unchanged ? previous : kept;
  }

  bool _showsSameAs(ForumPost other) =>
      eventId == other.eventId &&
      pubkey == other.pubkey &&
      content == other.content &&
      kind == other.kind &&
      createdAt == other.createdAt &&
      channelId == other.channelId &&
      _sameTags(tags, other.tags) &&
      threadSummary == other.threadSummary &&
      textUnavailable == other.textUnavailable;
}

bool _sameTags(List<List<String>> a, List<List<String>> b) {
  if (identical(a, b)) return true;
  if (a.length != b.length) return false;
  for (var index = 0; index < a.length; index++) {
    if (!listEquals(a[index], b[index])) return false;
  }
  return true;
}

/// Summary of replies on a forum post.
@immutable
class ForumThreadSummary {
  final int replyCount;
  final int descendantCount;
  final int? lastReplyAt;
  final List<String> participants;

  const ForumThreadSummary({
    required this.replyCount,
    required this.descendantCount,
    this.lastReplyAt,
    required this.participants,
  });

  factory ForumThreadSummary.fromJson(Map<String, dynamic> json) {
    return ForumThreadSummary(
      replyCount: json['reply_count'] as int? ?? 0,
      descendantCount: json['descendant_count'] as int? ?? 0,
      lastReplyAt: json['last_reply_at'] as int?,
      participants:
          (json['participants'] as List<dynamic>?)
              ?.map((e) => e as String)
              .toList() ??
          const [],
    );
  }

  @override
  bool operator ==(Object other) =>
      other is ForumThreadSummary &&
      replyCount == other.replyCount &&
      descendantCount == other.descendantCount &&
      lastReplyAt == other.lastReplyAt &&
      listEquals(participants, other.participants);

  @override
  int get hashCode => Object.hash(
    replyCount,
    descendantCount,
    lastReplyAt,
    Object.hashAll(participants),
  );
}

/// A reply within a forum thread.
@immutable
class ThreadReply {
  final String eventId;
  final String pubkey;
  final String content;
  final int kind;
  final int createdAt;
  final String channelId;
  final List<List<String>> tags;
  final String? parentEventId;
  final String? rootEventId;
  final int depth;

  const ThreadReply({
    required this.eventId,
    required this.pubkey,
    required this.content,
    required this.kind,
    required this.createdAt,
    required this.channelId,
    required this.tags,
    this.parentEventId,
    this.rootEventId,
    required this.depth,
  });

  factory ThreadReply.fromJson(Map<String, dynamic> json) {
    return ThreadReply(
      eventId: json['event_id'] as String,
      pubkey: json['pubkey'] as String,
      content: json['content'] as String,
      kind: json['kind'] as int,
      createdAt: json['created_at'] as int,
      channelId: json['channel_id'] as String,
      tags: (json['tags'] as List<dynamic>)
          .map((t) => (t as List<dynamic>).map((e) => e as String).toList())
          .toList(),
      parentEventId: json['parent_event_id'] as String?,
      rootEventId: json['root_event_id'] as String?,
      depth: json['depth'] as int? ?? 0,
    );
  }

  /// Build a [ThreadReply] from a raw Nostr event.
  factory ThreadReply.fromEvent(NostrEvent event) {
    final ref = event.threadReference;
    return ThreadReply(
      eventId: event.id,
      pubkey: event.pubkey,
      content: event.content,
      kind: event.kind,
      createdAt: event.createdAt,
      channelId: event.channelId ?? '',
      tags: event.tags,
      parentEventId: ref.parentId,
      rootEventId: ref.rootId,
      depth: 0,
    );
  }

  /// Keys the reply mentions: `p` tags and `mention` references.
  List<String> get mentionPubkeys => mentionedPubkeysFromTags(tags).toList();

  /// Keys the reply addresses with `p` tags, for eager profile preloads.
  /// `mention` references load through the rendered body instead, which
  /// backs off keys the relay said have no profile.
  List<String> get addressedPubkeys => readMentionTags(tags).mentions;
}

/// Paginated response for forum posts.
@immutable
class ForumPostsResponse {
  final List<ForumPost> posts;
  final int? nextCursor;

  /// Whether the relay refused access to the channel. The forum view hides
  /// the post list while this refusal is the latest result.
  final bool accessDenied;

  const ForumPostsResponse({required this.posts, this.nextCursor})
    : accessDenied = false;

  /// The forum-post read has no posts to show because access to the channel
  /// is refused: the relay refused this read, or it refused an earlier one
  /// and this read failed another way. Callers hide the post list and offer
  /// Retry.
  const ForumPostsResponse.accessDenied()
    : posts = const [],
      nextCursor = null,
      accessDenied = true;

  factory ForumPostsResponse.fromJson(Map<String, dynamic> json) {
    final messages = json['messages'] as List<dynamic>? ?? const [];
    return ForumPostsResponse(
      posts: messages
          .cast<Map<String, dynamic>>()
          .map(ForumPost.fromJson)
          .toList(),
      nextCursor: json['next_cursor'] as int?,
    );
  }

  /// Build the newest [limit] posts from events of the post kinds. See
  /// [ForumPostsResponse.newest] for which events are posts.
  factory ForumPostsResponse.fromEvents(
    List<NostrEvent> events, {
    required int limit,
  }) =>
      ForumPostsResponse.newest(events.map(ForumPost.fromEvent), limit: limit);

  /// Build the newest [limit] posts from [candidates]: one [ForumPost] per
  /// event of the post kinds (45001, 9 and 40002), replies included, in any
  /// order, from one source or several.
  ///
  /// A candidate with a reply parent is a reply, never a post, whatever its
  /// kind. A candidate that appears twice is one post. The posts of every
  /// source are merged into one list in the order of [ForumPost.newestFirst].
  factory ForumPostsResponse.newest(
    Iterable<ForumPost> candidates, {
    required int limit,
  }) {
    final postsById = {
      for (final candidate in candidates)
        if (parseThreadReference(candidate.tags).parentId == null)
          candidate.eventId: candidate,
    };
    return ForumPostsResponse(
      posts: ForumPost.newestFirst(postsById.values).take(limit).toList(),
      nextCursor: null,
    );
  }
}

/// Response for a single forum thread with replies.
@immutable
class ForumThreadResponse {
  final ForumPost post;
  final List<ThreadReply> replies;
  final int totalReplies;
  final String? nextCursor;

  /// Whether the last request for agent replies failed. [replies] then has
  /// the agent replies of the last request that succeeded, if one did, and
  /// may lack newer ones.
  final bool agentRepliesUnavailable;

  const ForumThreadResponse({
    required this.post,
    required this.replies,
    required this.totalReplies,
    this.nextCursor,
    this.agentRepliesUnavailable = false,
  });

  factory ForumThreadResponse.fromJson(Map<String, dynamic> json) {
    final repliesJson = json['replies'] as List<dynamic>? ?? const [];
    return ForumThreadResponse(
      post: ForumPost.fromJson(json['root'] as Map<String, dynamic>),
      replies: repliesJson
          .cast<Map<String, dynamic>>()
          .map(ThreadReply.fromJson)
          .toList(),
      totalReplies: json['total_replies'] as int? ?? 0,
      nextCursor: json['next_cursor'] as String?,
    );
  }

  /// Build from a root event and the reply events of one read or several.
  /// A reply that appears twice is one reply. Replies are in thread order,
  /// oldest first, so the UI can render them top-down.
  factory ForumThreadResponse.fromEvents({
    required NostrEvent root,
    required List<NostrEvent> replies,
    bool agentRepliesUnavailable = false,
  }) {
    final repliesById = {for (final reply in replies) reply.id: reply};
    final sortedReplies = repliesById.values.toList()
      ..sort(compareThreadRepliesChronologically);
    return ForumThreadResponse(
      post: ForumPost.fromEvent(root),
      replies: sortedReplies.map(ThreadReply.fromEvent).toList(),
      totalReplies: sortedReplies.length,
      nextCursor: null,
      agentRepliesUnavailable: agentRepliesUnavailable,
    );
  }
}

/// Format a unix timestamp as a relative time string (e.g. "2h ago").
String formatRelativeTime(int timestamp) {
  final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
  final diff = now - timestamp;

  if (diff < 60) return 'just now';
  if (diff < 3600) return '${diff ~/ 60}m ago';
  if (diff < 86400) return '${diff ~/ 3600}h ago';
  if (diff < 604800) return '${diff ~/ 86400}d ago';

  final dt = DateTime.fromMillisecondsSinceEpoch(
    timestamp * 1000,
    isUtc: true,
  ).toLocal();
  return '${dt.month}/${dt.day}/${dt.year}';
}
