import 'package:buzz/features/channels/huddle_timeline.dart';
import 'package:buzz/features/channels/minimized_messages/claims.dart';
import 'package:buzz/features/channels/minimized_messages/grouping.dart';
import 'package:buzz/features/channels/minimized_messages/preference.dart';
import 'package:buzz/features/channels/timeline_message.dart';
import 'package:buzz/shared/relay/channel_event_order.dart';
import 'package:buzz/shared/relay/channel_window.dart';
import 'package:buzz/shared/relay/relay.dart';
import 'package:buzz/shared/theme/theme_provider.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

final _owner = 'a' * 64;
final _agent = 'b' * 64;
final _relay = ['relayed-from', _agent, 'trails'];
const _title = ['thread-title', '1'];
final _start = DateTime(2026, 5, 12, 12).millisecondsSinceEpoch ~/ 1000;
String _id(int n) => n.toRadixString(16).padLeft(64, '0');

NostrEvent _post(
  int n, {
  String? signer,
  int kind = 9,
  String? body,
  List<List<String>> tags = const [_title],
  int? time,
}) => NostrEvent(
  id: _id(n),
  pubkey: signer ?? _owner,
  kind: kind,
  createdAt: time ?? _start + n,
  content: body ?? 'Post $n',
  sig: '',
  tags: [
    ['h', 'trail'],
    ...tags,
  ],
);

FoldedTimeline _fold(
  List<NostrEvent> events, {
  MinimizedMode mode = MinimizedMode.gutter,
  Map<String, String> owners = const {},
  Set<String> unconfirmed = const {},
  TimelineFormatter? formatter,
  String? relayKey,
}) {
  final messages = (formatter ?? TimelineFormatter()).format(
    [...events]..sort(compareChannelTimelineEventsChronologically),
    agentOwners: owners,
    relayPubkey: relayKey,
  );
  return foldMinimizedRuns(
    groupMembershipTimelineEntries(buildVisibleMainTimelineEntries(messages)),
    verifiedOwners: owners,
    mode: mode,
    unconfirmed: unconfirmed,
  );
}

class _Relay extends RelayConfigNotifier {
  _Relay(this.url);
  final String url;
  @override
  RelayConfig build() => RelayConfig(baseUrl: url);
}

// Count reads of parent links and ordering keys, independent of machine speed.
class _CountedReply extends TimelineMessage {
  _CountedReply(int index, this.onParent, this.onTime)
    : super(
        id: _id(index),
        parentId: _id(index - 1),
        pubkey: 'user${index % 5}',
        createdAt: index ~/ 2,
        content: 'Reply',
      );

  final void Function() onParent;
  final void Function() onTime;

  @override
  String? get parentId {
    onParent();
    return super.parentId;
  }

  @override
  int get createdAt {
    onTime();
    return super.createdAt;
  }
}

void main() {
  test('Solo counts nested replies with linear work in both modes', () {
    const depth = 1024;
    var parents = 0, times = 0;
    final roots = TimelineFormatter().format([
      _post(0),
      _post(depth + 1),
      _post(depth + 2, tags: [_relay]),
      _post(depth + 3),
    ]);
    NostrEvent reply(int offset, String author, {int parent = 2}) => _post(
      depth + offset,
      signer: author,
      tags: [
        ['e', _id(depth + parent), '', 'reply'],
      ],
    );
    final messages = [
      ...roots,
      // Children can precede parents. Later input wins timestamp ties.
      for (var i = depth; i > 0; i--)
        _CountedReply(i, () => parents++, () => times++),
      ...TimelineFormatter().format([
        // Siblings are visited newest first. An older duplicate must
        // not displace its author, and a nested reply can promote one.
        reply(4, 'a' * 64),
        reply(5, 'b' * 64),
        reply(6, 'd' * 64),
        reply(7, 'd' * 64),
        reply(8, 'c' * 64),
        reply(9, 'c' * 64, parent: 6),
      ]),
    ];
    final entries = buildMainTimelineEntries(
      messages,
      flat: true,
      relaySummaries: {
        roots.last.id: const ChannelWindowThreadSummary(
          replyCount: 1,
          descendantCount: 8,
          lastReplyAt: 42,
          participantPubkeys: ['someone'],
          isCountPending: true,
        ),
      },
    );
    expect(parents, lessThanOrEqualTo(2 * depth));
    expect(times, lessThanOrEqualTo(4 * depth));
    expect(entries.map((e) => e.message), messages);
    final title = entries.first.summary!;
    expect(title.replyCount, depth);
    expect(title.lastReplyAt, depth ~/ 2);
    expect(title.participantPubkeys, ['user3', 'user2', 'user4']);
    expect(entries[1].summary, isNull);
    final relay = entries[2].summary!;
    expect(relay.replyCount, 6);
    expect(relay.lastReplyAt, _start + depth + 9);
    expect(relay.participantPubkeys, ['b' * 64, 'd' * 64, 'c' * 64]);
    expect(entries[3].summary!.replyCount, 8);
    expect(entries[3].summary!.isCountPending, isTrue);
    expect(entries.skip(4).every((entry) => entry.summary == null), isTrue);
    for (final mode in MinimizedMode.values) {
      final folded = foldMinimizedRuns(
        groupMembershipTimelineEntries(entries),
        mode: mode,
        verifiedOwners: {_agent: _owner},
      );
      expect(folded.marks, {
        roots.first.id,
        if (mode == MinimizedMode.rows) roots[1].id,
        roots.last.id,
      });
      expect(folded.rows.expand((group) => group), entries);
    }
  });

  test(
    'older pages, late notices, deletes and midnight preserve order and member lookup',
    () {
      final a = _post(1), b = _post(3, signer: _agent);
      final single = _fold([b]);
      expect(single.marks, {b.id});
      final unread = {b.id};
      final older = _fold([b, a]);
      expect(older.rows.single.map((e) => e.message.id), [a.id, b.id]);
      expect(older.slotById[unread.single], older.slotById[a.id]);
      expect(markKind(older.rows.single), MarkKind.title);
      for (final split in [
        _post(2, tags: []),
        _post(
          2,
          kind: 40099,
          body: '{"type":"member_joined","actor":"atlas","target":"fern"}',
        ),
      ]) {
        final late = _fold([a, b, split]);
        expect(late.rows.length, 3);
        expect(late.marks, {a.id, b.id});
        final removed = _fold([
          a,
          b,
          split,
          _post(
            4,
            kind: 5,
            tags: [
              ['e', split.id],
            ],
          ),
        ]);
        expect(removed.rows.single.length, 2);
      }
      final hidden = _post(
        2,
        kind: 40099,
        body: '{"type":"member_joined","actor":"fern","target":"fern"}',
      );
      expect(_fold([a, hidden, b]).rows.single.length, 2);
      final midnight = DateTime(2026, 5, 13).millisecondsSinceEpoch ~/ 1000;
      expect(
        _fold([
          _post(4, time: midnight - 1),
          _post(5, time: midnight),
        ]).rows.length,
        2,
      );
    },
  );

  test(
    'only signed top-level claims with usable content fold, controls remain available',
    () {
      for (final post in [
        _post(1, tags: []),
        _post(1, kind: 40002),
        _post(1, kind: 40008),
        _post(1, body: ' \n '),
        _post(1, body: '---'),
        for (final empty in [
          '\u202e\u2066',
          '> \u202e',
          '# \u2066',
          '---\n\u202e',
          '1. \u202e',
        ])
          _post(1, body: empty),
        _post(
          1,
          body: '',
          tags: [
            _title,
            ['imeta', 'broken'],
          ],
        ),
        _post(
          1,
          tags: [
            ['thread-title', '0'],
          ],
        ),
        _post(
          1,
          tags: [
            ['thread-title', '1', 'extra'],
          ],
        ),
        for (final other in [
          _title,
          ['audience', 'details'],
          ['plugin-request', 'card'],
          ['message-data', '{}'],
          ['buzz:sent-from-thread', _id(4)],
          ['buzz:forward', '1', '{}'],
          ['buzz:workflow', 'true'],
          ['e', _id(8), '', 'reply'],
        ])
          _post(1, tags: [_title, other]),
      ]) {
        expect(
          _fold([post]).marks,
          isEmpty,
          reason: '${post.tags} ${post.content.runes.toList()}',
        );
      }
      final image = _post(
        2,
        body: '',
        tags: [
          _title,
          [
            'imeta',
            'url https://example.org/map',
            'filename Map.png',
            'm image/png',
          ],
        ],
      );
      expect(
        _fold([image]).rows.single.single.message.minimized!.title,
        'Map.png',
      );
      final visible = _post(1, body: '\u202e\nNorth');
      expect(_fold([visible]).marks, contains(visible.id));
      // Only rendering unwraps inline Markdown. Keep its label nonempty.
      final hidden = _post(1, body: '**\u202e**');
      expect(
        _fold([hidden]).rows.single.single.message.minimized!.title,
        'Message',
      );
      final rich = _post(1, body: '**North**\ntrail ||closed||');
      expect(
        _fold([rich]).rows.single.single.message.minimized!.title,
        'North trail [Spoiler]',
      );
      final quiet = _post(
        1,
        tags: [
          _title,
          ['audience', 'agents'],
        ],
      );
      final edit = _post(
        2,
        kind: 40003,
        tags: [
          ['e', quiet.id],
        ],
      );
      expect(
        _fold([quiet, edit]).rows.single.single.message.minimized!.original,
        same(quiet),
      );
      final failed = _post(3), unknown = _post(4);
      final result = _fold(
        [rich, failed, unknown, image],
        unconfirmed: {failed.id, unknown.id},
      );
      expect(result.marks, {rich.id});
      expect(result.rows.map((g) => g.length), [2, 1, 1]);
    },
  );

  test(
    'only the newest live signer decision wins independently of later text and owner edits',
    () {
      final formatter = TimelineFormatter();
      final original = _post(1, tags: [], signer: _agent);
      NostrEvent edit(int n, List<List<String>> tags, {String? signer}) =>
          _post(
            n,
            kind: 40003,
            signer: signer ?? _agent,
            tags: [
              ['e', original.id],
              ...tags,
            ],
          );
      final on = edit(2, [_title]),
          off = edit(3, [
            ['thread-title', '0'],
          ]);
      final text = edit(4, []), malformed = edit(5, [_title, _title]);
      final owner = edit(6, [
        ['thread-title', '0'],
      ], signer: _owner);
      FoldedTimeline run(List<NostrEvent> edits) => _fold(
        [original, ...edits],
        formatter: formatter,
        owners: {_agent: _owner},
      );
      expect(run([text]).marks, isEmpty);
      expect(
        run([text, on]).rows.single.single.message.minimized!.title,
        'Post 4',
      );
      expect(run([on, text, off]).marks, isEmpty);
      expect(
        run([on, malformed, owner]).rows.single.single.message.minimized!.title,
        'Post 6',
      );
      expect(
        run([
          on,
          off,
          text,
          _post(
            7,
            kind: 5,
            tags: [
              ['e', off.id],
            ],
          ),
        ]).marks,
        {original.id},
      );
      expect(
        _fold([
          _post(1),
          _post(
            2,
            kind: 40003,
            tags: [
              ['e', original.id],
              ['thread-title', '0'],
            ],
          ),
        ]).marks,
        isEmpty,
      );
    },
  );

  test(
    'public relays require checked ownership, preserve replies and only strip the unchanged notice',
    () {
      final owners = {_agent: _owner};
      var notices = 0;
      debugOnRelayNotice = () => notices++;
      addTearDown(() => debugOnRelayNotice = null);
      final relay = _post(2, tags: [_relay], body: 'Through Fern\n\nRoute');
      expect(_fold([relay]).marks, isEmpty);
      final keys = buildMainTimelineEntries(
        formatTimeline([
          _post(
            0,
            tags: [
              ['relayed-from', 'd' * 64],
            ],
          ),
          relay,
        ]),
      );
      expect(foldableAgentKeys(keys), '$_agent,${'d' * 64}');
      expect(
        foldableAgentKeys(keys.reversed.toList()),
        foldableAgentKeys(keys),
      );
      expect(
        notices,
        0,
        reason: 'formatting, discovery and unverified folding',
      );
      final upper = _post(1, signer: _owner.toUpperCase(), tags: [_relay]);
      expect(_fold([upper], owners: owners).marks, {upper.id});
      expect(_fold([relay], owners: {_agent: 'c' * 64}).marks, isEmpty);
      expect(notices, 1, reason: 'only the verified uppercase signer');
      final long = r'\[' * 100000;
      final huge = _post(6, tags: [_relay], body: '$long\n\nRoute');
      expect(relayNotice(huge.content), isNull);
      final longEdit = _post(
        7,
        kind: 40003,
        body: huge.content,
        tags: [
          ['e', relay.id],
        ],
      );
      expect(
        _fold([
          relay,
          longEdit,
        ], owners: owners).rows.single.single.message.minimized!.body,
        huge.content,
      );
      expect(
        _fold([
          huge,
        ], owners: owners).rows.single.single.message.minimized!.body,
        huge.content,
      );
      for (final tags in [
        [_relay, _relay],
        [
          ['relayed-from', 'bad'],
        ],
        [
          ['relayed-from', _owner],
        ],
        [
          ['relayed-from', _agent.toUpperCase()],
        ],
        [
          _relay,
          ['audience', 'agents'],
        ],
        [
          _relay,
          ['message-data', '{}'],
        ],
        [
          _relay,
          ['e', _id(5), '', 'reply'],
        ],
      ]) {
        expect(_fold([_post(2, tags: tags)], owners: owners).marks, isEmpty);
      }
      expect(
        _fold(
          [
            _post(
              2,
              tags: [
                _relay,
                ['actor', _agent],
              ],
            ),
          ],
          owners: owners,
          relayKey: _owner,
        ).marks,
        isEmpty,
      );
      final reply = _post(
        3,
        tags: [
          ['e', relay.id, '', 'reply'],
        ],
      );
      expect(_fold([relay, reply], owners: owners).marks, isEmpty);
      expect(_fold([_post(2), reply], owners: owners).marks, {relay.id});
      final mixed = _fold([_post(1), relay], owners: owners);
      expect(markKind(mixed.rows.single), MarkKind.mixed);
      expect(mixed.rows.single.last.message.minimized!.relay?.source, 'trails');
      for (final (body, expected) in [
        ('Through [Fern](nostr:key)\n\nNew', 'New'),
        ('Through Fern\n\n\n  New', '  New'),
        ('Different\n\nNew', 'Different\n\nNew'),
        ('Through Fern today', 'Through Fern today'),
        ('Through Fern\n\n${'x' * 5000}', 'x' * 5000),
      ]) {
        final edit = _post(
          4,
          kind: 40003,
          tags: [
            ['e', relay.id],
          ],
          body: body,
        );
        final result = _fold([relay, edit], owners: owners);
        expect(markKind(result.rows.single), MarkKind.relay);
        final displayed = result.rows.single.single.message.minimized!;
        expect(displayed.body, expected);
        if (expected.length > 4096) expect(displayed.title, '${'x' * 279}…');
      }
      final plain = _post(3, tags: [_relay], body: 'No notice');
      expect(
        _fold([
          plain,
        ], owners: owners).rows.single.single.message.minimized!.body,
        'No notice',
      );
    },
  );

  test(
    'count caps only the label and compact rows retain every unique message',
    () {
      var previews = 0;
      debugOnMinimizedPreview = () => previews++;
      addTearDown(() => debugOnMinimizedPreview = null);
      final events = List.generate(104, _post);
      events[1] = _post(1, body: '1. North');
      expect(_fold([_post(2, body: '> \u202e')]).marks, isEmpty);
      expect(previews, 0, reason: 'control-only title check');
      formatTimeline(events);
      expect(previews, 0, reason: 'shared formatter, including Home actions');
      final mark = _fold([...events, events.first]);
      expect(markCount(99), '99');
      expect(markCount(mark.rows.single.length), '99+');
      expect(mark.slotById.length, 104);
      final rows = _fold([...events, events.first], mode: MinimizedMode.rows);
      expect(
        rows.rows.map((r) => r.single.message.id),
        events.map((e) => e.id),
      );
      expect(rows.marks.length, 104);
      expect(previews, 0, reason: 'off-screen groups and compact rows');
      final latest = mark.rows.single.last.message.minimized!;
      expect(latest.title, 'Post 103');
      expect(latest.title, 'Post 103');
      expect(previews, 1, reason: 'only the displayed title, cached');
    },
  );

  test(
    'local defaults and persisted choices partition by community, identity and conversation',
    () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      ProviderContainer scope({
        String? me,
        String url = 'https://example.org',
      }) {
        final container = ProviderContainer(
          overrides: [
            savedPrefsProvider.overrideWithValue(prefs),
            myPubkeyProvider.overrideWithValue(me ?? _owner),
            relayConfigProvider.overrideWith(() => _Relay(url)),
          ],
        );
        addTearDown(container.dispose);
        return container;
      }

      final chat = minimizedModeProvider((channelId: 'a', solo: false));
      final solo = minimizedModeProvider((channelId: 'b', solo: true));
      final first = scope();
      expect(first.read(chat), MinimizedMode.gutter);
      expect(first.read(solo), MinimizedMode.rows);
      expect(await first.read(chat.notifier).save(MinimizedMode.rows), isTrue);
      expect(scope().read(chat), MinimizedMode.rows);
      expect(scope(me: _agent).read(chat), MinimizedMode.gutter);
      expect(
        scope(url: 'https://other.example.org').read(chat),
        MinimizedMode.gutter,
      );
      expect(
        scope().read(minimizedModeProvider((channelId: 'c', solo: false))),
        MinimizedMode.gutter,
      );
    },
  );
}
