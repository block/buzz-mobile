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

/// What the relay's effective-edit lookup established for one message: the
/// signed `original`, and the latest live `edit` of it, or no edit.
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
/// Returns null when the answer establishes nothing:
/// - the request fails, or the device is offline;
/// - the relay answers an error. A 404 means the message is gone or this
///   reader may not see it, and the relay does not say which;
/// - the relay does not support the lookup. An older relay ignores the
///   extension and answers with an ordinary event array, which says nothing
///   about edits;
/// - the answer does not verify.
///
/// Verified here: the envelope and its version, the id and signature of
/// each event, that the original is [eventId] in [channelId] and of a kind
/// the lookup covers, and that the edit is a kind:40003 event in
/// [channelId] that targets [eventId].
///
/// Not verified here: whether the edit's signer may edit the message. The
/// relay picks the latest live edit by time and does not check that, so the
/// caller judges the edit with [winningEdits].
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
