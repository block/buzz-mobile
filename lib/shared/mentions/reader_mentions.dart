import 'dart:collection';

import 'package:flutter/foundation.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../relay/relay.dart';
import '../relay/relay_author_provider.dart';
import '../relay/relay_document.dart';
import '../verified_profiles/verified_profile_directory.dart';

/// How this community's relay reads the mentions of the reader, its groups'
/// included (NIP-11 `live_mentions.reader_groups`), or null while its
/// document is unread or advertises none. Mentions are then read as main
/// reads them, by `#p` alone. The document is the one profile discovery
/// reads on each connection, so this makes no request of its own.
final readerGroupMentionsProvider = Provider<ReaderGroupMentions?>((ref) {
  // Watched so discovery reads the document on each connection.
  ref.watch(verifiedProfilesProvider.notifier).requestRelayDocument();
  return ref.watch(
    relayDocumentProvider.select((info) => info?.readerGroupMentions),
  );
});

extension ReaderGroupMentionsFilter on ReaderGroupMentions {
  /// The filter for the mentions of [reader] among [kinds], those the relay
  /// takes kept: `#p` exactly the reader, both markers in `#t`, no `#g`.
  /// Every event it returns mentions the reader, through a `p` tag or a group
  /// the reader is in now. A WebSocket REQ must carry it alone.
  NostrFilter filter(
    String reader, {
    required Iterable<int> kinds,
    required int limit,
    int? since,
    int? until,
  }) => NostrFilter(
    kinds: [
      for (final kind in kinds)
        if (this.kinds.contains(kind)) kind,
    ],
    tags: {
      '#p': [reader],
      '#t': markers,
    },
    limit: limit,
    since: since,
    until: until,
  );
}

/// The events the relay returned through [readerGroupMentionsProvider]'s
/// filter, newest kept: each one mentions the reader, whether or not its own
/// tags say so (a group-only mention names no one). Channel unread, Activity
/// and the read actions judge a message a mention when its tags address the
/// reader or it is here, so none of them needs the reader's groups.
@immutable
class ReaderMentions {
  const ReaderMentions._(this._events);

  static const empty = ReaderMentions._({});

  final Map<String, NostrEvent> _events;

  /// Whether the relay returned the event [id] as a mention of the reader.
  bool contains(String id) => _events.containsKey(id);

  Iterable<NostrEvent> get events => _events.values;

  int get length => _events.length;
}

/// Most events [ReaderMentions] keeps: a few Activity pages. The oldest go
/// first; an evicted one is judged by its tags again, as main does.
const maxReaderMentions = 500;

class ReaderMentionsNotifier extends Notifier<ReaderMentions> {
  @override
  ReaderMentions build() {
    // One community's or identity's mentions never stand for another's.
    ref.watch(relayConfigProvider.select((config) => config.baseUrl));
    ref.watch(myPubkeyProvider);
    return ReaderMentions.empty;
  }

  /// Keeps [events], which the relay returned through the mentions filter.
  /// Publishes only when one is new, so a read that returns what is known
  /// rebuilds nothing. Bounded by [maxReaderMentions].
  void add(Iterable<NostrEvent> events) {
    LinkedHashMap<String, NostrEvent>? next;
    for (final event in events) {
      if (state.contains(event.id) || next?.containsKey(event.id) == true) {
        continue;
      }
      (next ??= LinkedHashMap.of(state._events))[event.id] = event;
    }
    if (next == null) return;
    while (next.length > maxReaderMentions) {
      next.remove(next.keys.first);
    }
    state = ReaderMentions._(next);
  }
}

final readerMentionsProvider =
    NotifierProvider<ReaderMentionsNotifier, ReaderMentions>(
      ReaderMentionsNotifier.new,
    );
