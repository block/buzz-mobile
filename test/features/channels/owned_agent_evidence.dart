import 'dart:convert';
import 'dart:typed_data';

import 'package:buzz/shared/crypto/event_signing.dart';
import 'package:buzz/shared/crypto/nip_oa.dart';
import 'package:buzz/shared/profile/verified_profile_owner.dart';
import 'package:buzz/shared/relay/nostr_models.dart';
import 'package:hooks_riverpod/misc.dart' show Override;
import 'package:nostr/nostr.dart' as nostr;
import 'package:pointycastle/digests/sha256.dart';

/// [agent]'s signed profile, attesting [owner] as its owner unless [owner]
/// is null.
NostrEvent signedAgentProfile(
  nostr.Keys agent, {
  nostr.Keys? owner,
  int createdAt = 1,
}) => NostrEvent.fromJson(
  signNostrEvent(
    kind: 0,
    content: jsonEncode({'name': 'Scout'}),
    secretKey: agent.secret,
    createdAt: createdAt,
    tags: [if (owner != null) _authTag(owner, agent.public)],
  ).toMap(),
);

List<String> _authTag(nostr.Keys owner, String agentPubkey) {
  final digest = SHA256Digest().process(
    Uint8List.fromList(utf8.encode('nostr:agent-auth:$agentPubkey:')),
  );
  final message = digest
      .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
      .join();
  return [
    'auth',
    owner.public,
    '',
    nostr.Schnorr.sign(secretKey: owner.secret, message: message),
  ];
}

/// Checks owner attestations on the test isolate, which fake async can run,
/// each batch once [gate]'s future completes, when one is given.
Override checkOwnersInTest({Future<void> Function()? gate}) =>
    ownerEvidenceVerifierProvider.overrideWithValue((batch) async {
      await gate?.call();
      return [for (final event in batch) verifiedProfileOaOwnerPubkey(event)];
    });
