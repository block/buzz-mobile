import 'dart:convert';
import 'dart:typed_data';

import 'package:buzz/shared/crypto/event_signing.dart';
import 'package:buzz/shared/relay/nostr_models.dart';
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
