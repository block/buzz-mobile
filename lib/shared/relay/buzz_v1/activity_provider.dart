import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../../../features/age_gate/age_signal_provider.dart';
import '../../../features/channels/channel.dart';
import '../../../features/channels/channel_mutes/channel_mutes_provider.dart';
import '../../../features/channels/channel_unread.dart';
import '../../../features/channels/channels_provider.dart';
import '../../community/community.dart';
import '../../community/community_provider.dart';
import '../../hosted/builderlab_account.dart' show AccountFailure;
import '../../hosted/hosted_relay_auth.dart'
    show hostedHttpClientFactoryProvider;
import '../../read_state/read_state_provider.dart'
    show nipRsSettledProvider, readStateProvider;
import '../app_lifecycle_provider.dart';
import '../media_disk_cache.dart' show mediaCacheRootProvider;
import '../nip11_document.dart';
import '../relay_http_query_client.dart';
import '../relay_provider.dart';
import '../relay_session.dart' show relaySessionProvider;
import '../relay_session_types.dart' show SessionStatus;
import '../../theme/theme_provider.dart' show savedPrefsProvider;
import 'activity_api.dart';
import 'activity_carryover.dart';
import 'activity_client.dart';
import 'activity_flags.dart';
import 'activity_mute_edits.dart';
import 'activity_switch.dart';
import 'activity_store.dart';

export 'activity_switch.dart';

/// Whether the relay at [origin] advertises `buzz_v1` version 2 in its
/// NIP-11 document. Throws when the document can't be read: a
/// [Nip11StatusException] when the relay answered with another status.
/// [canSend], checked as the request goes out, holds back one still waiting
/// for its sign-in headers once it says no.
typedef BuzzV1Discovery =
    Future<bool> Function(Uri origin, {bool Function()? canSend});

/// Read as the relay session reads NIP-11 for its snapshot: through the
/// hosted relay client, which adds sign-in headers only for a relay that
/// requires them.
final buzzV1DiscoveryProvider = Provider<BuzzV1Discovery>(
  (ref) => (origin, {canSend}) async {
    final client = ref.read(hostedHttpClientFactoryProvider)(canSend: canSend);
    try {
      return buzzV1Advertised(
        (await fetchNip11Document(
          client,
          origin.replace(path: '/'),
          followRedirects: false,
        )).document,
      );
    } finally {
      client.close();
    }
  },
);

/// Where the list for a [activityStorageKey] is saved: a file under the
/// caches root, or nowhere when there is none (isolated tests).
final buzzV1ActivityStorageProvider =
    Provider<ActivityStorage Function(String key)>(
      (ref) =>
          (key) => SqliteActivityStorage(
            ref
                .read(mediaCacheRootProvider.future)
                .then(
                  (root) =>
                      root == null ? null : activityStorageFile(root, key),
                ),
          ),
    );

/// Where the one-time flags for a [activityStorageKey] are kept: the app's
/// preferences, beside the NIP-RS journal, not the caches directory.
final buzzV1ActivityFlagsProvider =
    Provider<ActivityFlagStorage Function(String key)>(
      (ref) =>
          (key) => PrefsActivityFlagStorage(ref.read(savedPrefsProvider), key),
    );

/// Jitter for reconnect waits and read backoff.
final buzzV1RandomProvider = Provider<math.Random>((ref) => math.Random());

/// The list's relay unreads for the active community, or null while they
/// are off: not built in, no signing key, the relay doesn't advertise them,
/// or discovery hasn't answered yet. Home starts sync for carryover and
/// direct reads while continuing to display local badges.
final buzzV1ActivityProvider =
    NotifierProvider<BuzzV1ActivityNotifier, ActivityState?>(
      BuzzV1ActivityNotifier.new,
    );

class BuzzV1ActivityNotifier extends Notifier<ActivityState?> {
  _ActivityBinding? _binding;
  ActivityMuteEdits? _edits;

  bool get _accepting =>
      _binding?._absent == false && _binding?._store?.flagsKnown != false;

  void recordMarks(List<ReadIntent> marks) {
    if (_accepting) _edits?.recordMarks(marks);
  }

  void recordAutomaticMarks(List<ReadIntent> marks) {
    if (_accepting) _edits?.recordAutomaticMarks(marks);
  }

  Future<void> flushMarks() async {
    await _edits?.firstSaved();
  }

  @override
  ActivityState? build() {
    _binding = null;
    _edits = null;
    if (!BuzzV1ActivitySwitch.enabled) return null;
    if (ref.watch(ageSignalProvider) == AgeSignalState.restricted) return null;
    final config = ref.watch(relayConfigProvider);
    final nsec = config.nsec;
    final pubkey = pubkeyFromNsec(nsec);
    if (nsec == null || nsec.isEmpty || pubkey == null) return null;
    final base = Uri.tryParse(config.baseUrl);
    final web =
        base != null && (base.isScheme('https') || base.isScheme('http'));
    if (!web || base.host.isEmpty) return null;
    // Active ID resolution can still expose the old config after leave.
    bool member(AsyncValue<List<Community>> list) =>
        list.value?.any(
          (c) =>
              !c.accountSyncRemoved &&
              config.isSameCommunity(
                RelayConfig(baseUrl: c.relayUrl, nsec: c.nsec),
              ),
        ) ==
        true;
    if (!ref.watch(communityListProvider.select(member))) return null;
    bool retained() => ref.mounted && member(ref.read(communityListProvider));
    final origin = Uri.parse(base.origin);

    final key = activityStorageKey(pubkey, config.baseUrl);
    final edits = ref.read(activityMuteEditsProvider(key));
    _edits = edits;
    final random = ref.read(buzzV1RandomProvider);
    final carrySource = ref.read(buzzV1CarrySourceProvider);
    final settled = ValueNotifier(ref.read(nipRsSettledProvider));
    ref.onDispose(settled.dispose);
    late final _ActivityBinding binding;
    binding = _ActivityBinding(
      random: random,
      settled: () =>
          retained() &&
          ref.read(nipRsSettledProvider) &&
          ref.read(appForegroundProvider) &&
          ref.read(relaySessionProvider).status == SessionStatus.connected,
      // A discovery waiting on sign-in when the app leaves isn't sent.
      discover: () => ref.read(buzzV1DiscoveryProvider)(
        origin,
        canSend: () => binding.sending && retained(),
      ),
      connect: () {
        late final ActivityStore store;
        final client = BuzzV1Client(
          relayOrigin: origin,
          nsec: nsec,
          pubkey: pubkey,
          http: RelayHttpQueryClient(
            // A request waiting on sign-in when the app leaves isn't sent.
            client: ref.read(hostedHttpClientFactoryProvider)(
              canSend: () => store.canSend && retained(),
              canPost: () =>
                  identical(binding._store, store) && binding.canTransfer,
            ),
          ),
        );
        store = ActivityStore(
          flags: ref.read(buzzV1ActivityFlagsProvider)(key),
          muteEdits: edits,
          read: client.activity,
          onRead: binding.listRead,
          onRefused: binding.refused,
          storage: ref.read(buzzV1ActivityStorageProvider)(
            activityStorageKey(pubkey, config.baseUrl),
          ),
          random: random,
        );
        final changes = store.carried || !store.flagsKnown
            ? null
            : ref.listen(
                buzzV1CarryChangesProvider,
                (_, _) => binding.carryTrigger(),
              );
        binding._carry = ActivityCarryover(
          store: store,
          source: carrySource,
          send: (batch) => binding.transfer(batch, refresh: false),
          canTransfer: () => binding.canTransfer,
          onCompleted: changes?.close,
          settled: settled,
          random: random,
        );
        binding._closeChanges = changes?.close;
        return (store: store, client: client);
      },
      onState: (next) {
        if (_binding == binding) state = next;
      },
    );
    _binding = binding;
    if (carrySource is _DeviceCarrySource) {
      final history = carrySource._history;
      history.onRecovered = binding.evidenceChanged;
      ref.onDispose(() => history.onRecovered = null);
    }
    ref.onDispose(binding.dispose);
    ref.listen(nipRsSettledProvider, (_, ready) {
      settled.value = ready;
      if (ready) binding.carryTrigger();
    });

    if (!ref.read(appForegroundProvider)) binding.backgrounded();
    bool connectedNow() =>
        ref.read(relaySessionProvider).status == SessionStatus.connected;
    var connections = 0;
    // Foreground, not every `resumed`: Control Center, a system alert or the
    // app switcher pass through `inactive` without leaving the app.
    ref.listen(appForegroundProvider, (was, foreground) {
      if (!foreground) return binding.backgrounded();
      if (was != false) return;
      binding.resuming();
      binding.evidenceChanged();
      // Resume is published before the session hears it, as the channel
      // list finds. Let the session decide first: one that reconnects reads
      // when it connects, so reading here too would read twice.
      final before = connections;
      scheduleMicrotask(() {
        if (ref.mounted && connections == before && connectedNow()) {
          binding.resumedConnected();
        }
      });
    });
    var hadConnected = connectedNow();
    ref.listen(
      relaySessionProvider.select(
        (session) => session.status == SessionStatus.connected,
      ),
      (was, connected) {
        if (!connected || was == true) return;
        connections++;
        binding.carryTrigger();
        hadConnected ? binding.reconnected() : binding.connected();
        hadConnected = true;
      },
    );
    Future.microtask(binding.start);
    return null;
  }

  /// Brings the list up to date now: a `since` read, or page one. Shares a
  /// read already running. Does nothing while relay unreads are off or the
  /// app is in the background.
  Future<void> syncActivity() => _binding?.sync() ?? Future.value();

  /// One migration batch at a time. The caller owns the durable plan.
  Future<List<IntentOutcome>> transferUnreads(List<ReadIntent> batch) {
    if (batch.length > activityMaxIntents ||
        batch.any((intent) => intent.type != ReadIntentType.carryUnread)) {
      throw ArgumentError(
        'Expected at most $activityMaxIntents unread transfers',
      );
    }
    if (batch.isEmpty) return Future.value([]);
    return _binding?.transfer(batch) ??
        Future.value(List.filled(batch.length, IntentOutcome.unknown));
  }
}

/// Discovery, the store and the triggers for one person on one relay.
class _ActivityBinding {
  _ActivityBinding({
    required this.random,
    required this.discover,
    required this.settled,
    required this.connect,
    required this.onState,
  });

  final bool Function() settled;
  final Future<bool> Function() discover;
  final ({ActivityStore store, BuzzV1Client client}) Function() connect;
  final void Function(ActivityState?) onState;
  final math.Random random;

  ActivityStore? _store;
  BuzzV1Client? _client;
  Future<ActivityStore?>? _opening;

  /// The relay doesn't advertise `buzz_v1` version 2, or refused its NIP-11
  /// document for good: nothing to read until it reconnects or the provider
  /// rebuilds.
  bool _absent = false;

  /// The app came back to the foreground and hasn't read since: the next
  /// connection, or the session found still connected, reads once.
  bool _resuming = false;

  /// In the background a connection reads nothing; the next resume does.
  bool _background = false;
  bool _closed = false;

  /// Whether a request may go out now: in the foreground, not closed.
  bool get sending => !_background && !_closed;
  Timer? _jitter;
  Timer? _rediscover;
  int _discoveryFailures = 0;

  /// Discovers once. A discovery that failed in a way that may clear by
  /// itself runs again after about 5 s, doubling to about 5 min, or sooner
  /// on the next trigger. A relay with no NIP-11 document (404, 410) counts
  /// as not offering `buzz_v1`; any other refusal, or an account signed out
  /// or denied, waits for the next trigger.
  Future<ActivityStore?> _open() => _opening ??= () async {
    final bool advertised;
    try {
      advertised = await discover();
    } on Object catch (error) {
      debugPrint('buzz_v1 discovery failed: $error');
      _opening = null;
      switch (error) {
        case Nip11StatusException(statusCode: 404 || 410):
          _waitForTrigger();
          _absent = true;
        case Nip11StatusException(:final statusCode)
            when statusCode != 408 && statusCode != 429 && statusCode < 500:
          _waitForTrigger();
        case AccountFailure() when error != AccountFailure.unavailable:
          _waitForTrigger();
        case FormatException():
          // A document that isn't NIP-11 JSON won't fix itself.
          _waitForTrigger();
        default:
          _retryDiscovery();
      }
      return null;
    }
    _rediscover?.cancel();
    _discoveryFailures = 0;
    if (_closed) return null;
    if (!advertised) {
      _absent = true;
      return null;
    }
    if (_store != null) return _store;
    final ({ActivityStore store, BuzzV1Client client}) opened;
    try {
      opened = connect();
    } on Object catch (error) {
      // Discovery answered; the next trigger builds the store again.
      debugPrint('buzz_v1 activity store failed to open: $error');
      _opening = null;
      return null;
    }
    final (:store, :client) = opened;
    // Opened by a discovery that answered after the app left: it starts no
    // request until the resume, as one opened before would.
    if (_background) store.pause();
    _store = store;
    _client = client;
    store.addListener(() {
      if (!_hidden) onState(store.state);
    });
    onState(store.state);
    return store;
  }();

  ActivityCarryover? _carry;
  VoidCallback? _closeChanges;
  void carryTrigger() {
    if (sending) unawaited(_carry?.run());
  }

  void evidenceChanged() {
    if (sending) _carry?.evidenceChanged();
  }

  void _closePlan() {
    _closeChanges?.call();
    _closeChanges = null;
    _carry?.dispose();
    _carry = null;
  }

  bool _hidden = false;
  bool _fresh = false;
  bool _posting = false;
  bool get canTransfer => sending && _fresh && _store!.canSend && settled();

  void listRead() {
    _fresh = true;
    if (_hidden) onState(_store!.state);
    _hidden = false;
    carryTrigger();
  }

  void refused(int status) {
    _hidden = true;
    _fresh = false;
    onState(null);
    if (status == 404 || status == 410) {
      _opening = null;
      if (sending) unawaited(_open());
    }
  }

  /// The caller persists the plan and decides when to retry unknown outcomes.
  Future<List<IntentOutcome>> transfer(
    List<ReadIntent> intents, {
    bool refresh = true,
  }) async {
    if (!_posting && canTransfer) {
      _posting = true;
      try {
        final result = await _client!.readState(intents);
        if (refresh &&
            !_closed &&
            result.outcomes.contains(IntentOutcome.applied)) {
          unawaited(sync());
        }
        return result.outcomes;
      } on BuzzV1Exception catch (error) {
        if (!_closed) _store!.requestFailed(error);
      } on Object catch (error) {
        debugPrint('Activity transfer failed: ${error.runtimeType}');
      } finally {
        _posting = false;
      }
    }
    return List.filled(intents.length, IntentOutcome.unknown);
  }

  /// The first read, unless the app started in the background: then the
  /// first resume reads.
  void start() {
    if (!_background) unawaited(sync());
  }

  /// One read, unless the app is in the background: checked again once
  /// discovery answers, and the store checks before each request.
  Future<void> sync() async {
    if (_closed || _absent || _background) return;
    final store = await _open();
    if (_closed || _background) return;
    await store?.sync();
  }

  void _waitForTrigger() {
    _rediscover?.cancel();
    _discoveryFailures = 0;
  }

  /// A discovery that failed after the app left waits for the resume.
  void _retryDiscovery() {
    if (_closed || _background) return;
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

  /// The first connection: discovery that failed offline runs now, as does
  /// the read of a resume that waited for it. Once the store exists, it
  /// retries its own failed reads.
  void connected() {
    if (_background) return;
    if (_resuming || (_store == null && _opening == null)) {
      _resuming = false;
      unawaited(sync());
    }
  }

  /// Back after a drop. Every client reconnects at once after a relay
  /// restart, so each waits a random 0-10 s first; a resume reads at once,
  /// since only this app came back. A restart may also have turned
  /// `buzz_v1` on, so a relay that lacked it is asked again.
  void reconnected() {
    if (_absent) {
      _absent = false;
      _opening = null;
    }
    _jitter?.cancel();
    if (_background) return;
    if (_resuming) {
      _resuming = false;
      unawaited(sync());
      return;
    }
    final started = _store?.readsStarted;
    _jitter = Timer(Duration(milliseconds: random.nextInt(10001)), () {
      if (_store?.readsStarted == started) unawaited(sync());
    });
  }

  /// Back in the foreground: one read, by [resumedConnected] or the next
  /// connection, whichever comes first.
  void resuming() {
    _background = false;
    _resuming = true;
    _store?.unpause();
  }

  /// The session was still connected after a resume: read now, unless a
  /// connection already did.
  void resumedConnected() {
    if (!_resuming) return;
    _resuming = false;
    unawaited(sync());
  }

  /// In the background no trigger reads: a reconnect wait, discovery retry
  /// or store retry still running is dropped, a read or discovery in flight
  /// starts no further request, a connection made meanwhile reads nothing,
  /// and the next resume reads instead.
  void backgrounded() {
    _background = true;
    _resuming = false;
    _jitter?.cancel();
    _rediscover?.cancel();
    _store?.pause();
  }

  void dispose() {
    _closed = true;
    _jitter?.cancel();
    _rediscover?.cancel();
    _closePlan();
    _store?.dispose();
    _client?.close();
  }
}

/// What the carryover reads of this device.
final buzzV1CarrySourceProvider = Provider<CarryoverSource>(
  _DeviceCarrySource.new,
);

/// Changes whenever what [buzzV1CarrySourceProvider] shows may have: the
/// mutes or the channel list. The unread history settling notifies
/// nothing; the carryover looks again on its own backoff.
final buzzV1CarryChangesProvider = Provider.autoDispose<Object?>(
  (ref) => (
    ref.watch(channelMutesProvider.select((mutes) => mutes.version)),
    ref.watch(channelsProvider),
  ),
);

/// NIP-RS, the channel list and the mutes, read when the carryover asks.
class _DeviceCarrySource implements CarryoverSource {
  _DeviceCarrySource(this._ref);

  final Ref _ref;

  final _history = CarryHistoryReader();

  ChannelsNotifier get _channels => _ref.read(channelsProvider.notifier);

  @override
  Set<String>? muted() {
    final mutes = _ref.read(channelMutesProvider);
    return mutes.isReady && mutes.relayLoaded ? mutedChannelIdsOf(mutes) : null;
  }

  @override
  bool get confirmed => _channels.carryRosterReady;

  @override
  bool get evidenceReady => _history.ready(_channels);

  /// From NIP-RS alone: no channel list or unread walk.
  @override
  bool get storesNothing =>
      _ref.read(readStateProvider).contexts.isEmpty &&
      _ref.read(readStateProvider.notifier).activeChannelOverrides.isEmpty;

  /// Member channels the list shows, as the channel list highlights them.
  @override
  CarryInputs inputs() {
    final notifier = _channels;
    final readState = _ref.read(readStateProvider);
    final hidden = notifier.hiddenDmIds;
    final channels = [
      for (final channel
          in _ref.read(channelsProvider).value ?? const <Channel>[])
        if (channel.isMember &&
            !channel.isArchived &&
            !hidden.contains(channel.id))
          channel,
    ];
    final highlights = computeChannelListHighlights(
      channels: channels,
      readState: readState,
      channelsNotifier: notifier,
    );
    for (final channel in channels) {
      final extra = recoveredHighlights(
        channel,
        readState,
        _history.events(channel.id),
      );
      if (extra.rowUnread) highlights.rowUnread.add(channel.id);
      if (extra.attention) highlights.attention.add(channel.id);
    }
    final forced = readState.locallyForcedChannelIds;
    return CarryInputs(
      contexts: readState.contexts,
      overridden: _ref.read(readStateProvider.notifier).activeChannelOverrides,
      channels: [
        for (final channel in channels)
          CarryChannel(
            id: channel.id,
            dm: channel.isDm,
            rowUnread: highlights.rowUnread.contains(channel.id),
            attention: highlights.attention.contains(channel.id),
            forced: forced.contains(channel.id),
          ),
      ],
    );
  }
}
