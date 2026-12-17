import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:buzz/shared/auth/auth_provider.dart';
import 'package:buzz/shared/channels/effective_edit_lookup.dart';
import 'package:buzz/shared/crypto/event_signing.dart';
import 'package:buzz/shared/relay/relay.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart' as http_testing;
import 'package:nostr/nostr.dart' as nostr;

const _channel = '8f3b6c1e-2d4a-4b7c-9e1f-0a2b3c4d5e6f';
const _otherChannel = '11111111-2222-4333-8444-555555555555';

final _author = nostr.Keys.generate();

Map<String, dynamic> _signed(
  int kind,
  String content, {
  String channel = _channel,
  String? names,
}) => signNostrEvent(
  secretKey: _author.secret,
  kind: kind,
  content: content,
  createdAt: 1700000000,
  tags: [
    ['h', channel],
    if (names != null) ['e', names],
  ],
).toMap();

final _original = _signed(EventKind.streamMessage, 'Original text');
final _originalId = _original['id'] as String;
final _edit = _signed(
  EventKind.streamMessageEdit,
  'Earlier edit',
  names: _originalId,
);

Map<String, dynamic> _envelope({
  Object? original,
  Object? edit,
  Object version = 1,
}) => {
  'effective_edit': version,
  'original': original ?? _original,
  'edit': edit,
};

class _PendingAuth extends AuthNotifier {
  @override
  Future<AuthState> build() => Completer<AuthState>().future;
}

class _Config extends RelayConfigNotifier {
  @override
  RelayConfig build() => RelayConfig(
    baseUrl: 'https://relay.example.org',
    nsec: nostr.Keys.generate().nsec,
  );
}

/// Looks up [_original] on a session whose HTTP transport is [answer].
Future<EffectiveEdit?> _lookUp(
  FutureOr<http.Response> Function(http.Request request) answer, {
  String? eventId,
}) {
  final session = RelaySessionNotifier(
    httpClient: http_testing.MockClient((request) async => answer(request)),
  );
  final container = ProviderContainer(
    overrides: [
      authProvider.overrideWith(_PendingAuth.new),
      relaySessionProvider.overrideWith(() => session),
      relayConfigProvider.overrideWith(_Config.new),
    ],
  );
  addTearDown(container.dispose);
  container.read(relaySessionProvider);
  return lookUpEffectiveEdit(
    session,
    channelId: _channel,
    eventId: eventId ?? _originalId,
  );
}

http.Response _json(Object? body, {int status = 200}) => http.Response.bytes(
  utf8.encode(jsonEncode(body)),
  status,
  headers: {'content-type': 'application/json'},
);

void main() {
  test('sends one authenticated POST /query with the exact version-1 '
      'filter, and the id in lowercase', () async {
    final requests = <http.Request>[];
    final answer = await _lookUp((request) {
      requests.add(request);
      return _json(_envelope(edit: _edit));
    }, eventId: _originalId.toUpperCase());

    final request = requests.single;
    expect(request.method, 'POST');
    expect(request.url.toString(), 'https://relay.example.org/query');
    expect(request.headers['Authorization'], startsWith('Nostr '));
    expect(jsonDecode(request.body), [
      {
        'kinds': [9, 40002, 40008, 45001, 45003],
        'ids': [_originalId],
        '#h': [_channel],
        'effective_edit': 1,
        'consistency': 'strong',
      },
    ]);
    expect(answer?.original.id, _originalId);
    expect(answer?.edit?.content, 'Earlier edit');
  });

  test('a version-1 answer with no edit says no edit applies', () async {
    final answer = await _lookUp((_) => _json(_envelope()));
    expect(answer?.original.content, 'Original text');
    expect(answer, isNotNull);
    expect(answer?.edit, isNull);
  });

  group('establishes nothing when', () {
    final tampered = {..._edit, 'content': 'Forged edit'};
    final cases = <String, FutureOr<http.Response> Function(http.Request)>{
      'an older relay answers with an event array': (_) => _json([_original]),
      'an older relay answers with an empty array': (_) => _json(const []),
      'the relay answers 404': (_) =>
          _json({'error': 'message not found'}, status: 404),
      'the relay answers 400': (_) =>
          _json({'error': 'invalid channel'}, status: 400),
      'the relay answers 500': (_) => _json({'error': 'down'}, status: 500),
      'the network fails': (_) => throw const SocketException('offline'),
      'the answer is not JSON': (_) => http.Response('<html>', 200),
      'the answer is larger than the lookup reads': (_) =>
          http.Response('[${' ' * (512 * 1024)}]', 200),
      'the envelope is another version': (_) =>
          _json(_envelope(edit: _edit, version: 2)),
      'the envelope has no edit field': (_) =>
          _json({'effective_edit': 1, 'original': _original}),
      'the original is not signed': (_) =>
          _json(_envelope(original: {..._original, 'content': 'Forged'})),
      'the original is another message': (_) => _json(
        _envelope(original: _signed(EventKind.streamMessage, 'Another')),
      ),
      'the original is in another channel': (_) => _json(
        _envelope(
          original: _signed(
            EventKind.streamMessage,
            'Original text',
            channel: _otherChannel,
          ),
        ),
      ),
      'the edit is not signed': (_) => _json(_envelope(edit: tampered)),
      'the edit is not an event': (_) => _json(_envelope(edit: 'none')),
      'the edit targets another message': (_) => _json(
        _envelope(
          edit: _signed(
            EventKind.streamMessageEdit,
            'Stray edit',
            names: 'b' * 64,
          ),
        ),
      ),
      'the edit is in another channel': (_) => _json(
        _envelope(
          edit: _signed(
            EventKind.streamMessageEdit,
            'Stray edit',
            channel: _otherChannel,
            names: _originalId,
          ),
        ),
      ),
      'the edit is not an edit event': (_) => _json(
        _envelope(
          edit: _signed(EventKind.streamMessage, 'A reply', names: _originalId),
        ),
      ),
    };
    for (final MapEntry(key: name, value: answer) in cases.entries) {
      test(name, () async => expect(await _lookUp(answer), isNull));
    }
  });
}
