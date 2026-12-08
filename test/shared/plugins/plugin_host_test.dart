import 'dart:convert';
import 'dart:io';

import 'package:buzz/shared/plugins/artifact_sync.dart';
import 'package:buzz/shared/plugins/plugin_cache.dart';
import 'package:buzz/shared/plugins/plugin_host.dart';
import 'package:buzz/shared/relay/nostr_models.dart';
import 'package:buzz/shared/relay/relay_session.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

/// The relay boundary: records each query and subscription.
class _FakeSession extends RelaySessionNotifier {
  final List<List<Map<String, dynamic>>> queries = [];
  final Map<String, _Sub> subs = {};
  List<NostrEvent> results = [];

  @override
  SessionState build() => const SessionState(status: SessionStatus.connected);

  @override
  Future<List<NostrEvent>> queryRelay(
    List<NostrFilter> filters, {
    Duration timeout = const Duration(seconds: 8),
  }) async {
    queries.add(filters.map((f) => f.toJson()).toList());
    return results;
  }

  @override
  Future<void Function()> subscribe(
    NostrFilter filter,
    void Function(NostrEvent) onEvent, {
    void Function(String message)? onClosed,
  }) async => _add(_Sub(filter, onEvent, onClosed, null));

  @override
  Future<void Function()> subscribeWithStatus(
    NostrFilter filter,
    void Function(NostrEvent) onEvent, {
    void Function(String message)? onClosed,
    required void Function(RelaySubscriptionStatus status) onStatusChanged,
    bool resumeSince = true,
  }) async {
    expect(resumeSince, isFalse);
    return _add(_Sub(filter, onEvent, onClosed, onStatusChanged));
  }

  void Function() _add(_Sub sub) {
    final key = jsonEncode(sub.filter.toJson());
    subs[key] = sub;
    return () => subs.remove(key);
  }
}

class _Sub {
  _Sub(this.filter, this.onEvent, this.onClosed, this.onStatus);
  final NostrFilter filter;
  final void Function(NostrEvent) onEvent;
  final void Function(String)? onClosed;
  final void Function(RelaySubscriptionStatus)? onStatus;
}

NostrEvent _doc(String id, {String d = 'a', String? op, int kind = 45010}) =>
    NostrEvent(
      id: id,
      pubkey: 'author',
      createdAt: 1,
      kind: kind,
      tags: [
        ['h', 'channel-1'],
        ['d', d],
        ['type', 'buzz.doc'],
        if (op != null) ['op', op],
      ],
      content: '# Hi',
      sig: 'sig',
    );

void main() {
  late Directory dir;
  late _FakeSession session;
  late ProviderContainer container;
  late List<String> scripts;
  late List<Uri> opened;
  late PluginHost host;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('plugin_host_test');
    session = _FakeSession();
    container = ProviderContainer(
      overrides: [relaySessionProvider.overrideWith(() => session)],
    );
    scripts = [];
    opened = [];
    host = PluginHost(
      session: container.read(relaySessionProvider.notifier),
      viewer: () async => (pubkey: 'viewer', relayAuthor: 'relay'),
      cache: () async => PluginCache(File('${dir.path}/docs/cache')),
      openUrl: (url) async => opened.add(url),
      runJavaScript: (script) async => scripts.add(script),
    );
  });

  tearDown(() {
    host.dispose();
    container.dispose();
    dir.deleteSync(recursive: true);
  });

  Future<String> call(
    int id,
    String method, [
    Map<String, Object?> params = const {},
  ]) async {
    scripts.clear();
    await host.handleMessage(
      jsonEncode({'id': id, 'method': method, 'params': params}),
    );
    return scripts.single;
  }

  test('a page reads, follows and caches through the host', () async {
    expect(
      await call(1, 'whoami'),
      'window.__buzzHost.reply(1, true, '
      '{"pubkey":"viewer","relayAuthor":"relay"})',
    );

    // A query passes tags and relay extensions through, defaulting limit.
    session.results = [_doc('a')];
    final reply = await call(2, 'query', {
      'filters': [
        {
          'kinds': [39000],
          '#t': ['system'],
          'consistency': 'strong',
        },
      ],
    });
    expect(session.queries.single, [
      {
        'kinds': [39000],
        'limit': 100,
        '#t': ['system'],
        'consistency': 'strong',
      },
    ]);
    expect(reply, contains('"id":"a"'));

    // A subscription forwards live events; resubscribing under the same id
    // replaces it, and unsubscribe ends it.
    await call(3, 'subscribe', {
      'subId': 's1',
      'filter': {
        'kinds': [1],
      },
    });
    scripts.clear();
    session.subs.values.single.onEvent(_doc('b'));
    await pumpEventQueue();
    expect(
      scripts.single,
      startsWith('window.__buzzHost.event("s1", {"id":"b"'),
    );
    await call(4, 'subscribe', {
      'subId': 's1',
      'filter': {
        'kinds': [45010],
      },
    });
    expect(session.subs, hasLength(1));
    await call(5, 'unsubscribe', {'subId': 's1'});
    expect(session.subs, isEmpty);

    // The cache starts empty and keeps what the page writes.
    expect(await call(6, 'cacheGet'), 'window.__buzzHost.reply(6, true, null)');
    await call(7, 'cacheSet', {'value': '[{"id":"b"}]'});
    expect(
      await call(8, 'cacheGet'),
      'window.__buzzHost.reply(8, true, "[{\\"id\\":\\"b\\"}]")',
    );

    // Only web links open, and nothing can sign or publish.
    await call(9, 'openUrl', {'url': 'https://example.org/a'});
    expect(opened, [Uri.parse('https://example.org/a')]);
    for (final (id, method, params) in [
      (10, 'openUrl', {'url': 'buzz://message?id=1'}),
      (11, 'openUrl', {'url': 'javascript:alert(1)'}),
      (12, 'sign', {'kind': 1, 'content': '', 'tags': <Object>[]}),
      (13, 'publish', {'event': <String, Object>{}}),
    ]) {
      expect(
        await call(id, method, params),
        startsWith('window.__buzzHost.reply($id, false, '),
      );
    }
    expect(opened, hasLength(1));
  });

  test('a page follows docs through the host\'s NIP-AR sync', () {
    fakeAsync((async) {
      final snapshots = <Map<String, dynamic>>[];
      void ids(String status, List<String> expected) {
        final last = snapshots.last;
        expect(last['status'], status);
        expect([for (final e in last['events'] as List) e['id']], expected);
      }

      host.handleMessage(
        jsonEncode({
          'id': 1,
          'method': 'sync',
          'params': {
            'subId': 'docs',
            'filter': {
              'kinds': [45010],
              '#h': ['channel-1'],
              '#type': ['buzz.doc'],
            },
          },
        }),
      );
      async.flushMicrotasks();
      expect(scripts.single, 'window.__buzzHost.reply(1, true, null)');
      scripts.clear();
      void collect() {
        async.flushMicrotasks();
        for (final script in scripts) {
          const prefix = 'window.__buzzHost.snapshot("docs", ';
          expect(script, startsWith(prefix));
          snapshots.add(
            jsonDecode(script.substring(prefix.length, script.length - 1))
                as Map<String, dynamic>,
          );
        }
        scripts.clear();
      }

      // The REQ asks for current heads with no limit.
      final first = session.subs.values.single;
      expect(first.filter.toJson(), {
        'kinds': [45010],
        '#h': ['channel-1'],
        '#type': ['buzz.doc'],
        'artifact': 'current',
      });

      // Nothing shows until EOSE completes the set.
      first.onEvent(_doc('a1'));
      first.onEvent(_doc('b1', d: 'b'));
      collect();
      expect(snapshots, isEmpty);
      first.onStatus!(RelaySubscriptionStatus.ready);
      collect();
      ids('live', ['a1', 'b1']);

      // After EOSE a new head replaces its doc, and removals drop it.
      first.onEvent(_doc('a2'));
      first.onEvent(_doc('b2', d: 'b', op: 'delete'));
      collect();
      ids('live', ['a2']);
      first.onEvent(_doc('c1', d: 'c'));
      first.onEvent(_doc('c2', d: 'c', kind: artifactRemovedKind));
      collect();
      ids('live', ['a2']);

      // A retry may have dropped events: keep the set as stale, ignore the
      // old stream, and sync again after the backoff.
      first.onStatus!(RelaySubscriptionStatus.retrying);
      collect();
      ids('stale', ['a2']);
      expect(session.subs, isEmpty);
      first.onEvent(_doc('a9'));
      async.elapse(const Duration(milliseconds: 1500));
      collect();
      final second = session.subs.values.single;
      second.onEvent(_doc('a3'));
      second.onStatus!(RelaySubscriptionStatus.ready);
      collect();
      ids('live', ['a3']);

      // A later EOSE (a replay after reconnecting) and a CLOSED resync too.
      second.onStatus!(RelaySubscriptionStatus.ready);
      collect();
      ids('stale', ['a3']);
      async.elapse(const Duration(seconds: 3));
      final third = session.subs.values.single;
      third.onClosed!('auth-required: no');
      collect();
      ids('stale', ['a3']);
      async.elapse(const Duration(seconds: 6));
      expect(session.subs, hasLength(1));

      // Closing the page ends the sync and its retries, and it hears nothing.
      final last = session.subs.values.single;
      host.dispose();
      expect(session.subs, isEmpty);
      last.onEvent(_doc('late'));
      last.onStatus!(RelaySubscriptionStatus.ready);
      async.elapse(const Duration(minutes: 1));
      collect();
      expect(session.subs, isEmpty);
      expect(snapshots.last['status'], 'stale');
    });
  });

  test('a closed page stops its subscriptions and hears nothing', () async {
    await call(1, 'subscribe', {
      'subId': 's1',
      'filter': {
        'kinds': [45010],
      },
    });
    final sub = session.subs.values.single;
    host.dispose();
    expect(session.subs, isEmpty);
    scripts.clear();
    sub.onEvent(_doc('late'));
    await host.handleMessage(jsonEncode({'id': 2, 'method': 'whoami'}));
    expect(scripts, isEmpty);
  });

  test('the cache refuses an oversized value and keeps the last one', () async {
    final cache = PluginCache(File('${dir.path}/docs/cache'));
    await cache.write('kept');
    await expectLater(
      cache.write('x' * (pluginCacheMaxBytes + 1)),
      throwsArgumentError,
    );
    expect(await cache.read(), 'kept');
  });
}
