import 'package:flutter/foundation.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../../shared/relay/relay.dart';
import '../channels/channel_management_provider.dart';
import '../../shared/custom_emoji/custom_emoji.dart';
import '../../shared/custom_emoji/custom_emoji_provider.dart';
import 'forum_models.dart';

/// Posts the forum list shows, and the most each of its reads asks for.
const _postListLimit = 50;

/// Fetches the forum posts (kind:45001) of a channel from the relay.
///
/// The forum list shows these together with the desktop and agent posts of
/// [forumMessagesProvider]; [forumPostListProvider] merges the two.
/// Invalidate to refresh (e.g. after creating a new post).
///
/// A refusal of access to the channel is this read's result
/// ([ForumPostsResponse.accessDenied]), not its error, as it is for
/// [forumMessagesProvider]. A result is not retried automatically, and the
/// refusal replaces what an earlier read found.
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
/// relay configuration (the account or the community) rebuilds the forum
/// reads. This leaves out a result kept from before such a change, until a
/// read gives a result after it.
final forumPostsStateProvider =
    Provider.family<AsyncValue<ForumPostsResponse>, String>((ref, channelId) {
      final state = ref.watch(forumPostsProvider(channelId));
      final reads = ref.watch(_forumReadsProvider(channelId));
      return reads.discardPreviousPostsResult ? state.unwrapPrevious() : state;
    });

/// Use this to render or merge the desktop and agent posts, in place of
/// [forumMessagesProvider]. It leaves out a result kept from before a change
/// of relay configuration, as [forumPostsStateProvider] does.
final forumMessagesStateProvider =
    Provider.family<AsyncValue<ForumMessages>, String>((ref, channelId) {
      final state = ref.watch(forumMessagesProvider(channelId));
      final reads = ref.watch(_forumReadsProvider(channelId));
      return reads.discardPreviousMessagesResult
          ? state.unwrapPrevious()
          : state;
    });

/// What the two reads of one forum remember for the relay configuration in
/// use: the account and the community. A change of it starts a new memory.
final _forumReadsProvider = Provider.family<_ForumReads, String>((
  ref,
  channelId,
) {
  ref.watch(relayConfigProvider);
  return _ForumReads(afterChange: !ref.isFirstBuild);
});

class _ForumReads {
  _ForumReads({required bool afterChange})
    : discardPreviousPostsResult = afterChange,
      discardPreviousMessagesResult = afterChange;

  /// Whether the forum-post read was refused access to the channel and has
  /// not succeeded since.
  bool postsRefused = false;

  /// Whether the result [forumPostsProvider] holds is from before the relay
  /// configuration changed, and so is left out.
  bool discardPreviousPostsResult;

  /// Whether the result [forumMessagesProvider] holds is from before the
  /// relay configuration changed, and so is left out.
  bool discardPreviousMessagesResult;
}

/// Whether one run of a forum read is still the one its provider listens to.
///
/// Invalidating or rebuilding a provider starts a new read while an earlier
/// one may still be waiting for the relay. The provider drops the earlier
/// read's result, and that read must not write what it found to
/// [_ForumReads] either.
class _ReadLifetime {
  _ReadLifetime(Ref ref) {
    ref.onDispose(() => isCurrent = false);
  }

  bool isCurrent = true;
}

/// Fetches the desktop (kind:9) and agent (kind:40002) messages of forum
/// [channelId] that may be posts. [forumPostListProvider] drops the replies
/// among them.
///
/// This read has its own state, so the forum posts show without waiting for
/// it, and its failure shows beside them.
/// Riverpod retry is disabled because one load can make two requests.
/// The visible list polls every 15 seconds, with a pause after the
/// relay reports a query deadline. The user can also tap Retry.
///
/// A refusal of access to the channel is this read's result
/// ([ForumMessages.accessDenied]), not its error. A provider keeps its last
/// result through later errors, so the refusal replaces what an earlier read
/// found and stays until a read succeeds. The list does not poll while
/// access is refused; Retry and reopening the forum read again.
///
/// Read [forumMessagesStateProvider] to show the result.
final forumMessagesProvider = FutureProvider.family<ForumMessages, String>((
  ref,
  channelId,
) async {
  final session = ref.watch(relaySessionProvider.notifier);
  final reads = ref.watch(_forumReadsProvider(channelId));
  final readLifetime = _ReadLifetime(ref);
  final List<NostrEvent> events;
  try {
    events = await _fetchForumMessages(session, channelId);
  } catch (error) {
    if (!isRelayChannelAccessDenied(error)) rethrow;
    debugPrint('[forumMessagesProvider] access refused for $channelId: $error');
    if (readLifetime.isCurrent) reads.discardPreviousMessagesResult = false;
    return const ForumMessages.accessDenied();
  }
  if (readLifetime.isCurrent) reads.discardPreviousMessagesResult = false;
  // The HTTP endpoint appends an event describing the page it served, so the
  // events are checked against what was asked for.
  return ForumMessages([
    for (final event in events)
      if (NostrFilters.forumMessageKinds.contains(event.kind) &&
          event.channelId == channelId)
        event,
  ]);
}, retry: (_, _) => null);

/// The result of the desktop and agent read of a forum.
class ForumMessages {
  const ForumMessages(this.events) : accessDenied = false;

  /// The relay refused access to the channel.
  const ForumMessages.accessDenied() : events = const [], accessDenied = true;

  final List<NostrEvent> events;

  /// Whether the relay refused access to the channel. The forum view hides
  /// the post list while this refusal is the latest result.
  final bool accessDenied;
}

/// The newest [_postListLimit] posts across [forumPostsProvider] and
/// [forumMessagesProvider], merged from whichever of the two has a result.
///
/// The forum view hides this list until the forum-post read has a result,
/// and while the latest result of either read is a refusal of access to
/// the channel.
final forumPostListProvider = Provider.family<List<ForumPost>, String>((
  ref,
  channelId,
) {
  // Only the results are watched, so a read that starts or fails with the
  // same result does not merge the posts again.
  final forumPosts = ref
      .watch(forumPostsStateProvider(channelId).select((state) => state.value))
      ?.posts;
  final messages = ref.watch(
    forumMessagesStateProvider(channelId).select((state) => state.value),
  );
  return ForumPostsResponse.newest([
    ...?forumPosts,
    ...?messages?.events.map(ForumPost.fromEvent),
  ], limit: _postListLimit).posts;
});

/// Reads the desktop and agent messages of forum [channelId], asking the
/// relay for top-level ones where it can select them.
///
/// The relay's HTTP query endpoint is asked first: it is the only transport
/// that applies `top_level`. Its answer can still include direct replies
/// that authors also shared to the channel, and those count toward the limit.
///
/// What follows a failed query depends on how it failed:
///
/// - A WebSocket fallback can run only in the relay session that started
///   the HTTP query. If that session was rebuilt or disposed while the
///   query was pending, the app skips the fallback.
/// - The client times out waiting for the HTTP answer, the connection is
///   lost, or the relay answers with an error status (404 from a relay with
///   no such endpoint included): one WebSocket request for the same kinds
///   without `top_level` follows. That request can return replies at any
///   depth, so newer replies can fill its limit and keep an older post out
///   of the result.
/// - The relay reports that it stopped the query at its deadline
///   ([isRelayDeadlineError]): the failure is rethrown with no second
///   request, which would repeat the same slow work.
/// - The relay refuses access to the channel
///   ([isRelayChannelAccessDenied]): the refusal is rethrown with no second
///   request, so it never becomes an ordinary failure on the other
///   transport.
Future<List<NostrEvent>> _fetchForumMessages(
  RelaySessionNotifier session,
  String channelId,
) async {
  final generation = session.contextGeneration;
  try {
    return await session.queryRelay([
      NostrFilters.forumMessages(
        channelId,
        limit: _postListLimit,
        topLevel: true,
      ),
    ]);
  } catch (error) {
    final sessionContextChanged = session.contextGeneration != generation;
    if (sessionContextChanged ||
        isRelayDeadlineError(error) ||
        isRelayChannelAccessDenied(error)) {
      rethrow;
    }
    debugPrint(
      '[forumMessagesProvider] top-level query unavailable for $channelId, '
      'falling back to WS history: $error',
    );
  }
  return session.fetchHistory(
    NostrFilters.forumMessages(channelId, limit: _postListLimit),
  );
}

/// Fetches a forum thread (root post + replies) from the relay.
final forumThreadProvider =
    FutureProvider.family<
      ForumThreadResponse,
      ({String channelId, String eventId})
    >((ref, args) async {
      final session = ref.watch(relaySessionProvider.notifier);

      final results = await Future.wait([
        // Root event lookup by id.
        session.fetchHistory(
          NostrFilter(
            kinds: const [9, 40002, 45001, 45003],
            ids: [args.eventId],
            limit: 1,
          ),
        ),
        // Replies pointing at this root.
        session.fetchHistory(
          NostrFilters.forumThread(args.eventId, args.channelId),
        ),
      ]);

      final rootEvents = results[0];
      final replyEvents = results[1];
      if (rootEvents.isEmpty) {
        throw Exception('Forum thread not found: ${args.eventId}');
      }
      return ForumThreadResponse.fromEvents(
        root: rootEvents.first,
        replies: replyEvents,
      );
    });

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
  } else {
    // A deleted post may be a desktop or agent message.
    ref.invalidate(forumMessagesProvider(channelId));
  }
}
