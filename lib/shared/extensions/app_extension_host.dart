import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:math';

import 'package:buzz_extension_api/buzz_extension_api.dart';
import 'package:flutter/foundation.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:nostr/nostr.dart' as nostr;

import '../crypto/event_signing.dart';
import '../relay/relay.dart';
import 'app_extension_widgets.dart';

/// The identity extensions act as: the active community's key and relay.
final extensionIdentityProvider = Provider<ExtensionIdentity?>((ref) {
  final config = ref.watch(relayConfigProvider);
  final pubkey = pubkeyFromNsec(config.nsec);
  if (pubkey == null) return null;
  return ExtensionIdentity(pubkey: pubkey, relayUrl: config.wsUrl);
});

/// The facade every compiled-in extension receives.
final extensionHostProvider = Provider<ExtensionHost>((ref) {
  final host = AppExtensionHost._(ref, widgets: const AppExtensionWidgets());
  // Listened to through the container, which never pauses them. A page
  // covering the extension's pauses the host, and its own listeners with it,
  // but its subscriptions must still end when the identity changes.
  final identity = ref.container.listen(
    extensionIdentityProvider,
    (_, next) => host._identityChanged(next),
  );
  // A session rebuilt for the same identity (for example once sign-in
  // settles) drops its live subscriptions; reopen them on the new one.
  final session = ref.container.listen(
    relaySessionProvider,
    (_, _) => host._sessionChanged(),
  );
  ref.onDispose(() {
    identity.close();
    session.close();
    host._dispose();
  });
  return host;
});

/// [ExtensionHost] over the app's relay session and signing key.
///
/// It hands extensions events and identities, never the key, the session or
/// app state. Subscriptions belong to the identity they started under and end
/// when it changes, so an extension never mixes two identities' events. They
/// survive reconnects and session rebuilds for the same identity.
final class AppExtensionHost extends ExtensionHost {
  AppExtensionHost._(this._ref, {required this.widgets});

  final Ref _ref;

  @override
  final ExtensionWidgets widgets;

  final _identityChanges = StreamController<ExtensionIdentity?>.broadcast();
  final _subscriptions = <_ExtensionSubscription>{};

  /// Publishes still on their way, by the session they went to and event id.
  final _publishing = <(Object, String), Future<ExtensionEvent>>{};

  /// Increases when the identity changes, so streams drop what is still
  /// buffered for the previous one, including streams that already ended.
  var _identityEpoch = 0;

  @override
  ExtensionIdentity? get identity => _ref.read(extensionIdentityProvider);

  @override
  Stream<ExtensionIdentity?> get identityChanges => _identityChanges.stream;

  @override
  Stream<ExtensionEvent> subscribe(
    List<ExtensionFilter> filters, {
    void Function()? onStoredEventsDelivered,
    bool verified = false,
  }) {
    if (filters.length > maxExtensionFilters) {
      throw ArgumentError.value(
        filters.length,
        'filters',
        'At most $maxExtensionFilters filters per subscription',
      );
    }
    ExtensionIdentity? current() => _ref.mounted ? identity : null;
    // Reading the identity first delivers a change the host hasn't heard of
    // yet, so the stream belongs to the new identity rather than being ended
    // with the old one's.
    final startedUnder = current();
    return _ExtensionSubscription(
      filters,
      onStoredEventsDelivered: onStoredEventsDelivered,
      verified: verified,
      session: () => _ref.read(relaySessionProvider.notifier),
      startedUnder: startedUnder,
      epoch: _identityEpoch,
      identity: current,
      identityEpoch: () => _identityEpoch,
      // Held only once listened to, so a stream never listened to isn't kept.
      onListen: _subscriptions.add,
      onDone: _subscriptions.remove,
    ).stream;
  }

  @override
  Future<ExtensionEvent> publish(ExtensionUnsignedEvent event) async {
    final config = _ref.read(relayConfigProvider);
    final pubkey = pubkeyFromNsec(config.nsec);
    if (pubkey == null) {
      throw StateError('No active identity to publish as');
    }
    // Two identical events in the same second share an id, and the session
    // tracks one acknowledgement per id, so join the one already on its way
    // to the same session. Another relay never saw that one.
    final createdAt =
        event.createdAt ?? DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final id = nostr.Event.unsigned(
      pubkey: pubkey,
      kind: event.kind,
      content: event.content,
      createdAt: createdAt,
      tags: event.tags,
    ).id;
    final session = _ref.read(relaySessionProvider.notifier);
    final key = (session.liveSubscriptionOwner, id);
    final pending = _publishing[key];
    if (pending != null) return pending;
    final published = _submit(session, config.nsec, event, createdAt);
    _publishing[key] = published;
    try {
      return await published;
    } finally {
      _publishing.remove(key);
    }
  }

  Future<ExtensionEvent> _submit(
    RelaySessionNotifier session,
    String? nsec,
    ExtensionUnsignedEvent event,
    int createdAt,
  ) async {
    final relay = SignedEventRelay(session: session, nsec: nsec);
    NostrEvent? signed;
    // The relay's OK carries only the event id, so keep the signed event.
    try {
      await relay.submit(
        kind: event.kind,
        content: event.content,
        tags: event.tags,
        createdAt: createdAt,
        onSigned: (value) => signed = value,
      );
    } on RelayEventRejectedException catch (error, stackTrace) {
      Error.throwWithStackTrace(
        ExtensionPublishRejected(error.message),
        stackTrace,
      );
    } on RelayNotConnectedError catch (error, stackTrace) {
      // A StateError inside the app, but the API keeps StateError for "no
      // identity": this one is worth retrying.
      Error.throwWithStackTrace(
        ExtensionRelayUnavailable(error.message),
        stackTrace,
      );
    }
    return extensionEventFrom(signed!);
  }

  void _identityChanged(ExtensionIdentity? next) {
    _identityEpoch++;
    for (final subscription in _subscriptions.toList()) {
      subscription.close();
    }
    _identityChanges.add(next);
  }

  void _sessionChanged() {
    for (final subscription in _subscriptions.toList()) {
      subscription.reopenIfDropped();
    }
  }

  void _dispose() {
    _identityEpoch++;
    for (final subscription in _subscriptions.toList()) {
      subscription.close();
    }
    unawaited(_identityChanges.close());
  }
}

/// One [ExtensionHost.subscribe] stream: one relay subscription carrying
/// every filter, deduplicated by event id across reconnects and reopens.
class _ExtensionSubscription {
  _ExtensionSubscription(
    this._filters, {
    required void Function()? onStoredEventsDelivered,
    required bool verified,
    required RelaySessionNotifier Function() session,
    required ExtensionIdentity? startedUnder,
    required int epoch,
    required ExtensionIdentity? Function() identity,
    required int Function() identityEpoch,
    required void Function(_ExtensionSubscription) onListen,
    required void Function(_ExtensionSubscription) onDone,
  }) : _verified = verified,
       _session = session,
       _identity = startedUnder,
       _epoch = epoch,
       _currentIdentity = identity,
       _identityEpoch = identityEpoch,
       _onDone = onDone {
    _controller = StreamController<Object>(
      onListen: () {
        onListen(this);
        unawaited(_open());
      },
      onCancel: close,
    );
    // The end-of-stored-events marker travels in the stream, so the callback
    // runs only after the listener has every stored event, and never after
    // the listener has gone.
    stream = _controller.stream.transform(
      StreamTransformer.fromHandlers(
        handleData: (item, sink) {
          // A paused listener may still hold what arrived for an identity
          // that has since gone, before the host has heard it went.
          if (!_identityCurrent()) return;
          if (item is ExtensionEvent) {
            sink.add(item);
          } else {
            onStoredEventsDelivered?.call();
          }
        },
        handleError: (error, stackTrace, sink) {
          if (_identityCurrent()) sink.addError(error, stackTrace);
        },
      ),
    );
  }

  /// How many recent event ids the stream remembers to drop repeats: twice
  /// the largest replay the relay sends (every filter at the relay's
  /// 1,000-event cap), so a replay asked for again is still deduplicated
  /// after as many live events arrived in between.
  static const seenCapacity = 2 * maxExtensionFilters * 1000;

  final List<ExtensionFilter> _filters;

  /// Whether only events with a valid id and signature are delivered.
  final bool _verified;
  final RelaySessionNotifier Function() _session;
  final ExtensionIdentity? Function() _currentIdentity;
  final int Function() _identityEpoch;
  final void Function(_ExtensionSubscription) _onDone;
  late final StreamController<Object> _controller;
  late final Stream<ExtensionEvent> stream;
  final _cleanups = <void Function()>[];

  /// Recently delivered ids, and the same ids oldest first for eviction.
  final _seen = HashSet<String>();
  final _seenOrder = Queue<String>();
  var _closed = false;

  /// The host's identity epoch when the stream was made.
  final int _epoch;

  /// The identity the stream was made under.
  final ExtensionIdentity? _identity;

  /// Whether the identity is still the one the stream opened under. The
  /// epoch moves when the host hears of a change; the identity itself is
  /// read too, for a change the host hasn't heard of yet.
  bool _identityCurrent() =>
      _identityEpoch() == _epoch && _currentIdentity() == _identity;

  /// Whether every stored match has been delivered. Until then a reconnect
  /// or reopen asks for the full history again.
  var _storedDelivered = false;

  /// The newest `created_at` delivered, but never later than when it
  /// arrived, which a reopen resumes from, and a reconnect of a verified
  /// stream too. A fast clock can date an event ahead of now; resuming from
  /// it would skip other filters' on-time events.
  int? _newest;

  /// The session's live-subscription owner the open REQ belongs to; null
  /// before [_open].
  Object? _owner;

  Future<void> _open() async {
    if (_identity == null) {
      _fail(StateError('No active identity to subscribe as'));
      return;
    }
    if (!_identityCurrent()) {
      // Listened to or reopened after the identity changed.
      close();
      return;
    }
    if (_closed) return;
    if (_filters.isEmpty) {
      _settleStored();
      return;
    }
    final session = _session();
    final owner = _owner = session.liveSubscriptionOwner;
    bool current() => !_closed && identical(_owner, owner);
    var refused = false;
    try {
      final cleanup = await session.subscribeWithStatus(
        // The session resumes from every event the relay sent, so a verified
        // stream resumes from what it delivered instead, read again for each
        // REQ: a forged event must not move the resume point past real ones.
        _verified
            ? _ExtensionReqFilter(_reopenFilters)
            : _ExtensionReqFilter.fixed(
                _reopenFilters(),
                resumable: () => _storedDelivered,
              ),
        _deliver,
        onClosed: (message) {
          refused = true;
          if (current()) _fail(ExtensionSubscriptionClosed(message));
        },
        // EOSE reports ready after its stored events are delivered.
        onStatusChanged: (status) {
          if (current() && status == RelaySubscriptionStatus.ready) {
            _settleStored();
          }
        },
      );
      // Cancelled or reopened while the REQ was opening.
      if (current()) {
        _cleanups.add(cleanup);
      } else {
        cleanup();
      }
    } on RelayClosedException catch (error, stackTrace) {
      // [onClosed] has already reported a refusal.
      if (!refused && current()) {
        _fail(ExtensionSubscriptionClosed(error.message), stackTrace);
      }
    } catch (error, stackTrace) {
      if (current()) _fail(error, stackTrace);
    }
  }

  /// The filters for a new REQ: as given until stored events are delivered,
  /// then resumed from shortly before the newest event seen, as the session
  /// resumes its own subscriptions.
  List<ExtensionFilter> _reopenFilters() {
    final newest = _newest;
    if (!_storedDelivered || newest == null) return _filters;
    return [
      for (final filter in _filters)
        _resumed(filter, newest - relayReplaySkewSeconds),
    ];
  }

  void _settleStored() {
    if (_closed || _storedDelivered) return;
    _storedDelivered = true;
    _controller.add(const _StoredEventsDelivered());
  }

  void _fail(Object error, [StackTrace? stackTrace]) {
    if (_closed) return;
    _controller.addError(error, stackTrace);
    close();
  }

  /// Reopens the REQ when the session was rebuilt under it. Events seen
  /// before are not delivered again.
  void reopenIfDropped() {
    final owner = _owner;
    if (_closed || owner == null) return;
    if (identical(_session().liveSubscriptionOwner, owner)) return;
    // The rebuild already forgot the old REQ.
    _cleanups.clear();
    unawaited(_open());
  }

  void _deliver(NostrEvent event) {
    if (_closed) return;
    // A failed event counts toward neither dedupe nor the resume point.
    if (_verified && !_authentic(event)) {
      debugPrint('[Extensions] Dropped an event that failed verification');
      return;
    }
    if (!_seen.add(event.id)) return;
    _seenOrder.addLast(event.id);
    if (_seenOrder.length > seenCapacity) {
      _seen.remove(_seenOrder.removeFirst());
    }
    final arrived = min(
      event.createdAt,
      DateTime.now().millisecondsSinceEpoch ~/ 1000,
    );
    final newest = _newest;
    if (newest == null || arrived > newest) _newest = arrived;
    _controller.add(extensionEventFrom(event));
  }

  void close() {
    if (_closed) return;
    _closed = true;
    for (final cleanup in _cleanups) {
      cleanup();
    }
    _cleanups.clear();
    _onDone(this);
    unawaited(_controller.close());
  }
}

/// Whether [event]'s id matches its content and its signature matches its id
/// and pubkey (NIP-01), checked natively.
bool _authentic(NostrEvent event) {
  try {
    verifiedNostrEventFromJson(jsonEncode(event.toJson()));
    return true;
  } on Exception {
    return false;
  }
}

/// Marks the end of stored events in a subscription's internal stream.
class _StoredEventsDelivered {
  const _StoredEventsDelivered();
}

/// The relay filter for [filter]. Omitted fields stay omitted on the wire,
/// so a filter without kinds or a limit means what NIP-01 says it means.
NostrFilter relayFilterFrom(ExtensionFilter filter) => _ExtensionRelayFilter(
  kinds: filter.kinds,
  authors: filter.authors,
  ids: filter.ids,
  limit: filter.limit,
  since: filter.since,
  until: filter.until,
  tags: {
    for (final MapEntry(:key, :value) in (filter.tags ?? const {}).entries)
      '#$key': value,
  },
);

/// [filter] narrowed to events from [since] on. A live-only filter
/// (`limit: 0`) stays as it is: its events can carry older timestamps, and
/// the relay would match them against the narrowed `since`.
ExtensionFilter _resumed(ExtensionFilter filter, int since) {
  if (filter.limit == 0) return filter;
  final until = filter.until;
  var resumed = max(filter.since ?? 0, since);
  if (until != null) resumed = min(resumed, until);
  return ExtensionFilter(
    ids: filter.ids,
    authors: filter.authors,
    kinds: filter.kinds,
    tags: filter.tags,
    since: max(0, resumed),
    until: until,
    limit: filter.limit,
  );
}

ExtensionEvent extensionEventFrom(NostrEvent event) => ExtensionEvent(
  id: event.id,
  pubkey: event.pubkey,
  kind: event.kind,
  createdAt: event.createdAt,
  tags: event.tags,
  content: event.content,
  sig: event.sig,
);

/// Every filter of one [ExtensionHost.subscribe] call, sent in one REQ. The
/// relay matches each event once, against all of them, and applies each
/// filter's own limit.
class _ExtensionReqFilter extends NostrFilter {
  /// Filters read again for every REQ, for a subscription that resumes from
  /// its own record rather than the session's: [copyWithSince] keeps them.
  const _ExtensionReqFilter(this._filters)
    : resumable = _never,
      super(kinds: const [], limit: 0);

  /// [filters] as given, narrowed by the session once [resumable].
  _ExtensionReqFilter.fixed(
    List<ExtensionFilter> filters, {
    required this.resumable,
  }) : _filters = (() => filters),
       super(kinds: const [], limit: 0);

  final List<ExtensionFilter> Function() _filters;

  List<ExtensionFilter> get filters => _filters();

  /// Whether a reconnect may narrow the REQ. Until the first EOSE it must
  /// ask for everything again, or it would skip older stored events.
  final bool Function() resumable;

  static bool _never() => false;

  /// After the first EOSE every filter takes the session's resume point,
  /// which already weighs the newest event against how long the stream was
  /// live, except live-only filters (see [_resumed]).
  @override
  NostrFilter copyWithSince(int since) => resumable()
      ? _ExtensionReqFilter.fixed([
          for (final filter in filters) _resumed(filter, since),
        ], resumable: resumable)
      : this;

  @override
  List<Map<String, dynamic>> toReqFilters() => [
    for (final filter in filters) relayFilterFrom(filter).toJson(),
  ];

  @override
  Map<String, dynamic> toJson() => toReqFilters().first;
}

class _ExtensionRelayFilter extends NostrFilter {
  const _ExtensionRelayFilter({
    required List<int>? kinds,
    super.authors,
    super.ids,
    int? limit,
    super.since,
    super.until,
    super.tags,
  }) : _anyKind = kinds == null,
       _defaultLimit = limit == null,
       super(kinds: kinds ?? const [], limit: limit ?? 0);

  final bool _anyKind;
  final bool _defaultLimit;

  @override
  Map<String, dynamic> toJson() {
    final json = super.toJson();
    if (_anyKind) json.remove('kinds');
    if (_defaultLimit) json.remove('limit');
    return json;
  }
}
