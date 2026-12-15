import 'dart:async';

import 'package:buzz/shared/community/community.dart';
import 'package:buzz/shared/community/community_provider.dart';
import 'package:buzz/shared/push/push_bridge.dart';
import 'package:buzz/shared/push/verified_names_push_export.dart';
import 'package:buzz/shared/relay/nip11_document.dart';
import 'package:buzz/shared/relay/relay_provider.dart';
import 'package:buzz/shared/verified_profiles/verified_profile.dart';
import 'package:buzz/shared/verified_profiles/verified_profile_directory.dart';
import 'package:buzz/shared/verified_profiles/verified_profile_discovery_fetch.dart';
import 'package:buzz/shared/verified_profiles/verified_profile_proof.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../../helpers/fake_relay.dart';
import '../verified_profiles/verified_profile_fixture.dart';

class _Harness {
  _Harness(
    this.async, {
    bool pushNotificationsEnabled = true,
    String relayUrl = 'https://relay.test',
  }) {
    community = Community(
      id: 'community-1',
      name: 'Test',
      relayUrl: relayUrl,
      nsec: relay.keys.nsec,
      pushNotificationsEnabled: pushNotificationsEnabled,
      addedAt: DateTime.utc(2026),
    );
    container = ProviderContainer(
      overrides: [
        ...relay.overrides,
        activeCommunityProvider.overrideWith((ref) async => community),
        verifiedProfileDiscoveryFetchProvider.overrideWith(
          (ref) => () async {
            discoveryReads++;
            if (discoveryUnavailable) throw StateError('discovery unavailable');
            return Nip11Document(
              discovery,
              responseUrl: Uri.parse('https://relay.test/'),
            );
          },
        ),
        verifiedProfileProofCheckerProvider.overrideWithValue((events) async {
          proofAttempts++;
          await proofGate?.future;
          return [for (final e in events) hasVerifiedEventProof(e)];
        }),
        verifiedNamesPushWriterProvider.overrideWithValue((payload) async {
          writeAttempts++;
          await shareGate?.future;
          if (failures > 0) {
            failures--;
            throw StateError('bridge unavailable');
          }
          sent.add(payload);
        }),
      ],
    );
  }

  final FakeAsync async;
  final relay = FakeRelay();
  late final Community community;
  late final ProviderContainer container;
  Object discovery = discoveryDocument(authority);
  bool discoveryUnavailable = false;
  final sent = <Map<String, Object?>>[];
  int failures = 0;
  int proofAttempts = 0;
  int discoveryReads = 0;
  int writeAttempts = 0;
  Completer<void>? proofGate;
  Completer<void>? shareGate;

  void settle([Duration duration = const Duration(milliseconds: 100)]) =>
      async.elapse(duration);

  void start(Iterable<String> subjects, {bool export = true}) {
    container.listen(activeCommunityProvider, (_, _) {});
    container.listen(verifiedProfilesProvider, (_, _) {});
    if (export) container.listen(verifiedNamesPushExportProvider, (_, _) {});
    settle();
    container.read(verifiedProfilesProvider.notifier).track(subjects);
    settle();
  }
}

void _exportTest(
  String name,
  void Function(_Harness h) body, {
  TargetPlatform platform = TargetPlatform.iOS,
  bool pushNotificationsEnabled = true,
  String relayUrl = 'https://relay.test',
  Map<String, String> sessions = const {'community-1': 'session-1'},
}) {
  test(name, () {
    debugDefaultTargetPlatformOverride = platform;
    buzzPushNotificationSessions.value = sessions;
    addTearDown(() {
      debugDefaultTargetPlatformOverride = null;
      buzzPushNotificationSessions.value = const {};
    });
    fakeAsync((async) {
      final h = _Harness(
        async,
        pushNotificationsEnabled: pushNotificationsEnabled,
        relayUrl: relayUrl,
      );
      addTearDown(h.container.dispose);
      body(h);
    });
  });
}

void main() {
  test('a disabled export clears with no authority and no entries', () {
    final payload = verifiedNamesPushPayload(
      community: Community(
        id: 'community-1',
        name: 'Test',
        relayUrl: 'https://relay.test',
        addedAt: DateTime.utc(2026),
      ),
      account: 'f' * 64,
      notificationSessionId: 'session-1',
      export: const VerifiedProfileExport.disabled(
        discoveryOrigin: 'https://relay.test',
        authorityConfirmedAt: 1797300000000,
      ),
    );
    expect(payload, {
      'section': 'verifiedNames',
      'communityId': 'community-1',
      'notificationSessionId': 'session-1',
      'relayUrl': 'https://relay.test',
      'account': 'f' * 64,
      'discoveryOrigin': 'https://relay.test',
      'authority': null,
      'authorityConfirmedAt': 1797300000000,
      'disabled': true,
      'heads': <Object>[],
      'absent': <Object>[],
    });
  });

  _exportTest('shares confirmed names once, after the burst settles', (h) {
    h.relay.seed([signedProjection(profileTags(subjectA))]);
    h.start([subjectA, subjectB]);
    expect(h.sent, isEmpty, reason: 'still within the debounce');

    h.settle(verifiedNamesPushExportDebounce);
    final payload = h.sent.single;
    expect(payload['section'], 'verifiedNames');
    expect(payload['communityId'], 'community-1');
    expect(payload['notificationSessionId'], 'session-1');
    expect(payload['relayUrl'], 'https://relay.test');
    expect(payload['account'], h.relay.keys.public);
    expect(payload['discoveryOrigin'], 'https://relay.test');
    expect(payload['authority'], authority.pubkey);
    expect(payload['authorityConfirmedAt'], isA<int>());
    expect(payload['disabled'], isFalse);
    final head = (payload['heads']! as List).single as Map;
    expect((head['event'] as Map)['tags'], contains(equals(['d', subjectA])));
    expect(head['confirmedAt'], isA<int>());
    final absent = (payload['absent']! as List).single as Map;
    expect(absent['pubkey'], subjectB);
    expect(absent['confirmedAt'], isA<int>());
  });

  _exportTest('a discovery refresh shares the renewed signer, not new names', (
    h,
  ) {
    h.relay.seed([signedProjection(profileTags(subjectA))]);
    h.start([subjectA]);
    h.settle(verifiedNamesPushExportDebounce);
    final first = h.sent.single;

    h.settle(const Duration(minutes: 5));
    h.settle(verifiedNamesPushExportDebounce);
    final refreshed = h.sent.last;
    expect(h.sent, hasLength(2));
    expect(
      refreshed['authorityConfirmedAt']! as int,
      greaterThan(first['authorityConfirmedAt']! as int),
    );
    expect(refreshed['heads'], first['heads']);
  });

  _exportTest('a newer head is shared again', (h) {
    h.relay.seed([signedProjection(profileTags(subjectA), createdAt: 2000)]);
    h.start([subjectA]);
    h.settle(verifiedNamesPushExportDebounce);
    expect(h.sent, hasLength(1));

    h.relay.deliver(
      signedProjection(retractionTags(subjectA), createdAt: 2200),
    );
    h.settle(); // Let the relay event arrive before timing the debounce.
    h.settle(verifiedNamesPushExportDebounce);
    expect(h.sent, hasLength(2));
    final head = (h.sent.last['heads']! as List).single as Map;
    expect((head['event'] as Map)['created_at'], 2200);
  });

  _exportTest('a disable seen before a send goes out ahead of later names', (
    h,
  ) {
    h.relay.seed([signedProjection(profileTags(subjectA))]);
    h.start([subjectA]);
    h.settle(verifiedNamesPushExportDebounce);
    expect(h.sent.single['disabled'], isFalse);

    // The relay turns the feature off, then on again before the next send:
    // the connection drops, so the disabled export is never flushed.
    h.discovery = <String, Object>{};
    h.settle(const Duration(minutes: 5));
    h.discovery = discoveryDocument(authority);
    h.relay.drop();
    h.settle(const Duration(seconds: 10));

    expect([for (final p in h.sent) p['disabled']], [false, true, false]);
    final names = h.sent.last;
    expect(names['heads']! as List, hasLength(1));
  });

  _exportTest('a coalesced signer rotation still reaches the receiver', (h) {
    h.relay.seed([signedProjection(profileTags(subjectA))]);
    h.start([subjectA]);
    h.settle(verifiedNamesPushExportDebounce);
    expect(h.sent.single['authority'], authority.pubkey);

    final heldShare = h.shareGate = Completer<void>();
    h.settle(const Duration(minutes: 5, seconds: 2));
    expect(h.writeAttempts, 2);
    expect(h.sent, hasLength(1), reason: 'an ordinary bridge write is pending');

    final other = VerifiedProfileAuthority(
      pubkey: relayKeysOther().public,
      multipleIssuers: false,
    );
    h.discovery = discoveryDocument(other);
    h.settle(const Duration(minutes: 5));
    final directory = h.container.read(verifiedProfilesProvider.notifier);
    final config = h.container.read(relayConfigProvider);
    expect(directory.confirmedExport(config)?.authority, other.pubkey);

    h.discovery = discoveryDocument(authority);
    h.relay.drop();
    h.settle(const Duration(seconds: 10));
    expect(directory.confirmedExport(config)?.authority, authority.pubkey);
    expect(h.writeAttempts, 2, reason: 'writes are serialized');

    heldShare.complete();
    h.settle(verifiedNamesPushExportDebounce * 2);
    final transitions = <Object?>[];
    for (final sent in h.sent) {
      final signer = sent['authority'];
      if (transitions.isEmpty || transitions.last != signer) {
        transitions.add(signer);
      }
    }
    expect(
      transitions,
      [authority.pubkey, other.pubkey, authority.pubkey],
      reason: 'this wire format needs the intervening authority to reset names',
    );
  });

  _exportTest('unavailable discovery does not cancel a confirmed disable', (h) {
    h.relay.seed([signedProjection(profileTags(subjectA))]);
    h.start([subjectA]);
    h.settle(verifiedNamesPushExportDebounce);
    expect(h.sent.single['disabled'], false);
    expect(h.sent.single['heads'] as List, hasLength(1));

    final heldShare = h.shareGate = Completer<void>();
    h.settle(const Duration(minutes: 5, seconds: 2));
    expect(h.writeAttempts, 2);
    expect(h.sent, hasLength(1));

    h.discovery = <String, Object>{};
    h.settle(const Duration(minutes: 5));
    final directory = h.container.read(verifiedProfilesProvider.notifier);
    final config = h.container.read(relayConfigProvider);
    final disable = directory.confirmedExport(config, limit: 0);
    expect(disable?.disabled, true, reason: 'successful same-origin disable');

    h.discoveryUnavailable = true;
    final readsBeforeDrop = h.discoveryReads;
    h.relay.drop();
    h.settle(const Duration(seconds: 10));
    expect(h.discoveryReads, readsBeforeDrop + 1);
    expect(directory.confirmedExport(config), isNull);
    expect(h.writeAttempts, 2, reason: 'the writer is still busy');
    final requests = (h.discoveryReads, h.relay.reqs.length);

    heldShare.complete();
    h.settle(verifiedNamesPushExportDebounce * 2);
    expect((h.discoveryReads, h.relay.reqs.length), requests);
    final clears = h.sent.where((p) => p['disabled'] == true);
    expect(
      clears.map((p) => p['authorityConfirmedAt']),
      [disable!.authorityConfirmedAt],
      reason:
          'deliver the existing clear without turning a failed read into a fact',
    );
    expect(clears.single['heads'] as List, isEmpty);
    expect(clears.single['absent'] as List, isEmpty);
    expect(clears.single['notificationSessionId'], 'session-1');
  });

  _exportTest('a queued positive does not follow a newer disable', (h) {
    final old = signedProjection(profileTags(subjectA));
    h.relay.seed([old]);
    h.start([subjectA]);
    h.settle(verifiedNamesPushExportDebounce);
    expect(h.sent.single['authority'], authority.pubkey);

    final heldShare = h.shareGate = Completer<void>();
    h.settle(const Duration(minutes: 5, seconds: 2));
    final other = VerifiedProfileAuthority(
      pubkey: relayKeysOther().public,
      multipleIssuers: false,
    );
    h.discovery = discoveryDocument(other);
    h.settle(const Duration(minutes: 5));
    final directory = h.container.read(verifiedProfilesProvider.notifier);
    final config = h.container.read(relayConfigProvider);
    expect(directory.confirmedExport(config)?.authority, other.pubkey);

    h.discovery = discoveryDocument(authority);
    h.relay.drop();
    h.settle(const Duration(seconds: 10));
    expect(
      directory.confirmedExport(config)?.confirmations.single.head?.id,
      old.id,
    );
    final heldReset = h.shareGate = Completer<void>();
    heldShare.complete();
    h.settle(verifiedNamesPushExportDebounce * 2);
    expect(
      h.writeAttempts,
      3,
      reason: 'the intermediate authority write is held',
    );
    expect(h.sent, hasLength(2));

    h.discovery = <String, Object>{};
    h.relay.drop();
    h.settle(const Duration(seconds: 10));
    expect(directory.confirmedExport(config, limit: 0)?.disabled, true);

    heldReset.complete();
    h.settle(verifiedNamesPushExportDebounce * 2);
    expect(h.sent.skip(2).map((p) => p['authority']), [
      other.pubkey,
      null,
    ], reason: 'do not start the stale positive after a known disable');
    expect(h.sent.last['disabled'], true);
  });

  _exportTest('a failed share is sent again on the next change', (h) {
    h.failures = 1;
    h.relay.seed([signedProjection(profileTags(subjectA))]);
    h.start([subjectA]);
    h.settle(verifiedNamesPushExportDebounce);
    expect(h.sent, isEmpty);

    h.settle(const Duration(minutes: 5));
    h.settle(verifiedNamesPushExportDebounce);
    expect(h.sent, hasLength(1));
  });

  _exportTest(
    'a new notification session cannot inherit the prior authority observation',
    (h) {
      h.relay.seed([signedProjection(profileTags(subjectA))]);
      h.start([subjectA]);
      h.settle(verifiedNamesPushExportDebounce);
      expect(h.sent.single['notificationSessionId'], 'session-1');

      buzzPushNotificationSessions.value = const {'community-1': 'session-2'};
      h.settle(verifiedNamesPushExportDebounce);
      expect(h.sent.map((p) => p['notificationSessionId']), [
        'session-1',
      ], reason: 'the old discovery result was not confirmed under session-2');
    },
  );

  _exportTest(
    'a proof started for a previous native session cannot name a sender in the next session',
    (h) {
      final old = signedProjection(profileTags(subjectA));
      h.relay.seed([old]);
      final gate = h.proofGate = Completer<void>();
      h.start([subjectA]);
      expect(h.proofAttempts, 1);
      expect(h.sent, isEmpty);

      buzzPushNotificationSessions.value = const {'community-1': 'session-2'};
      gate.complete();
      h.settle(verifiedNamesPushExportDebounce * 2);
      final newSessionHeads = [
        for (final payload in h.sent)
          if (payload['notificationSessionId'] == 'session-2')
            ...payload['heads']! as List<Object?>,
      ];
      expect(
        newSessionHeads,
        isEmpty,
        reason: 'a new receipt is not a new sender confirmation',
      );
    },
  );

  _exportTest('nothing is shared before the extension confirms a session', (h) {
    h.relay.seed([signedProjection(profileTags(subjectA))]);
    h.start([subjectA]);
    h.settle(verifiedNamesPushExportDebounce);
    expect(h.sent, isEmpty);
    expect(h.proofAttempts, 1);
    final requests = h.relay.reqs.length;

    // No proof work for a label began under this receipt.
    buzzPushNotificationSessions.value = const {'community-1': 'session-1'};
    h.settle(verifiedNamesPushExportDebounce * 2);
    expect(
      h.relay.reqs.length,
      requests,
      reason: 'receipts do not reread names',
    );
    final earlierHeads = [
      for (final p in h.sent) ...p['heads']! as List<Object?>,
    ];
    expect(
      earlierHeads,
      isEmpty,
      reason: 'a first receipt does not authorize relabeling earlier proof',
    );
  }, sessions: const {});

  _exportTest('export reuses foreground discovery, lookups, and proofs', (h) {
    (int, int, int) traffic(_Harness run) =>
        (run.discoveryReads, run.relay.reqs.length, run.proofAttempts);

    (int, int, int) exercise(_Harness run, {required bool export}) {
      buzzPushNotificationSessions.value = const {};
      run.relay.seed([signedProjection(profileTags(subjectA))]);
      run.start(const [], export: export);
      run.settle(verifiedNamesPushExportDebounce);
      expect(traffic(run), (0, 0, 0));
      run.container.read(verifiedProfilesProvider.notifier).track([subjectA]);
      run.settle();
      final beforeReceipt = traffic(run);
      expect(beforeReceipt, (1, 1, 1));

      buzzPushNotificationSessions.value = const {'community-1': 'session-1'};
      run.settle(verifiedNamesPushExportDebounce * 2);
      expect(traffic(run), beforeReceipt);
      buzzPushNotificationSessions.value = const {'community-1': 'session-2'};
      run.settle(verifiedNamesPushExportDebounce * 2);
      expect(traffic(run), beforeReceipt);

      run.settle(const Duration(minutes: 5));
      run.relay.deliver(
        signedProjection(retractionTags(subjectA), createdAt: 2200),
      );
      run.settle();
      run.settle(verifiedNamesPushExportDebounce * 2);
      return traffic(run);
    }

    final control = _Harness(h.async);
    final withoutExport = exercise(control, export: false);
    control.container.dispose();
    final withExport = exercise(h, export: true);
    expect(withExport, withoutExport);
    expect(withExport, (2, 1, 2));
    expect(h.sent.last['notificationSessionId'], 'session-2');
    expect(h.sent.last['heads'] as List, hasLength(1));
  });

  _exportTest('nothing is shared while notifications are off', (h) {
    h.relay.seed([signedProjection(profileTags(subjectA))]);
    h.start([subjectA]);
    h.settle(verifiedNamesPushExportDebounce);
    expect(h.sent, isEmpty);
  }, pushNotificationsEnabled: false);

  _exportTest('nothing is shared for a community the session does not follow', (
    h,
  ) {
    h.relay.seed([signedProjection(profileTags(subjectA))]);
    h.start([subjectA]);
    h.settle(verifiedNamesPushExportDebounce);
    expect(h.sent, isEmpty);
  }, relayUrl: 'https://other.test');

  _exportTest('nothing is shared off iOS', (h) {
    h.relay.seed([signedProjection(profileTags(subjectA))]);
    h.start([subjectA]);
    h.settle(verifiedNamesPushExportDebounce);
    expect(h.sent, isEmpty);
  }, platform: TargetPlatform.android);
}
