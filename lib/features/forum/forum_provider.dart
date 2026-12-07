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

    _relayKeySubscription?.close();
    _relayKeySubscription = null;
    return _PostsSource(
      ForumRootReader(session, channelId, config.baseUrl, checkScope),
      ref.read,
      _watchRelayKey,
      _releaseRelayKey,
      () => _retryRelayKey(config.baseUrl),
      () => _loadRelayKey(config.baseUrl),
    );
  }

  ProviderSubscription<String?>? _relayKeySubscription;

  /// Returns the trusted signing key for the current relay and identity, if
  /// available. Starts watching the key if it isn't already watched and
  /// requests a re-render when it changes. The watch ends when no loaded edit
  /// needs the key or the list is reopened.
  String? _watchRelayKey() {
    final watch = _relayKeySubscription ??= ref.listen(editRelayKeyProvider, (
      previous,
      next,
    ) {
      if (previous != next) renderAgain();
    });
    return watch.read();
  }

  /// Stops watching the key once no loaded edit needs it, so later page
  /// reads no longer ask the relay for it.
  void _releaseRelayKey() {
    _relayKeySubscription?.close();
    _relayKeySubscription = null;
  }

  /// Waits for the relay's answer when no key is held yet, so a page read
  /// with an edit that needs the key can show it at once. A failed request
  /// leaves the edit unapplied; [_retryRelayKey] repeats it on later reads.
  Future<void> _loadRelayKey(String relayUrl) async {
    if (_watchRelayKey() != null) return;
    if (ref.read(relaySessionProvider).status != SessionStatus.connected) {
      return;
    }
    try {
      await ref.read(relayAuthorProvider(relayUrl).future);
    } catch (_) {
      // The list stays readable without the key.
    }
  }

  /// Asks the relay for its key again when a loaded edit still waits for one
  /// and the last request ended without it.
  void _retryRelayKey(String relayUrl) {
    final watch = _relayKeySubscription;
    if (watch == null || watch.read() != null) return;
    if (ref.read(relaySessionProvider).status != SessionStatus.connected) {
      return;
    }
    final lookup = relayAuthorProvider(relayUrl);
    if (!ref.read(lookup).isLoading) ref.invalidate(lookup);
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

  /// Reads the shared relay signing key, and keeps the list following it.
  final String? Function() watchRelayKey;

  /// Stops watching the relay key.
  final void Function() releaseRelayKey;

  /// Repeats a relay key request that ended without a key.
  final void Function() retryRelayKey;

  /// Waits for the relay key request in flight, if no key is held yet.
  final Future<void> Function() loadRelayKey;

  /// Whether this reader has ever fetched an HTTPS channel window. After a
  /// switch to standard filters, the store can still contain edits from
  /// earlier HTTPS windows.
  bool _hasReadChannelWindow = false;

  _PostsSource(
    this.reader,
    this.read,
    this.watchRelayKey,
    this.releaseRelayKey,
    this.retryRelayKey,
    this.loadRelayKey,
  );

  @override
  Future<ChannelWindowPage> fetch(ChannelPageCursor? cursor) async {
    final page = await reader.fetch(cursor);
    retryRelayKey();
    if (reader.usesLegacyFilters) return page;
    _hasReadChannelWindow = true;
    // Renders decide from every loaded post whether the key is needed. This
    // wait only lets a page that brings such an edit show it straight away.
    if (editAuthorityNeeds([
      for (final row in page.rows) row.event,
      ...page.aux,
    ]).relayKey) {
      await loadRelayKey();
    }
    return page;
  }

  String? _relayKeyFor(List<NostrEvent> events) {
    if (editAuthorityNeeds(events).relayKey) return watchRelayKey();
    releaseRelayKey();
    return null;
  }

  @override
  ForumPostsResponse render(
    ChannelWindowStore store, {
    bool loadingMore = false,
    Object? loadMoreError,
    Object? refreshError,
  }) => ForumPostsResponse.fromWindow(
    store,
    // Keep checking retained HTTPS-window edits after a switch to standard
    // filters. A fallback read replaces the edits for posts it fetches again
    // with edits signed by the original signer. Rendering uses cached
    // profiles and the shared relay signing key when an edit needs them.
    editAuthority: _hasReadChannelWindow
        ? (events) => (
            owners: readEditAuthority(read, events).owners,
            // Read the current key only when a loaded edit needs it to
            // tell whether the relay signed the original message.
            relayKey: _relayKeyFor(events),
          )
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
