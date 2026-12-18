part of 'forum_widgets_test.dart';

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
      ...channelHistoryBinding,
      userCacheProvider.overrideWith(() => _FakeUserCacheNotifier(users)),
      profileProvider.overrideWith(() => _FakeProfileNotifier()),
      savedPrefsProvider.overrideWithValue(_testPrefs),
      if (session != null)
        ...session.overrides
      else
        // The channel has no desktop or agent posts.
        relaySessionProvider.overrideWith(
          () => _ForumRelay()..window = [_windowEnd()],
        ),
      forumPostsProvider(ch.id).overrideWith((ref) async => postsResponse),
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

  /// Forum-surface attempts only: the posts list (45001) or the thread's
  /// desktop and forum replies (`#e`), excluding shared sub-providers such as
  /// profiles and emoji. A thread's read of agent replies runs beside its
  /// other reply read and is not counted again.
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
      if (!filter.kinds.contains(EventKind.streamMessageV2)) forumAttempts++;
      if (park case final park?) await park.future;
    }
    if (error case final error?) throw error;
    return const [];
  }

  /// The channel's own messages: a forum with no desktop or agent posts.
  @override
  Future<List<NostrEvent>> queryRelay(
    List<NostrFilter> filters, {
    Duration timeout = const Duration(seconds: 8),
  }) async => [
    if (filters.single.extensions['top_level'] == true) _windowEnd(),
  ];

  @override
  Future<void Function()> subscribe(
    NostrFilter filter,
    void Function(NostrEvent) onEvent, {
    void Function(String message)? onClosed,
  }) async => () {};
}

Widget _buildLiveForum(
  RelaySessionNotifier session,
  Widget child, {
  // Isolate the timers from Riverpod's own error retry. A forum thread has
  // a retry policy of its own, which this does not replace.
  Duration? Function(int retryCount, Object error) retry = _noRetry,
  List<Override> overrides = const [],
  // What gives the forum the channel's history, in place of the app's.
  WatchChannelHistory? watchHistory,
}) => ProviderScope(
  retry: retry,
  overrides: [
    ...overrides,
    if (watchHistory == null)
      ...channelHistoryBinding
    else ...[
      watchChannelHistoryProvider.overrideWithValue(watchHistory),
      retryChannelHistoryProvider.overrideWithValue(
        retryChannelMessagesHistory,
      ),
    ],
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
