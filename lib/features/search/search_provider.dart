import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../../shared/hosted/hosted_relay_auth.dart' show HostedRequestExpired;
import '../../shared/relay/relay.dart';
import '../../shared/relay/relay_query_response.dart' show readInHalves;
import '../channels/channel.dart';
import '../channels/channel_management_provider.dart';
import '../channels/channels_provider.dart';
import '../channels/edit_authority.dart';
import '../channels/timeline_message.dart';
import 'name_match.dart';

@immutable
class SearchHit {
  final String eventId;

  /// The message's latest text, which an edit may have replaced.
  final String content;
  final int kind;
  final String pubkey;
  final String? channelId;
  final String? channelName;
  final int createdAt;
  final double score;

  /// The tags the message was sent with, which place it in its thread.
  final List<List<String>> tags;

  /// The tags that go with [content], or null when no edit replaced it.
  final List<List<String>>? editTags;

  const SearchHit({
    required this.eventId,
    required this.content,
    required this.kind,
    required this.pubkey,
    this.channelId,
    this.channelName,
    required this.createdAt,
    required this.score,
    this.tags = const [],
    this.editTags,
  });

  factory SearchHit.fromJson(Map<String, dynamic> json) => SearchHit(
    eventId: json['event_id'] as String,
    content: json['content'] as String? ?? '',
    kind: json['kind'] as int? ?? 9,
    pubkey: json['pubkey'] as String,
    channelId: json['channel_id'] as String?,
    channelName: json['channel_name'] as String?,
    createdAt: json['created_at'] as int? ?? 0,
    score: (json['score'] as num?)?.toDouble() ?? 0.0,
    tags:
        (json['tags'] as List<dynamic>?)
            ?.map((t) => (t as List<dynamic>).map((e) => e as String).toList())
            .toList() ??
        const [],
  );
}

enum MessageSearchFailure { none, failed, retryUnavailable }

@immutable
class SearchState {
  final String query;
  final List<SearchHit> messageResults;
  final List<DirectoryUser> userResults;
  final List<Channel> channelResults;

  // Each kind of result loads on its own, so a slow one does not keep a
  // filter that leaves it out loading.
  final bool messagesLoading;
  final bool peopleLoading;
  final bool channelsLoading;

  /// Distinguishes an empty result from a failed search or a blocked retry.
  final MessageSearchFailure messageSearchFailure;

  /// The open-channel directory failed to load, so channel results may be
  /// missing open channels the user has not joined.
  final bool channelSearchFailed;

  const SearchState({
    this.query = '',
    this.messageResults = const [],
    this.userResults = const [],
    this.channelResults = const [],
    this.messagesLoading = false,
    this.peopleLoading = false,
    this.channelsLoading = false,
    this.messageSearchFailure = MessageSearchFailure.none,
    this.channelSearchFailed = false,
  });

  const SearchState.initial()
    : query = '',
      messageResults = const [],
      userResults = const [],
      channelResults = const [],
      messagesLoading = false,
      peopleLoading = false,
      channelsLoading = false,
      messageSearchFailure = MessageSearchFailure.none,
      channelSearchFailed = false;

  SearchState copyWith({
    String? query,
    List<SearchHit>? messageResults,
    List<DirectoryUser>? userResults,
    List<Channel>? channelResults,
    bool? messagesLoading,
    bool? peopleLoading,
    bool? channelsLoading,
    MessageSearchFailure? messageSearchFailure,
    bool? channelSearchFailed,
  }) => SearchState(
    query: query ?? this.query,
    messageResults: messageResults ?? this.messageResults,
    userResults: userResults ?? this.userResults,
    channelResults: channelResults ?? this.channelResults,
    messagesLoading: messagesLoading ?? this.messagesLoading,
    peopleLoading: peopleLoading ?? this.peopleLoading,
    channelsLoading: channelsLoading ?? this.channelsLoading,
    messageSearchFailure: messageSearchFailure ?? this.messageSearchFailure,
    channelSearchFailed: channelSearchFailed ?? this.channelSearchFailed,
  );
}

/// The channel name text a search [query] matches: lowercased, without a
/// leading "#".
String _channelNeedle(String query) =>
    query.trim().toLowerCase().replaceFirst(RegExp(r'^#'), '');

/// Whether [query] searches open channels. A bare "#" does not, as on desktop.
bool _searchesOpenChannels(String query) => _channelNeedle(query).isNotEmpty;

/// Most channel rows one query shows, ranked best first.
const searchChannelResultLimit = 8;

/// Most people rows one query shows.
const searchPeopleShown = 8;

/// Ranks [channels] for a search [query] with the same rules as desktop
/// (buzz-app `SearchResults.tsx` and `store.ts` `searchPublic`): name match
/// rank first, an archived channel half a step behind a live one, then joined
/// channels in list order before open ones by name. A bare "#" lists joined
/// channels only, since desktop does not search open channels for it.
List<Channel> rankSearchChannels(Iterable<Channel> channels, String query) {
  final needle = _channelNeedle(query);
  final ranked = <({Channel channel, double rank, int order})>[];
  for (final channel in channels) {
    if (channel.isDm) continue;
    // An archived channel stays findable only by its members.
    final visible = channel.isArchived || needle.isEmpty
        ? channel.isMember
        : channel.visibility == 'open' || channel.isMember;
    if (!visible) continue;
    final rank = matchRank(channel.name, needle);
    if (rank == null) continue;
    ranked.add((
      channel: channel,
      rank: rank + (channel.isArchived ? 0.5 : 0),
      order: ranked.length,
    ));
  }
  ranked.sort((a, b) {
    final byRank = a.rank.compareTo(b.rank);
    if (byRank != 0) return byRank;
    // Joined channels win ties and keep the list's order.
    if (a.channel.isMember != b.channel.isMember) {
      return a.channel.isMember ? -1 : 1;
    }
    if (a.channel.isMember) return a.order.compareTo(b.order);
    final byName = a.channel.name.compareTo(b.channel.name);
    return byName != 0 ? byName : a.channel.id.compareTo(b.channel.id);
  });
  return [
    for (final entry in ranked.take(searchChannelResultLimit)) entry.channel,
  ];
}

class SearchNotifier extends Notifier<SearchState> {
  Timer? _debounce;

  // The search pages on screen, and the reads waiting for one to return.
  final _pages = <Object>{};
  Completer<void>? _pageReturns;

  // Completes when the last page leaves or the query changes, which stops the
  // reads not sent yet, and when a message search ends.
  var _interrupted = Completer<void>();

  // Holds edit reads back after the relay limits one. Kept apart from the
  // session's own gate, so search never delays what a conversation sends.
  final _editReadLimit = RelayRateLimitGate();

  // The messages the current query found, or null until the relay answers,
  // and the edit each one shows once that is settled: null for its own text.
  // A retry reads only the rest.
  List<NostrEvent>? _found;
  final _settled = <String, TimelineMessage?>{};

  // The directory load this search started, until its future completes. The
  // shared directory status is not enough: production marks it loading only
  // after memberships arrive, and loaded before the new list is installed.
  // A rebuild drops it, so a load from an earlier community cannot settle a
  // newer one.
  Object? _directoryLoad;

  // This search has loaded, or tried to load, the directory. Until then an
  // unloaded directory is not a failure to report.
  bool _directoryAttempted = false;

  // Bumped by every new query, clear and rebuild. A lookup writes its result
  // only while its generation is current, so a late reply to an earlier query,
  // even one with the same text, cannot settle the current spinner.
  int _generation = 0;

  @override
  SearchState build() {
    // Watch relayConfig so search state resets on a community or identity
    // switch: myPubkeyProvider derives from its nsec.
    ref.watch(relayConfigProvider);
    _startOver();
    _directoryLoad = null;
    _directoryAttempted = false;
    // Channel rows are ranked once per query, so live channel events never
    // reorder rows under a finger: they only update the shown rows' content.
    // Rows are ranked again when the set of channels or their names change
    // (the first load, a directory install, a rename); the directory status
    // for this community also drives the spinner.
    ref.listen(channelsProvider, (previous, next) {
      final channels = next.asData?.value;
      if (channels == null) return;
      final before = previous?.asData?.value;
      if (before == null || !_sameChannels(before, channels)) {
        _refreshChannels();
      } else {
        _updateShownChannels(channels);
      }
    });
    ref.listen(
      channelDirectoryLoadStatusProvider,
      (_, _) => _refreshChannels(),
    );
    // Offline, a directory load fails at once. Load it again on reconnect, so
    // the failure clears without another query.
    ref.listen(relaySessionProvider, (previous, next) {
      if (next.status == SessionStatus.connected &&
          previous?.status != SessionStatus.connected &&
          _directoryFailed) {
        retryChannels();
      }
    });
    ref.onDispose(() {
      _debounce?.cancel();
      _interrupt();
      _editReadLimit.reset();
    });
    return const SearchState.initial();
  }

  /// Drops what the last query found and retires its lookups.
  int _startOver() {
    _interrupt();
    _found = null;
    _settled.clear();
    return ++_generation;
  }

  void _interrupt() {
    _interrupted.complete();
    _interrupted = Completer<void>();
  }

  /// Marks a search page as on screen until the returned callback runs.
  ///
  /// A search whose page is covered or closed reads no edits, which would
  /// compete with what the user opened instead. It goes on when a page
  /// returns.
  VoidCallback pageShown() {
    final page = Object();
    _pages.add(page);
    _pageReturns?.complete();
    _pageReturns = null;
    return () {
      _pages.remove(page);
      if (_pages.isEmpty) _interrupt();
    };
  }

  void search(String query) {
    _debounce?.cancel();

    final trimmed = query.trim();
    if (trimmed.isEmpty) {
      clear();
      return;
    }

    final generation = _startOver();
    // Loading from the keystroke, so no filter shows "No results" before the
    // lookups start.
    state = SearchState(
      query: trimmed,
      messagesLoading: true,
      peopleLoading: true,
      channelsLoading: true,
    );

    _debounce = Timer(const Duration(milliseconds: 300), () {
      _executeSearch(trimmed, generation);
    });
  }

  void _executeSearch(String query, int generation) {
    if (generation != _generation) return;

    // Like desktop, a bare "#" lists joined channels without the directory.
    if (_searchesOpenChannels(query)) _loadDirectory();
    _refreshChannels();
    _searchMessages(query, generation);
    _searchUsers(query, generation);
  }

  bool get _channelsLoading =>
      (_debounce?.isActive ?? false) ||
      (_searchesOpenChannels(state.query) &&
          (_directoryLoad != null ||
              _directoryStatus == ChannelDirectoryLoadStatus.loading));

  /// This community's directory status, or null when the status describes
  /// another community or no load has started.
  ChannelDirectoryLoadStatus? get _directoryStatus {
    final directory = ref.read(channelDirectoryLoadStatusProvider);
    final scope = channelDirectoryScope(
      ref.read(relayConfigProvider).baseUrl,
      ref.read(myPubkeyProvider),
    );
    return directory.scope == scope ? directory.status : null;
  }

  /// Whether this community's directory is not loaded and no load for it is
  /// running: it failed, or a newer channel refresh retired the load.
  bool get _directoryMissing => switch (_directoryStatus) {
    ChannelDirectoryLoadStatus.loaded ||
    ChannelDirectoryLoadStatus.loading => false,
    _ => true,
  };

  /// Whether this search loaded the directory for the current query and it
  /// did not load. An earlier failure stays hidden while the next load runs.
  bool get _directoryFailed =>
      _searchesOpenChannels(state.query) &&
      _directoryAttempted &&
      _directoryLoad == null &&
      _directoryMissing;

  /// Loads the directory again after it failed, like desktop's Retry channels.
  void retryChannels() {
    _loadDirectory();
    _refreshChannels();
  }

  /// Finishes the message search for the current query after it failed: reads
  /// what its missing messages need, or searches again if it found none.
  void retryMessages() {
    if (state.messageSearchFailure == MessageSearchFailure.none) return;
    // A queued retry could send after the user changes or clears the query.
    // Only the search itself needs the socket: the rest is read over HTTP.
    final canSend = _found == null
        ? ref.read(relaySessionProvider.notifier).canSendHistoryNow
        : !_editReadLimit.isActive;
    if (!canSend) {
      if (state.messageSearchFailure != MessageSearchFailure.retryUnavailable) {
        state = state.copyWith(
          messageSearchFailure: MessageSearchFailure.retryUnavailable,
        );
      }
      return;
    }
    state = state.copyWith(
      messageSearchFailure: MessageSearchFailure.none,
      messagesLoading: true,
    );
    _searchMessages(state.query, _generation);
  }

  /// Loads the open-channel directory so search also finds open channels the
  /// user has not joined, as desktop search does.
  void _loadDirectory() {
    if (_directoryLoad != null) return;
    final load = _directoryLoad = Object();
    _directoryAttempted = true;
    final channels = ref.read(channelsProvider.notifier);
    Future<void> ensure() => channels.ensureDirectoryLoaded();
    unawaited(
      ensure()
          .then((_) {
            // A membership refresh that starts during the load retires it.
            // Nothing failed, so the load ends with no status for this
            // community, or idle. Load it again once; if that is retired
            // too, search offers Retry instead of looping. A relay error
            // ends in error and is not retried automatically.
            if (!ref.mounted ||
                _directoryLoad != load ||
                !_directoryMissing ||
                _directoryStatus == ChannelDirectoryLoadStatus.error) {
              return null;
            }
            return ensure();
          })
          .catchError((Object error) {
            debugPrint(
              '[SearchNotifier] channel directory load failed: $error',
            );
          })
          .whenComplete(() {
            if (!ref.mounted || _directoryLoad != load) return;
            _directoryLoad = null;
            _refreshChannels();
          }),
    );
  }

  /// The kinds of message an edit can replace the text of.
  static const _editedKinds = {
    EventKind.streamMessage,
    EventKind.streamMessageV2,
  };

  Future<void> _searchMessages(String query, int generation) async {
    bool current() => ref.mounted && generation == _generation;
    try {
      if (_found == null) {
        final found = await ref
            .read(relaySessionProvider.notifier)
            .fetchHistory(
              NostrFilter(
                kinds: const [9, 40002, 45001, 45003],
                search: query,
                limit: 20,
              ),
            );
        if (!current()) return;
        _found = found;
        for (final event in found) {
          if (!_editedKinds.contains(event.kind)) _settled[event.id] = null;
        }
        _showMessages();
      }
      await _settleMessages(current);
    } catch (error) {
      if (current()) debugPrint('Message search failed: $error');
    }
    if (!current()) return;
    // The reads are done. While they listen for this, it keeps their replies.
    _interrupt();
    final finished =
        _found?.every((event) => _settled.containsKey(event.id)) ?? false;
    state = state.copyWith(
      messagesLoading: false,
      messageSearchFailure: finished
          ? MessageSearchFailure.none
          : MessageSearchFailure.failed,
    );
  }

  /// Publishes the settled messages, in the order the relay ranked them.
  void _showMessages() {
    // Channel-name lookup from the cached channels list — not all hits
    // will have a known channel (e.g. ones we're not a member of).
    final channelsById = {
      for (final c
          in ref.read(channelsProvider).asData?.value ?? const <Channel>[])
        c.id: c.name,
    };
    state = state.copyWith(
      messageResults: [
        for (final event in _found ?? const <NostrEvent>[])
          if (_settled.containsKey(event.id))
            SearchHit(
              eventId: event.id,
              content: _settled[event.id]?.content ?? event.content,
              kind: event.kind,
              pubkey: event.pubkey,
              channelId: event.channelId,
              channelName: channelsById[event.channelId],
              createdAt: event.createdAt,
              score: 0.0,
              tags: event.tags,
              editTags: _settled[event.id]?.tags,
            ),
      ],
    );
  }

  /// The most edits read for one message. The newest nearly always holds its
  /// latest text. The rest settle edits made in the same second.
  static const _editsPerMessage = 5;

  /// The most bytes one read of edits or profiles may take. The relay allows
  /// 256 KiB of text in each.
  static const _maxReadBytes = 4 * 1024 * 1024;

  /// Reads the edits of the messages found but not settled, and shows each
  /// message once its latest text is known. None shows before that, since its
  /// author may have removed the text it was sent with.
  Future<void> _settleMessages(bool Function() current) async {
    final messages = [
      for (final event in _found!)
        if (!_settled.containsKey(event.id)) event,
    ];
    if (messages.isEmpty) return;
    // The messages whose edits are read but don't settle them yet.
    final edits = <NostrEvent, ({List<NostrEvent> newestFirst, bool full})>{};
    List<NostrEvent> unsettled() => [
      for (final MapEntry(key: message, value: read) in edits.entries) ...[
        message,
        ...read.newestFirst,
      ],
    ];
    void settle(EditEvidence evidence) {
      if (!current()) return;
      edits.removeWhere((message, read) {
        final latest = _latestEdit(message, read, evidence);
        if (latest != null) _settled[message.id] = latest.edit;
        return latest != null;
      });
      _showMessages();
    }

    await readInHalves(messages, (part) async {
      // One filter each, so a much-edited message cannot crowd out another.
      final read = await _whileShown(
        () => _query([
          for (final message in part)
            NostrFilter(
              kinds: const [EventKind.streamMessageEdit],
              tags: {
                '#e': [message.id],
              },
              limit: _editsPerMessage,
            ),
        ]),
        current,
      );
      if (!current()) return;
      for (final message in part) {
        edits[message] = _editsOf(message.id, read);
      }
      // Most messages need nothing more, so they don't wait for the rest.
      settle(await heldEditEvidence(ref, unsettled()));
    });
    if (!current() || edits.isEmpty) return;
    settle(
      await loadEditEvidence(
        ref,
        unsettled(),
        query: (filter) => _query([filter]),
        whileWanted: <T>(read) =>
            _whileShown<T>(() => read(_interrupted.future), current),
      ),
    );
  }

  /// The edits of message [id] in [read], newest first as the relay orders
  /// them, and whether there may be older ones it left out.
  ({List<NostrEvent> newestFirst, bool full}) _editsOf(
    String id,
    List<NostrEvent> read,
  ) {
    final found = [
      for (final edit in read)
        if (edit.tags.any((t) => t.length > 1 && t[0] == 'e' && t[1] == id))
          edit,
    ]..sort(_newestFirst);
    final full = found.length >= _editsPerMessage;
    final oldest = found.lastOrNull?.createdAt;
    return (
      newestFirst: [
        for (final edit in found)
          // A full read can stop partway through its oldest second, so the
          // edit that wins that second may be one it left out.
          if (firstEditTarget(edit.tags) == id.toLowerCase() &&
              !(full && edit.createdAt == oldest))
            edit,
      ],
      full: full,
    );
  }

  /// The order in which edits win (docs/effective-message-edits.md).
  static int _newestFirst(NostrEvent a, NostrEvent b) {
    final byTime = b.createdAt.compareTo(a.createdAt);
    return byTime != 0 ? byTime : b.id.compareTo(a.id);
  }

  /// The edit [message] shows in its channel, null inside the record when none
  /// replaced its text. Null when [evidence] can't tell, or the edits read
  /// left out the one that counts.
  ({TimelineMessage? edit})? _latestEdit(
    NostrEvent message,
    ({List<NostrEvent> newestFirst, bool full}) edits,
    EditEvidence evidence,
  ) {
    final (:authority, :unread) = evidence;
    for (final edit in edits.newestFirst) {
      final pair = [message, edit];
      final shown = formatTimeline(
        pair,
        agentOwners: authority.owners,
        relayPubkey: authority.relayKey,
      ).single;
      if (shown.edited) return (edit: shown);
      final mayCount =
          editOwnerCandidates(pair, authority.relayKey).any(unread.contains) ||
          (authority.relayKey == null && editAuthorityNeeds(pair).relayKey);
      if (mayCount) return null;
    }
    return edits.full ? null : (edit: null);
  }

  /// Queries the relay over HTTP, off the socket conversations load on. Call
  /// it at once in [_whileShown], which checks that the read is wanted.
  ///
  /// If the last page leaves or the query changes during sign-in, this fails
  /// then and is never sent, so nothing waits for it. A query already sent
  /// goes on.
  Future<List<NostrEvent>> _query(List<NostrFilter> filters) {
    final interrupted = _interrupted;
    var sent = false;
    final read = ref
        .read(relaySessionProvider.notifier)
        .queryWhileEligible(
          filters,
          // Asked last, right before the query is sent.
          () => sent = !interrupted.isCompleted && !_editReadLimit.isActive,
          maxBytes: _maxReadBytes,
          rateLimit: _editReadLimit,
        );
    return Future.any([
      read,
      interrupted.future.then(
        (_) => sent ? read : throw HostedRequestExpired(),
      ),
    ]);
  }

  /// Starts [read] once a search page is on screen and the relay's last limit
  /// has passed, and again if the page left before it finished or it was held
  /// back before it was sent, as when an earlier search met a limit. Throws
  /// once the search is not [current].
  Future<T> _whileShown<T>(
    Future<T> Function() read,
    bool Function() current,
  ) async {
    while (true) {
      while (current() && (_pages.isEmpty || _editReadLimit.isActive)) {
        await Future.any([
          _pages.isEmpty
              ? (_pageReturns ??= Completer<void>()).future
              : _editReadLimit.wait(),
          // A changed query drops its search at once.
          _interrupted.future,
        ]);
      }
      if (!current()) throw StateError('The search changed');
      final interrupted = _interrupted;
      try {
        return await read();
      } catch (error) {
        final again = interrupted.isCompleted || error is HostedRequestExpired;
        if (!current() || !again) rethrow;
      }
    }
  }

  /// People asked of the directory search: more than [searchPeopleShown],
  /// so archived people the page leaves out do not leave it short.
  static const _peopleSearchLimit = 3 * searchPeopleShown;

  Future<void> _searchUsers(String query, int generation) async {
    List<DirectoryUser>? users;
    try {
      users = await ref
          .read(channelActionsProvider)
          .searchUsers(query, limit: _peopleSearchLimit);
    } catch (_) {
      // User search failure is non-critical — keep existing results.
    }
    if (!ref.mounted || generation != _generation) return;
    state = state.copyWith(userResults: users, peopleLoading: false);
  }

  /// Whether [a] and [b] hold the same channels under the same names, so a
  /// query would match the same ones. A rename, as a directory check can
  /// install, changes the matches.
  static bool _sameChannels(List<Channel> a, List<Channel> b) {
    if (a.length != b.length) return false;
    final names = {for (final channel in a) channel.id: channel.name};
    return b.every(
      (channel) =>
          names.containsKey(channel.id) && names[channel.id] == channel.name,
    );
  }

  /// Shows each shown channel's latest content (membership, member count,
  /// name) in the rows' existing order.
  void _updateShownChannels(List<Channel> channels) {
    final shown = state.channelResults;
    if (shown.isEmpty) return;
    final byId = {for (final channel in channels) channel.id: channel};
    final updated = [for (final row in shown) byId[row.id] ?? row];
    for (var i = 0; i < shown.length; i++) {
      if (!identical(updated[i], shown[i])) {
        state = state.copyWith(channelResults: updated);
        return;
      }
    }
  }

  /// Publishes the channel rows and spinner for the current query.
  void _refreshChannels() {
    if (state.query.isEmpty) return;
    state = state.copyWith(
      // A reload keeps the previous community's list in AsyncLoading; only
      // installed data belongs to this search's community.
      channelResults: rankSearchChannels(
        ref.read(channelsProvider).asData?.value ?? const <Channel>[],
        state.query,
      ),
      // The notice clears when another caller loads the directory.
      channelSearchFailed: _directoryFailed,
      channelsLoading: _channelsLoading,
    );
  }

  void clear() {
    _debounce?.cancel();
    _startOver();
    state = const SearchState.initial();
  }
}

final searchProvider = NotifierProvider<SearchNotifier, SearchState>(
  SearchNotifier.new,
);
