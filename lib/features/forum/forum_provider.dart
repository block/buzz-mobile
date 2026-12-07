import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:hooks_riverpod/misc.dart' show ProviderListenable;

import '../../shared/relay/relay.dart';
import '../../shared/relay/relay_author_provider.dart';
import '../../shared/relay/channel_window.dart';
import '../../shared/relay/thread_window.dart';
import '../channels/channel_management_provider.dart';
import '../../shared/channels/edit_authority.dart';
import '../../shared/channels/edit_authorization.dart';
import '../../shared/custom_emoji/custom_emoji.dart';
import '../../shared/custom_emoji/custom_emoji_provider.dart';
import 'forum_models.dart';
import 'forum_ancestry.dart';
import 'forum_auxiliary.dart';
import 'forum_reader.dart';
import 'forum_root_reader.dart';
import 'forum_window.dart';

/// Pages forum roots without letting reply volume consume the row budget.
final forumPostsProvider =
    AsyncNotifierProvider.family<
      ForumPostsNotifier,
      ForumPostsResponse,
      String
    >(ForumPostsNotifier.new);

/// In-memory forum roots. Polls merge only the head; invalidation resets scope.
class ForumPostsNotifier extends ForumReader<ForumPostsResponse> {
  final String channelId;
  ForumPostsNotifier(this.channelId);

  @override
  Future<ForumSource<ForumPostsResponse>> open(
    void Function() checkActive,
  ) async {
    final config = ref.watch(relayConfigProvider);
    final session = ref.watch(relaySessionProvider.notifier);
    void checkScope() {
      checkActive();
      if (!identical(config, ref.read(relayConfigProvider))) {
        throw StateError('Forum community or identity changed');
      }
    }

    return _PostsSource(
      ForumRootReader(session, channelId, config.baseUrl, checkScope),
      ref.read,
      () => ref.read(relayAuthorProvider(config.baseUrl).future),
    );
  }
}

/// The channel-scoped identity of a forum root.
typedef ForumThreadArgs = ({String channelId, String eventId});

/// Pages mixed-kind replies, admitting only resolved ancestry.
final forumThreadProvider =
    AsyncNotifierProvider.family<
      ForumThreadNotifier,
      ForumThreadResponse,
      ForumThreadArgs
    >(ForumThreadNotifier.new);

/// In-memory thread history with explicit unresolved and continuation state.
class ForumThreadNotifier extends ForumReader<ForumThreadResponse> {
  final ForumThreadArgs args;
  ForumThreadNotifier(this.args);

  @override
  Future<ForumSource<ForumThreadResponse>> open(
    void Function() checkActive,
  ) async {
    final config = ref.watch(relayConfigProvider);
    final session = ref.watch(relaySessionProvider.notifier);
    final reader = ref.watch(myPubkeyProvider);
    void checkScope() {
      checkActive();
      if (!identical(config, ref.read(relayConfigProvider))) {
        throw StateError('Forum community or identity changed');
      }
    }

    checkScope();
    final roots = await session.queryRelay([
      NostrFilter(
        kinds: NostrFilters.forumRootKinds,
        ids: [args.eventId],
        tags: {
          '#h': [args.channelId],
        },
        limit: 1,
      ),
    ]);
    checkScope();
    if (roots.length != 1 ||
        roots.single.id != args.eventId ||
        roots.single.channelId != args.channelId ||
        !NostrFilters.forumRootKinds.contains(roots.single.kind) ||
        roots.single.threadReference.parentId != null) {
      throw StateError('Forum thread not found in this channel');
    }
    await verifyForumEvents(roots);
    checkScope();
    final relayAuthor = await ref.watch(
      relayAuthorProvider(config.baseUrl).future,
    );
    checkScope();
    if (relayAuthor == null || reader == null) {
      throw StateError('Cannot authenticate forum thread bounds');
    }
    return _ThreadSource(
      session,
      roots.single,
      config.baseUrl,
      reader,
      relayAuthor,
      checkScope,
      ref.read,
    );
  }
}

/// `ref.read` of the notifier that owns a source.
typedef _Read = T Function<T>(ProviderListenable<T> provider);

class _PostsSource implements ForumSource<ForumPostsResponse> {
  final ForumRootReader reader;
  final _Read read;

  /// Asks the relay for its signing key, as thread reads do.
  final Future<String?> Function() readRelayKey;

  /// A channel window page has been read, so the store may hold edits the
  /// relay served under its own authorization.
  bool _servedWindow = false;
  String? _relayKey;

  _PostsSource(this.reader, this.read, this.readRelayKey);

  @override
  Future<ChannelWindowPage> fetch(ChannelPageCursor? cursor) async {
    final page = await reader.fetch(cursor);
    if (reader.usesLegacyFilters) return page;
    _servedWindow = true;
    // An edit of a relay-signed post by the author it names counts only once
    // the relay's signing key is known. Ask for the key when a page first
    // holds such an edit; a failed lookup is retried on the next page read.
    if (_relayKey == null &&
        editAuthorityNeeds([
          for (final row in page.rows) row.event,
          ...page.aux,
        ]).relayKey) {
      try {
        _relayKey = await readRelayKey();
      } catch (_) {
        // Without the key the edit stays unapplied, as for any signer the
        // app cannot verify.
      }
    }
    return page;
  }

  @override
  ForumPostsResponse render(
    ChannelWindowStore store, {
    bool loadingMore = false,
    Object? loadMoreError,
    Object? refreshError,
  }) => ForumPostsResponse.fromWindow(
    store,
    // Channel windows are served over HTTPS only. Fallback pages hold just
    // the edits their target's signer made, which need no evidence, and a
    // fallback read replaces the edits of the posts it reads. Posts kept
    // from before a switch to fallback, and not read again since, keep the
    // edits they were served with. Each render reads the profiles cached by then, so an owner's
    // edit can appear on a later refresh, once the author's signed profile
    // has arrived.
    editAuthority: _servedWindow
        ? (events) {
            final cached = readEditAuthority(read, events);
            return (
              owners: cached.owners,
              relayKey: _relayKey ?? cached.relayKey,
            );
          }
        : null,
    isLoadingMore: loadingMore,
    loadMoreError: loadMoreError,
    refreshError: refreshError,
    hasUnconfirmedContinuation: reader.usesLegacyFilters,
  );
}

class _ThreadSource implements ForumSource<ForumThreadResponse> {
  final RelaySessionNotifier session;
  final NostrEvent root;
  final String relayUrl;
  final String reader;
  final String relayAuthor;
  final void Function() checkActive;
  final _Read read;
  ForumAncestry ancestry;

  _ThreadSource(
    this.session,
    this.root,
    this.relayUrl,
    this.reader,
    this.relayAuthor,
    this.checkActive,
    this.read,
  ) : ancestry = ForumAncestry(root);

  bool get _relayUsesHttps => Uri.parse(relayUrl).scheme == 'https';

  @override
  Future<ChannelWindowPage> fetch(ChannelPageCursor? cursor) async {
    final filter = NostrFilters.forumThread(
      root.id,
      root.channelId!,
      until: cursor?.createdAt,
      beforeId: cursor?.eventId,
    );
    checkActive();
    final events = await session.queryRelay([filter]);
    checkActive();
    final page = await decodeThreadWindow(
      events,
      ThreadWindowRequest(
        relayUrl: relayUrl,
        reader: reader,
        relayAuthor: relayAuthor,
        filter: filter,
      ),
      cursor,
    );
    checkActive();
    await verifyForumEvents(page.aux);
    checkActive();
    final next = ancestry.copy();
    await next.resolve(
      session,
      page.rows.map((row) => row.event).toList(),
      checkActive,
    );
    checkActive();
    ancestry = next;
    if (_relayUsesHttps) return page;
    // Signed bounds authenticate pagination, not HTTP response provenance.
    var unconfirmed = false;
    final targets = {
      root.id: root,
      for (final row in page.rows) row.event.id: row.event,
      for (final event in page.aux) event.id: event,
    };
    final targetIds = targets.keys.toSet();
    final aux = page.aux.where((event) {
      if (!forumAuxiliaryAuthorMatches(event, targets)) {
        unconfirmed = true;
        return false;
      }
      return true;
    }).toList();
    return ForumWindowPage(
      startCursor: page.startCursor,
      rows: page.rows,
      aux: aux,
      nextCursor: page.nextCursor,
      hasMore: page.hasMore,
      incompletePostIds: unconfirmed
          ? page.rows.map((row) => row.event.id).toSet()
          : const {},
      hasUnconfirmedRootEffects: unconfirmed && page.rows.isEmpty,
      auxiliaryTargets: {
        for (final event in aux)
          if (event.kind == EventKind.deletion ||
              event.kind == EventKind.nip29DeleteEvent)
            event.id: forumKnownDeletionTargets(event, targetIds),
      },
    );
  }

  @override
  ForumThreadResponse render(
    ChannelWindowStore store, {
    bool loadingMore = false,
    Object? loadMoreError,
    Object? refreshError,
  }) => ForumThreadResponse.fromWindow(
    root: root,
    store: store,
    verifiedReplyIds: ancestry.verified,
    // Plain HTTP reads keep only edits signed by the original message's
    // signer. For HTTPS threads, use the relay key that verified the thread's
    // signed pagination metadata.
    editAuthority: _relayUsesHttps
        ? (events) => (
            owners: readEditAuthority(read, events).owners,
            relayKey: relayAuthor,
          )
        : null,
    isLoadingMore: loadingMore,
    loadMoreError: loadMoreError,
    refreshError: refreshError,
  );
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
