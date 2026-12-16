import 'dart:async';
import 'dart:convert';
import 'dart:isolate';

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

/// One write to the notification extension: [export], confirmed for the
/// community [communityId] at [relayUrl], signed in as [account] under the
/// extension's [notificationSessionId]. It carries no key, so it can go to a
/// worker isolate.
typedef VerifiedNamesPushRequest = ({
  String communityId,
  String relayUrl,
  String account,
  String notificationSessionId,
  VerifiedProfileExport export,
});

/// The `verifiedNames` snapshot section for [request].
///
/// Times are Unix milliseconds. Each entry carries the time the relay
/// confirmed it; a subject left out means no new information. A disabled
/// export carries no authority and no entries.
Map<String, Object?> verifiedNamesPushPayload(
  VerifiedNamesPushRequest request,
) => {
  'section': 'verifiedNames',
  'communityId': request.communityId,
  'notificationSessionId': request.notificationSessionId,
  'relayUrl': request.relayUrl,
  'account': request.account,
  'discoveryOrigin': request.export.discoveryOrigin,
  'authority': request.export.authority,
  'authorityConfirmedAt': request.export.authorityConfirmedAt,
  'disabled': request.export.disabled,
  'heads': [
    for (final confirmation in request.export.confirmations)
      if (confirmation.head case final head?)
        {'event': head.toJson(), 'confirmedAt': confirmation.confirmedAt},
  ],
  'absent': [
    for (final confirmation in request.export.confirmations)
      if (confirmation.head == null)
        {
          'pubkey': confirmation.pubkey,
          'confirmedAt': confirmation.confirmedAt,
        },
  ],
};

/// [verifiedNamesPushPayload] as UTF-8 JSON, the frame the extension reads.
///
/// It lists up to [verifiedProfileExportLimit] signed heads of up to 4,096
/// units each, and JSON spends up to six bytes on a unit, so a frame can reach
/// about 6.5 MB: production builds it on a worker isolate.
Uint8List verifiedNamesPushFrame(VerifiedNamesPushRequest request) =>
    utf8.encode(jsonEncode(verifiedNamesPushPayload(request)));

/// Identifies [request]'s [verifiedNamesPushPayload] without building or
/// encoding it, so checking an unchanged export encodes no head.
///
/// Every head an export lists is proven, so its id commits to everything in it
/// but its signature, which is included too: equal fingerprints mean equal
/// payloads. Heads and absences are listed in the payload's order. At most
/// [verifiedProfileExportLimit] fixed-size entries after the scalars.
String verifiedNamesPushFingerprint(VerifiedNamesPushRequest request) {
  final export = request.export;
  final fingerprint = StringBuffer(
    jsonEncode([
      request.communityId,
      request.notificationSessionId,
      request.relayUrl,
      request.account,
      export.discoveryOrigin,
      export.authority,
      export.authorityConfirmedAt,
    ]),
  );
  for (final confirmation in export.confirmations) {
    if (confirmation.head case final head?) {
      fingerprint.write(
        '\n+${head.id} ${head.sig} ${confirmation.confirmedAt}',
      );
    }
  }
  for (final confirmation in export.confirmations) {
    if (confirmation.head == null) {
      fingerprint.write(
        '\n-${confirmation.pubkey} ${confirmation.confirmedAt}',
      );
    }
  }
  return fingerprint.toString();
}

/// Builds one [verifiedNamesPushFrame].
typedef VerifiedNamesPushEncoder =
    Future<Uint8List> Function(VerifiedNamesPushRequest request);

/// Production builds each frame on a worker isolate, so a large export never
/// stalls the UI isolate. Tests build it in place, under fake time.
final verifiedNamesPushEncoderProvider = Provider<VerifiedNamesPushEncoder>(
  (ref) => _encodeOnWorker,
);

Future<Uint8List> _encodeOnWorker(VerifiedNamesPushRequest request) =>
    Isolate.run(() => verifiedNamesPushFrame(request));

/// Sends one [verifiedNamesPushFrame] to the notification extension.
typedef VerifiedNamesPushWriter = Future<void> Function(Uint8List frame);

final verifiedNamesPushWriterProvider = Provider<VerifiedNamesPushWriter>(
  (ref) => shareVerifiedNamesWithNotifications,
);

typedef _Target = ({
  Community community,
  RelayConfig config,
  String account,
  String session,
});

/// One write: what it carries, the signer it tells the extension about, the
/// last observation it accounts for, and its fingerprint when it carries the
/// current names.
typedef _Plan = ({
  VerifiedNamesPushRequest request,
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
/// disable. Each frame is built off the UI isolate: one whose signer changed
/// meanwhile is worked out again, and names that changed meanwhile follow in
/// the next write. An unchanged export is not sent again, and noticing that
/// encodes nothing; a failed one is sent on the next change. When the signer, or whether the feature is on, changed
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
  // Counts changes of the bound sign-in, so a frame built under an earlier
  // one is recognized even after that sign-in comes back.
  var bindings = 0;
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
      bindings++;
      observations.clear();
      sentAuthority.clear();
      lastSent.clear();
    }
    return binding;
  }

  /// The next write the extension needs, or null when it is up to date.
  /// Worked out afresh before every write, so a write queued behind a slow
  /// one never goes out after the signer it describes has changed.
  _Plan? plan(_Target current) {
    final id = current.community.id;
    final export = ref
        .read(verifiedProfilesProvider.notifier)
        .confirmedExport(current.config);
    final seen = observations[id] ?? const <(int, VerifiedProfileExport)>[];
    final told = sentAuthority.containsKey(id);
    final last = sentAuthority[id];
    VerifiedNamesPushRequest requestFor(VerifiedProfileExport value) => (
      communityId: current.community.id,
      relayUrl: current.community.relayUrl,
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
        request: requestFor(pending.$2),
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
          request: requestFor(reset.$2),
          authority: reset.$2.authority,
          through: reset.$1,
          fingerprint: null,
        );
      }
    }
    // Compared before anything is built, so an unchanged export encodes no
    // head.
    final request = requestFor(export);
    final fingerprint = verifiedNamesPushFingerprint(request);
    if (fingerprint == lastSent[id]) return null;
    return (
      request: request,
      authority: export.authority,
      through: observed,
      fingerprint: fingerprint,
    );
  }

  Future<void> share() async {
    final encode = ref.read(verifiedNamesPushEncoderProvider);
    final writer = ref.read(verifiedNamesPushWriterProvider);
    while (true) {
      final current = target();
      if (current == null) return;
      final binding = _binding(current.community, current.session);
      // Already bound by the listeners; this only guards against a change
      // they have not seen yet.
      if (bind() != binding) return;
      final next = plan(current);
      if (next == null) return;
      final planned = (bindings: bindings, observed: observed);
      final Uint8List frame;
      try {
        frame = await encode(next.request);
      } catch (error) {
        debugPrint('[VerifiedNamesPushExport] encode failed: $error');
        return;
      }
      if (!ref.mounted) return;
      // The frame was built off the UI isolate, so the state may have moved
      // on meanwhile: check the target again, as each pass does. A sign-in
      // change has already reset what was sent and forgotten the facts, so
      // the frame is dropped, even if that sign-in has since come back. A
      // signer change must go out first, so plan again. Newer names alone go
      // out with the next write.
      if (target() == null ||
          bind() != binding ||
          bindings != planned.bindings) {
        return;
      }
      if (observed != planned.observed) continue;
      final id = current.community.id;
      try {
        await writer(frame);
      } catch (error) {
        debugPrint('[VerifiedNamesPushExport] share failed: $error');
        return;
      }
      // A sign-in change during the write has already reset what was sent.
      if (bindings != planned.bindings) return;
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
