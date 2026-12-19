import 'dart:async';
import 'dart:convert';

import 'package:buzz/shared/activity/feed_item.dart';
import 'package:buzz/features/activity/inbox_item.dart';
import 'package:buzz/features/activity/inbox_read_state.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nostr/nostr.dart' as nostr;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
import 'package:buzz/shared/read_state/read_state_format.dart';
import 'package:buzz/shared/read_state/read_state_manager.dart';
import 'package:buzz/shared/read_state/read_state_provider.dart';
import 'package:buzz/shared/read_state/read_state_storage.dart';
import 'package:buzz/shared/theme/community_theme_preference.dart';
import 'package:buzz/shared/read_state/thread_follows_format.dart';
import 'package:buzz/shared/relay/relay.dart';
import 'package:buzz/shared/relay/read_state_snapshot.dart';

import '../../../helpers/signed_event.dart';

part 'read_state_sync_devices.dart';
part 'read_state_sync_live.dart';
part 'read_state_sync_expiry.dart';

/// Two installations of one identity against one in-memory relay: the NIP-RS
/// Buzz profile's synced mark read, whole-channel mark unread and thread
/// follows. Each device gets its own storage scope through its own relay URL.
void main() {
  final fixture = _SyncFixture();
  setUp(fixture.reset);
  fixture.devicesTests();
  fixture.liveTests();
  fixture.expiryTests();
}

class _SyncFixture {
  final channel = 'chan-1';
  final root = 'a' * 64;
  late nostr.Keys keys;
  late ReadStateCrypto crypto;
  late _MemoryRelay relay;
  late SharedPreferences prefs;
  var clock = 1800000000;

  Future<void> reset() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    keys = nostr.Keys.generate();
    crypto = ReadStateCrypto.tryCreate(nsec: keys.nsec, pubkey: keys.public)!;
    relay = _MemoryRelay();
    clock = 1800000000;
  }

  Future<ReadStateManager> device(String name) async {
    final manager = ReadStateManager(
      pubkey: keys.public,
      relayUrl: 'https://$name.example',
      prefs: prefs,
      crypto: crypto,
      relaySession: relay,
      signedEventRelay: SignedEventRelay(session: relay, nsec: keys.nsec),
      remoteEnabled: true,
      onChanged: () {},
      now: () => clock,
    );
    addTearDown(() => manager.dispose(flushPending: false));
    await manager.initialize();
    return manager;
  }

  /// A reconnect: [device] reopens a lost subscription, and the replay's
  /// ready reads the snapshot.
  Future<void> reconnect(ReadStateManager device) async {
    await device.reinitializeRemote();
    relay.ready();
    await pumpEventQueue();
  }

  /// Publishes [from] and lets [to] read the relay, as a reconnect would.
  Future<void> sync(ReadStateManager from, ReadStateManager to) async {
    await from.flush();
    relay.ready();
    await pumpEventQueue();
  }

  Iterable<Map<String, int>> readStateBlobs() => [
    for (final event in relay.retained.values)
      if (hasValidReadStateTags(event))
        decodeReadStateBlob(crypto.decrypt(event.content))!.contexts
      else if (hasValidUnreadStateTags(event))
        decodeReadStateBlob(
          crypto.decrypt(event.content),
          version: 2,
        )!.contexts,
  ];

  ReadStateManager localDevice(
    SharedPreferences prefs, {
    String relayUrl = 'https://phone.example',
    nostr.Keys? identity,
  }) {
    final manager = ReadStateManager(
      pubkey: (identity ?? keys).public,
      relayUrl: relayUrl,
      prefs: prefs,
      crypto: crypto,
      relaySession: null,
      signedEventRelay: null,
      remoteEnabled: false,
      onChanged: () {},
      now: () => clock,
    );
    addTearDown(() => manager.dispose(flushPending: false));
    return manager;
  }

  Future<_FailingStore> recordJournalWrites() async {
    final store = _FailingStore();
    SharedPreferencesStorePlatform.instance = store;
    SharedPreferences.resetStatic();
    prefs = await SharedPreferences.getInstance();
    return store;
  }

  Future<void> reopenPrefs() async {
    SharedPreferences.resetStatic();
    prefs = await SharedPreferences.getInstance();
  }

  String journalKeyOf(SharedPreferences prefs) => prefs.getKeys().singleWhere(
    (key) => key.startsWith('buzz.nip-rs.journal.v1:'),
  );

  /// [from]'s own unread record, as it last published it.
  Map<String, int> ownUnread(ReadStateManager from) {
    final journal = ReadStateStorage(prefs).readJournal(
      '${keys.public}:${Uri.encodeComponent(normalizeCommunityRelayUrl(from.relayUrl))}',
    )!;
    final record =
        relay.retained['$readStateUnreadDTagPrefix${journal['unreadSlot']}']!;
    return decodeReadStateBlob(
      crypto.decrypt(record.content),
      version: 2,
    )!.contexts;
  }

  /// The channel group in [from]'s own unread record.
  Map<String, int> ownGroup(ReadStateManager from) {
    final blob = ownUnread(from);
    return {
      for (final key in [
        channel,
        'ov_s:$channel',
        'ov_c:$channel',
        'ov_b:$channel',
      ])
        key: ?blob[key],
    };
  }

  /// Peers' groups that overfill the unread record once merged.
  Future<void> overfill() async {
    for (var peer = 0; peer < 3; peer++) {
      relay.retained['read-state-unread-v2:peer$peer'] = _readStateEvent(
        unread: true,
        keys: keys,
        crypto: crypto,
        clientId: 'peer$peer',
        slot: 'peer$peer',
        contexts: {
          for (var index = 0; index < 160; index++)
            for (final id in ['$peer-$index'.padLeft(36, '0')]) ...{
              id: clock - 100,
              'ov_s:$id': clock - 90,
              'ov_c:$id': 0,
              'ov_b:$id': clock - 100,
            },
        },
        createdAt: clock - 50,
      );
    }
  }
}

NostrEvent _readStateEvent({
  required nostr.Keys keys,
  required ReadStateCrypto crypto,
  required String clientId,
  required String slot,
  required Map<String, int> contexts,
  required int createdAt,
  // The version-2 unread record instead of read positions.
  bool unread = false,
}) => signedBy(
  keys,
  NostrEvent(
    id: 'event-$clientId-$createdAt',
    pubkey: keys.public,
    createdAt: createdAt,
    kind: EventKind.readState,
    tags: [
      [
        'd',
        unread
            ? '$readStateUnreadDTagPrefix${_unreadSlot(slot)}'
            : '$readStateDTagPrefix$slot',
      ],
      ['t', unread ? readStateUnreadTag : 'read-state'],
    ],
    content: crypto.encrypt(
      jsonEncode(
        ReadStateBlob(
          clientId: clientId,
          contexts: contexts,
          version: unread ? 2 : 1,
        ).toJson(),
      ),
    ),
    sig: 'sig',
  ),
);

NostrEvent _followEvent({
  required ReadStateCrypto crypto,
  required nostr.Keys keys,
  required String slot,
  required Map<String, ThreadFollowChoice> choices,
  required int createdAt,
  String clientId = 'peer',
  String? content,
}) => signedBy(
  keys,
  NostrEvent(
    id: 'follow-$slot-$createdAt',
    pubkey: keys.public,
    createdAt: createdAt,
    kind: EventKind.readState,
    tags: [
      ['d', '$threadFollowsDTagPrefix$slot'],
      ['t', threadFollowsTag],
    ],
    content: crypto.encrypt(
      content ??
          ThreadFollowsBlob(
            clientId: clientId,
            entries: {
              for (final MapEntry(:key, :value) in choices.entries)
                key: {'follow': value.follow, 'at': value.at},
            },
          ).encode(),
    ),
    sig: 'sig',
  ),
);

/// A relay that keeps the newest event per coordinate and serves them all as
/// the read-state snapshot.
class _MemoryRelay extends RelaySessionNotifier {
  final retained = <String, NostrEvent>{};
  final _live = <void Function(NostrEvent)>[];
  bool failNext = false;
  int fetches = 0;

  /// Runs as each event reaches the relay, before it is stored.
  void Function(NostrEvent event)? beforePublish;
  bool offline = false;

  /// Holds each snapshot read started while set, until it completes.
  Future<void>? hold;

  /// Fails each snapshot read started while set, after any [hold].
  Object? fetchError;

  /// Delivers [event] to live subscribers without retaining it.
  void deliver(NostrEvent event) {
    for (final onEvent in List.of(_live)) {
      onEvent(event);
    }
  }

  List<NostrEvent> followEvents() => [
    for (final event in retained.values)
      if (threadFollowsSlotOf(event) != null) event,
  ];

  @override
  Future<List<NostrEvent>> fetchReadStateSnapshot({
    Duration timeout = const Duration(seconds: 8),
  }) async {
    if (offline) throw TimeoutException('offline');
    fetches++;
    final held = hold;
    final error = fetchError;
    if (held != null) await held;
    if (error != null) throw error;
    return retained.values.toList();
  }

  final List<void Function(RelaySubscriptionStatus)> _statusListeners = [];

  /// Reports every live subscription ready again, as a reconnect's replay
  /// does.
  void ready() {
    for (final listener in List.of(_statusListeners)) {
      listener(RelaySubscriptionStatus.ready);
    }
  }

  @override
  Future<void Function()> subscribeWithStatus(
    NostrFilter filter,
    void Function(NostrEvent) onEvent, {
    void Function(String message)? onClosed,
    required void Function(RelaySubscriptionStatus status) onStatusChanged,
    bool resumeSince = true,
  }) async {
    final unsubscribe = await subscribe(filter, onEvent, onClosed: onClosed);
    _statusListeners.add(onStatusChanged);
    onStatusChanged(RelaySubscriptionStatus.ready);
    return () {
      _statusListeners.remove(onStatusChanged);
      unsubscribe();
    };
  }

  @override
  Future<void Function()> subscribe(
    NostrFilter filter,
    void Function(NostrEvent) onEvent, {
    void Function(String message)? onClosed,
  }) async {
    if (offline) throw TimeoutException('offline');
    _live.add(onEvent);
    return () => _live.remove(onEvent);
  }

  @override
  Future<NostrEvent> publish(
    NostrEvent event, {
    Duration timeout = const Duration(seconds: 8),
    Future<bool> Function()? mayPublish,
  }) async {
    if (failNext) {
      failNext = false;
      throw TimeoutException('relay timeout');
    }
    beforePublish?.call(event);
    final d = event.tags.firstWhere((tag) => tag.first == 'd')[1];
    final head = retained[d];
    // NIP-01 replaceable: a newer created_at wins, then the lower id.
    if (head == null ||
        event.createdAt > head.createdAt ||
        event.createdAt == head.createdAt && event.id.compareTo(head.id) < 0) {
      retained[d] = event;
    }
    deliver(event);
    // What `RelaySessionNotifier._handleOk` returns: the ID only.
    return NostrEvent(
      id: event.id,
      pubkey: '',
      createdAt: 0,
      kind: 0,
      tags: [],
      content: '',
      sig: '',
    );
  }
}

/// A conforming 32-lowercase-hex unread slot named after [name].
String _unreadSlot(String name) => name.codeUnits
    .map((c) => c.toRadixString(16))
    .join()
    .padRight(32, '0')
    .substring(0, 32);

/// Shared preferences whose journal writes fail while [fail] is set.
class _FailingStore extends InMemorySharedPreferencesStore {
  _FailingStore() : super.empty();
  bool fail = false;

  /// Runs on each journal write after its JSON was encoded.
  Future<void> Function(String encoded)? onJournal;

  @override
  Future<bool> setValue(String valueType, String key, Object value) async {
    final journal = key.contains('buzz.nip-rs.journal');
    final failing = fail;
    if (journal) await onJournal?.call(value as String);
    if (failing && journal) return false;
    return super.setValue(valueType, key, value);
  }

  /// Fails removing a side record, leaving it stored, while set.
  bool failRemove = false;

  @override
  Future<bool> remove(String key) async {
    if (failRemove && key.contains('buzz.nip-rs.journal.v1.reads:')) {
      return false;
    }
    return super.remove(key);
  }
}
