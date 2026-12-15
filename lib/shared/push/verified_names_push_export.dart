import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../community/community.dart';
import '../community/community_provider.dart';
import '../relay/relay_provider.dart';
import '../verified_profiles/verified_profile_directory.dart';
import 'push_bridge.dart';

/// How long the exporter waits for related confirmations to settle before it
/// shares them. Confirmations arrive in bursts, one batch after another.
const verifiedNamesPushExportDebounce = Duration(seconds: 1);

/// The `syncPushSnapshot` arguments for [export], confirmed for [community]
/// signed in as [account] under the extension's [notificationSessionId].
///
/// Times are Unix milliseconds. Each entry carries the time the relay
/// confirmed it; a subject left out means no new information. A disabled
/// export carries no authority and no entries.
Map<String, Object?> verifiedNamesPushPayload({
  required Community community,
  required String account,
  required String notificationSessionId,
  required VerifiedProfileExport export,
}) => {
  'section': 'verifiedNames',
  'communityId': community.id,
  'notificationSessionId': notificationSessionId,
  'relayUrl': community.relayUrl,
  'account': account,
  'discoveryOrigin': export.discoveryOrigin,
  'authority': export.authority,
  'authorityConfirmedAt': export.authorityConfirmedAt,
  'disabled': export.disabled,
  'heads': [
    for (final confirmation in export.confirmations)
      if (confirmation.head case final head?)
        {'event': head.toJson(), 'confirmedAt': confirmation.confirmedAt},
  ],
  'absent': [
    for (final confirmation in export.confirmations)
      if (confirmation.head == null)
        {
          'pubkey': confirmation.pubkey,
          'confirmedAt': confirmation.confirmedAt,
        },
  ],
};

/// Sends one [verifiedNamesPushPayload] to the notification extension.
typedef VerifiedNamesPushWriter =
    Future<void> Function(Map<String, Object?> payload);

final verifiedNamesPushWriterProvider = Provider<VerifiedNamesPushWriter>(
  (ref) => shareVerifiedNamesWithNotifications,
);

typedef _Target = ({
  Community community,
  RelayConfig config,
  String account,
  String session,
});

/// One write: its payload, the signer it tells the extension about, the
/// last observation it accounts for, and its fingerprint when it carries the
/// current names.
typedef _Plan = ({
  Map<String, Object?> payload,
  String? authority,
  int through,
  String? fingerprint,
});

/// The notification sign-in a target's facts belong to.
String _binding(Community community, String session) =>
    '${community.id}\n$session';

/// Shares the active community's relay-confirmed verified names with the iOS
/// notification extension, so a push can name its sender without a request
/// of its own. Held while the user is signed in.
///
/// Only a push-enabled community whose relay session the notifier follows,
/// and whose sign-in the extension has confirmed with a notification
/// session, is shared, and only what the relay confirmed on that session.
/// Facts and the discovery observation are bound to that sign-in: when the
/// session or the active community changes, including the first session
/// after startup, they are forgotten and new confirmations supply them,
/// without a request of their own.
///
/// Sends run one at a time, and each write is worked out afresh from the
/// current state, so names queued behind a slow write never follow a newer
/// disable. An unchanged payload is not sent again; a failed one is sent on
/// the next change. When the signer, or whether the feature is on, changed
/// and changed back while a send waited, the latest observation that differs
/// goes out first, with its own confirmation time, so the extension still
/// drops names confirmed before the change. A confirmed change is delivered
/// even while discovery is unavailable, which adds no fact. A signer change
/// is never sent as a disable.
final verifiedNamesPushExportProvider = Provider<void>((ref) {
  Timer? pending;
  var tail = Future<void>.value();
  final lastSent = <String, String>{};
  // The signer, or null when off, the extension last received per community.
  final sentAuthority = <String, String?>{};
  // Signer observations (a signer, or none when the feature is off) since the
  // last send, oldest first, each with its order of arrival.
  final observations = <String, List<(int, VerifiedProfileExport)>>{};
  var observed = 0;
  String? bound;

  _Target? target() {
    if (defaultTargetPlatform != TargetPlatform.iOS) return null;
    final community = ref.read(activeCommunityProvider).value;
    if (community == null || !community.pushNotificationsEnabled) return null;
    final config = ref.read(relayConfigProvider);
    final communityConfig = RelayConfig(
      baseUrl: community.relayUrl,
      nsec: community.nsec,
    );
    if (!communityConfig.isSameCommunity(config)) return null;
    final account = community.pubkey ?? pubkeyFromNsec(community.nsec);
    final session = buzzPushNotificationSessions.value[community.id];
    if (account == null || session == null) return null;
    return (
      community: community,
      config: config,
      account: account.toLowerCase(),
      session: session,
    );
  }

  /// Binds the notifier to the active community's notification sign-in, or
  /// to none, and forgets signer observations made under any other.
  String? bind() {
    final community = ref.read(activeCommunityProvider).value;
    final session = community == null
        ? null
        : buzzPushNotificationSessions.value[community.id];
    final binding = community == null || session == null
        ? null
        : _binding(community, session);
    ref.read(verifiedProfilesProvider.notifier).bindExportSession(binding);
    if (binding != bound) {
      bound = binding;
      observations.clear();
      sentAuthority.clear();
      lastSent.clear();
    }
    return binding;
  }

  /// The next payload the extension needs, or null when it is up to date.
  /// Worked out afresh before every write, so a payload queued behind a slow
  /// write never goes out after the state it describes has changed.
  _Plan? plan(_Target current) {
    final id = current.community.id;
    final export = ref
        .read(verifiedProfilesProvider.notifier)
        .confirmedExport(current.config);
    final seen = observations[id] ?? const <(int, VerifiedProfileExport)>[];
    final told = sentAuthority.containsKey(id);
    final last = sentAuthority[id];
    Map<String, Object?> payloadFor(VerifiedProfileExport value) =>
        verifiedNamesPushPayload(
          community: current.community,
          account: current.account,
          notificationSessionId: current.session,
          export: value,
        );
    (int, VerifiedProfileExport)? latestDiffering(
      bool Function(String? authority) differs,
    ) {
      for (final entry in seen.reversed) {
        if (differs(entry.$2.authority)) return entry;
      }
      return null;
    }

    if (export == null) {
      // Discovery is unavailable: deliver a signer change or disable already
      // confirmed, but add no fact.
      final pending = latestDiffering((a) => !told || a != last);
      if (pending == null) return null;
      return (
        payload: payloadFor(pending.$2),
        authority: pending.$2.authority,
        through: pending.$1,
        fingerprint: null,
      );
    }
    // The extension drops names only when the signer it last heard of
    // changes, so a change that reverted before this send goes out first.
    if (!told || last == export.authority) {
      final reset = latestDiffering((a) => a != export.authority);
      if (reset != null) {
        return (
          payload: payloadFor(reset.$2),
          authority: reset.$2.authority,
          through: reset.$1,
          fingerprint: null,
        );
      }
    }
    final payload = payloadFor(export);
    final fingerprint = jsonEncode(payload);
    if (fingerprint == lastSent[id]) return null;
    return (
      payload: payload,
      authority: export.authority,
      through: observed,
      fingerprint: fingerprint,
    );
  }

  Future<void> share() async {
    final writer = ref.read(verifiedNamesPushWriterProvider);
    while (true) {
      final current = target();
      if (current == null) return;
      // Already bound by the listeners; this only guards against a change
      // they have not seen yet.
      if (bind() != _binding(current.community, current.session)) return;
      final next = plan(current);
      if (next == null) return;
      final id = current.community.id;
      try {
        await writer(next.payload);
      } catch (error) {
        debugPrint('[VerifiedNamesPushExport] share failed: $error');
        return;
      }
      // A sign-in change during the write has already reset what was sent.
      if (bound != _binding(current.community, current.session)) return;
      sentAuthority[id] = next.authority;
      if (next.fingerprint case final fingerprint?) lastSent[id] = fingerprint;
      observations[id]?.removeWhere((entry) => entry.$1 <= next.through);
    }
  }

  void schedule() {
    pending?.cancel();
    pending = Timer(verifiedNamesPushExportDebounce, () {
      tail = tail.then((_) => share());
    });
  }

  ref.listen(verifiedProfileExportRevisionProvider, (_, _) {
    // A signer can change and change back before the next send, so note each
    // change, with its own time, as it is confirmed.
    final current = target();
    if (current != null &&
        bind() == _binding(current.community, current.session)) {
      final probe = ref
          .read(verifiedProfilesProvider.notifier)
          .confirmedExport(current.config, limit: 0);
      if (probe != null) {
        final seen = observations.putIfAbsent(current.community.id, () => []);
        if (seen.isEmpty || seen.last.$2.authority != probe.authority) {
          seen.add((++observed, probe));
        }
      }
    }
    schedule();
  });
  // A rejoin is a new local community on the same relay and key, and a new
  // session is a new sign-in: both start the facts over.
  ref.listen(activeCommunityProvider.select((value) => value.value?.id), (
    _,
    _,
  ) {
    bind();
    schedule();
  });
  void onSessions() {
    bind();
    schedule();
  }

  bind();

  buzzPushNotificationSessions.addListener(onSessions);
  ref.onDispose(() {
    pending?.cancel();
    buzzPushNotificationSessions.removeListener(onSessions);
  });
});
