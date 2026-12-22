part of 'activity_provider_test.dart';

void _fallbackTests() {
  Future<HomeFeedResponse> load(_RecordingSessionNotifier session) async {
    final container = ProviderContainer(
      overrides: [
        relayConfigProvider.overrideWith(_FixedRelayConfigNotifier.new),
        myPubkeyProvider.overrideWithValue('me_pk'),
        relaySessionProvider.overrideWith(() => session),
        channelsProvider.overrideWith(
          () => _FixedChannelsNotifier(const <Channel>[]),
        ),
      ],
    );
    addTearDown(container.dispose);

    await container.read(channelsProvider.future);
    return container.read(activityProvider.future);
  }

  test('falls back to websocket history when the HTTP batch fails', () async {
    final session = _RecordingSessionNotifier()
      ..seed(_mentionEvent('fallback-mention', 1_700_000_001))
      ..failNextQueryRelay = true;
    final feed = await load(session);

    expect(session.queryFilterCounts, [3]);
    expect(session.mentionFetchCount, 1);
    expect(feed.mentions.map((item) => item.id), ['fallback-mention']);
  });

  for (final reason in [
    'error: temporarily unavailable',
    'error: query timed out',
    'invalid: filter',
    'restricted: not a channel member',
    'rate-limited: retry in 10s',
  ]) {
    test('Activity history fallback handles $reason', () async {
      final session = _RecordingSessionNotifier()
        ..seed(_mentionEvent('mention', 1700000001))
        ..failNextQueryRelay = true;
      session.deliverHistory = (filter, stored) {
        if (stored.isNotEmpty && session.mentionFetchCount == 1) {
          throw RelayClosedException(RelayCall.history, reason);
        }
        return stored;
      };
      final feed = await load(session);
      final recovers = reason == 'error: temporarily unavailable';
      expect(session.queryFilterCounts, [3]);
      expect(session.mentionFetchCount, recovers ? 2 : 1);
      expect(session.histories.length, recovers ? 4 : 3);
      expect(feed.complete, recovers);
      expect(feed.mentions.map((item) => item.id), recovers ? ['mention'] : []);
    });
  }

  test(
    'persistent transient closure leaves a partial feed after one retry',
    () async {
      final session = _RecordingSessionNotifier()
        ..seed(_mentionEvent('mention', 1700000001))
        ..failNextQueryRelay = true
        ..deliverHistory = (filter, stored) {
          if (stored.isNotEmpty) {
            throw RelayClosedException(RelayCall.history, 'error: busy');
          }
          return stored;
        };
      expect((await load(session)).complete, isFalse);
      expect(session.mentionFetchCount, 2);
    },
  );

  test(
    'a retired Activity read cannot resend its filter after backoff',
    () async {
      final closed = RelayClosedException(RelayCall.history, 'error: busy');
      final session = _RecordingSessionNotifier()
        ..deliverHistory = (_, _) => throw closed;
      var current = true;
      final read = session.fetchHistoryWithRetry(
        NostrFilters.channelMetadata(['channel']),
        isCurrent: () => current,
      );
      await Future<void>.delayed(Duration.zero);
      current = false;
      await expectLater(read, throwsA(same(closed)));
      expect(session.histories, hasLength(1));
    },
  );
}
