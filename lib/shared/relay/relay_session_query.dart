part of 'relay_session.dart';

extension on RelaySessionNotifier {
  /// POSTs [payload] as JSON to relay [path] with NIP-98 auth and decodes
  /// the event array it answers.
  Future<List<NostrEvent>> _postForEvents(
    String path,
    Object payload, {
    required Duration timeout,
  }) async {
    if (_disposed || _ageRestricted) {
      throw StateError('Relay session is unavailable');
    }
    final generation = _contextGeneration;
    final config = _snapshotConfig;
    final url = Uri.parse(config.baseUrl).resolve(path).toString();
    final bodyBytes = utf8.encode(jsonEncode(payload));
    // Reuse the session transport on success. A timeout rotates immediately
    // for new queries, then closes the retired client after its peers finish.
    final response = await _httpQueryClient.post(
      Uri.parse(url),
      headers: {
        'Authorization': buildNip98AuthHeader(
          method: 'POST',
          url: url,
          bodyBytes: bodyBytes,
          nsec: config.nsec,
          pubkey: _signingPubkey,
        ),
        'Content-Type': 'application/json',
      },
      body: bodyBytes,
      timeout: timeout,
      decorate: (client, active) => HostedRelayHttpClient(
        _snapshotAuth,
        config,
        inner: client,
        canSend: () =>
            active() && !_disposed && generation == _contextGeneration,
      ),
    );
    bool retired() =>
        _disposed || _ageRestricted || generation != _contextGeneration;
    if (retired()) {
      throw StateError('Relay query belongs to a retired session');
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      final body = relayResponseText(
        response.bodyBytes,
        response.headers['content-type'],
      );
      _activateRateLimitGateFromHttpError(body);
      throw RelayQueryException(response.statusCode, body);
    }
    // Decoding runs off the UI isolate, so the session can retire meanwhile.
    // A retired session reports that, not whatever its bytes decoded to.
    final List<NostrEvent> events;
    try {
      events = await _queryDecoder(response);
    } catch (error, stackTrace) {
      if (retired()) {
        throw StateError('Relay query belongs to a retired session');
      }
      _diagnostics.reportError(
        error,
        stackTrace,
        operation: DiagnosticOperation.relayQuery,
      );
      rethrow;
    }
    if (retired()) {
      throw StateError('Relay query belongs to a retired session');
    }
    return events;
  }

  /// POSTs [filters] as JSON to the relay's `/query` with NIP-98 auth and
  /// returns the body of a successful response, at most [maxBytes] as
  /// received, without decoding it.
  Future<RelayQueryBody> _queryRelayBody(
    List<Map<String, Object?>> filters, {
    required int maxBytes,
    required Duration timeout,
  }) async {
    if (_disposed || _ageRestricted) {
      throw StateError('Relay session is unavailable');
    }
    final generation = _contextGeneration;
    final config = _snapshotConfig;
    final url = Uri.parse(config.baseUrl).resolve('/query');
    final body = utf8.encode(jsonEncode(filters));
    final request = http.Request('POST', url)
      ..bodyBytes = body
      ..headers.addAll({
        'Content-Type': 'application/json',
        'Authorization': buildNip98AuthHeader(
          method: 'POST',
          url: url.toString(),
          bodyBytes: body,
          nsec: config.nsec,
          pubkey: _signingPubkey,
        ),
      });
    final response = await _httpQueryClient.sendBounded(
      request,
      maxBytes: maxBytes,
      timeout: timeout,
      call: RelayCall.query,
      decorate: (client, active) => HostedRelayHttpClient(
        _snapshotAuth,
        config,
        inner: client,
        canSend: () =>
            active() && !_disposed && generation == _contextGeneration,
      ),
    );
    if (_disposed || _ageRestricted || generation != _contextGeneration) {
      throw StateError('Relay query belongs to a retired session');
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      final text = relayResponseText(
        response.bodyBytes,
        response.headers['content-type'],
        maxInflatedBytes: maxBytes,
      );
      _activateRateLimitGateFromHttpError(text);
      throw RelayQueryException(response.statusCode, text);
    }
    return (
      bytes: response.bodyBytes,
      contentType: response.headers['content-type'],
    );
  }
}
