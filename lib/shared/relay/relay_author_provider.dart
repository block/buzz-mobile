import 'dart:async';
import 'dart:convert';

import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:buzz/shared/http/app_http_client.dart';

final relayInformationClientProvider = Provider<http.Client>((ref) {
  final client = newAppHttpClient();
  ref.onDispose(client.close);
  return client;
});

/// The relay's NIP-11 information document, or null when it isn't a JSON
/// object or the relay doesn't serve one (any status but 200).
final relayInformationProvider = FutureProvider.autoDispose
    .family<Map<String, Object?>?, String>((ref, relayUrl) async {
      final source = Uri.parse(relayUrl);
      final uri = source.replace(
        scheme: switch (source.scheme) {
          'wss' => 'https',
          'ws' => 'http',
          final scheme => scheme,
        },
      );
      final client = ref.watch(relayInformationClientProvider);
      // Completed on every exit, so a dropped, refused or timed-out response
      // stops downloading on a shared session instead of staying in flight.
      final abort = Completer<void>();
      final bytes = <int>[];
      try {
        final request = http.AbortableRequest(
          'GET',
          uri,
          abortTrigger: abort.future,
        )..headers['Accept'] = 'application/nostr+json';
        final response = await client
            .send(request)
            .timeout(
              const Duration(seconds: 3),
              onTimeout: () {
                noteHttpDeadline(request);
                throw TimeoutException(
                  'Future not completed',
                  const Duration(seconds: 3),
                );
              },
            );
        if (response.statusCode != 200) return null;
        final chunks = StreamIterator(
          response.stream.timeout(const Duration(seconds: 3)),
        );
        try {
          await (() async {
            while (await chunks.moveNext()) {
              if (bytes.length + chunks.current.length > 256 * 1024) {
                throw const FormatException(
                  'Relay information exceeds size limit',
                );
              }
              bytes.addAll(chunks.current);
            }
          })().timeout(const Duration(seconds: 3));
        } finally {
          await chunks.cancel();
        }
      } finally {
        if (!abort.isCompleted) abort.complete();
      }
      final info = jsonDecode(utf8.decode(bytes));
      return info is Map ? Map<String, Object?>.from(info) : null;
    });

/// NIP-11 `self` identifies the relay signer; `pubkey` is only a contact key.
final relayAuthorProvider = FutureProvider.autoDispose.family<String?, String>((
  ref,
  relayUrl,
) async {
  final info = await ref.watch(relayInformationProvider(relayUrl).future);
  final author = info?['self'];
  return author is String && RegExp(r'^[0-9a-f]{64}$').hasMatch(author)
      ? author
      : null;
});

/// Whether the relay lists the NIP-MA extension (a channel can have a
/// membership authority) in its NIP-11 `supported_extensions`. A relay that
/// can't be read, or that doesn't say, is treated as not supporting it.
final relaySupportsMembershipAuthorityProvider = FutureProvider.autoDispose
    .family<bool, String>((ref, relayUrl) async {
      try {
        final info = await ref.watch(relayInformationProvider(relayUrl).future);
        final extensions = info?['supported_extensions'];
        return extensions is List &&
            extensions.contains('buzz-membership-authority');
      } catch (_) {
        return false;
      }
    });
