import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:buzz/app.dart';
import 'package:buzz/shared/community/community.dart';
import 'package:buzz/shared/community/community_provider.dart';
import 'package:buzz/shared/hosted/hosted_relay_auth.dart';
import 'package:buzz/shared/http/app_http_client.dart';
import 'package:buzz/shared/outbox/text_outbox_store.dart'
    show outboxDirectoryLookupProvider;
import 'package:buzz/shared/relay/buzz_v1/activity_api.dart';
import 'package:buzz/shared/relay/buzz_v1/activity_flags.dart';
import 'package:buzz/shared/relay/buzz_v1/activity_provider.dart';
import 'package:buzz/shared/relay/relay.dart';
import 'package:flutter/foundation.dart' show SynchronousFuture;
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:nostr/nostr.dart' as nostr;

import '../shared/relay/buzz_v1/fake_buzz_v1_relay.dart';
import '../shared/relay/buzz_v1/memory_activity_storage.dart';
import 'app_journey.dart';

const _general = '11111111-1111-4111-8111-111111111111';

bool _signal(Map<String, dynamic> filter) =>
    (filter['kinds'] as List?)?.contains(EventKind.readStateSignal) ?? false;

void main() {
  testWidgets('Home starts relay unreads at sign-in with the build flag, '
      'then asks again for a refused read-state signal when it reconnects, and '
      'reads for other devices but skips covered echoes of its own writes', (
    tester,
  ) async {
    BuzzV1ActivitySwitch.debugEnabledOverride = true;
    addTearDown(() => BuzzV1ActivitySwitch.debugEnabledOverride = null);
    final root = Directory.systemTemp.createTempSync('signal-');
    addTearDown(() => root.deleteSync(recursive: true));
    var posts = 0;
    late Completer<http.Response> response;
    final relayKeys = nostr.Keys.generate();
    late final FakeBuzzV1Relay activity;
    final app = await AppJourney.start(
      tester,
      channels: {_general: 'general'},
      beforeLaunch: (app) {
        activity = FakeBuzzV1Relay(pubkey: app.relay.pubkey);
        app.relay.refuseReq(_signal, 'restricted: not yet');
      },
      overrides: [
        outboxDirectoryLookupProvider.overrideWithValue(() async => root),
        buzzV1ActivityFlagsProvider.overrideWithValue(
          (key) => MemoryActivityFlagStorage(
            const ActivityFlags(carried: true, mutesMoved: true),
          ),
        ),
        buzzV1ActivityStorageProvider.overrideWithValue(
          (key) => MemoryActivityStorage(),
        ),
        communityListProvider.overrideWith(_Communities.new),
        hostedHttpClientFactoryProvider.overrideWithValue(
          ({
            HttpTraffic traffic = HttpTraffic.api,
            bool Function()? canSend,
            bool Function()? canPost,
          }) => MockClient((request) async {
            if (request.url.path.endsWith('/me/read-state') &&
                request.method == 'POST') {
              posts++;
              return response.future;
            }
            if (request.url.path != '/') {
              return activity.client.get(request.url, headers: request.headers);
            }
            return http.Response(
              jsonEncode({
                'self': relayKeys.public,
                'buzz_v1': {'version': 2, 'base_path': '/buzz/v1'},
                'supported_extensions': ['buzz-v1-read-state-signal'],
              }),
              200,
            );
          }),
        ),
      ],
    );
    Iterable<Object?> asked() => app.relay.reqs.where(
      (req) => req.skip(2).cast<Map<String, dynamic>>().any(_signal),
    );
    expect(activity.requests, hasLength(1));
    expect(asked(), hasLength(1));

    app.relay.drop();
    await app.settle(const Duration(seconds: 30));
    expect(asked(), hasLength(2));

    Future<int> readsAfterSignal(
      nostr.Keys author, {
      required String to,
    }) async {
      final before = activity.requests.length;
      app.relay.deliver(
        app.relay.sign(
          kind: EventKind.readStateSignal,
          author: author,
          tags: [
            ['p', to],
          ],
        ),
      );
      await app.settle();
      return activity.requests.length - before;
    }

    expect(
      await readsAfterSignal(nostr.Keys.generate(), to: app.relay.pubkey),
      0,
    );
    expect(
      await readsAfterSignal(relayKeys, to: nostr.Keys.generate().public),
      0,
    );
    expect(await readsAfterSignal(relayKeys, to: app.relay.pubkey), 1);
    final container = ProviderScope.containerOf(
      tester.element(find.byType(App)),
      listen: false,
    );
    void signal(String content) => app.relay.deliver(
      app.relay.sign(
        kind: EventKind.readStateSignal,
        author: relayKeys,
        content: content,
        tags: [
          ['p', app.relay.pubkey],
        ],
      ),
    );
    Future<void> write(
      String token, {
      required int at,
      required int reads,
      bool first = false,
      bool missing = false,
      List<String> others = const [],
    }) async {
      final before = activity.requests.length;
      final previous = posts;
      response = Completer();
      container.read(buzzV1ActivityProvider.notifier).recordMarks([
        ReadIntent.markThrough(_general, hex(token)),
      ]);
      await app.settle();
      expect(posts, previous + 1);
      if (first) {
        signal(token);
        others.forEach(signal);
        await app.settle();
        if (others.isEmpty) expect(activity.requests, hasLength(before));
      }
      response.complete(
        http.Response(
          jsonEncode({
            'outcomes': [
              {'status': 'applied'},
            ],
            if (!missing) 'rows': [channelRow(_general, at: at)],
            'signal': token,
          }),
          200,
        ),
      );
      await app.settle();
      if (!first) {
        signal(token);
        others.forEach(signal);
      }
      await app.settle();
      expect(activity.requests.length - before, reads, reason: token);
    }

    int? preview() => container
        .read(buzzV1ActivityProvider)
        ?.rows['channel:$_general']
        ?.preview
        ?.createdAt;
    await write('a', at: 10, reads: 0);
    expect(preview(), 10);
    await write('b', at: 20, reads: 0, first: true);
    expect(preview(), 20);
    await write('c', at: 15, reads: 1);
    expect(preview(), 20);
    await write('d', at: 30, reads: 1, missing: true);
    await write('e', at: 40, reads: 1, others: ['shared', 'different']);
    expect(preview(), 40);
    await write('f', at: 50, reads: 1, first: true, others: ['unmatched']);
    await app.quit();
  });
}

/// The community this phone is signed in to, as the journey's config has it.
class _Communities extends CommunityListNotifier {
  @override
  Future<List<Community>> build() => SynchronousFuture([
    Community.create(
      name: 'relay',
      relayUrl: ref.read(relayConfigProvider).baseUrl,
      nsec: ref.read(relayConfigProvider).nsec,
    ),
  ]);
}
