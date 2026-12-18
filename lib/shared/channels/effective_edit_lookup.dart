import 'dart:convert';
import 'dart:isolate';

import 'package:flutter/foundation.dart';

import '../crypto/event_signing.dart';
import '../relay/relay.dart';
import '../relay/relay_query_response.dart';
import 'message_edit_rules.dart';

/// The message kinds the relay's effective-edit lookup covers, in the order
/// its one accepted filter lists them (block/buzz
/// `docs/effective-message-edits.md`).
const _lookupKinds = [9, 40002, 40008, 45001, 45003];

/// The version of the lookup this app asks for, and the only one it reads.
const _lookupVersion = 1;

/// The most bytes read of a lookup's answer, as received and once inflated.
/// The answer holds two events.
const _maxAnswerBytes = 512 * 1024;

/// The result of [lookUpEffectiveEdit] for one message.
typedef EffectiveEdit = ({NostrEvent original, NostrEvent? edit});

/// Runs the decode and the signature checks of a lookup's answer off the
/// calling isolate. Tests run them in place, since fake time never delivers
/// another isolate's result.
@visibleForTesting
Future<T> Function<T>(T Function() decode) debugRunEffectiveEditDecode =
    Isolate.run;

/// Asks the relay which edit of message [eventId] in [channelId] is in
/// effect, with one authenticated `POST /query` through [session].
///
/// A non-null result contains the verified original and the relay's
/// reported edit. If that result has `edit: null`, the relay reports that
/// no edit applies. The function itself returns null for failed requests,
/// unsupported responses such as a plain event array, or responses that
/// fail verification. A 404 leaves the cause unknown, so the forum keeps
/// the card and its text unavailable. The lookup verifies the response
/// version, event IDs and signatures, channel, original kind, and the
/// edit's kind and target. Before displaying a returned edit, callers must
/// check the signer's authority with [winningEdits].
Future<EffectiveEdit?> lookUpEffectiveEdit(
  RelaySessionNotifier session, {
  required String channelId,
  required String eventId,
}) async {
  final target = eventId.toLowerCase();
  try {
    final answer = await session.queryRelayBody([
      {
        'kinds': _lookupKinds,
        'ids': [target],
        '#h': [channelId],
        'effective_edit': _lookupVersion,
        'consistency': 'strong',
      },
    ], maxBytes: _maxAnswerBytes);
    return await _decode(answer.bytes, answer.contentType, channelId, target);
  } catch (error) {
    // The error can quote the relay's answer, so only its type is logged.
    debugPrint('[effectiveEdit] no answer: ${error.runtimeType}');
    return null;
  }
}

// Takes only what the decode needs, so the isolate closure cannot capture
// the session.
Future<EffectiveEdit?> _decode(
  Uint8List bytes,
  String? contentType,
  String channelId,
  String eventId,
) => debugRunEffectiveEditDecode(
  () => _parse(bytes, contentType, channelId, eventId),
);

EffectiveEdit? _parse(
  Uint8List bytes,
  String? contentType,
  String channelId,
  String eventId,
) {
  final answer = jsonDecode(
    relayResponseText(bytes, contentType, maxInflatedBytes: _maxAnswerBytes),
  );
  if (answer is! Map<String, dynamic> ||
      answer['effective_edit'] != _lookupVersion ||
      !answer.containsKey('edit')) {
    return null;
  }
  final original = _verifiedEvent(answer['original']);
  if (original == null ||
      original.id != eventId ||
      !_lookupKinds.contains(original.kind) ||
      original.channelId != channelId) {
    return null;
  }
  if (answer['edit'] == null) return (original: original, edit: null);
  final edit = _verifiedEvent(answer['edit']);
  if (edit == null ||
      edit.kind != EventKind.streamMessageEdit ||
      edit.channelId != channelId ||
      editTargetOf(edit) != eventId) {
    return null;
  }
  return (original: original, edit: edit);
}

/// The event [json] holds, when its id and signature are valid.
NostrEvent? _verifiedEvent(Object? json) {
  if (json is! Map<String, dynamic>) return null;
  try {
    verifiedNostrEventFromJson(jsonEncode(json));
    return NostrEvent.fromJson(json);
  } catch (_) {
    return null;
  }
}
