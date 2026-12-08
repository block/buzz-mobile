import 'dart:async';
import 'dart:math';

import '../relay/nostr_models.dart';
import '../relay/relay_session.dart';

/// Where an [ArtifactSync] is: `loading` until its first complete set,
/// `live` while the stream is exact, `stale` while it waits to resync.
enum ArtifactSyncStatus { loading, live, stale }

/// One state of an [ArtifactSync]: the current head of each artifact.
typedef ArtifactSnapshot = ({
  ArtifactSyncStatus status,
  List<NostrEvent> events,
  String? error,
});

/// The kind a relay sends when an artifact is removed.
const artifactRemovedKind = 45011;

/// Follows the current head of every artifact matching a filter, through a
/// NIP-AR sync: a REQ with `artifact: "current"` and no `limit` streams every
/// head, then EOSE marks the set complete; after it, each change arrives as
/// its new head, or as a removal.
///
/// The set is replaced only at the first EOSE. Any later EOSE (a reconnect
/// replay), retry or CLOSED means the stream may have missed something, so it
/// keeps the last set as stale and starts a fresh sync after a capped,
/// jittered backoff. Artifacts are keyed by their `h` and `d` tags.
class ArtifactSync {
  ArtifactSync({
    required this.session,
    required NostrFilter filter,
    required this.onSnapshot,
    Random? random,
  }) : _filter = filter,
       _random = random ?? Random() {
    unawaited(_start());
  }

  final RelaySessionNotifier session;
  final void Function(ArtifactSnapshot snapshot) onSnapshot;
  final NostrFilter _filter;
  final Random _random;

  ArtifactSnapshot _snapshot = (
    status: ArtifactSyncStatus.loading,
    events: const [],
    error: null,
  );
  void Function()? _stop;
  Timer? _retry;
  int _generation = 0;
  int _failures = 0;
  bool _disposed = false;

  ArtifactSnapshot get snapshot => _snapshot;

  void dispose() {
    _disposed = true;
    _generation++;
    _retry?.cancel();
    _stop?.call();
    _stop = null;
  }

  Future<void> _start() async {
    final mine = ++_generation;
    _stop?.call();
    _stop = null;
    final pending = <String, NostrEvent>{};
    Map<String, NostrEvent>? committed;

    void publish() => _set((
      status: ArtifactSyncStatus.live,
      events: List.unmodifiable(committed!.values),
      error: null,
    ));

    void restart(String reason) {
      if (mine != _generation || _disposed) return;
      _generation++;
      _stop?.call();
      _stop = null;
      _failures++;
      final base = min(30000, 500 * pow(2, _failures).toInt());
      final delay = Duration(
        milliseconds: (base * (0.5 + _random.nextDouble())).round(),
      );
      _set((
        status: ArtifactSyncStatus.stale,
        events: _snapshot.events,
        error: reason,
      ));
      _retry = Timer(delay, () => unawaited(_start()));
    }

    void onEvent(NostrEvent event) {
      if (mine != _generation) return;
      final target = committed ?? pending;
      final key = '${_tag(event, 'h')}:${_tag(event, 'd')}';
      if (_removed(event)) {
        target.remove(key);
      } else {
        target[key] = event;
      }
      if (committed != null) publish();
    }

    void onStatus(RelaySubscriptionStatus status) {
      if (mine != _generation) return;
      if (status == RelaySubscriptionStatus.ready && committed == null) {
        committed = pending;
        _failures = 0;
        publish();
      } else {
        restart('resync (${status.name})');
      }
    }

    try {
      final stop = await session.subscribeWithStatus(
        NostrFilter(
          kinds: _filter.kinds,
          authors: _filter.authors,
          ids: _filter.ids,
          since: _filter.since,
          until: _filter.until,
          tags: _filter.tags,
          extensions: {
            ..._filter.extensions,
            'artifact': 'current',
            'limit': null,
          },
        ),
        onEvent,
        resumeSince: false,
        onStatusChanged: onStatus,
        onClosed: restart,
      );
      if (mine != _generation || _disposed) {
        stop();
      } else {
        _stop = stop;
      }
    } catch (error) {
      restart(error.toString());
    }
  }

  bool _removed(NostrEvent event) {
    if (event.kind == artifactRemovedKind) return true;
    if (_tag(event, 'op') == 'delete') return true;
    final channels = _filter.tags['#h'];
    if (channels != null && !channels.contains(_tag(event, 'h'))) return true;
    final types = _filter.tags['#type'];
    return types != null && !types.contains(_tag(event, 'type'));
  }

  void _set(ArtifactSnapshot next) {
    _snapshot = next;
    if (!_disposed) onSnapshot(next);
  }
}

String? _tag(NostrEvent event, String name) {
  for (final tag in event.tags) {
    if (tag.length > 1 && tag[0] == name) return tag[1];
  }
  return null;
}
