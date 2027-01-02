import 'package:buzz/shared/drafts/compose_drafts_provider.dart';
import 'package:buzz/shared/drafts/draft_attachments.dart';
import 'package:buzz/shared/relay/relay.dart';
import 'package:buzz/shared/theme/theme_provider.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FixedRelayConfigNotifier extends RelayConfigNotifier {
  final RelayConfig _config;
  _FixedRelayConfigNotifier(this._config);

  @override
  RelayConfig build() => _config;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<ProviderContainer> containerWithPrefs({
    String relayUrl = 'https://relay-a.example',
    String? pubkey = 'pk_a',
  }) async {
    final prefs = await SharedPreferences.getInstance();
    final container = ProviderContainer(
      overrides: [
        savedPrefsProvider.overrideWithValue(prefs),
        relayConfigProvider.overrideWith(
          () => _FixedRelayConfigNotifier(RelayConfig(baseUrl: relayUrl)),
        ),
        myPubkeyProvider.overrideWithValue(pubkey),
      ],
    );
    addTearDown(container.dispose);
    return container;
  }

  test(
    'Solo Retry retires its original attachment across restart and preserves the next draft',
    () async {
      SharedPreferences.setMockInitialValues({});
      final container = await containerWithPrefs();
      final drafts = container.read(composeDraftsProvider.notifier);
      const key = 'new-solo';
      void stage(String leaf) => drafts.save(
        key: key,
        channelId: key,
        text: 'same caption',
        attachments: [
          DraftAttachment(
            kind: DraftAttachmentKind.image,
            name: 'photo.png',
            leaf: leaf,
          ),
        ],
      );
      stage('a' * 32);
      final original = drafts.draftFor(key)!.fingerprint;
      final finish = drafts.beginUpload(key)!;
      stage('b' * 32);
      expect(await finish(false), isTrue);
      final restarted = await containerWithPrefs();
      final store = restarted.read(composeDraftsProvider.notifier);
      expect(restarted.read(composeDraftsProvider), hasLength(2));
      expect(await store.retireSoloDraft(original), isTrue);
      expect(
        restarted.read(composeDraftsProvider).single.attachments.single.leaf,
        'b' * 32,
      );
      expect(await store.retireSoloDraft(original), isTrue);
      expect(store.draftFor(key), isNotNull);
      const note = DraftAttachment(
        kind: DraftAttachmentKind.voiceNote,
        name: 'note',
        mime: 'audio/mp4',
        duration: Duration(seconds: 1),
        waveform: [0.4],
      );
      store.save(
        key: 'other',
        channelId: 'other',
        text: '',
        attachments: [note],
      );
      final digest = store.draftFor('other')!.fingerprint;
      await store.pendingWrite;
      final loaded = (await containerWithPrefs()).read(
        composeDraftsProvider.notifier,
      );
      expect(loaded.draftFor('other')!.fingerprint, digest);
      expect(await loaded.retireSoloDraft(digest), isTrue);
      expect(loaded.draftFor('other'), isNull);
      store.remove('other');
      expect(
        await store.retireSoloDraft(store.draftFor(key)!.fingerprint),
        isTrue,
      );
      expect(restarted.read(composeDraftsProvider), isEmpty);
    },
  );

  test('late delivery clears only the submitted draft', () async {
    SharedPreferences.setMockInitialValues({});
    final container = await containerWithPrefs();
    final drafts = container.read(composeDraftsProvider.notifier);
    void save(String text) => drafts.save(key: 'c', channelId: 'c', text: text);
    save('submitted');
    final firstDelivery = drafts.cleanupAfterSend('c');
    save('next draft');
    firstDelivery();
    expect(drafts.textFor('c'), 'next draft');
    drafts.cleanupAfterSend('c')();
    expect(drafts.textFor('c'), isNull);
  });
  test(
    'an invite-joined community keeps its drafts after origin canonicalization',
    () async {
      // Written by a build that stored the invite link's wss:// origin
      // verbatim; RelayConfig now canonicalizes that to https://, so the key
      // the app computes no longer matches the key on disk.
      const legacyKey = 'compose_drafts_v1:wss://relay-a.example:pk_a';
      const canonicalKey = 'compose_drafts_v1:https://relay-a.example:pk_a';
      SharedPreferences.setMockInitialValues({
        legacyKey:
            '[{"key":"ch1","channel_id":"ch1","text":"unsent work",'
            '"updated_at":1700000000}]',
      });

      final container = await containerWithPrefs(
        relayUrl: 'wss://relay-a.example',
      );

      final drafts = container.read(composeDraftsProvider);
      expect(drafts, hasLength(1), reason: 'draft survives the upgrade');
      expect(drafts.single.text, 'unsent work');

      await Future<void>.delayed(Duration.zero);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(canonicalKey), isNotNull);
      expect(prefs.getString(legacyKey), isNull);
    },
  );

  test('label-keyed bindings migrate in one longest-match pass', () {
    final scout = 'a' * 64;
    final marie = 'b' * 64;
    ComposeDraft read(String text, Object? keys) => ComposeDraft.fromJson({
      'key': 'ch1',
      'channel_id': 'ch1',
      'text': text,
      'mention_keys': keys,
      'updated_at': 1,
    })!;
    ComposeDraftMention bound(int start, int end, String key) =>
        ComposeDraftMention(start: start, end: end, pubkey: key, legacy: true);

    for (final (text, keys, mentions) in [
      // The shorter label never takes the longer label's occurrence.
      (
        '@Scout @Scout Marie',
        {'Scout': scout, 'Scout Marie': marie},
        [bound(0, 6, scout), bound(7, 19, marie)],
      ),
      (
        '@Scout Marie and @scout',
        {'Scout Marie': marie, 'Scout': scout},
        [bound(0, 12, marie), bound(17, 23, scout)],
      ),
      // Review of #9699: backticks read as spaces, as the old saver read
      // them, so a label inside code keeps its key. The composer holds the
      // binding dormant while the code is there.
      ('`@Scout` now', {'Scout': scout}, [bound(1, 7, scout)]),
      (
        '`@Scout` and @Scout',
        {'Scout': scout},
        [bound(1, 7, scout), bound(13, 19, scout)],
      ),
      ('`@Scout now`', {'Scout': scout}, [bound(1, 7, scout)]),
      ('`ping @Scout now`', {'Scout': scout}, [bound(6, 12, scout)]),
      ('```\n@Scout\n```', {'Scout': scout}, [bound(4, 10, scout)]),
      ('```@Scout\n```', {'Scout': scout}, [bound(3, 9, scout)]),
      // The longest label still wins inside the backticks.
      (
        '`@Scout Marie`',
        {'Scout': scout, 'Scout Marie': marie},
        [bound(1, 13, marie)],
      ),
      // An unclosed backtick is not code. The label's key is read here all
      // the same; the composer drops it when it takes the draft, since the
      // old send notified nobody after a backtick (exact_mention_tests).
      ('`@Scout hi', {'Scout': scout}, [bound(1, 7, scout)]),
      // A label no longer in the text binds nothing.
      ('hello', {'Scout': scout}, <ComposeDraftMention>[]),
    ]) {
      final draft = read(text, keys);
      expect(draft.mentionsInvalid, isFalse, reason: text);
      expect(draft.mentions, mentions, reason: text);
      // The migrated record is saved as positions, still marked until the
      // composer has read the roster.
      expect(
        ComposeDraft.fromJson(draft.toJson())!.mentions,
        mentions,
        reason: text,
      );
    }

    // Labels that differ only by case never said which key was meant.
    for (final keys in <Object?>[
      {'Scout': scout, 'scout': marie},
      {'Scout': 'not-a-key'},
      {'': scout},
      'Scout',
    ]) {
      final draft = read('@Scout', keys);
      expect(draft.mentionsInvalid, isTrue, reason: '$keys');
      expect(draft.mentions, isEmpty);
    }
  });

  test('a draft keeps who it named quietly once their chip is gone', () {
    final mary = 'a' * 64;
    final ann = 'c' * 64;
    const text = 'cc @Mary @Ann, @Mary and @Annie';
    final draft = ComposeDraft(
      key: 'ch1',
      channelId: 'ch1',
      threadHeadId: null,
      text: text,
      updatedAt: 1,
      mentions: [
        ComposeDraftMention(start: 3, end: 8, pubkey: mary, quiet: true),
      ],
      quietKeys: [(key: mary, name: 'Mary'), (key: ann, name: 'Ann')],
    );
    final json = draft.toJson();
    // Their typed names notify nobody here, so they are saved dotted as a
    // chip is, and a build that ignores `quiet_keys` binds neither. Annie
    // is another name.
    expect(json['text'], 'cc @.Mary @.Ann, @.Mary and @Annie');
    // Mary's quiet binding already names her.
    expect(json['quiet_keys'], [
      {'key': ann, 'name': 'Ann'},
    ]);
    final read = ComposeDraft.fromJson(json)!;
    expect(read.text, text);
    expect(read.quietKeys, draft.quietKeys);
    // An entry that is no key and name is skipped, and a draft without any
    // has none: its dotted name stays as saved and notifies nobody.
    expect(
      ComposeDraft.fromJson({
        ...json,
        'quiet_keys': [
          {'key': ann, 'name': 'Ann'},
          ann,
          {'key': ann.toUpperCase(), 'name': 'Ann'},
          {'key': ann},
          7,
        ],
      })!.quietKeys,
      draft.quietKeys,
    );
    final unnamed = ComposeDraft.fromJson({...json, 'quiet_keys': 'Ann'})!;
    expect(unnamed.quietKeys, [(key: mary, name: 'Mary')]);
    expect(unnamed.text, 'cc @Mary @.Ann, @Mary and @Annie');
    final plain = ComposeDraft(
      key: 'ch1',
      channelId: 'ch1',
      threadHeadId: null,
      text: 'hi',
      updatedAt: 1,
    ).toJson();
    expect(plain.containsKey('quiet_keys'), isFalse);
  });

  test('quiet names are saved apart and as picked', () {
    final mary = 'a' * 64;
    final ned = 'b' * 64;
    ComposeDraft? read(String text, Map<String, Object?> mentions) =>
        ComposeDraft.fromJson({
          'key': 'ch1',
          'channel_id': 'ch1',
          'text': text,
          'updated_at': 1,
          ...mentions,
        });
    final draft = ComposeDraft(
      key: 'ch1',
      channelId: 'ch1',
      threadHeadId: null,
      text: 'cc @Mary @Ned',
      updatedAt: 1,
      mentions: [
        ComposeDraftMention(start: 3, end: 8, pubkey: mary, quiet: true),
        ComposeDraftMention(start: 9, end: 13, pubkey: ned),
      ],
    );
    final json = draft.toJson();
    // A build that predates quiet names reads only `text` and `mentions`: it
    // shows `@.Mary` as text and notifies only Ned.
    expect(json['text'], 'cc @.Mary @Ned');
    expect(json['mentions'], [
      {'start': 10, 'end': 14, 'pubkey': ned},
    ]);
    expect(json['quiet_mentions'], [
      {'start': 3, 'end': 9, 'pubkey': mary, 'quiet': true},
    ]);
    final restored = ComposeDraft.fromJson(json)!;
    expect(restored.text, draft.text);
    expect(restored.mentions, draft.mentions);

    // Every name inside a quiet label is dotted too, so a build that
    // predates quiet names reads no typed `@Bob` in `Sam @Bob` to notify.
    final sam = 'e' * 64;
    final label = ComposeDraft(
      key: 'ch1',
      channelId: 'ch1',
      threadHeadId: null,
      text: 'hi @Sam @Bob @Ned',
      updatedAt: 1,
      mentions: [
        ComposeDraftMention(start: 3, end: 12, pubkey: sam, quiet: true),
        ComposeDraftMention(start: 13, end: 17, pubkey: ned),
      ],
    );
    final labelJson = label.toJson();
    expect(labelJson['text'], 'hi @.Sam @.Bob @Ned');
    expect(labelJson['mentions'], [
      {'start': 15, 'end': 19, 'pubkey': ned},
    ]);
    expect(labelJson['quiet_mentions'], [
      {'start': 3, 'end': 14, 'pubkey': sam, 'quiet': true},
    ]);
    expect(ComposeDraft.fromJson(labelJson)!.text, label.text);
    expect(ComposeDraft.fromJson(labelJson)!.mentions, label.mentions);
    // A label saved with only its first dot, as an earlier build of this
    // change wrote it, still reads back whole.
    final firstDotOnly = read('hi @.Sam @Bob', {
      'quiet_mentions': [
        {'start': 3, 'end': 13, 'pubkey': sam},
      ],
    })!;
    expect(firstDotOnly.text, 'hi @Sam @Bob');
    expect(firstDotOnly.mentions, [
      ComposeDraftMention(start: 3, end: 12, pubkey: sam, quiet: true),
    ]);

    // Many quiet names round-trip, each dot placed and removed in turn.
    final many = ComposeDraft(
      key: 'ch1',
      channelId: 'ch1',
      threadHeadId: null,
      text: List.filled(512, '@Mary').join(' '),
      updatedAt: 1,
      mentions: [
        for (var i = 0; i < 512; i++)
          ComposeDraftMention(
            start: i * 6,
            end: i * 6 + 5,
            pubkey: mary,
            quiet: true,
          ),
      ],
    );
    final manyJson = many.toJson();
    expect(manyJson['text'], List.filled(512, '@.Mary').join(' '));
    expect(ComposeDraft.fromJson(manyJson)!.mentions, many.mentions);

    final undotted = {'start': 3, 'end': 8, 'pubkey': mary};
    for (final (text, bindings) in <(String, Map<String, Object?>)>[
      ('cc @.Mary @Ned', {'mentions': <Object>[], 'quiet_mentions': 'Mary'}),
      (
        'cc @.Mary @Ned',
        {
          'mentions': <Object>[],
          'quiet_mentions': [
            {'start': 3, 'end': 6, 'pubkey': mary},
          ],
        },
      ),
      // Saved without its dot, as an older build of this change wrote it.
      (
        'cc @Mary @Ned',
        {
          'mentions': <Object>[],
          'quiet_mentions': [undotted],
        },
      ),
      // Marked quiet among the recipients: still no dot to drop, so `@Mary`
      // never reads `@ary`.
      (
        'cc @Mary @Ned',
        {
          'mentions': [
            {...undotted, 'quiet': true},
          ],
        },
      ),
      (
        'cc @. @Ned',
        {
          'mentions': <Object>[],
          'quiet_mentions': [
            {'start': 3, 'end': 5, 'pubkey': mary},
          ],
        },
      ),
    ]) {
      final restored = read(text, bindings);
      expect(restored!.mentionsInvalid, isTrue, reason: '$bindings');
      expect(restored.mentions, isEmpty);
      // The dot stays, so the text still notifies nobody.
      expect(restored.text, text);
    }
  });

  test('composeDraftKey separates channel and thread composers', () {
    expect(composeDraftKey('ch1'), 'ch1');
    expect(composeDraftKey('ch1', threadHeadId: 't1'), 'ch1:t1');
  });

  test('save adds a draft and textFor returns it', () async {
    SharedPreferences.setMockInitialValues({});
    final container = await containerWithPrefs();
    final notifier = container.read(composeDraftsProvider.notifier);

    notifier.save(key: 'ch1', channelId: 'ch1', text: 'hello there');

    final drafts = container.read(composeDraftsProvider);
    expect(drafts, hasLength(1));
    expect(drafts.single.text, 'hello there');
    expect(notifier.textFor('ch1'), 'hello there');
  });

  test('empty text removes the draft', () async {
    SharedPreferences.setMockInitialValues({});
    final container = await containerWithPrefs();
    final notifier = container.read(composeDraftsProvider.notifier);

    notifier.save(key: 'ch1', channelId: 'ch1', text: 'hello');
    notifier.save(key: 'ch1', channelId: 'ch1', text: '   ');

    expect(container.read(composeDraftsProvider), isEmpty);
  });

  test('drafts persist across container restarts', () async {
    SharedPreferences.setMockInitialValues({});
    final first = await containerWithPrefs();
    first
        .read(composeDraftsProvider.notifier)
        .save(key: 'ch1:t1', channelId: 'ch1', threadHeadId: 't1', text: 'wip');

    final second = await containerWithPrefs();
    final restored = second.read(composeDraftsProvider);
    expect(restored, hasLength(1));
    expect(restored.single.channelId, 'ch1');
    expect(restored.single.threadHeadId, 't1');
    expect(restored.single.text, 'wip');
  });

  test('remove deletes by key', () async {
    SharedPreferences.setMockInitialValues({});
    final container = await containerWithPrefs();
    final notifier = container.read(composeDraftsProvider.notifier);

    notifier.save(key: 'ch1', channelId: 'ch1', text: 'hello');
    notifier.remove('ch1');

    expect(container.read(composeDraftsProvider), isEmpty);
  });

  test('malformed persisted json is ignored', () async {
    SharedPreferences.setMockInitialValues({
      'compose_drafts_v1:https://relay-a.example:pk_a': '{not valid',
    });
    final container = await containerWithPrefs();
    expect(container.read(composeDraftsProvider), isEmpty);
  });

  test('drafts are isolated per community', () async {
    SharedPreferences.setMockInitialValues({});
    final communityA = await containerWithPrefs(
      relayUrl: 'https://relay-a.example',
    );
    communityA
        .read(composeDraftsProvider.notifier)
        .save(key: 'ch1', channelId: 'ch1', text: 'secret from A');

    // Same channel id in another community must not see A's draft.
    final communityB = await containerWithPrefs(
      relayUrl: 'https://relay-b.example',
    );
    expect(communityB.read(composeDraftsProvider), isEmpty);
    expect(
      communityB.read(composeDraftsProvider.notifier).textFor('ch1'),
      isNull,
    );

    // A's own store is untouched.
    final communityAAgain = await containerWithPrefs(
      relayUrl: 'https://relay-a.example',
    );
    expect(
      communityAAgain.read(composeDraftsProvider.notifier).textFor('ch1'),
      'secret from A',
    );
  });

  test('drafts are isolated per account pubkey', () async {
    SharedPreferences.setMockInitialValues({});
    final accountA = await containerWithPrefs(pubkey: 'pk_a');
    accountA
        .read(composeDraftsProvider.notifier)
        .save(key: 'ch1', channelId: 'ch1', text: 'account A draft');

    // Same relay, different account: a colliding channel id must not
    // restore the other account's draft.
    final accountB = await containerWithPrefs(pubkey: 'pk_b');
    expect(accountB.read(composeDraftsProvider), isEmpty);
    expect(
      accountB.read(composeDraftsProvider.notifier).textFor('ch1'),
      isNull,
    );
  });

  test('in-place identity change rebuilds onto the new store', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final container = ProviderContainer(
      overrides: [
        savedPrefsProvider.overrideWithValue(prefs),
        // Real derivation path: myPubkeyProvider derives from the config's
        // nsec, so an in-place config change simulates an account/community
        // switch without restarting the container.
        relayConfigProvider.overrideWith(
          () => _FixedRelayConfigNotifier(
            const RelayConfig(baseUrl: 'https://relay-a.example'),
          ),
        ),
      ],
    );
    addTearDown(container.dispose);

    // Seed a draft for the initial identity (nsec-less config → 'anon').
    container
        .read(composeDraftsProvider.notifier)
        .save(key: 'ch1', channelId: 'ch1', text: 'first identity draft');
    expect(container.read(composeDraftsProvider), hasLength(1));

    // Switch community in place: the drafts provider must rebuild against
    // the new identity's (empty) store, not keep the old state.
    container
        .read(relayConfigProvider.notifier)
        .update(baseUrl: 'https://relay-b.example');
    expect(container.read(composeDraftsProvider), isEmpty);
    expect(
      container.read(composeDraftsProvider.notifier).textFor('ch1'),
      isNull,
    );

    // Switching back restores the original identity's draft.
    container
        .read(relayConfigProvider.notifier)
        .update(baseUrl: 'https://relay-a.example');
    expect(
      container.read(composeDraftsProvider.notifier).textFor('ch1'),
      'first identity draft',
    );
  });
}
