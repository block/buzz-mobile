import 'package:buzz/shared/relay/relay.dart';
import 'package:flutter_test/flutter_test.dart';

import 'mentions_filter_rules.dart';

void main() {
  final me = 'a' * 64;
  Map<String, dynamic> pair([Map<String, dynamic> changes = const {}]) => {
    'kinds': [9],
    '#p': [me],
    '#t': ['buzz:mentions', 'buzz:mentions-groups'],
    ...changes,
  };
  String? refusal(Map<String, dynamic> filter, {bool groupsOn = true}) =>
      mentionsRefusal([filter], reader: me, groupsOn: groupsOn);

  test('takes the marker pair for the reader and every mention kind', () {
    expect(refusal(pair()), isNull);
    expect(
      refusal(
        pair({
          'kinds': [9, 40002, 40003, 40007, 45001, 45003, 46010],
        }),
      ),
      isNull,
    );
  });

  test('refuses what the relay refuses', () {
    for (final (changes, reason) in <(Map<String, dynamic>, String)>[
      ({'kinds': <int>[]}, 'requires kinds'),
      ({'kinds': null}, 'requires kinds'),
      (
        {
          'kinds': [9, 1],
        },
        'requires kinds',
      ),
      ({'#p': null}, 'exactly your own pubkey'),
      ({'#p': <String>[]}, 'exactly your own pubkey'),
      (
        {
          '#p': ['b' * 64],
        },
        'exactly your own pubkey',
      ),
      (
        {
          '#p': [me, 'b' * 64],
        },
        'exactly your own pubkey',
      ),
      (
        {
          '#g': ['g'],
        },
        '#g',
      ),
      (
        {
          '#h': ['h'],
        },
        '#h',
      ),
      (
        {
          'ids': ['c' * 64],
        },
        'ids or search',
      ),
      ({'search': 'x'}, 'ids or search'),
      (
        {
          '#t': ['buzz:mentions-groups'],
        },
        'only valid beside',
      ),
    ]) {
      final filter = pair(changes)..removeWhere((_, value) => value == null);
      expect(refusal(filter), contains(reason), reason: '$changes');
    }
    expect(
      mentionsRefusal([
        pair(),
        {
          'kinds': [9],
        },
      ], reader: me),
      contains('only filter'),
    );
  });

  test('refuses the pair while group mentions are off', () {
    expect(refusal(pair(), groupsOn: false), groupMentionsOff);
    // The groups' kinds belong to the pair.
    expect(
      refusal(
        pair({
          '#t': ['buzz:mentions'],
          'kinds': [45001],
        }),
      ),
      contains('requires kinds'),
    );
  });

  test('refuses values the relay cannot parse', () {
    for (final changes in <Map<String, dynamic>>[
      {
        'kinds': [9.0],
      },
      {
        'kinds': [70000],
      },
      {'since': -1},
      {'until': 1.5},
      {'limit': -1},
      {
        'authors': ['short'],
      },
      {'#t': 'buzz:mentions'},
    ]) {
      expect(
        refusal(pair(changes)),
        startsWith('invalid filters'),
        reason: '$changes',
      );
    }
  });

  test('checks the cursor and consistency of a history read', () {
    String? query(Map<String, dynamic> changes) =>
        mentionsQueryRefusal([pair(changes)], reader: me);
    expect(query({'before_id': 'c' * 64, 'until': 5}), isNull);
    expect(query({'consistency': 'strong'}), isNull);
    expect(query({'before_id': 'c' * 64}), contains('requires until'));
    expect(query({'before_id': 'c' * 63, 'until': 5}), contains('64-char'));
    expect(query({'before_id': 7, 'until': 5}), contains('64-char'));
    expect(query({'consistency': 'weak'}), contains('"strong"'));
    expect(query({'kinds': <int>[]}), contains('requires kinds'));
  });

  test('takes the marker alone as a mentions read only in a REQ', () {
    final direct = pair({
      '#t': ['buzz:mentions'],
    });
    expect(isMentionsReq([direct]), isTrue);
    expect(isMentionsQuery([direct]), isFalse);
    expect(isMentionsReq([pair()]), isTrue);
    // Refused whatever it asks for, so no test relay may let it through.
    for (final malformed in <Object?>[
      'buzz:mentions',
      ['buzz:mentions', 1],
    ]) {
      final filters = [
        pair({'#t': malformed}),
      ];
      expect(isMentionsReq(filters), isTrue);
      expect(isMentionsQuery(filters), isTrue);
      expect(refusal(filters.single), 'invalid filters: #t');
    }
    expect(isMentionsQuery([pair()]), isTrue);
    final groups = pair({
      '#t': ['buzz:mentions-groups'],
    });
    expect(isMentionsQuery([groups]), isTrue);
    expect(isMentionsQuery([groups], groupsOn: false), isFalse);
    expect(isMentionsReq([groups], groupsOn: false), isFalse);
    expect(isMentionsQuery([pair()], groupsOn: false), isTrue);
  });

  test('matches each side by its own kinds, and by every other tag', () {
    NostrEvent event(
      int kind,
      List<List<String>> tags, {
      String author = 'author',
    }) => NostrEvent(
      id: 'e' * 64,
      pubkey: author,
      createdAt: 1,
      kind: kind,
      tags: tags,
      content: '',
      sig: '',
    );
    bool matches(NostrEvent event, [Map<String, dynamic> changes = const {}]) =>
        mentionsMatch(
          pair(changes),
          event,
          reader: me,
          inGroup: (group) => group == 'mine',
        );
    final byP = ['p', me];
    const byG = ['g', 'mine'];
    expect(matches(event(9, [byP])), isTrue);
    expect(matches(event(9, [byG])), isTrue);
    expect(
      matches(
        event(9, [
          ['g', 'other'],
        ]),
      ),
      isFalse,
    );
    expect(matches(event(9, [byG], author: me)), isFalse);
    expect(matches(event(46010, [byG])), isFalse);
    expect(matches(event(46010, [byP])), isTrue);
    expect(matches(event(40002, [byG])), isTrue);
    expect(matches(event(40002, [byP])), isFalse);
    const direct = {
      '#t': ['buzz:mentions'],
    };
    expect(matches(event(9, [byG]), direct), isFalse);
    expect(matches(event(9, [byP]), direct), isTrue);
    const topic = {
      '#t': ['buzz:mentions', 'buzz:mentions-groups', 'news'],
    };
    const news = ['t', 'news'];
    expect(matches(event(9, [byG]), topic), isFalse);
    expect(matches(event(9, [byP]), topic), isFalse);
    expect(matches(event(9, [byG, news]), topic), isTrue);
  });
}
