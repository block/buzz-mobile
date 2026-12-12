import 'dart:async';
import 'dart:convert';

import 'package:buzz/features/forum/forum_provider.dart';
import 'package:buzz/shared/crypto/event_signing.dart';
import 'package:buzz/shared/profile/user_cache_provider.dart';
import 'package:buzz/shared/relay/relay.dart';
import 'package:buzz/shared/relay/relay_author_provider.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

const _channel = '11111111-1111-4111-8111-111111111111';
const _relay = 'https://relay.example';
const _secret =
    '0000000000000000000000000000000000000000000000000000000000000001';
final _author = derivePublicKeyHex(_secret);

NostrEvent _event(
  int kind,
  int time, {
  String? parent,
  String? root,
  String channel = _channel,
  String content = '',
  List<List<String>> tags = const [],
}) => NostrEvent.fromJson(
  jsonDecode(
        signNostrEvent(
          kind: kind,
          createdAt: time,
          secretKey: _secret,
          content: content,
          tags: [
            ['h', channel],
            if (parent != null) ['e', parent, '', 'reply'],
            if (root != null) ['e', root, '', 'root'],
            ...tags,
          ],
        ).toJson(),
      )
      as Map<String, dynamic>,
);

Map<String, Object> _cursor(NostrEvent event) => {
  'created_at': event.createdAt,
  'id': event.id,
};

List<NostrEvent> _window(
  NostrFilter filter,
  List<NostrEvent> rows, {
  NostrEvent? next,
  List<NostrEvent> aux = const [],
  bool thread = false,
  bool corruptSignature = false,
  String? boundChannel,
}) {
  final String key;
  if (thread) {
    // Independent serialization of the NIP-CW binding, rather than using the
    // production request object's key helper to generate its own test oracle.
    final binding = jsonEncode([
      'tw',
      1,
      'older',
      'relay.example',
      _author,
      _channel,
      filter.tags['#e']!.single,
      50,
      100,
      [9, 40002, 45003],
      filter.until == null
          ? null
          : [filter.until, filter.extensions['before_id']],
      true,
    ]);
    key = 'tw:1:${sha256.convert(utf8.encode(binding))}';
  } else {
    key =
        '$_channel:${filter.until == null ? 'head' : '${filter.until}:${filter.extensions['before_id']}'}';
  }
  final bound = NostrEvent.fromJson(
    jsonDecode(
          signNostrEvent(
            kind: thread ? 39007 : 39006,
            createdAt: 9000,
            secretKey: _secret,
            tags: [
              ['d', key],
              ['h', boundChannel ?? _channel],
              if (thread) ['e', filter.tags['#e']!.single],
            ],
            content: jsonEncode({
              if (thread) 'version': 1,
              if (thread) 'direction': 'older',
              'has_more': next != null,
              'next_cursor': next == null ? null : _cursor(next),
            }),
          ).toJson(),
        )
        as Map<String, dynamic>,
  );
  return [
    ...rows,
    ...aux,
    if (!corruptSignature)
      bound
    else
      NostrEvent(
        id: bound.id,
        pubkey: bound.pubkey,
        createdAt: bound.createdAt,
        kind: bound.kind,
        tags: bound.tags,
        content: bound.content,
        sig: '0' * 128,
      ),
  ];
}

class _Session extends RelaySessionNotifier {
  final FutureOr<List<NostrEvent>> Function(NostrFilter) answer;
  final filters = <NostrFilter>[];

  /// Signed profiles the relay holds, served to the user cache.
  final profiles = <NostrEvent>[];
  _Session(this.answer);
  @override
  SessionState build() => const SessionState(status: SessionStatus.connected);
  @override
  Future<List<NostrEvent>> queryRelay(
    List<NostrFilter> filters, {
    Duration timeout = const Duration(seconds: 8),
  }) async {
    this.filters.addAll(filters);
    return answer(filters.single);
  }

  @override
  Future<List<NostrEvent>> fetchHistory(
    NostrFilter filter, {
    Duration timeout = const Duration(seconds: 8),
  }) async => [
    for (final profile in profiles)
      if (filter.authors?.contains(profile.pubkey) ?? false) profile,
  ];
}

class _Config extends RelayConfigNotifier {
  @override
  RelayConfig build() => const RelayConfig(baseUrl: _relay);
}

ProviderContainer _container(
  _Session session, {
  String relayUrl = _relay,
  Future<String?> Function()? relayAuthor,
}) {
  final c = ProviderContainer(
    retry: (_, _) => null,
    overrides: [
      relayConfigProvider.overrideWith(_Config.new),
      relaySessionProvider.overrideWith(() => session),
      myPubkeyProvider.overrideWithValue(_author),
      relayAuthorProvider(
        relayUrl,
      ).overrideWith((ref) => relayAuthor?.call() ?? Future.value(_author)),
    ],
  );
  if (relayUrl != _relay) {
    c.read(relayConfigProvider.notifier).update(baseUrl: relayUrl);
  }
  return c;
}

const _second =
    '0000000000000000000000000000000000000000000000000000000000000002';

NostrEvent _signedAs(
  int kind,
  int time,
  String secret,
  List<List<String>> tags,
  String content,
) => NostrEvent.fromJson(
  jsonDecode(
        signNostrEvent(
          kind: kind,
          createdAt: time,
          secretKey: secret,
          tags: [
            ['h', _channel],
            ...tags,
          ],
          content: content,
        ).toJson(),
      )
      as Map<String, dynamic>,
);

/// A profile for the [_second] key whose signed attestation names [_author]
/// as its owner.
NostrEvent _ownedProfile() {
  final agent = derivePublicKeyHex(_second);
  final sig = signSchnorrHex(
    secretKey: _secret,
    messageHex: sha256
        .convert(utf8.encode('nostr:agent-auth:$agent:'))
        .toString(),
  );
  return NostrEvent.fromJson(
    jsonDecode(
          signNostrEvent(
            kind: 0,
            createdAt: 1,
            secretKey: _second,
            content: jsonEncode({'name': 'Agent'}),
            tags: [
              ['auth', _author, '', sig],
            ],
          ).toJson(),
        )
        as Map<String, dynamic>,
  );
}

void main() {
  for (final path in ['channel', 'thread', 'fallback']) {
    test(
      '$path applies an edit naming two events to its first target only',
      () async {
        final other = _event(9, 10, content: 'original post');
        final own = _signedAs(9, 20, _second, [], 'other post');
        // The edit's signer wrote only the first event it names. The later
        // reference gives it no authority over that event and leaves no gap.
        final edit = _signedAs(40003, 30, _second, [
          ['e', own.id],
          ['e', other.id],
        ], 'replacement');
        final session = _Session((f) {
          if (f.ids != null) return [other];
          if (path == 'fallback') {
            if (f.extensions.isNotEmpty) return [];
            if (!f.tags.containsKey('#e')) return [own, other];
            return f.until == null && f.tags['#e']!.contains(own.id)
                ? [edit]
                : [];
          }
          return _window(
            f,
            path == 'thread' ? [] : [own, other],
            thread: path == 'thread',
            aux: [edit],
          );
        });
        final c = _container(session);
        addTearDown(c.dispose);
        if (path == 'thread') {
          // The thread's root is the later reference; the first target is
          // outside the thread.
          final r = await c.read(
            forumThreadProvider((
              channelId: _channel,
              eventId: other.id,
            )).future,
          );
          expect(r.post.content, 'original post');
          expect(r.post.pubkey, other.pubkey);
          expect(r.isIncomplete, isFalse);
          expect(r.hasUnconfirmedHistory, isFalse);
          expect(r.refreshError, isNull);
        } else {
          final r = await c.read(forumPostsProvider(_channel).future);
          final post = r.posts.singleWhere((p) => p.eventId == other.id);
          expect(post.content, 'original post');
          expect(post.pubkey, other.pubkey);
          expect(
            r.posts.singleWhere((p) => p.eventId == own.id).content,
            'replacement',
          );
          if (path == 'channel') {
            expect(r.hasUnconfirmedHistory, isFalse);
          }
          expect(r.refreshError, isNull);
        }
      },
    );
  }

  for (final kind in [5, 9005, 40003]) {
    test('HTTP thread excludes unverified auxiliary kind $kind', () async {
      final root = _event(9, 10, content: 'root');
      final reply = _event(
        45003,
        20,
        parent: root.id,
        content: 'original reply',
      );
      final effect = _signedAs(kind, 30, _second, [
        ['e', reply.id],
      ], 'replacement');
      final session = _Session(
        (f) => f.ids != null
            ? [root]
            : _window(f, [reply], thread: true, aux: [effect]),
      );
      final c = ProviderContainer(
        retry: (_, _) => null,
        overrides: [
          relayConfigProvider.overrideWith(_Config.new),
          relaySessionProvider.overrideWith(() => session),
          myPubkeyProvider.overrideWithValue(_author),
          relayAuthorProvider(
            'http://relay.example',
          ).overrideWith((ref) async => _author),
        ],
      );
      addTearDown(c.dispose);
      c
          .read(relayConfigProvider.notifier)
          .update(baseUrl: 'http://relay.example');
      final r = await c.read(
        forumThreadProvider((channelId: _channel, eventId: root.id)).future,
      );
      expect(r.replies, hasLength(1));
      expect(r.replies.single.content, 'original reply');
      expect(r.replies.single.pubkey, reply.pubkey);
      expect(r.isIncomplete, isTrue);
      expect(r.hasUnconfirmedHistory, isTrue);
      expect(r.refreshError, isNull);
    });
  }

  test('head refresh preserves an unretried continuation error', () async {
    final head = _event(9, 10);
    var failOlder = true;
    var failHead = false;
    final older = _event(9, 5);
    final session = _Session((f) {
      if (f.until != null) {
        if (failOlder) throw RelayException(500, 'older page failed');
        return _window(f, [older]);
      }
      if (failHead) throw RelayException(500, 'head failed');
      return _window(f, [head], next: head);
    });
    final c = _container(session);
    addTearDown(c.dispose);
    final p = forumPostsProvider(_channel);
    await c.read(p.future);
    await c.read(p.notifier).loadMore();
    expect(c.read(p).requireValue.loadMoreError, isNotNull);
    await c.read(p.notifier).refresh();
    expect(c.read(p).requireValue.loadMoreError, isNotNull);
    failHead = true;
    await c.read(p.notifier).refresh();
    expect(c.read(p).requireValue.loadMoreError, isNotNull);
    expect(c.read(p).requireValue.refreshError, isNotNull);
    failOlder = false;
    await c.read(p.notifier).loadMore();
    expect(c.read(p).requireValue.loadMoreError, isNull);
    expect(c.read(p).requireValue.refreshError, isNotNull);
  });

  for (final path in ['channel', 'thread', 'fallback', 'HTTP']) {
    test(
      "$path applies the author's edit to an uppercase-only target",
      () async {
        final root = _event(9, 10, content: 'original');
        // The first valid target is matched whatever its case; the malformed
        // reference before it is skipped.
        final edit = _event(
          40003,
          30,
          content: 'updated',
          tags: [
            ['e', 'not-an-id'],
            ['e', root.id.toUpperCase()],
          ],
        );
        final thread = path == 'thread' || path == 'HTTP';
        final session = _Session((f) {
          if (f.ids != null) return [root];
          if (path == 'fallback') {
            if (f.extensions.isNotEmpty) return [];
            if (!f.tags.containsKey('#e')) return [root];
            return f.until == null && f.tags['#e']!.contains(root.id)
                ? [edit]
                : [];
          }
          return _window(f, thread ? [] : [root], thread: thread, aux: [edit]);
        });
        final c = _container(
          session,
          relayUrl: path == 'HTTP' ? 'http://relay.example' : _relay,
        );
        addTearDown(c.dispose);
        if (thread) {
          final r = await c.read(
            forumThreadProvider((channelId: _channel, eventId: root.id)).future,
          );
          expect(r.post.content, 'updated');
          expect(r.hasUnconfirmedHistory, isFalse);
        } else {
          final r = await c.read(forumPostsProvider(_channel).future);
          expect(r.posts.single.content, 'updated');
          if (path == 'channel') {
            expect(r.hasUnconfirmedHistory, isFalse);
          }
        }
      },
    );
  }

  // An edit signed by a different key than its target. [_author] is the
  // verified owner of the [_second] key only when the relay serves
  // [_ownedProfile].
  for (final path in ['channel', 'thread', 'fallback', 'HTTP']) {
    final served = path == 'channel' || path == 'thread';
    final thread = path == 'thread' || path == 'HTTP';
    final agent = derivePublicKeyHex(_second);
    ({ProviderContainer container, String rootId}) open({required bool owned}) {
      final root = _signedAs(9, 10, _second, [], 'original');
      final edit = _event(
        40003,
        30,
        content: 'updated',
        tags: [
          ['e', root.id],
        ],
      );
      final session = _Session((f) {
        if (f.ids != null) return [root];
        if (path == 'fallback') {
          if (f.extensions.isNotEmpty) return [];
          if (!f.tags.containsKey('#e')) return [root];
          return f.until == null && f.tags['#e']!.contains(root.id)
              ? [edit]
              : [];
        }
        return _window(f, thread ? [] : [root], thread: thread, aux: [edit]);
      });
      if (owned) session.profiles.add(_ownedProfile());
      final c = _container(
        session,
        relayUrl: path == 'HTTP' ? 'http://relay.example' : _relay,
      );
      addTearDown(c.dispose);
      return (container: c, rootId: root.id);
    }

    Future<({String content, bool unconfirmed})> read(
      ProviderContainer c,
      String rootId, {
      bool refresh = false,
    }) async {
      if (thread) {
        final p = forumThreadProvider((channelId: _channel, eventId: rootId));
        if (refresh) await c.read(p.notifier).refresh();
        final r = await c.read(p.future);
        return (content: r.post.content, unconfirmed: r.hasUnconfirmedHistory);
      }
      final p = forumPostsProvider(_channel);
      if (refresh) await c.read(p.notifier).refresh();
      final r = await c.read(p.future);
      return (
        content: r.posts.single.content,
        unconfirmed: r.hasUnconfirmedHistory,
      );
    }

    if (served) {
      test("$path applies a verified owner's edit on the refresh after the "
          "author's signed profile is cached", () async {
        final (:container, :rootId) = open(owned: true);
        // Nothing is cached yet: the first read shows the original and asks
        // for the author's profile.
        final cold = await read(container, rootId);
        expect(cold.content, 'original');
        expect(cold.unconfirmed, isFalse);
        await container.read(userCacheProvider.notifier).preload([agent]);
        expect(container.read(userCacheProvider)[agent]?.ownerPubkey, _author);
        final warm = await read(container, rootId, refresh: true);
        expect(warm.content, 'updated');
        expect(warm.unconfirmed, isFalse);
      });

      test('$path ignores an edit from a different signer without verified '
          'ownership', () async {
        final (:container, :rootId) = open(owned: false);
        expect((await read(container, rootId)).content, 'original');
        await container.read(userCacheProvider.notifier).preload([agent]);
        final later = await read(container, rootId, refresh: true);
        expect(later.content, 'original');
        expect(later.unconfirmed, isFalse);
      });
    } else {
      test("$path excludes a verified owner's edit", () async {
        final (:container, :rootId) = open(owned: true);
        await container.read(userCacheProvider.notifier).preload([agent]);
        expect(container.read(userCacheProvider)[agent]?.ownerPubkey, _author);
        final r = await read(container, rootId);
        expect(r.content, 'original');
        expect(r.unconfirmed, isTrue);
      });
    }
  }

  test("the post list and the thread both apply an attributed author's edit "
      'with nothing cached', () async {
    // The relay signed the post for the [_second] key, which then edits it.
    // The edit counts only once the relay's signing key is known.
    final root = _event(
      9,
      10,
      content: 'original',
      tags: [
        ['actor', derivePublicKeyHex(_second)],
      ],
    );
    final edit = _signedAs(40003, 30, _second, [
      ['e', root.id],
    ], 'updated');
    final session = _Session((f) {
      if (f.ids != null) return [root];
      final thread = f.tags.containsKey('#e');
      return _window(f, thread ? [] : [root], thread: thread, aux: [edit]);
    });
    final c = _container(session);
    addTearDown(c.dispose);
    final posts = await c.read(forumPostsProvider(_channel).future);
    final thread = await c.read(
      forumThreadProvider((channelId: _channel, eventId: root.id)).future,
    );
    expect(thread.post.content, 'updated');
    expect(posts.posts.single.content, 'updated');
    expect(posts.hasUnconfirmedHistory, isFalse);
  });

  test("a verified owner's edit on a served page stays applied after the "
      'reader falls back and the refresh fails', () async {
    final agent = derivePublicKeyHex(_second);
    final root = _signedAs(9, 10, _second, [], 'original');
    final edit = _event(
      40003,
      30,
      content: 'updated',
      tags: [
        ['e', root.id],
      ],
    );
    var windows = true;
    final session = _Session((f) {
      if (windows) return _window(f, [root], aux: [edit]);
      // The relay stops serving channel windows, and the standard-filter
      // scan that replaces them fails too.
      if (f.extensions.isNotEmpty) throw RelayException(404, 'unsupported');
      throw RelayException(503, 'unavailable');
    })..profiles.add(_ownedProfile());
    final c = _container(session);
    addTearDown(c.dispose);
    await c.read(userCacheProvider.notifier).preload([agent]);
    final provider = forumPostsProvider(_channel);
    expect((await c.read(provider.future)).posts.single.content, 'updated');
    windows = false;
    await c.read(provider.notifier).refresh();
    final after = await c.read(provider.future);
    expect(after.refreshError, isNotNull);
    expect(after.posts.single.content, 'updated');
  });

  test("a fallback reread drops a verified owner's edit from the rows it "
      'reads and keeps it on older served rows', () async {
    final agent = derivePublicKeyHex(_second);
    final head = _signedAs(9, 100, _second, [], 'head original');
    final older = _signedAs(9, 10, _second, [], 'older original');
    NostrEvent editOf(NostrEvent target, String content) => _event(
      40003,
      200,
      content: content,
      tags: [
        ['e', target.id],
      ],
    );
    final headEdit = editOf(head, 'head updated');
    final olderEdit = editOf(older, 'older updated');
    var windows = true;
    final session = _Session((f) {
      if (windows) {
        return f.until == null
            ? _window(f, [head], aux: [headEdit], next: head)
            : _window(f, [older], aux: [olderEdit]);
      }
      // The relay stops serving channel windows. The standard-filter scan
      // that replaces them reads the head post and then only replies, so it
      // never reaches the older post.
      if (f.extensions.isNotEmpty) throw RelayException(404, 'unsupported');
      if (f.tags.containsKey('#e')) {
        return f.until == null && f.tags['#e']!.contains(head.id)
            ? [headEdit]
            : [];
      }
      final until = f.until;
      return [
        if (until == null) head,
        _event(9, (until ?? 100) - 1, parent: head.id),
      ];
    })..profiles.add(_ownedProfile());
    final c = _container(session);
    addTearDown(c.dispose);
    await c.read(userCacheProvider.notifier).preload([agent]);
    final provider = forumPostsProvider(_channel);
    await c.read(provider.future);
    await c.read(provider.notifier).loadMore();
    final served = await c.read(provider.future);
    expect(served.posts.map((post) => post.content), [
      'head updated',
      'older updated',
    ]);
    expect(served.hasUnconfirmedHistory, isFalse);

    windows = false;
    await c.read(provider.notifier).refresh();
    final after = await c.read(provider.future);
    expect(after.refreshError, isNull);
    // The reread post takes the fallback rule: the owner's edit is not
    // signed by the post's signer, so it is left out and flagged.
    expect(after.posts.map((post) => post.content), [
      'head original',
      'older updated',
    ]);
    expect(after.hasUnconfirmedHistory, isTrue);
  });

  test("a head refresh retries the relay key an older post's edit still "
      'needs', () async {
    final head = _event(9, 100, content: 'head');
    // The relay signed the older post for the [_second] key, which then
    // edits it. The edit counts only once the relay's signing key is known.
    final older = _event(
      9,
      10,
      content: 'older original',
      tags: [
        ['actor', derivePublicKeyHex(_second)],
      ],
    );
    final edit = _signedAs(40003, 30, _second, [
      ['e', older.id],
    ], 'older updated');
    final session = _Session(
      (f) => f.until == null
          ? _window(f, [head], next: head)
          : _window(f, [older], aux: [edit]),
    );
    var fail = true;
    final c = _container(
      session,
      relayAuthor: () async =>
          fail ? throw StateError('relay information unavailable') : _author,
    );
    addTearDown(c.dispose);
    final provider = forumPostsProvider(_channel);
    await c.read(provider.future);
    await c.read(provider.notifier).loadMore();
    await pumpEventQueue();
    expect((await c.read(provider.future)).posts.map((post) => post.content), [
      'head',
      'older original',
    ]);

    // The refreshed head page holds no edit that needs the key.
    fail = false;
    await c.read(provider.notifier).refresh();
    await pumpEventQueue();
    final after = await c.read(provider.future);
    expect(after.posts.map((post) => post.content), ['head', 'older updated']);
    expect(after.refreshError, isNull);
    expect(after.hasUnconfirmedHistory, isFalse);
  });

  test('the post list stops asking for the relay key once no loaded edit '
      'needs it', () async {
    // The relay signed the post for the [_second] key, which then edits it.
    final root = _event(
      9,
      100,
      content: 'original',
      tags: [
        ['actor', derivePublicKeyHex(_second)],
      ],
    );
    final edit = _signedAs(40003, 130, _second, [
      ['e', root.id],
    ], 'updated');
    var windows = true;
    final session = _Session((f) {
      if (windows) return _window(f, [root], aux: [edit]);
      // The relay stops serving channel windows. The standard-filter read
      // fetches the post again and leaves out the edit, which the post's
      // signer did not sign.
      if (f.extensions.isNotEmpty) throw RelayException(404, 'unsupported');
      if (f.tags.containsKey('#e')) {
        return f.until == null && f.tags['#e']!.contains(root.id) ? [edit] : [];
      }
      final until = f.until;
      return [
        if (until == null) root,
        _event(9, (until ?? 100) - 1, parent: root.id),
      ];
    });
    // The relay's information never includes its signing key.
    var lookups = 0;
    final c = _container(
      session,
      relayAuthor: () async {
        lookups++;
        return null;
      },
    );
    addTearDown(c.dispose);
    final provider = forumPostsProvider(_channel);
    Future<void> refresh() async {
      await c.read(provider.notifier).refresh();
      await pumpEventQueue();
    }

    await c.read(provider.future);
    await pumpEventQueue();
    final first = lookups;
    expect(first, greaterThan(0));
    // While the edit waits for the key, each page read asks again.
    await refresh();
    await refresh();
    expect(lookups, greaterThan(first));
    expect((await c.read(provider.future)).posts.single.content, 'original');

    windows = false;
    await refresh();
    final after = await c.read(provider.future);
    expect(after.refreshError, isNull);
    expect(after.posts.single.content, 'original');
    expect(after.hasUnconfirmedHistory, isTrue);
    // No loaded edit needs the key any more, so later reads leave the
    // relay's information alone.
    final settled = lookups;
    await refresh();
    await refresh();
    await refresh();
    expect(lookups, settled);
  });

  test("the post list follows the relay's current signing key", () async {
    final root = _event(
      9,
      10,
      content: 'original',
      tags: [
        ['actor', derivePublicKeyHex(_second)],
      ],
    );
    final edit = _signedAs(40003, 30, _second, [
      ['e', root.id],
    ], 'updated');
    final session = _Session((f) => _window(f, [root], aux: [edit]));
    // The key learned first did not sign the post, so the post is not
    // recognized as relay-signed.
    var key = derivePublicKeyHex(_second);
    final c = _container(session, relayAuthor: () async => key);
    addTearDown(c.dispose);
    final provider = forumPostsProvider(_channel);
    await c.read(provider.future);
    await pumpEventQueue();
    expect((await c.read(provider.future)).posts.single.content, 'original');

    key = _author;
    // The relay now reports a different key, as after a reconnect.
    c.invalidate(relayAuthorProvider(_relay));
    await c.read(relayAuthorProvider(_relay).future);
    await pumpEventQueue();
    expect((await c.read(provider.future)).posts.single.content, 'updated');
    // The list was not read again for the new key.
    expect(session.filters.where((f) => f.until == null).length, 1);
  });

  test(
    'HTTPS thread applies a reply edit that also names the root to the reply only',
    () async {
      final root = _event(9, 1, content: 'original root');
      final reply = _event(
        45003,
        10,
        parent: root.id,
        content: 'original reply',
      );
      final edit = _event(
        40003,
        30,
        content: 'replacement',
        tags: [
          ['e', reply.id],
          ['e', root.id],
        ],
      );
      final session = _Session(
        (f) => f.ids != null
            ? [root]
            : _window(f, [reply], thread: true, aux: [edit]),
      );
      final c = _container(session);
      addTearDown(c.dispose);
      final r = await c.read(
        forumThreadProvider((channelId: _channel, eventId: root.id)).future,
      );
      expect(r.replies.single.content, 'replacement');
      expect(r.post.content, 'original root');
      expect(r.hasUnconfirmedHistory, isFalse);
      expect(r.refreshError, isNull);
    },
  );

  for (final kind in [5, 9005, 40003]) {
    test('HTTP thread applies author-signed auxiliary kind $kind', () async {
      final root = _event(9, 1);
      final reply = _event(
        45003,
        10,
        parent: root.id,
        content: 'original reply',
      );
      final effect = _event(
        kind,
        20,
        tags: [
          ['e', reply.id],
        ],
        content: 'updated',
      );
      final session = _Session(
        (f) => f.ids != null
            ? [root]
            : _window(f, [reply], thread: true, aux: [effect]),
      );
      final c = _container(session, relayUrl: 'http://relay.example');
      addTearDown(c.dispose);
      final r = await c.read(
        forumThreadProvider((channelId: _channel, eventId: root.id)).future,
      );
      if (kind == 40003) {
        expect(r.replies.single.content, 'updated');
      } else {
        expect(r.replies, isEmpty);
      }
      expect(r.hasUnconfirmedHistory, isFalse);
      expect(r.isIncomplete, isFalse);
    });
  }

  test('HTTP thread excludes a foreign deletion of an author edit', () async {
    final root = _event(9, 1);
    final reply = _event(45003, 10, parent: root.id, content: 'original reply');
    final edit = _event(
      40003,
      20,
      tags: [
        ['e', reply.id],
      ],
      content: 'updated',
    );
    final deletion = _signedAs(5, 30, _second, [
      ['e', edit.id],
    ], '');
    final session = _Session(
      (f) => f.ids != null
          ? [root]
          : _window(f, [reply], thread: true, aux: [edit, deletion]),
    );
    final c = _container(session, relayUrl: 'http://relay.example');
    addTearDown(c.dispose);
    final r = await c.read(
      forumThreadProvider((channelId: _channel, eventId: root.id)).future,
    );
    expect(r.replies.single.content, 'updated');
    expect(r.hasUnconfirmedHistory, isTrue);
    expect(r.refreshError, isNull);
  });

  for (final relayUrl in [_relay, 'http://relay.example']) {
    for (final part in ['root', 'row', 'aux', 'bounds']) {
      test(
        '$relayUrl thread rejects invalid $part signatures without downgrade',
        () async {
          final root = _event(9, 1);
          final reply = _event(45003, 10, parent: root.id);
          final edit = _event(
            40003,
            20,
            tags: [
              ['e', reply.id],
            ],
          );
          NostrEvent corrupt(NostrEvent e) =>
              NostrEvent.fromJson({...e.toJson(), 'sig': '0' * 128});
          final session = _Session(
            (f) => f.ids != null
                ? [part == 'root' ? corrupt(root) : root]
                : _window(
                    f,
                    [part == 'row' ? corrupt(reply) : reply],
                    thread: true,
                    aux: [part == 'aux' ? corrupt(edit) : edit],
                    corruptSignature: part == 'bounds',
                  ),
          );
          final c = _container(session, relayUrl: relayUrl);
          addTearDown(c.dispose);
          await expectLater(
            c.read(
              forumThreadProvider((
                channelId: _channel,
                eventId: root.id,
              )).future,
            ),
            throwsA(isA<FormatException>()),
          );
          expect(
            session.filters
                .where((f) => f.ids == null)
                .every((f) => f.extensions['thread_window'] == true),
            isTrue,
          );
        },
      );
    }
  }

  for (final http in [false, true]) {
    for (final valid in [false, true]) {
      test(
        '${http ? 'HTTP posts' : 'legacy fallback'} ${valid ? 'accepts signed' : 'rejects unsigned'} rows using standard filters',
        () async {
          final original = _event(9, 10, content: 'verified post');
          final row = valid
              ? original
              : NostrEvent.fromJson({...original.toJson(), 'sig': '0' * 128});
          final session = _Session((f) {
            if (f.extensions.isNotEmpty || f.tags.containsKey('#e')) return [];
            return [row];
          });
          final c = _container(
            session,
            relayUrl: http ? 'http://relay.example' : _relay,
          );
          addTearDown(c.dispose);
          final future = c.read(forumPostsProvider(_channel).future);
          if (valid) {
            final r = await future;
            expect(r.posts.single.content, 'verified post');
            expect(r.hasUnconfirmedContinuation, isTrue);
            expect(r.hasUnconfirmedHistory, isTrue);
          } else {
            await expectLater(future, throwsA(isA<FormatException>()));
          }
          if (http) {
            expect(session.filters.every((f) => f.extensions.isEmpty), isTrue);
          }
          expect(
            session.filters.any(
              (f) => f.extensions.isEmpty && !f.tags.containsKey('#e'),
            ),
            isTrue,
          );
        },
      );
    }
  }

  test(
    'HTTPS channel uses authenticated transport for row provenance',
    () async {
      final original = _event(9, 10, content: 'relay-served post');
      final row = NostrEvent.fromJson({...original.toJson(), 'sig': '0' * 128});
      final session = _Session((f) => _window(f, [row]));
      final c = _container(session);
      addTearDown(c.dispose);
      final r = await c.read(forumPostsProvider(_channel).future);
      expect(r.posts.single.content, 'relay-served post');
      expect(session.filters.single.extensions['top_level'], isTrue);
    },
  );

  for (final http in [false, true]) {
    test(
      '${http ? 'HTTP' : 'HTTPS'} thread resolves signed out-of-page ancestry and excludes references',
      () async {
        final root = _event(9, 1);
        final parent = _event(9, 10, parent: root.id);
        final nested = _event(45003, 20, parent: parent.id, root: root.id);
        final quote = _event(
          9,
          30,
          tags: [
            ['q', root.id],
          ],
        );
        final mention = _event(
          9,
          40,
          tags: [
            ['e', root.id, '', 'mention'],
          ],
        );
        final session = _Session((f) {
          if (f.ids != null) {
            return [root, parent].where((e) => f.ids!.contains(e.id)).toList();
          }
          return _window(f, [mention, quote, nested], thread: true);
        });
        final c = _container(
          session,
          relayUrl: http ? 'http://relay.example' : _relay,
        );
        addTearDown(c.dispose);
        final r = await c.read(
          forumThreadProvider((channelId: _channel, eventId: root.id)).future,
        );
        expect(r.replies.single.eventId, nested.id);
        expect(r.unresolvedReplies, 2);
        expect(r.isIncomplete, isTrue);
        expect(
          session.filters.any((f) => f.ids?.contains(parent.id) == true),
          isTrue,
        );
      },
    );
  }

  test(
    'an exhausted head refresh makes an old continuation error obsolete',
    () async {
      final head = _event(9, 10);
      var exhausted = false;
      final session = _Session((f) {
        if (f.until != null) throw RelayException(500, 'older page failed');
        return _window(f, [head], next: exhausted ? null : head);
      });
      final c = _container(session);
      addTearDown(c.dispose);
      final p = forumPostsProvider(_channel);
      await c.read(p.future);
      await c.read(p.notifier).loadMore();
      expect(c.read(p).requireValue.loadMoreError, isNotNull);
      exhausted = true;
      await c.read(p.notifier).refresh();
      expect(c.read(p).requireValue.loadMoreError, isNull);
      expect(c.read(p).requireValue.hasMore, isFalse);
    },
  );

  test(
    'HTTP thread retains per-page deletion authority while older replies load',
    () async {
      final root = _event(9, 1);
      final head = _event(45003, 100, parent: root.id, content: 'new reply');
      final older = _signedAs(45003, 50, _second, [
        ['e', root.id, '', 'reply'],
      ], 'older reply');
      final deletion = _event(
        5,
        200,
        tags: [
          ['e', head.id],
          ['e', older.id],
        ],
      );
      final session = _Session((f) {
        if (f.ids != null) return [root];
        return f.until == null
            ? _window(f, [head], next: head, thread: true, aux: [deletion])
            : _window(f, [older], thread: true, aux: [deletion]);
      });
      final c = _container(session, relayUrl: 'http://relay.example');
      addTearDown(c.dispose);
      final p = forumThreadProvider((channelId: _channel, eventId: root.id));
      expect((await c.read(p.future)).replies, isEmpty);
      await c.read(p.notifier).loadMore();
      final r = c.read(p).requireValue;
      expect(r.replies.map((reply) => reply.eventId), [older.id]);
      expect(r.hasUnconfirmedHistory, isTrue);
      expect(r.refreshError, isNull);
    },
  );

  for (final kind in [40003, 5, 9005]) {
    test(
      'HTTP thread preserves its root for unverified auxiliary kind $kind without reply rows',
      () async {
        final root = _event(9, 1, content: 'original root');
        final effect = _signedAs(kind, 10, _second, [
          ['e', root.id],
        ], 'replacement');
        final session = _Session(
          (f) => f.ids != null
              ? [root]
              : _window(f, [], thread: true, aux: [effect]),
        );
        final c = _container(session, relayUrl: 'http://relay.example');
        addTearDown(c.dispose);
        final r = await c.read(
          forumThreadProvider((channelId: _channel, eventId: root.id)).future,
        );
        expect(r.post.content, 'original root');
        expect(r.hasUnconfirmedHistory, isTrue);
        expect(r.refreshError, isNull);
      },
    );
  }

  for (final http in [false, true]) {
    test(
      '${http ? 'HTTP posts' : 'legacy fallback'} reuse root classification for replies and references',
      () async {
        final root = _event(9, 1);
        final agent = _event(40002, 2);
        final mobile = _event(45001, 3);
        final reply = _event(9, 4, parent: root.id);
        final nested = _event(40002, 5, parent: reply.id, root: root.id);
        final quote = _event(
          9,
          6,
          tags: [
            ['q', root.id],
          ],
        );
        final mention = _event(
          40002,
          7,
          tags: [
            ['e', root.id, '', 'mention'],
          ],
        );
        final session = _Session((f) {
          if (f.extensions.isNotEmpty || f.tags.containsKey('#e')) return [];
          return [mention, quote, nested, reply, mobile, agent, root];
        });
        final c = _container(
          session,
          relayUrl: http ? 'http://relay.example' : _relay,
        );
        addTearDown(c.dispose);
        final r = await c.read(forumPostsProvider(_channel).future);
        expect(r.posts.map((p) => p.eventId), [
          mention.id,
          quote.id,
          mobile.id,
          agent.id,
          root.id,
        ]);
        expect(r.hasUnconfirmedContinuation, isTrue);
      },
    );
  }
}
