import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../../shared/relay/relay.dart';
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
    _generation++;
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
    });
    return const SearchState.initial();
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
    return () => _pages.remove(page);
  }

  void search(String query) {
    _debounce?.cancel();

    final trimmed = query.trim();
    if (trimmed.isEmpty) {
      clear();
      return;
    }

    final generation = ++_generation;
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

  /// Searches messages again after the search for the current query failed.
  void retryMessages() {
    if (state.messageSearchFailure == MessageSearchFailure.none) return;
    // A queued retry could send after the user changes or clears the query.
    if (!ref.read(relaySessionProvider.notifier).canSendHistoryNow) {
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
      final events = await ref
          .read(relaySessionProvider.notifier)
          .fetchHistory(
            NostrFilter(
              kinds: const [9, 40002, 45001, 45003],
              search: query,
              limit: 20,
            ),
          );
      if (!current()) return;

      // Read before the hits show, so none shows text its author has removed.
      final (:edited, :unknown) = await _readEdits([
        for (final event in events)
          if (_editedKinds.contains(event.kind)) event,
      ], current);
      if (!current()) return;

      // Channel-name lookup from the cached channels list — not all hits
      // will have a known channel (e.g. ones we're not a member of).
      final channelsById = {
        for (final c
            in ref.read(channelsProvider).asData?.value ?? const <Channel>[])
          c.id: c.name,
      };

      final hits = events
          .where((e) => !unknown.contains(e.id))
          .map(
            (e) => SearchHit(
              eventId: e.id,
              content: edited[e.id]?.content ?? e.content,
              kind: e.kind,
              pubkey: e.pubkey,
              channelId: e.channelId,
              channelName: e.channelId != null
                  ? channelsById[e.channelId!]
                  : null,
              createdAt: e.createdAt,
              score: 0.0,
              tags: e.tags,
              editTags: edited[e.id]?.tags,
            ),
          )
          .toList();

      state = state.copyWith(
        messageResults: hits,
        messagesLoading: false,
        messageSearchFailure: unknown.isEmpty
            ? MessageSearchFailure.none
            : MessageSearchFailure.failed,
      );
    } catch (e) {
      if (!current()) return;
      debugPrint('Message search failed: $e');
      state = state.copyWith(
        messagesLoading: false,
        messageSearchFailure: MessageSearchFailure.failed,
      );
    }
  }

  /// The most edits read for one message. The newest nearly always holds its
  /// latest text. The rest settle edits made in the same second.
  static const _editsPerMessage = 5;

  /// The latest edit of each of [messages] by someone who may edit it, as its
  /// channel shows it, and the messages whose latest text is unknown: the read
  /// failed or stopped at [_editsPerMessage], or what an edit is judged by
  /// could not be found.
  Future<({Map<String, TimelineMessage> edited, Set<String> unknown})>
  _readEdits(List<NostrEvent> messages, bool Function() current) async {
    const none = <String, TimelineMessage>{};
    final ids = {for (final message in messages) message.id};
    if (ids.isEmpty) return (edited: none, unknown: ids);
    try {
      // One filter each, so a much-edited message cannot crowd out another.
      final read = await _queryWhileShown([
        for (final id in ids)
          NostrFilter(
            kinds: const [EventKind.streamMessageEdit],
            tags: {
              '#e': [id],
            },
            limit: _editsPerMessage,
          ),
      ], current);
      if (read.isEmpty) return (edited: none, unknown: <String>{});
      final edits = <String?, List<NostrEvent>>{};
      for (final edit in read) {
        (edits[edit.getTagValue('e')?.toLowerCase()] ??= []).add(edit);
      }
      final full = <String?>{};
      for (final MapEntry(key: id, value: found) in edits.entries) {
        if (found.length < _editsPerMessage) continue;
        full.add(id);
        // The read can stop partway through its oldest second, so the edit
        // that wins that second may be one it left out.
        final oldest = found.map((edit) => edit.createdAt).reduce(min);
        found.removeWhere((edit) => edit.createdAt == oldest);
      }
      final events = [...messages, for (final found in edits.values) ...found];
      final (:authority, :unread) = await loadEditAuthority(
        ref,
        events,
        query: (filter) => _queryWhileShown([filter], current),
      );
      final edited = {
        for (final message in formatTimeline(
          events,
          agentOwners: authority.owners,
          relayPubkey: authority.relayKey,
        ))
          if (message.edited) message.id: message,
      };
      bool isUnknown(NostrEvent message) {
        final needs = editAuthorityNeeds([message, ...?edits[message.id]]);
        // Even with an edit that counts, a later one may come from the owner.
        if (needs.owners.any(unread.contains)) return true;
        return edited[message.id] == null &&
            (full.contains(message.id) ||
                needs.relayKey && authority.relayKey == null);
      }

      return (
        edited: edited,
        unknown: {
          for (final message in messages)
            if (isUnknown(message)) message.id,
        },
      );
    } catch (error) {
      if (current()) debugPrint('Search could not read edits: $error');
      return (edited: none, unknown: ids);
    }
  }

  /// Queries the relay over HTTP, off the socket conversations load on, while
  /// a search page is on screen. Waits for one to return, and asks again if
  /// the page left before the answer. Throws once the search is not [current].
  Future<List<NostrEvent>> _queryWhileShown(
    List<NostrFilter> filters,
    bool Function() current,
  ) async {
    while (true) {
      if (_pages.isEmpty) await (_pageReturns ??= Completer()).future;
      try {
        return await ref
            .read(relaySessionProvider.notifier)
            .queryWhileEligible(filters, () => current() && _pages.isNotEmpty);
      } catch (_) {
        if (!current() || _pages.isNotEmpty) rethrow;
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
    _generation++;
    state = const SearchState.initial();
  }
}

final searchProvider = NotifierProvider<SearchNotifier, SearchState>(
  SearchNotifier.new,
);
