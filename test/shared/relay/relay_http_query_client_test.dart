import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:buzz/shared/relay/relay_http_query_client.dart';
import 'package:buzz/shared/relay/relay_query_response.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  test('the default transport honors http.runWithClient', () async {
    final requests = <http.Request>[];
    final response = await http.runWithClient(
      () => RelayHttpQueryClient().post(
        Uri.parse('https://relay.example/query'),
        headers: const {'Content-Type': 'application/json'},
        body: const [],
        timeout: const Duration(seconds: 5),
      ),
      () => MockClient((request) async {
        requests.add(request);
        return http.Response('[]', 200);
      }),
    );

    expect(response.body, '[]');
    expect(requests.single.headers['Accept-Encoding'], 'gzip');
  });

  test('the default transport leaves a gzip body for the decoder', () async {
    final compressed = gzip.encode(utf8.encode('[]'));
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((request) async {
      request.response
        ..headers.set(HttpHeaders.contentEncodingHeader, 'gzip')
        ..headers.contentType = ContentType.json
        ..add(compressed);
      await request.response.close();
    });

    final client = RelayHttpQueryClient();
    addTearDown(client.close);
    final response = await client.post(
      Uri.parse('http://127.0.0.1:${server.port}/query'),
      headers: const {'Content-Type': 'application/json'},
      body: const [],
      timeout: const Duration(seconds: 5),
    );

    expect(response.bodyBytes, compressed);
    expect(
      relayResponseText(response.bodyBytes, response.headers['content-type']),
      '[]',
    );
  });

  test('a timed-out request is aborted, not left running', () async {
    final aborted = Completer<void>();
    final client = RelayHttpQueryClient(
      client: _HangingClient(onAbort: aborted.complete),
    );

    await expectLater(
      client.post(
        Uri.parse('https://relay.example/query'),
        headers: const {},
        body: const [],
        timeout: const Duration(milliseconds: 10),
      ),
      throwsA(isA<TimeoutException>()),
    );
    await aborted.future.timeout(const Duration(seconds: 5));
  });

  test('a timed-out bounded request is aborted, not left running', () async {
    final aborted = Completer<void>();
    final client = RelayHttpQueryClient(
      client: _HangingClient(onAbort: aborted.complete),
    );

    await expectLater(
      client.sendBounded(
        http.Request('GET', Uri.parse('https://relay.example/')),
        maxBytes: 1024,
        timeout: const Duration(milliseconds: 10),
        call: null,
      ),
      throwsA(isA<TimeoutException>()),
    );
    await aborted.future.timeout(const Duration(seconds: 5));
  });

  test('an oversized bounded response is aborted before it is read', () async {
    Future<void>? aborted;
    final client = RelayHttpQueryClient(
      client: MockClient.streaming((request, _) async {
        aborted = (request as http.Abortable).abortTrigger;
        return http.StreamedResponse(
          StreamController<List<int>>().stream,
          200,
          contentLength: 4096,
        );
      }),
    );

    await expectLater(
      client.sendBounded(
        http.Request('GET', Uri.parse('https://relay.example/')),
        maxBytes: 1024,
        timeout: const Duration(seconds: 5),
        call: null,
      ),
      throwsA(isA<FormatException>()),
    );
    await aborted!.timeout(const Duration(seconds: 1));
  });

  test(
    'sendBounded reassembles a multi-chunk body byte-for-byte up to maxBytes',
    () async {
      final chunks = <Uint8List>[
        Uint8List.fromList([0x01, 0x02, 0x03]),
        Uint8List.fromList([0x10, 0x20, 0x30, 0x40]),
        Uint8List.fromList([0xfe, 0xff]),
      ];
      final client = RelayHttpQueryClient(
        client: MockClient.streaming((request, _) async {
          return http.StreamedResponse(
            Stream<List<int>>.fromIterable(chunks),
            200,
          );
        }),
      );

      final response = await client.sendBounded(
        http.Request('GET', Uri.parse('https://relay.example/query')),
        maxBytes: 9,
        timeout: const Duration(seconds: 5),
        call: null,
      );

      expect(
        response.bodyBytes,
        orderedEquals([0x01, 0x02, 0x03, 0x10, 0x20, 0x30, 0x40, 0xfe, 0xff]),
      );
    },
  );

  test(
    'sendBounded aborts when streamed chunks exceed maxBytes without contentLength',
    () async {
      Future<void>? aborted;
      final client = RelayHttpQueryClient(
        client: MockClient.streaming((request, _) async {
          aborted = (request as http.Abortable).abortTrigger;
          return http.StreamedResponse(
            Stream<List<int>>.fromIterable([
              Uint8List.fromList([1, 2, 3, 4]),
              Uint8List.fromList([5, 6, 7, 8, 9, 10]),
            ]),
            200,
          );
        }),
      );

      await expectLater(
        client.sendBounded(
          http.Request('GET', Uri.parse('https://relay.example/query')),
          maxBytes: 9,
          timeout: const Duration(seconds: 5),
          call: null,
        ),
        throwsA(isA<RelayResponseTooLarge>()),
      );
      await aborted!.timeout(const Duration(seconds: 1));
    },
  );

  test('sendBounded keeps a single Uint8List chunk without copying', () async {
    final chunk = Uint8List.fromList([11, 22, 33, 44, 55]);
    final client = RelayHttpQueryClient(
      client: MockClient.streaming((request, _) async {
        return http.StreamedResponse(Stream<List<int>>.value(chunk), 200);
      }),
    );

    final response = await client.sendBounded(
      http.Request('GET', Uri.parse('https://relay.example/query')),
      maxBytes: 64,
      timeout: const Duration(seconds: 5),
      call: null,
    );

    expect(identical(response.bodyBytes, chunk), isTrue);
  });
}

/// Never responds; reports when the request's abort trigger fires.
class _HangingClient extends http.BaseClient {
  _HangingClient({required this.onAbort});

  final void Function() onAbort;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    final trigger = (request as http.Abortable).abortTrigger;
    trigger?.then((_) => onAbort());
    return Completer<http.StreamedResponse>().future;
  }
}
