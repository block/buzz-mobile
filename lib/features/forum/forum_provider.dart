import 'package:flutter/foundation.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../../shared/relay/relay.dart';
import '../channels/channel_management_provider.dart';
import '../../shared/custom_emoji/custom_emoji.dart';
import '../../shared/custom_emoji/custom_emoji_provider.dart';
import 'forum_channel_posts.dart';
import 'forum_models.dart';

/// Posts the forum list shows, and the most its forum-post read asks for.
const _postListLimit = 50;

/// Fetches the forum posts (kind:45001) of a channel from the relay.
///
/// The forum list shows these together with the desktop and agent posts of
/// [forumChannelPostsProvider]; [forumPostListProvider] merges the two.
/// Invalidate to refresh (e.g. after creating a new post).
///
/// A refusal of access to the channel is this read's result
/// ([ForumPostsResponse.accessDenied]), not its error. A result is not
/// retried automatically, and the refusal replaces what an earlier read
/// found.
///
/// The refusal stands until this read succeeds or the relay configuration
/// changes. While it stands, a forum-post read that fails for another reason
/// gives the refusal again instead of an error, so it makes one request and
/// is not retried automatically. A failure with no refusal standing is an
/// error, which the app's retry policy handles.
///
/// Read [forumPostsStateProvider] to show the result.
final forumPostsProvider = FutureProvider.family<ForumPostsResponse, String>((
  ref,
  channelId,
) async {
  final session = ref.watch(relaySessionProvider.notifier);
  final reads = ref.watch(_forumReadsProvider(channelId));
  final readLifetime = _ReadLifetime(ref);
  final List<NostrEvent> events;
  try {
    events = await session.fetchHistory(
      NostrFilters.forumPosts(channelId, limit: _postListLimit),
    );
  } catch (error) {
    final refused = isRelayChannelAccessDenied(error);
    if (!refused && !reads.postsRefused) rethrow;
    debugPrint(
      '[forumPostsProvider] access ${refused ? 'refused' : 'still refused'} '
      'for $channelId: $error',
    );
    if (readLifetime.isCurrent) {
      reads
        ..postsRefused = true
        ..discardPreviousPostsResult = false;
    }
    return const ForumPostsResponse.accessDenied();
  }
  if (readLifetime.isCurrent) {
    reads
      ..postsRefused = false
      ..discardPreviousPostsResult = false;
  }
  return ForumPostsResponse.fromEvents(events, limit: _postListLimit);
});

/// Use this to render or merge the forum posts, in place of
/// [forumPostsProvider].
///
/// A provider keeps its last result when it is rebuilt, and a change of
/// relay configuration (the account or the community) rebuilds the
/// forum-post read. This leaves out a result kept from before such a
/// change, until a read gives a result after it.
final forumPostsStateProvider =
    Provider.family<AsyncValue<ForumPostsResponse>, String>((ref, channelId) {
      final state = ref.watch(forumPostsProvider(channelId));
      final reads = ref.watch(_forumReadsProvider(channelId));
      return reads.discardPreviousPostsResult ? state.unwrapPrevious() : state;
    });

/// What the forum-post read of one forum remembers for the relay
/// configuration in use: the account and the community. A change of it
/// starts a new memory.
final _forumReadsProvider = Provider.family<_ForumReads, String>((
  ref,
  channelId,
) {
  ref.watch(relayConfigProvider);
  return _ForumReads(afterChange: !ref.isFirstBuild);
});

class _ForumReads {
  _ForumReads({required bool afterChange})
    : discardPreviousPostsResult = afterChange;

  /// Whether the forum-post read was refused access to the channel and has
  /// not succeeded since.
  bool postsRefused = false;

  /// Whether the result [forumPostsProvider] holds is from before the relay
  /// configuration changed, and so is left out.
  bool discardPreviousPostsResult;
}

/// Whether one run of a forum read is still the one its provider listens
/// to.
///
/// Invalidating or rebuilding a provider starts a new read while an earlier
/// one may still be waiting for the relay. The provider drops the earlier
/// read's result, and that read must not write what it found to
/// [_ForumReads] or [_LastAgentReplies] either.
class _ReadLifetime {
  _ReadLifetime(Ref ref) {
    ref.onDispose(() => isCurrent = false);
  }

  bool isCurrent = true;
}

/// The newest [_postListLimit] posts of forum [channelId] across its forum
/// posts ([forumPostsProvider]) and its desktop and agent posts
/// ([forumChannelPostsProvider]), merged from whichever of the two has posts.
///
/// The list is made with [ForumPost.keepUnchanged], so a merge that shows
/// the same posts in the same order gives the same list object. The forum
/// view builds its cards again only when the list is a different object.
///
/// The forum view hides this list while either source is refused access to
/// the channel.
final forumPostListProvider =
    NotifierProvider.family<_ForumPostList, List<ForumPost>, String>(
      _ForumPostList.new,
    );

class _ForumPostList extends Notifier<List<ForumPost>> {
  _ForumPostList(this.channelId);

  final String channelId;
  var _shown = const <ForumPost>[];

  @override
  List<ForumPost> build() {
    // Only the posts are watched, so a read that starts or fails with the
    // same posts does not merge them again.
    final forumPosts = ref
        .watch(
          forumPostsStateProvider(channelId).select((state) => state.value),
        )
        ?.posts;
    final channelPosts = ref.watch(
      forumChannelPostsProvider(channelId).select((state) => state.posts),
    );
    final newest = ForumPostsResponse.newest([
      ...?forumPosts,
      ...channelPosts,
    ], limit: _postListLimit);
    return _shown = ForumPost.keepUnchanged(_shown, newest.posts);
  }
}

/// Loads a forum thread's root post and replies from the relay. The
/// response lists replies oldest first.
///
/// Agent replies have their own 100-reply limit. Desktop and mobile replies
/// share a separate 100-reply limit.
///
/// An access denial or relay deadline from the agent request fails the whole
/// load. If the agent request fails for another reason and the other
/// requests succeed, the response uses any agent replies saved for this
/// thread and sets [ForumThreadResponse.agentRepliesUnavailable]. A
/// successful empty agent response clears the saved replies. A change of
/// account or community also clears them.
///
/// If the thread load reports a channel access denial, automatic retries and
/// polling stop. The Retry button invalidates [forumThreadProvider] to load
/// the thread again. The load waits for all three reads. If more than one
/// throws, the first error to reach [Future.wait] determines whether the app
/// retries. An ordinary agent-replies failure returns null, so it doesn't
/// count as an error here.
final forumThreadProvider =
    FutureProvider.family<
      ForumThreadResponse,
      ({String channelId, String eventId})
    >((ref, args) async {
      final session = ref.watch(relaySessionProvider.notifier);
      final lastAgentReplies = ref.watch(_lastAgentRepliesProvider(args));
      final readLifetime = _ReadLifetime(ref);

      final results = await Future.wait<List<NostrEvent>?>([
        // Root event lookup by id.
        session.fetchHistory(
          NostrFilter(
            kinds: const [9, 40002, 45001, 45003],
            ids: [args.eventId],
            limit: 1,
          ),
        ),
        // Desktop and forum replies pointing at this root.
        session.fetchHistory(
          NostrFilters.forumThread(args.eventId, args.channelId),
        ),
        _fetchAgentReplies(session, args.eventId, args.channelId),
      ]);

      final rootEvents = results[0]!;
      final agentReplies = results[2];
      if (rootEvents.isEmpty) {
        throw Exception('Forum thread not found: ${args.eventId}');
      }
      if (agentReplies != null && readLifetime.isCurrent) {
        lastAgentReplies.events = agentReplies;
      }
      return ForumThreadResponse.fromEvents(
        root: rootEvents.first,
        replies: [...results[1]!, ...agentReplies ?? lastAgentReplies.events],
        agentRepliesUnavailable: agentReplies == null,
      );
    }, retry: _forumThreadRetry);

/// The retry policy of [forumThreadProvider]: the app's
/// ([relayProviderRetry]), except that a load that reports a refusal of
/// access to the channel is not retried.
///
/// The refusal is of the whole channel, so the same requests would be
/// refused again. A provider's own policy replaces the policy of its
/// container, so this one passes every other error to the app's.
Duration? _forumThreadRetry(int retryCount, Object error) {
  if (isRelayChannelAccessDenied(error)) return null;
  return relayProviderRetry(retryCount, error);
}

/// Stores the latest successful agent replies for one thread in the current
/// account and community. Clears them when the account or community changes.
final _lastAgentRepliesProvider =
    Provider.family<_LastAgentReplies, ({String channelId, String eventId})>((
      ref,
      thread,
    ) {
      ref.watch(relayConfigProvider);
      return _LastAgentReplies();
    });

class _LastAgentReplies {
  List<NostrEvent> events = const [];
}

/// The agent replies of a forum thread, or null when the request fails in
/// an ordinary way.
///
/// A refusal of access to the channel and a relay deadline are rethrown and
/// fail the thread load: the thread page stops polling when the load reports
/// either (see [forumThreadProvider]), and a refusal is not something to show
/// replies beside.
Future<List<NostrEvent>?> _fetchAgentReplies(
  RelaySessionNotifier session,
  String rootId,
  String channelId,
) async {
  try {
    return await session.fetchHistory(
      NostrFilters.forumThreadAgentReplies(rootId, channelId),
    );
  } catch (error) {
    if (isRelayChannelAccessDenied(error) || isRelayDeadlineError(error)) {
      rethrow;
    }
    debugPrint('[forumThreadProvider] agent replies unavailable: $error');
    return null;
  }
}

/// A forum event delivery bound to the community where composition began.
///
/// Attachment uploads can outlive their route. Capturing the relay identity,
/// signing key, and emoji palette prevents a queued draft from being delivered
/// to a different community after the user switches relays.
class ForumEventDelivery {
  final ProviderContainer _container;
  final String _relayUrl;
  final String? _nsec;
  final SignedEventRelay _relay;
  final List<CustomEmoji> _customEmoji;

  ForumEventDelivery._({
    required ProviderContainer container,
    required String relayUrl,
    required String? nsec,
    required SignedEventRelay relay,
    required List<CustomEmoji> customEmoji,
  }) : _container = container,
       _relayUrl = relayUrl,
       _nsec = nsec,
       _relay = relay,
       _customEmoji = customEmoji;

  /// Captures the active community dependencies for a future delivery.
  factory ForumEventDelivery.capture(ProviderContainer container) {
    final config = container.read(relayConfigProvider);
    return ForumEventDelivery._(
      container: container,
      relayUrl: config.baseUrl,
      nsec: config.nsec,
      relay: SignedEventRelay(
        session: container.read(relaySessionProvider.notifier),
        nsec: config.nsec,
      ),
      customEmoji: List<CustomEmoji>.unmodifiable(
        container.read(customEmojiListProvider),
      ),
    );
  }

  /// Creates a new forum post (kind:45001).
  Future<void> createPost({
    required String channelId,
    required String content,
    List<String> mentionPubkeys = const [],
    List<List<String>> mediaTags = const [],
  }) async {
    await _submit(
      kind: EventKind.forumPost,
      channelId: channelId,
      content: content,
      mentionPubkeys: mentionPubkeys,
      mediaTags: mediaTags,
    );
    _container.invalidate(forumPostsProvider(channelId));
  }

  /// Creates a reply to a forum post (kind:45003).
  Future<void> createReply({
    required String channelId,
    required String parentEventId,
    required String content,
    List<String> mentionPubkeys = const [],
    List<List<String>> mediaTags = const [],
  }) async {
    await _submit(
      kind: EventKind.forumComment,
      channelId: channelId,
      parentEventId: parentEventId,
      content: content,
      mentionPubkeys: mentionPubkeys,
      mediaTags: mediaTags,
    );
    _container.invalidate(forumPostsProvider(channelId));
    _container.invalidate(
      forumThreadProvider((channelId: channelId, eventId: parentEventId)),
    );
  }

  Future<void> _submit({
    required int kind,
    required String channelId,
    required String content,
    String? parentEventId,
    required List<String> mentionPubkeys,
    required List<List<String>> mediaTags,
  }) async {
    final currentConfig = _container.read(relayConfigProvider);
    if (currentConfig.baseUrl != _relayUrl || currentConfig.nsec != _nsec) {
      throw ActiveCommunityChangedError(
        'Forum delivery cancelled because the active community changed',
      );
    }

    final selfPubkey = _relay.pubkey?.toLowerCase();
    final seen = <String>{?selfPubkey};
    final normalizedMentions = [
      for (final pk in mentionPubkeys)
        if (seen.add(pk.toLowerCase())) pk,
    ];

    await _relay.submit(
      kind: kind,
      content: content,
      tags: [
        ['h', channelId],
        if (parentEventId != null) ['e', parentEventId, '', 'reply'],
        for (final pk in normalizedMentions) ['p', pk],
        ...mediaTags,
        ...buildCustomEmojiTags(content, _customEmoji),
      ],
    );
  }
}

/// Deletes a forum post or reply and invalidates relevant caches.
Future<void> deleteForumEvent(
  WidgetRef ref, {
  required String channelId,
  required String eventId,
  String? rootEventId,
}) async {
  final actions = ref.read(channelActionsProvider);
  await actions.deleteMessage(channelId: channelId, eventId: eventId);
  ref.invalidate(forumPostsProvider(channelId));
  if (rootEventId != null) {
    ref.invalidate(
      forumThreadProvider((channelId: channelId, eventId: rootEventId)),
    );
  }
}
