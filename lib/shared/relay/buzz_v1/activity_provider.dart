import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../../hosted/hosted_relay_auth.dart'
    show hostedHttpClientFactoryProvider;
import '../../theme/theme_provider.dart' show savedPrefsProvider;
import '../app_lifecycle_provider.dart';
import '../nip11_document.dart';
import '../relay_http_query_client.dart';
import '../relay_provider.dart';
import '../relay_session.dart' show relaySessionProvider;
import '../relay_session_types.dart' show SessionStatus;
import 'activity_api.dart';
import 'activity_client.dart';
import 'activity_store.dart';

/// Relay unreads are built in only with `--dart-define=BUZZ_V1_ACTIVITY=true`.
///
/// Off by default because the relay starts a person's unread tracking at
/// their first list read and counts nothing older as unread: a background
/// read before any screen shows relay unreads would hide what is unread on
/// NIP-RS today when a later build switches over.
class BuzzV1ActivitySwitch {
  static const _built = bool.fromEnvironment('BUZZ_V1_ACTIVITY');

  @visibleForTesting
  static bool? debugEnabledOverride;

  static bool get enabled => debugEnabledOverride ?? _built;
}

/// Whether the relay at [origin] advertises `buzz_v1` version 2 in its
/// NIP-11 document. Throws when the document can't be read.
typedef BuzzV1Discovery = Future<bool> Function(Uri origin);

/// Read as the relay session reads NIP-11 for its snapshot: through the
/// hosted relay client, which adds sign-in headers only for a relay that
/// requires them.
final buzzV1DiscoveryProvider = Provider<BuzzV1Discovery>(
  (ref) => (origin) async {
    final client = ref.read(hostedHttpClientFactoryProvider)();
    try {
      return buzzV1Advertised(
        await fetchNip11Document(
          client,
          origin.replace(path: '/'),
          followRedirects: false,
        ),
      );
    } finally {
      client.close();
    }
  },
);

/// Jitter for reconnect waits and read backoff.
final buzzV1RandomProvider = Provider<math.Random>((ref) => math.Random());

/// The list's relay unreads for the active community, or null while they
/// are off: not built in, no signing key, the relay doesn't advertise them,
/// or discovery hasn't answered yet. Nothing reads this yet; it keeps the
/// list current on start, resume, reconnect and join.
final buzzV1ActivityProvider =
    NotifierProvider<BuzzV1ActivityNotifier, ActivityState?>(
      BuzzV1ActivityNotifier.new,
    );

class BuzzV1ActivityNotifier extends Notifier<ActivityState?> {
  _ActivityBinding? _binding;

  @override
  ActivityState? build() {
    _binding = null;
    if (!BuzzV1ActivitySwitch.enabled) return null;
    final config = ref.watch(relayConfigProvider);
    final nsec = config.nsec;
    final pubkey = pubkeyFromNsec(nsec);
    if (nsec == null || nsec.isEmpty || pubkey == null) return null;
    final base = Uri.tryParse(config.baseUrl);
    final web =
        base != null && (base.isScheme('https') || base.isScheme('http'));
    if (!web || base.host.isEmpty) return null;
    final origin = Uri.parse(base.origin);

    final random = ref.read(buzzV1RandomProvider);
    late final _ActivityBinding binding;
    binding = _ActivityBinding(
      random: random,
      discover: () => ref.read(buzzV1DiscoveryProvider)(origin),
      connect: () {
        final client = BuzzV1Client(
          relayOrigin: origin,
          nsec: nsec,
          pubkey: pubkey,
          http: RelayHttpQueryClient(
            client: ref.read(hostedHttpClientFactoryProvider)(),
          ),
        );
        final store = ActivityStore(
          read: client.activity,
          storage: PrefsActivityStorage(
            ref.read(savedPrefsProvider),
            activityStorageKey(pubkey, config.baseUrl),
          ),
          random: random,
        );
        return (store: store, close: client.close);
      },
      onState: (next) {
        if (_binding == binding) state = next;
      },
    );
    _binding = binding;
    ref.onDispose(binding.dispose);

    // Foreground, not every `resumed`: Control Center, a system alert or the
    // app switcher pass through `inactive` without leaving the app.
    ref.listen(appForegroundProvider, (was, foreground) {
      if (foreground && was == false) unawaited(binding.sync());
    });
    var hadConnected =
        ref.read(relaySessionProvider).status == SessionStatus.connected;
    ref.listen(
      relaySessionProvider.select(
        (session) => session.status == SessionStatus.connected,
      ),
      (was, connected) {
        if (!connected || was == true) return;
        hadConnected ? binding.reconnected() : binding.connected();
        hadConnected = true;
      },
    );
    Future.microtask(binding.sync);
    return null;
  }

  /// Brings the list up to date now: a `since` read, or page one. Shares a
  /// read already running. Does nothing while relay unreads are off.
  Future<void> syncActivity() => _binding?.sync() ?? Future.value();
}

/// Discovery, the store and the triggers for one person on one relay.
class _ActivityBinding {
  _ActivityBinding({
    required this.random,
    required this.discover,
    required this.connect,
    required this.onState,
  });

  final Future<bool> Function() discover;
  final ({ActivityStore store, void Function() close}) Function() connect;
  final void Function(ActivityState) onState;
  final math.Random random;

  ActivityStore? _store;
  void Function()? _close;
  Future<ActivityStore?>? _opening;

  /// The relay doesn't advertise `buzz_v1` version 2: nothing to read until
  /// it reconnects or the provider rebuilds.
  bool _absent = false;
  bool _closed = false;
  Timer? _jitter;
  Timer? _rediscover;
  int _discoveryFailures = 0;

  /// Discovers once. A failed discovery runs again after about 5 s,
  /// doubling to about 5 min, or sooner on the next trigger.
  Future<ActivityStore?> _open() => _opening ??= () async {
    final bool advertised;
    try {
      advertised = await discover();
    } on Object catch (error) {
      debugPrint('buzz_v1 discovery failed: $error');
      _opening = null;
      _retryDiscovery();
      return null;
    }
    _rediscover?.cancel();
    _discoveryFailures = 0;
    if (_closed) return null;
    if (!advertised) {
      _absent = true;
      return null;
    }
    final ({ActivityStore store, void Function() close}) opened;
    try {
      opened = connect();
    } on Object catch (error) {
      // Discovery answered; the next trigger builds the store again.
      debugPrint('buzz_v1 activity store failed to open: $error');
      _opening = null;
      return null;
    }
    final (:store, :close) = opened;
    _store = store;
    _close = close;
    store.addListener(() => onState(store.state));
    onState(store.state);
    return store;
  }();

  Future<void> sync() async {
    if (_closed || _absent) return;
    final store = _store ?? await _open();
    if (_closed) return;
    await store?.sync();
  }

  void _retryDiscovery() {
    if (_closed) return;
    final seconds = math.min(300, 5 << math.min(_discoveryFailures, 6));
    _discoveryFailures++;
    _rediscover?.cancel();
    // Up to a quarter longer, so clients that failed together spread out.
    final wait = seconds * 1000 * (1 + random.nextDouble() / 4);
    _rediscover = Timer(
      Duration(milliseconds: wait.round()),
      () => unawaited(sync()),
    );
  }

  /// The first connection: discovery that failed offline runs now. Once the
  /// store exists, it retries its own failed reads.
  void connected() {
    if (_store == null && _opening == null) unawaited(sync());
  }

  /// Back after a drop. Every client reconnects at once after a relay
  /// restart, so each waits a random 0-10 s first. A restart may also have
  /// turned `buzz_v1` on, so a relay that lacked it is asked again.
  void reconnected() {
    if (_absent) {
      _absent = false;
      _opening = null;
    }
    _jitter?.cancel();
    _jitter = Timer(
      Duration(milliseconds: random.nextInt(10001)),
      () => unawaited(sync()),
    );
  }

  void dispose() {
    _closed = true;
    _jitter?.cancel();
    _rediscover?.cancel();
    _store?.dispose();
    _close?.call();
  }
}
