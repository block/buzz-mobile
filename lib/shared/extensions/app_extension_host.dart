import 'dart:async';

import 'package:buzz_extension_api/buzz_extension_api.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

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
  final host = AppExtensionHost._(
    ref,
    widgets: AppExtensionWidgets(markdown: ref.read(extensionMarkdownProvider)),
  );
  ref.listen(
    extensionIdentityProvider,
    (_, next) => host._identityChanged(next),
  );
  // A session rebuilt for the same identity (for example once sign-in
  // settles) drops its live subscriptions; reopen them on the new one.
  ref.listen(relaySessionProvider, (_, _) => host._sessionChanged());
  ref.onDispose(host._dispose);
  return host;
});

/// [ExtensionHost] over the app's relay session and signing key.
///
/// Extensions get events and identities, never the key, the session or app
/// state. Subscriptions belong to the identity they started under and end
/// when it changes, so an extension never mixes two identities' events. They
/// survive reconnects and session rebuilds for the same identity.
class AppExtensionHost implements ExtensionHost {
  AppExtensionHost._(this._ref, {required this.widgets});

  final Ref _ref;

  @override
  final ExtensionWidgets widgets;

  final _identityChanges = StreamController<ExtensionIdentity?>.broadcast();
  final _subscriptions = <_ExtensionSubscription>{};

  @override
  ExtensionIdentity? get identity => _ref.read(extensionIdentityProvider);

  @override
  Stream<ExtensionIdentity?> get identityChanges => _identityChanges.stream;

  @override
  Stream<ExtensionEvent> subscribe(
    List<ExtensionFilter> filters, {
    void Function()? onStoredEventsDelivered,
  }) {
    final subscription = _ExtensionSubscription(
      filters,
      onStoredEventsDelivered: onStoredEventsDelivered,
      session: () => _ref.read(relaySessionProvider.notifier),
      hasIdentity: () => identity != null,
      onDone: _subscriptions.remove,
    );
    _subscriptions.add(subscription);
    return subscription.stream;
  }

  @override
  Future<ExtensionEvent> publish(ExtensionUnsignedEvent event) async {
    final config = _ref.read(relayConfigProvider);
    if (pubkeyFromNsec(config.nsec) == null) {
      throw StateError('No active identity to publish as');
    }
    final relay = SignedEventRelay(
      session: _ref.read(relaySessionProvider.notifier),
      nsec: config.nsec,
    );
    NostrEvent? signed;
    // The relay's OK carries only the event id, so keep the signed event.
    try {
      await relay.submit(
        kind: event.kind,
        content: event.content,
        tags: event.tags,
        createdAt: event.createdAt,
        onSigned: (value) => signed = value,
      );
    } on RelayEventRejectedException catch (error, stackTrace) {
      Error.throwWithStackTrace(
        ExtensionPublishRejected(error.message),
        stackTrace,
      );
    }
    return extensionEventFrom(signed!);
  }

  void _identityChanged(ExtensionIdentity? next) {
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
    for (final subscription in _subscriptions.toList()) {
      subscription.close();
    }
    unawaited(_identityChanges.close());
  }
}

/// One [ExtensionHost.subscribe] stream: a live relay subscription per
/// filter, merged and deduplicated by event id.
class _ExtensionSubscription {
  _ExtensionSubscription(
    this._filters, {
    required void Function()? onStoredEventsDelivered,
    required RelaySessionNotifier Function() session,
    required bool Function() hasIdentity,
    required void Function(_ExtensionSubscription) onDone,
  }) : _session = session,
       _hasIdentity = hasIdentity,
       _onDone = onDone {
    _controller = StreamController<Object>(onListen: _open, onCancel: close);
    // The end-of-stored-events marker travels in the stream, so the callback
    // runs only after the listener has every stored event, and never after
    // the listener has gone.
    stream = _controller.stream.transform(
      StreamTransformer.fromHandlers(
        handleData: (item, sink) {
          if (item is ExtensionEvent) {
            sink.add(item);
          } else {
            onStoredEventsDelivered?.call();
          }
        },
      ),
    );
  }

  final List<ExtensionFilter> _filters;
  final RelaySessionNotifier Function() _session;
  final bool Function() _hasIdentity;
  final void Function(_ExtensionSubscription) _onDone;
  late final StreamController<Object> _controller;
  late final Stream<ExtensionEvent> stream;
  final _cleanups = <void Function()>[];
  final _seen = <String>{};
  var _closed = false;

  /// Whether the stream has had its end-of-stored-events marker or an
  /// error, after either of which the marker never goes out.
  var _storedSettled = false;

  /// The session context the open REQs belong to; null before [_open].
  int? _generation;

  Future<void> _open() async {
    if (!_hasIdentity()) {
      _fail(StateError('No active identity to subscribe as'));
      close();
      return;
    }
    final session = _session();
    final generation = _generation = session.contextGeneration;
    bool current() => !_closed && _generation == generation;
    // Filters whose REQ reached EOSE on this session context.
    final stored = <int>{};
    void storedFor(int index) {
      if (!current() || !stored.add(index)) return;
      if (stored.length == _filters.length) _settleStored();
    }

    if (_filters.isEmpty) _settleStored();
    for (final (index, filter) in _filters.indexed) {
      if (!current()) return;
      try {
        final cleanup = await session.subscribeWithStatus(
          relayFilterFrom(filter),
          _deliver,
          onClosed: (message) {
            if (current()) _fail(ExtensionSubscriptionClosed(message));
          },
          // Each EOSE reports ready after its stored events are delivered.
          onStatusChanged: (status) {
            if (status == RelaySubscriptionStatus.ready) storedFor(index);
          },
        );
        // Cancelled or reopened while the REQ was opening.
        if (current()) {
          _cleanups.add(cleanup);
        } else {
          cleanup();
        }
      } catch (error, stackTrace) {
        if (current()) _fail(error, stackTrace);
      }
    }
  }

  void _settleStored() {
    if (_closed || _storedSettled) return;
    _storedSettled = true;
    _controller.add(const _StoredEventsDelivered());
  }

  void _fail(Object error, [StackTrace? stackTrace]) {
    _storedSettled = true;
    _controller.addError(error, stackTrace);
  }

  /// Reopens the REQs when the session was rebuilt under them. Events seen
  /// before are not delivered again.
  void reopenIfDropped() {
    final generation = _generation;
    if (_closed || generation == null) return;
    if (_session().contextGeneration == generation) return;
    // The rebuild already forgot the old REQs.
    _cleanups.clear();
    unawaited(_open());
  }

  void _deliver(NostrEvent event) {
    if (_closed || !_seen.add(event.id)) return;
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

ExtensionEvent extensionEventFrom(NostrEvent event) => ExtensionEvent(
  id: event.id,
  pubkey: event.pubkey,
  kind: event.kind,
  createdAt: event.createdAt,
  tags: event.tags,
  content: event.content,
  sig: event.sig,
);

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
  NostrFilter copyWithSince(int since) => _ExtensionRelayFilter(
    kinds: _anyKind ? null : kinds,
    authors: authors,
    ids: ids,
    limit: _defaultLimit ? null : limit,
    since: since,
    until: until,
    tags: tags,
  );

  @override
  Map<String, dynamic> toJson() {
    final json = super.toJson();
    if (_anyKind) json.remove('kinds');
    if (_defaultLimit) json.remove('limit');
    return json;
  }
}
