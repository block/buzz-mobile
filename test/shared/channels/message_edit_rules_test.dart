import 'package:buzz/shared/channels/message_edit_rules.dart';
import 'package:buzz/shared/relay/relay.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/thread_ids.dart';

final _author = 'a' * 64;
final _owner = 'b' * 64;
final _other = 'c' * 64;
final _relay = 'd' * 64;

NostrEvent _event({
  required String id,
  required int kind,
  String? signer,
  String channel = 'channel',
  String content = 'Original',
  int time = 1000,
  List<List<String>> tags = const [],
}) => NostrEvent(
  id: id,
  pubkey: signer ?? _author,
  kind: kind,
  createdAt: time,
  content: content,
  tags: [
    ['h', channel],
    ...tags,
  ],
  sig: '',
);

NostrEvent _message({
  String id = threadIdA,
  String? signer,
  int kind = EventKind.streamMessage,
  List<List<String>> tags = const [],
}) => _event(id: id, kind: kind, signer: signer, tags: tags);

/// An edit that names [threadIdA] unless [targets] says otherwise.
NostrEvent _edit({
  String id = 'edit',
  String? signer,
  String channel = 'channel',
  String content = 'Updated',
  int time = 2000,
  List<List<String>>? targets,
  List<List<String>> tags = const [],
}) => _event(
  id: id,
  kind: EventKind.streamMessageEdit,
  signer: signer,
  channel: channel,
  content: content,
  time: time,
  tags: [
    ...targets ??
        [
          ['e', threadIdA],
        ],
    ...tags,
  ],
);

NostrEvent _deletion(
  List<List<String>> tags, {
  int kind = EventKind.deletion,
}) => _event(id: 'deletion', kind: kind, tags: tags);

/// The edits that win among [events], with the deletions among them applied
/// and [_relay] as the relay's signing key.
Map<String, NostrEvent> _winners(
  List<NostrEvent> events, {
  Map<String, String> owners = const {},
}) => winningEdits(
  events,
  deletedIds: deletionTargets(events),
  agentOwners: owners,
  relayPubkey: _relay,
);

void main() {
  group('deletion targets', () {
    final cases = [
      (
        name: 'a kind 5 deletion names each of its e tags',
        events: [
          _deletion([
            ['e', threadIdA],
            ['e', 'b'],
          ]),
        ],
        expected: {threadIdA, 'b'},
      ),
      (
        name: 'a kind 9005 deletion names its e tags',
        events: [
          _deletion([
            ['e', threadIdA],
          ], kind: EventKind.nip29DeleteEvent),
        ],
        expected: {threadIdA},
      ),
      (
        name: 'an id is kept as the tag spells it',
        events: [
          _deletion([
            ['e', threadIdA.toUpperCase()],
          ]),
        ],
        expected: {threadIdA.toUpperCase()},
      ),
      (
        name: 'a tag that is not an e tag, or has no value, names nothing',
        events: [
          _deletion([
            ['e'],
            ['p', _other],
            ['a', threadIdA],
          ]),
        ],
        expected: <String>{},
      ),
      (
        name: 'the e tags of a message and of an edit name nothing',
        events: [
          _message(
            id: threadIdMid,
            tags: [
              ['e', threadIdRoot],
            ],
          ),
          _edit(),
        ],
        expected: <String>{},
      ),
    ];
    for (final scenario in cases) {
      test(scenario.name, () {
        expect(deletionTargets(scenario.events), scenario.expected);
      });
    }
  });

  group('edit selection by authority', () {
    final attributed = _message(
      signer: _relay,
      tags: [
        ['actor', _author],
      ],
    );
    final cases = [
      (
        name: 'the message signer may edit',
        target: _message(),
        edit: _edit(signer: _author.toUpperCase()),
        owners: <String, String>{},
        wins: true,
      ),
      for (final kind in [
        EventKind.streamMessage,
        EventKind.streamMessageV2,
        EventKind.streamMessageDiff,
      ])
        (
          name: 'a verified owner may edit kind $kind in the same channel',
          target: _message(kind: kind),
          edit: _edit(signer: _owner),
          owners: {_author: _owner},
          wins: true,
        ),
      (
        name: 'a signer who is neither author nor owner may not edit',
        target: _message(),
        edit: _edit(signer: _other),
        owners: {_author: _owner},
        wins: false,
      ),
      (
        name: 'an owner edit requires the same channel',
        target: _message(),
        edit: _edit(signer: _owner, channel: 'another-channel'),
        owners: {_author: _owner},
        wins: false,
      ),
      (
        name: 'an owner edit of kind 40008 requires the same channel',
        target: _message(kind: EventKind.streamMessageDiff),
        edit: _edit(signer: _owner, channel: 'another-channel'),
        owners: {_author: _owner},
        wins: false,
      ),
      (
        name: 'an owner edit requires a verified owner entry',
        target: _message(),
        edit: _edit(signer: _owner),
        owners: <String, String>{},
        wins: false,
      ),
      (
        name: 'owner tags on the edit grant nothing',
        target: _message(),
        edit: _edit(
          signer: _owner,
          tags: [
            ['auth', _owner],
            ['owner', _owner],
          ],
        ),
        owners: <String, String>{},
        wins: false,
      ),
      (
        name: 'owner tags on the message grant nothing',
        target: _message(
          tags: [
            ['auth', _owner],
            ['owner', _owner],
          ],
        ),
        edit: _edit(signer: _owner),
        owners: <String, String>{},
        wins: false,
      ),
      (
        name: 'an actor tag on a message the relay did not sign grants nothing',
        target: _message(
          tags: [
            ['actor', _other],
          ],
        ),
        edit: _edit(signer: _other),
        owners: <String, String>{},
        wins: false,
      ),
      for (final attribution in ['actor', 'p'])
        (
          name: 'the $attribution author of a relay-signed message may edit',
          target: _message(
            signer: _relay,
            tags: [
              [attribution, _author],
            ],
          ),
          edit: _edit(),
          owners: <String, String>{},
          wins: true,
        ),
      (
        name: 'the first valid p author follows invalid p tags',
        target: _message(
          signer: _relay,
          tags: [
            ['p'],
            ['p', 'short'],
            ['p', 'é' * 64],
            ['p', '${'a' * 63}g'],
            ['p', _author.toUpperCase()],
            ['p', _other],
          ],
        ),
        edit: _edit(),
        owners: <String, String>{},
        wins: true,
      ),
      (
        name: 'a later p author of a relay-signed message may not edit',
        target: _message(
          signer: _relay,
          tags: [
            ['p', _author],
            ['p', _other],
          ],
        ),
        edit: _edit(signer: _other),
        owners: <String, String>{},
        wins: false,
      ),
      (
        name: 'a valid actor takes precedence over p authors',
        target: _message(
          signer: _relay,
          tags: [
            ['p', _other],
            ['actor', _author],
          ],
        ),
        edit: _edit(),
        owners: <String, String>{},
        wins: true,
      ),
      (
        name: 'the relay may edit a message it signed for an author',
        target: attributed,
        edit: _edit(signer: _relay),
        owners: <String, String>{},
        wins: true,
      ),
      (
        name: 'a verified owner of an attributed author may edit',
        target: attributed,
        edit: _edit(signer: _owner),
        owners: {_author: _owner},
        wins: true,
      ),
      (
        name: 'a verified owner of an attributed kind 40008 author may edit',
        target: _message(
          signer: _relay,
          kind: EventKind.streamMessageDiff,
          tags: [
            ['actor', _author],
          ],
        ),
        edit: _edit(signer: _owner),
        owners: {_author: _owner},
        wins: true,
      ),
    ];
    for (final scenario in cases) {
      test(scenario.name, () {
        final edits = _winners([
          scenario.target,
          scenario.edit,
        ], owners: scenario.owners);
        expect(edits, scenario.wins ? {threadIdA: scenario.edit} : isEmpty);
      });
    }
  });

  group('the message an edit names', () {
    final cases = [
      (
        name: 'is its first valid target only',
        targets: [
          ['e', threadIdA],
          ['e', threadIdMid],
          ['e', threadIdRoot],
        ],
        firstSigner: _author,
        expected: [threadIdA],
      ),
      (
        name: 'is the only one whose signer is checked',
        targets: [
          ['e', threadIdA],
          ['e', threadIdMid],
          ['e', threadIdRoot],
        ],
        firstSigner: _other,
        expected: <String>[],
      ),
      (
        name: 'follows malformed references, in lowercase',
        targets: [
          ['e'],
          ['e', 'short'],
          ['e', 'é' * 64],
          ['e', '${'a' * 63}g'],
          ['e', '${threadIdA}0'],
          ['e', threadIdA.toUpperCase()],
          ['e', threadIdRoot],
        ],
        firstSigner: _author,
        expected: [threadIdA],
      ),
      (
        name: 'is not a later target when the first is not loaded',
        targets: [
          ['e', threadIdUnrelated],
          ['e', threadIdRoot],
        ],
        firstSigner: _author,
        expected: <String>[],
      ),
    ];
    for (final scenario in cases) {
      test(scenario.name, () {
        final edits = _winners([
          _message(signer: scenario.firstSigner),
          _message(id: threadIdMid),
          _message(id: threadIdRoot),
          _edit(targets: scenario.targets),
        ]);
        expect(edits.keys, scenario.expected);
      });
    }
  });

  group('a deletion', () {
    final cases = [
      (name: 'of the edit leaves it out', deleted: 'edit'),
      (name: 'of the message leaves its edit out', deleted: threadIdA),
    ];
    for (final scenario in cases) {
      test(scenario.name, () {
        final edits = _winners([
          _message(),
          _edit(),
          _deletion([
            ['e', scenario.deleted],
          ]),
        ]);
        expect(edits, isEmpty);
      });
    }
  });

  group('tie-breaking', () {
    final cases = [
      (
        name: 'the later timestamp wins',
        edits: [
          _edit(id: 'z', time: 2000),
          _edit(id: 'a', time: 3000),
        ],
        winner: 'a',
      ),
      (
        // As on the relay, even when `ms` points the other way.
        name: 'the greater id wins within one second',
        edits: [
          _edit(
            id: 'z',
            tags: [
              ['ms', '100'],
            ],
          ),
          _edit(
            id: 'a',
            tags: [
              ['ms', '900'],
            ],
          ),
        ],
        winner: 'z',
      ),
      (
        name: 'a later edit by a signer who may not edit does not win',
        edits: [
          _edit(id: 'earlier'),
          _edit(id: 'later', signer: _other, time: 3000),
        ],
        winner: 'earlier',
      ),
    ];
    for (final scenario in cases) {
      test('${scenario.name}, in any order', () {
        for (final edits in [scenario.edits, scenario.edits.reversed]) {
          expect(
            _winners([_message(), ...edits])[threadIdA]?.id,
            scenario.winner,
          );
        }
      });
    }
  });

  group('applying an edit', () {
    final message = _message(
      id: threadIdA.toUpperCase(),
      tags: [
        ['emoji', 'old', 'https://relay.example/old.png'],
      ],
    );
    final edit = _edit(
      content: 'Updated :new:',
      tags: [
        ['emoji', 'new', 'https://relay.example/new.png'],
      ],
    );

    test('replaces the content and the tags with the edit\'s', () {
      final found = winningEditOf({threadIdA: edit}, message);
      expect(found, same(edit));
      expect(contentWithEdit(message, found), (
        content: 'Updated :new:',
        tags: edit.tags,
      ));
    });

    test('leaves a message without an edit as it is', () {
      final found = winningEditOf(const {}, message);
      expect(found, isNull);
      expect(contentWithEdit(message, found), (
        content: 'Original',
        tags: message.tags,
      ));
    });
  });
}
