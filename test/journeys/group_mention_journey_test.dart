import 'dart:async';
import 'dart:convert';
import 'dart:math' show max;

import 'package:buzz/app.dart';
import 'package:buzz/features/channels/channels_provider.dart';
import 'package:buzz/features/channels/channel_mutes/channel_mutes_provider.dart';
import 'package:buzz/shared/mentions/reader_mentions.dart';
import 'package:buzz/features/activity/activity_provider.dart';
import 'package:buzz/features/activity/inbox_item.dart';
import 'package:clock/clock.dart' as fake;
import 'package:buzz/features/channels/mentions/mentionable_groups_provider.dart';
import 'package:buzz/shared/relay/relay.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:buzz/shared/profile/profile_event_parser.dart';
import 'package:buzz/shared/profile/user_cache_provider.dart';
import 'package:buzz/features/channels/message_mention_pill.dart';
import 'package:buzz/shared/drafts/compose_drafts_provider.dart';
import 'package:buzz/shared/mentions/mention_tags.dart';
import 'package:buzz/shared/relay/relay_author_provider.dart';
import 'package:buzz/shared/verified_profiles/verified_profile_discovery_fetch.dart';
import 'package:buzz/shared/theme/buzz_icons.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nostr/nostr.dart' as nostr;
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/fake_relay.dart';
import '../helpers/relay_document.dart';
import 'app_journey.dart';

const _general = '11111111-1111-4111-8111-111111111111';
const _eng = '22222222-2222-4222-8222-222222222222';
const _design = '33333333-3333-4333-8333-333333333333';
const _random = '44444444-4444-4444-8444-444444444444';
// A channel nothing mentions a group in.
const _projects = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
// A quiet channel: one old mention of a group, under many newer ones elsewhere.
const _quiet = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';
// A mentionable group of 33, the phone among them: 32 others.
const _staff = '77777777-7777-4777-8777-777777777777';
// A group whose handle a person in general shares.
const _ops = '88888888-8888-4888-8888-888888888888';

/// How long the channel list takes to read again after a change it was
/// told about: its quiet wait, and the gap it keeps between reads.
const _listReads = Duration(seconds: 12);

/// Replaces [id]'s roster, as the relay does when its members change.
void _setRoster(
  FakeRelay relay,
  nostr.Keys relayKeys,
  String id,
  List<String> members, {
  required int at,
}) {
  relay.stored.removeWhere(
    (event) => event.kind == 39002 && event.getTagValue('d') == id,
  );
  relay.seed([
    relay.sign(
      kind: 39002,
      author: relayKeys,
      createdAt: at,
      tags: [
        ['d', id],
        ['t', 'group'],
        for (final member in members) ['p', member],
      ],
    ),
  ]);
}

String _manyGroup(int i) =>
    '99999999-9999-4999-8999-${i.toRadixString(16).padLeft(12, '0')}';

/// Stores [metadata] as the group's only kind:39000, as the relay does: it is
/// replaceable.
void _replaceMetadata(FakeRelay relay, NostrEvent metadata) {
  relay.stored.removeWhere(
    (event) =>
        event.kind == 39000 &&
        event.getTagValue('d') == metadata.getTagValue('d'),
  );
  relay.seed([metadata]);
}

/// How many queries the channel list's own roster read has made: the ones
/// for the viewer's memberships, which opt out of group rosters. Each read is
/// a page and the empty page after it.
int _listRosterQueries(FakeRelay relay) =>
    [for (final query in relay.queries) ...query]
        .where(
          (f) =>
              (f['kinds'] as List?)?.contains(39002) == true &&
              f['#p'] != null &&
              f['#t'] == null,
        )
        .length;

/// Whether [filter] names a group id among its `#h` channels.
bool _namesInH(Map<dynamic, dynamic> filter, Set<String> groups) =>
    ((filter['#h'] as List?) ?? const []).any(groups.contains);

void main() {
  testWidgets('a teammate mentions a group the phone is in, and the phone '
      'mentions a group back', (tester) async {
    final relayKeys = nostr.Keys.generate();
    final avery = nostr.Keys.generate();
    // In random with the phone, not in general and not in staff.
    final quinn = nostr.Keys.generate();
    // In general with the phone, and named like the group ops.
    final opsPerson = nostr.Keys.generate();
    var clock = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final launchedAt = clock;
    // Newer than the last, and no older than the test's clock, which the
    // phone's live reads start from.
    int tick() =>
        clock = max(clock + 1, fake.clock.now().millisecondsSinceEpoch ~/ 1000);
    // When the relay's NIP-11 document arrives; the last step holds it back.
    var relayInfo = Completer<void>()..complete();
    final app = await AppJourney.start(
      tester,
      channels: {
        _general: 'general',
        _random: 'random',
        _projects: 'projects',
        _quiet: 'quiet',
      },
      overrides: [
        // Profile parsing is real, off the isolate fake async can't run.
        profileEventBatchParserProvider.overrideWithValue(
          (events) async => events.map(parseProfileEvent).toList(),
        ),
        // The relay's NIP-11 document: it signs as `relayKeys`, routes group
        // mentions, and reads the mentions of the reader's groups.
        relayDocumentOverride(
          () => relayInfo.future.then(
            (_) => RelayInformation(
              self: relayKeys.public,
              extensions: const {
                'buzz-mentionable-groups',
                'buzz-live-mentions',
              },
              readerGroupMentions: readerGroupMentions,
            ),
          ),
        ),
      ],
      beforeLaunch: (app) {
        NostrEvent group(String id, String handle, {bool mentionable = true}) =>
            app.relay.sign(
              kind: 39000,
              author: relayKeys,
              createdAt: launchedAt - 1000,
              tags: [
                ['d', id],
                ['name', handle],
                ['t', 'group'],
                if (mentionable) ['t', 'mentionable'],
                ['handle', handle],
                if (mentionable) ['mentionable'],
              ],
            );
        // The relay knows the phone is in eng and staff.
        app.relay.readerGroups.addAll({_eng, _staff});
        app.relay.seed([
          group(_eng, 'eng'),
          group(_staff, 'staff'),
          group(_ops, 'ops'),
          // 33 more groups than a message may mention, for the limit.
          for (var i = 0; i < 33; i++) group(_manyGroup(i), 'many$i'),
          // The phone has been in eng and staff since before the launch.
          for (final id in [_eng, _staff])
            app.relay.sign(
              kind: EventKind.memberAddedNotification,
              createdAt: launchedAt - 500,
              author: relayKeys,
              tags: [
                ['p', app.relay.pubkey],
                ['h', id],
                ['t', 'group'],
              ],
            ),
          app.relay.sign(
            kind: 39002,
            author: relayKeys,
            tags: [
              ['d', _staff],
              ['t', 'group'],
              ['p', app.relay.pubkey],
              ['p', avery.public],
              for (var i = 0; i < 31; i++) ['p', nostr.Keys.generate().public],
            ],
          ),
          app.relay.sign(
            kind: 39002,
            author: relayKeys,
            tags: [
              ['d', _ops],
              ['t', 'group'],
              ['p', avery.public],
            ],
          ),
          app.relay.sign(
            kind: 39002,
            createdAt: launchedAt + 5,
            tags: [
              ['d', _general],
              ['p', app.relay.pubkey],
              ['p', opsPerson.public],
            ],
          ),
          app.relay.sign(
            kind: 0,
            author: opsPerson,
            content: '{"name":"Ops","display_name":"Ops"}',
            tags: const [],
          ),
          app.relay.sign(
            kind: 39002,
            createdAt: launchedAt + 5,
            tags: [
              ['d', _random],
              ['p', app.relay.pubkey],
              ['p', quinn.public],
            ],
          ),
          app.relay.sign(
            kind: 0,
            author: quinn,
            content: '{"name":"Quinn","display_name":"Quinn"}',
            tags: const [],
          ),
          // Not mentionable: never offered, never a chip.
          group(_design, 'design', mentionable: false),
          app.relay.sign(
            kind: 39002,
            author: relayKeys,
            tags: [
              ['d', _eng],
              ['t', 'group'],
              ['p', app.relay.pubkey],
              ['p', avery.public],
            ],
          ),
        ]);
      },
    );
    await app.openTab('Messages');
    expect(app.badges, isEmpty);

    // A group mention reaches the phone as a mention of its own.
    app.relay.deliver(
      app.relay.sign(
        kind: EventKind.streamMessage,
        content: '@eng please review the launch plan',
        createdAt: tick(),
        author: avery,
        tags: [
          ['h', _general],
          ['g', _eng],
        ],
      ),
    );
    await app.settle();
    expect(app.badges['general'], 'Needs your attention');

    // A group that isn't mentionable mentions nobody: ordinary unread.
    app.relay.deliver(
      app.relay.sign(
        kind: EventKind.streamMessage,
        content: '@design have a look',
        createdAt: tick(),
        author: avery,
        tags: [
          ['h', _random],
          ['g', _design],
        ],
      ),
    );
    await app.settle();
    expect(app.badges['random'], 'Unread');

    // A dropped connection keeps the phone's groups: the mention keeps its
    // attention through the reconnect.
    app.relay.drop();
    await app.settle(const Duration(seconds: 10));
    expect(app.relay.sockets.length, greaterThan(1), reason: 'reconnected');
    expect(app.badges['general'], 'Needs your attention');

    await app.tapText('general');
    expect(app.sees('please review the launch plan'), isTrue);
    // The received group mention draws as the group's chip.
    expect(
      find.byWidgetPredicate(
        (widget) =>
            widget is MessageMentionPill &&
            widget.pubkey == groupMentionKey(_eng) &&
            widget.label == 'eng',
      ),
      findsOneWidget,
    );

    // The phone mentions the group: one chip, sent as one `g` tag.
    await tester.tap(find.text('Message'));
    await app.settle(const Duration(seconds: 1));
    await tester.enterText(find.byType(TextField), '@en');
    await app.settle(const Duration(seconds: 1));
    final popover = find.byKey(const ValueKey('mention-suggestions-popover'));
    expect(
      find.descendant(of: popover, matching: find.text('group')),
      findsOneWidget,
    );
    await tester.tap(find.descendant(of: popover, matching: find.text('eng')));
    await app.settle(const Duration(seconds: 1));
    await tester.enterText(
      find.byType(TextField),
      '${tester.widget<TextField>(find.byType(TextField)).controller!.text}'
      'thanks all',
    );
    await app.settle(const Duration(seconds: 1));
    await tester.tap(find.byIcon(BuzzIcons.arrowUp));
    await app.settle();
    // Avery is in the group but not in general: asked about, as a person
    // outside the conversation would be. Doing nothing still sends the
    // group mention, and adds no reference per member.
    app.expectSees(['1 member of @eng is not in this conversation']);
    await app.tapText('Do nothing');

    final sent = app.sent(EventKind.streamMessage).single;
    expect(sent.content, '@eng thanks all');
    expect(
      sent.tags
          .where((tag) => const {'g', 'p', 'mention'}.contains(tag[0]))
          .toList(),
      [
        ['g', _eng],
      ],
    );

    // A group of 33 with the phone in it, and one person outside the
    // conversation. The relay leaves the sender out of a group's push, so
    // the group reaches 32 people: 33 if Quinn is notified too, 32 if not.
    // Inviting notifies Quinn, so it is refused and nobody is added; doing
    // nothing names Quinn without notifying, so the message goes.
    await tester.tap(find.text('Message'));
    await app.settle(const Duration(seconds: 1));
    final composer = find.byType(TextField);
    String draft() => tester.widget<TextField>(composer).controller!.text;
    await tester.enterText(composer, '@sta');
    await app.settle(const Duration(seconds: 1));
    await tester.tap(
      find.descendant(of: popover, matching: find.text('staff')),
    );
    await app.settle(const Duration(seconds: 1));
    await tester.enterText(composer, '${draft()}and @Qui');
    await app.settle(const Duration(seconds: 1));
    await tester.tap(
      find.descendant(of: popover, matching: find.text('Quinn')),
    );
    await app.settle(const Duration(seconds: 1));
    await tester.enterText(composer, '${draft()}standup moved');
    await app.settle(const Duration(seconds: 1));
    await tester.tap(find.byIcon(BuzzIcons.arrowUp));
    await app.settle();
    expect(app.sees('at most 32 people'), isFalse);
    await app.tapText('Invite');
    expect(app.sees('at most 32 people'), isTrue);
    expect(app.relay.published.where((event) => event.kind == 9000), isEmpty);
    await tester.tap(find.byIcon(BuzzIcons.arrowUp));
    await app.settle();
    await app.tapText('Do nothing');
    final within = app.sent(EventKind.streamMessage).last;
    expect(within.content, '@staff and @Quinn standup moved');
    expect(
      within.tags
          .where((tag) => const {'g', 'p', 'mention'}.contains(tag[0]))
          .toList(),
      [
        ['g', _staff],
        ['mention', quinn.public],
      ],
    );

    // An admin turns the group off while its chip sits in the composer: the
    // send reads the group again, and keeps `@eng` as text, no `g`. The relay stamps metadata when it
    // changes: now, and newer than the last.
    var metadataClock = launchedAt;
    NostrEvent engMetadata({required bool mentionable}) => app.relay.sign(
      kind: 39000,
      author: relayKeys,
      createdAt: metadataClock = max(
        metadataClock + 1,
        DateTime.now().millisecondsSinceEpoch ~/ 1000,
      ),
      tags: [
        ['d', _eng],
        ['name', 'eng'],
        ['t', 'group'],
        if (mentionable) ['t', 'mentionable'],
        ['handle', 'eng'],
        if (mentionable) ['mentionable'],
      ],
    );
    // An admin edit: the relay stores fresh metadata. The phone is not told;
    // it reads the community's groups again on its next connection.
    Future<void> adminEditsEng({required bool mentionable}) async {
      _replaceMetadata(app.relay, engMetadata(mentionable: mentionable));
      app.relay.drop();
      await app.settle(_listReads);
    }

    Future<void> openComposer() async {
      if (find.byType(TextField).evaluate().isNotEmpty) return;
      await tester.tap(find.text('Message'));
      await app.settle(const Duration(seconds: 1));
    }

    await openComposer();
    await tester.enterText(find.byType(TextField), '@en');
    await app.settle(const Duration(seconds: 1));
    await tester.tap(find.descendant(of: popover, matching: find.text('eng')));
    await app.settle(const Duration(seconds: 1));
    await adminEditsEng(mentionable: false);
    await tester.enterText(
      find.byType(TextField),
      '${tester.widget<TextField>(find.byType(TextField)).controller!.text}'
      'never mind',
    );
    await app.settle(const Duration(seconds: 1));
    await tester.tap(find.byIcon(BuzzIcons.arrowUp));
    await app.settle();
    final textOnly = app.sent(EventKind.streamMessage).last;
    expect(textOnly.content, '@eng never mind');
    expect(textOnly.tags.where((tag) => tag[0] == 'g'), isEmpty);
    // Turned back on: offered again once the community's groups are read.
    await adminEditsEng(mentionable: true);
    await openComposer();
    await tester.enterText(find.byType(TextField), '@en');
    await app.settle();
    expect(
      find.descendant(of: popover, matching: find.text('group')),
      findsOneWidget,
    );
    await tester.enterText(find.byType(TextField), '');
    await app.settle(const Duration(seconds: 1));

    // The phone is in eng, whose member Avery is outside this channel. With
    // the prompt open an admin turns eng off, and the phone hears nothing of
    // it. The sender confirmed Avery, so Avery is added as shown, with no
    // second look at eng. The relay rejects the message for its `g` tag: the
    // send fails as any other, with the draft kept. Sending again reads eng
    // afresh, so it goes out as text and adds nobody more.
    await openComposer();
    await tester.enterText(find.byType(TextField), '@en');
    await app.settle(const Duration(seconds: 1));
    await tester.tap(find.descendant(of: popover, matching: find.text('eng')));
    await app.settle(const Duration(seconds: 1));
    await tester.enterText(
      find.byType(TextField),
      '${tester.widget<TextField>(find.byType(TextField)).controller!.text}'
      'while you were deciding',
    );
    await app.settle(const Duration(seconds: 1));
    await tester.tap(find.byIcon(BuzzIcons.arrowUp));
    await app.settle();
    app.expectSees(['1 member of @eng is not in this conversation']);
    _replaceMetadata(app.relay, engMetadata(mentionable: false));
    bool namesEng(NostrEvent event) =>
        event.tags.any((tag) => tag[0] == 'g' && tag[1] == _eng);
    app.relay.rejectNext(groupTagRefusal, match: namesEng);
    await app.tapText('Invite');
    await app.settle(const Duration(milliseconds: 500));
    expect(app.sees('g tag must name a mentionable group'), isTrue);
    await app.settle(const Duration(milliseconds: 1500));
    expect(
      [
        for (final event in app.relay.published)
          if (event.kind == 9000) event.getTagValue('p'),
      ],
      [avery.public],
    );
    // The notice has gone, and the list has read eng again, before the send
    // button can be reached. The draft is kept.
    await app.settle(const Duration(seconds: 10));
    expect(
      find.textContaining('while you were deciding', findRichText: true),
      findsOneWidget,
    );
    await tester.tap(find.byIcon(BuzzIcons.arrowUp));
    await app.settle();
    final disabled = app.sent(EventKind.streamMessage).last;
    expect(disabled.content, '@eng while you were deciding');
    expect(disabled.tags.where((tag) => tag[0] == 'g'), isEmpty);
    expect(
      app.relay.published.where((event) => event.kind == 9000),
      hasLength(1),
    );
    expect(app.sees('g tag must name a mentionable group'), isFalse);

    // Two groups, and only one of them is off: eng, which the phone is in,
    // and ops, which it is not. Sending reads both afresh, and sending
    // again keeps ops as a group and sends eng as text.
    await adminEditsEng(mentionable: true);
    await app.settle(const Duration(seconds: 10));
    await openComposer();
    await tester.enterText(find.byType(TextField), '@en');
    await app.settle(const Duration(seconds: 1));
    await tester.tap(find.descendant(of: popover, matching: find.text('eng')));
    await app.settle(const Duration(seconds: 1));
    await tester.enterText(
      find.byType(TextField),
      '${tester.widget<TextField>(find.byType(TextField)).controller!.text}'
      'and @ops',
    );
    await app.settle(const Duration(seconds: 1));
    await tester.tap(find.descendant(of: popover, matching: find.text('ops')));
    await app.settle(const Duration(seconds: 1));
    await tester.enterText(
      find.byType(TextField),
      '${tester.widget<TextField>(find.byType(TextField)).controller!.text}'
      'one of us is off',
    );
    await app.settle(const Duration(seconds: 1));
    await tester.tap(find.byIcon(BuzzIcons.arrowUp));
    await app.settle();
    app.expectSees(['1 member of @eng', '1 member of @ops']);
    _replaceMetadata(app.relay, engMetadata(mentionable: false));
    app.relay.rejectNext(groupTagRefusal, match: namesEng);
    await app.tapText('Invite');
    await app.settle(const Duration(milliseconds: 500));
    expect(app.sees('g tag must name a mentionable group'), isTrue);
    await app.settle(const Duration(seconds: 10));
    await tester.tap(find.byIcon(BuzzIcons.arrowUp));
    await app.settle();
    // Avery is asked about again here, since the roster read has not changed.
    await app.tapText('Do nothing');
    await app.settle();
    final oneOff = app.sent(EventKind.streamMessage).last;
    expect(oneOff.content, '@eng and @ops one of us is off');
    expect(
      oneOff.tags.where((tag) => tag[0] == 'g').map((tag) => tag[1]).toList(),
      [_ops],
    );
    // Back as it was for what follows.
    await adminEditsEng(mentionable: true);
    await app.settle(const Duration(seconds: 10));

    // A reply mentions the group in a thread the phone isn't in: only the
    // group makes it a mention.
    await app.openTab('Messages');
    final root = app.relay.sign(
      kind: EventKind.streamMessage,
      content: 'release checklist',
      createdAt: tick(),
      author: avery,
      tags: [
        ['h', _random],
      ],
    );
    app.relay.deliver(root);
    app.relay.deliver(
      app.relay.sign(
        kind: EventKind.streamMessage,
        content: '@eng can someone sign off?',
        createdAt: tick(),
        author: avery,
        tags: [
          ['h', _random],
          ['e', root.id, '', 'root'],
          ['e', root.id, '', 'reply'],
          ['g', _eng],
        ],
      ),
    );
    await app.settle();
    expect(
      app.badges['random'],
      'Needs your attention',
      reason: app.screen.join(' | ').replaceAll('\n', ' '),
    );

    // Removed from the group: the relay no longer returns its mentions, so
    // the next one is ordinary unread, and Activity does not list it.
    _setRoster(app.relay, relayKeys, _eng, [avery.public], at: tick());
    app.relay.readerGroups.remove(_eng);
    app.relay.deliver(
      app.relay.sign(
        kind: EventKind.streamMessage,
        content: '@eng anyone left?',
        createdAt: tick(),
        author: avery,
        tags: [
          ['h', _projects],
          ['g', _eng],
        ],
      ),
    );
    await app.settle();
    expect(app.badges['projects'], 'Unread');
    await app.openTab('Activity');
    expect(app.sees('anyone left?'), isFalse);
    expect(app.sees('can someone sign off?'), isTrue);

    // A message may mention at most 32 groups. 33 chips are refused before
    // any group's members are read or anyone is asked about.
    await app.openTab('Messages');
    await app.tapText('general');
    await openComposer();
    for (var i = 0; i < 33; i++) {
      await tester.enterText(composer, '${draft()}@many$i');
      await app.settle(const Duration(seconds: 1));
      await tester.tap(
        find.descendant(of: popover, matching: find.text('many$i')),
      );
      await app.settle(const Duration(seconds: 1));
    }
    await tester.enterText(composer, '${draft()}all hands');
    await app.settle(const Duration(seconds: 1));
    final sentBefore = app.sent(EventKind.streamMessage).length;
    await tester.tap(find.byIcon(BuzzIcons.arrowUp));
    await app.settle();
    expect(app.sees('at most 32 groups'), isTrue);
    expect(app.sent(EventKind.streamMessage), hasLength(sentBefore));
    final manyIds = {for (var i = 0; i < 33; i++) _manyGroup(i)};
    Iterable<Map<dynamic, dynamic>> everyFilter() => [
      for (final query in app.relay.queries) ...query,
      for (final req in app.relay.reqs) ...req.skip(2).whereType<Map>(),
    ];
    expect(
      everyFilter().where(
        (filter) => ((filter['#d'] as List?) ?? const []).any(manyIds.contains),
      ),
      isEmpty,
      reason: 'no group roster is read for a send that is refused',
    );
    await tester.enterText(composer, '');
    await app.settle(const Duration(seconds: 1));

    // A group and a person with the same name in one message. The person is
    // written with their key, the group by its handle alone, and each still
    // draws as its own chip.
    await tester.enterText(composer, '@Op');
    await app.settle(const Duration(seconds: 1));
    await tester.enterText(composer, '@ops');
    await app.settle(const Duration(seconds: 1));
    await tester.tap(find.descendant(of: popover, matching: find.text('ops')));
    await app.settle(const Duration(seconds: 1));
    await tester.enterText(composer, '${draft()}and @Ops');
    await app.settle(const Duration(seconds: 1));
    await tester.tap(find.descendant(of: popover, matching: find.text('Ops')));
    await app.settle(const Duration(seconds: 1));
    await tester.enterText(composer, '${draft()}please look');
    await app.settle(const Duration(seconds: 1));
    await tester.tap(find.byIcon(BuzzIcons.arrowUp));
    await app.settle();
    await app.tapText('Do nothing');
    final namesakes = app.sent(EventKind.streamMessage).last;
    expect(
      namesakes.content,
      '@ops and @Ops (${opsPerson.public}) please look',
    );
    expect(
      namesakes.tags
          .where((tag) => const {'g', 'p', 'mention'}.contains(tag[0]))
          .toList(),
      [
        ['p', opsPerson.public],
        ['g', _ops],
      ],
    );
    Finder chip(String key, String label) => find.byWidgetPredicate(
      (widget) =>
          widget is MessageMentionPill &&
          widget.pubkey == key &&
          widget.label == label,
    );
    // One in each message that names ops: this one and the two-group one.
    expect(chip(groupMentionKey(_ops), 'ops'), findsNWidgets(2));
    // The group keeps the bare handle, so the person's chip carries the
    // short form of their key.
    expect(
      chip(
        opsPerson.public,
        'Ops (${opsPerson.public.substring(0, 8)}…'
        '${opsPerson.public.substring(60)})',
      ),
      findsOneWidget,
    );

    // Two groups share Avery. Each group's entry counts its own members, and
    // Avery is added once.
    await openComposer();
    await tester.enterText(composer, '@en');
    await app.settle(const Duration(seconds: 1));
    await tester.tap(find.descendant(of: popover, matching: find.text('eng')));
    await app.settle(const Duration(seconds: 1));
    await tester.enterText(composer, '${draft()}and @ops');
    await app.settle(const Duration(seconds: 1));
    await tester.tap(find.descendant(of: popover, matching: find.text('ops')));
    await app.settle(const Duration(seconds: 1));
    await tester.enterText(composer, '${draft()}share the notes');
    await app.settle(const Duration(seconds: 1));
    await tester.tap(find.byIcon(BuzzIcons.arrowUp));
    await app.settle();
    app.expectSees(['1 member of @eng', '1 member of @ops']);
    await app.tapText('Invite');
    await app.settle(const Duration(seconds: 2));
    expect(
      [
        for (final event in app.relay.published)
          if (event.kind == 9000) event.getTagValue('p'),
      ],
      [avery.public, avery.public, avery.public],
      reason: 'one add for Avery in each of the steps above, and one in this',
    );
    final shared = app.sent(EventKind.streamMessage).last;
    expect(
      shared.tags.where((tag) => tag[0] == 'g').map((tag) => tag[1]).toSet(),
      {_eng, _ops},
    );

    // The relay turns ops off after the picker listed it, and the phone is
    // not in it, so nothing tells the phone. The send reads the group again:
    // it goes as text, with no `g` and nobody invited for it.
    NostrEvent groupOff(String id, String handle) => app.relay.sign(
      kind: 39000,
      author: relayKeys,
      createdAt: DateTime.now().millisecondsSinceEpoch ~/ 1000 + 60,
      tags: [
        ['d', id],
        ['name', handle],
        ['t', 'group'],
        ['handle', handle],
      ],
    );
    await openComposer();
    await tester.enterText(composer, '@ops');
    await app.settle(const Duration(seconds: 1));
    await tester.tap(find.descendant(of: popover, matching: find.text('ops')));
    await app.settle(const Duration(seconds: 1));
    _replaceMetadata(app.relay, groupOff(_ops, 'ops'));
    await tester.enterText(composer, '${draft()}is closed');
    await app.settle(const Duration(seconds: 1));
    await tester.tap(find.byIcon(BuzzIcons.arrowUp));
    await app.settle();
    expect(app.sees('members of @ops'), isFalse);
    final closed = app.sent(EventKind.streamMessage).last;
    expect(closed.content, '@ops is closed');
    expect(closed.tags.where((tag) => tag[0] == 'g'), isEmpty);
    expect(
      app.relay.published.where((event) => event.kind == 9000),
      hasLength(3), // Avery, once in each step above.
    );

    // The relay can still refuse one: a group turned off between the read
    // and the send. The send says so, and sending again goes as text.
    final manyZero = _manyGroup(0);
    await openComposer();
    await tester.enterText(composer, '@many0');
    await app.settle(const Duration(seconds: 1));
    await tester.tap(
      find.descendant(of: popover, matching: find.text('many0')),
    );
    await app.settle(const Duration(seconds: 1));
    await tester.enterText(composer, '${draft()}is closed');
    await app.settle(const Duration(seconds: 1));
    bool namesMany(NostrEvent event) =>
        event.tags.any((tag) => tag[0] == 'g' && tag[1] == manyZero);
    app.relay.rejectNext(groupTagRefusal, match: namesMany);
    app.relay.onPublish = (event) {
      if (namesMany(event)) {
        _replaceMetadata(app.relay, groupOff(manyZero, 'many0'));
      }
    };
    await tester.tap(find.byIcon(BuzzIcons.arrowUp));
    await app.settle();
    expect(app.sees('g tag must name a mentionable group'), isTrue);
    app.relay.onPublish = null;
    // The notice goes away before the send button can be reached.
    await app.settle(const Duration(seconds: 10));
    await tester.tap(find.byIcon(BuzzIcons.arrowUp));
    await app.settle();
    final retried = app.sent(EventKind.streamMessage).last;
    expect(retried.content, '@many0 is closed');
    expect(retried.tags.where((tag) => tag[0] == 'g'), isEmpty);

    // The phone is added to eng again, and leaves a draft that mentions it
    // and a person this phone has not loaded. The draft's group key names no
    // profile, so it is never asked of the relay as an author.
    _setRoster(app.relay, relayKeys, _eng, [
      app.relay.pubkey,
      avery.public,
    ], at: tick());
    app.relay.readerGroups.add(_eng);
    await openComposer();
    await tester.enterText(composer, '@en');
    await app.settle(const Duration(seconds: 1));
    await tester.tap(find.descendant(of: popover, matching: find.text('eng')));
    await app.settle(const Duration(seconds: 1));
    await tester.enterText(composer, '${draft()}and @Qui');
    await app.settle(const Duration(seconds: 1));
    await tester.tap(
      find.descendant(of: popover, matching: find.text('Quinn')),
    );
    await app.settle(const Duration(seconds: 1));
    await tester.enterText(composer, '${draft()}tomorrow');
    await app.settle(const Duration(seconds: 2));

    // While the app is closed, messages mention the group. On the next launch
    // the relay's document arrives only after the first catch-up has read the
    // channels; the mentions still earn attention then, the one in quiet too,
    // though it is older than the newest mentions Activity reads.
    await app.quit();
    // Many mentions of eng in random, and one in a channel nothing else
    // mentions a group in.
    app.relay.seed([
      app.relay.sign(
        kind: EventKind.streamMessage,
        content: '@eng the quiet one',
        createdAt: tick(),
        author: avery,
        tags: [
          ['h', _quiet],
          ['g', _eng],
        ],
      ),
      for (var i = 0; i < 60; i++)
        app.relay.sign(
          kind: EventKind.streamMessage,
          content: '@eng busy $i',
          createdAt: tick(),
          author: avery,
          tags: [
            ['h', _random],
            ['g', _eng],
          ],
        ),
    ]);
    relayInfo = Completer<void>();
    await app.launch();
    await app.openTab('Messages');
    // The row may also announce how many updates it holds.
    String? random() => app.badges.entries
        .where((entry) => entry.key.startsWith('random'))
        .map((entry) => entry.value)
        .firstOrNull;
    // The relay's document is not read yet: mentions are read as main reads
    // them, by `#p`, so a group mention is ordinary unread until it is.
    await app.settle();
    expect(random(), 'Unread');
    expect(app.badges['quiet'], 'Unread');
    relayInfo.complete();
    await app.settle(_listReads);
    expect(random(), 'Needs your attention');
    expect(app.badges['quiet'], 'Needs your attention');

    // The restored draft's group key and its person are both in the open
    // composer, and only real keys were ever asked for as authors.
    await app.tapText('general');
    await app.settle(const Duration(seconds: 2));
    // The restored draft shows collapsed; a tap opens it.
    await tester.tap(find.textContaining('tomorrow', findRichText: true));
    await app.settle(const Duration(seconds: 1));
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      '@eng and @Quinn tomorrow',
    );
    final authors = [
      for (final filter in everyFilter())
        ...((filter['authors'] as List?) ?? const []).cast<String>(),
    ];
    expect(
      authors.where((author) => !RegExp(r'^[0-9a-f]{64}$').hasMatch(author)),
      isEmpty,
    );

    // Groups never entered the channel list's own reads and subscriptions:
    // no `#h` names one.
    final groupIds = {_eng, _staff, _ops, _design, ...manyIds};
    expect(everyFilter().where((f) => _namesInH(f, groupIds)), isEmpty);
    expect(app.badges.keys.where((name) => name.contains('eng')), isEmpty);

    // The restored draft is sent while eng is on, and the prompt asks about
    // eng's member and Quinn. While it is open an admin turns eng off, and
    // Invite still adds both, as shown: the message keeps its `g` tag, and
    // the relay, which here takes it, decides what to do with it.
    await app.settle(_listReads);
    // The relay applies an add to the channel's roster, as it would.
    app.relay.onPublish = (event) {
      if (event.kind != 9000) return;
      final channel = event.getTagValue('h');
      final roster = app.relay.stored.lastWhere(
        (stored) => stored.kind == 39002 && stored.getTagValue('d') == channel,
      );
      app.relay.stored.remove(roster);
      app.relay.seed([
        app.relay.sign(
          kind: 39002,
          createdAt: tick(),
          tags: [
            ...roster.tags,
            ['p', event.getTagValue('p')!],
          ],
        ),
      ]);
    };
    await tester.tap(find.byIcon(BuzzIcons.arrowUp));
    await app.settle();
    expect(find.widgetWithText(TextButton, 'Invite'), findsOneWidget);
    await adminEditsEng(mentionable: false);
    await app.tapText('Invite');
    await app.settle(const Duration(seconds: 1));
    expect(
      [
        for (final event in app.relay.published)
          if (event.kind == 9000) event.getTagValue('p'),
      ],
      [quinn.public, avery.public],
    );
    final invited = app.sent(EventKind.streamMessage).last;
    expect(invited.content, '@eng and @Quinn tomorrow');
    expect(invited.tags.where((tag) => tag[0] == 'g').toList(), [
      ['g', _eng],
    ]);
    expect(invited.tags.where((tag) => tag[0] == 'p').toList(), [
      ['p', quinn.public],
    ]);
    await app.quit();
  });

  // The reads of group metadata by id that a send makes of the groups it names
  // (queries to the writer: a replica may not have heard of a change).
  bool sendTimeRead(Map<String, dynamic> filter) =>
      (filter['kinds'] as List?)?.contains(39000) == true &&
      (filter['#t'] as List?)?.contains('mentionable') == true &&
      filter['#d'] != null &&
      filter['consistency'] == 'strong';

  int sendTimeReads(FakeRelay relay) => [
    for (final query in relay.queries)
      for (final filter in query)
        if (sendTimeRead(filter)) filter,
  ].length;

  Future<void> resume(WidgetTester tester) async {
    for (final state in [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
  }

  // A refused send is a failed send: sending again reads the group again and
  // sends it as text, with a channel refresh in between or not.
  for (final refresh in [false, true]) {
    testWidgets(
      'a forum post the relay refuses for a group tag reads the group '
      'again, and sending again goes as text'
      '${refresh ? ', with a refresh before the retry' : ''}',
      (tester) async {
        const forum = 'cccccccc-cccc-4ccc-8ccc-cccccccccccc';
        final relayKeys = nostr.Keys.generate();
        final avery = nostr.Keys.generate();
        var clock = DateTime.now().millisecondsSinceEpoch ~/ 1000;
        final launchedAt = clock;
        NostrEvent engMetadata(FakeRelay relay, {required bool mentionable}) =>
            relay.sign(
              kind: 39000,
              author: relayKeys,
              createdAt: ++clock,
              tags: [
                ['d', _eng],
                ['name', 'eng'],
                ['t', 'group'],
                if (mentionable) ['t', 'mentionable'],
                ['handle', 'eng'],
                if (mentionable) ['mentionable'],
              ],
            );
        final app = await AppJourney.start(
          tester,
          channels: {forum: 'ideas'},
          overrides: [
            relayDocumentOverride(
              () => Future.value(
                RelayInformation(
                  self: relayKeys.public,
                  extensions: const {'buzz-mentionable-groups'},
                ),
              ),
            ),
          ],
          beforeLaunch: (app) {
            app.relay.stored.removeWhere(
              (event) => event.kind == 39000 && event.getTagValue('d') == forum,
            );
            app.relay.seed([
              app.relay.sign(
                kind: 39000,
                tags: [
                  ['d', forum],
                  ['name', 'ideas'],
                  ['t', 'forum'],
                  ['public'],
                ],
              ),
              engMetadata(app.relay, mentionable: true),
              app.relay.sign(
                kind: EventKind.forumPost,
                content: 'first post',
                createdAt: launchedAt - 100,
                author: avery,
                tags: [
                  ['h', forum],
                ],
              ),
              app.relay.sign(
                kind: 39002,
                author: relayKeys,
                tags: [
                  ['d', _eng],
                  ['t', 'group'],
                  ['p', app.relay.pubkey],
                  ['p', avery.public],
                ],
              ),
              app.relay.sign(
                kind: EventKind.memberAddedNotification,
                createdAt: launchedAt - 500,
                author: relayKeys,
                tags: [
                  ['p', app.relay.pubkey],
                  ['h', _eng],
                  ['t', 'group'],
                ],
              ),
            ]);
          },
        );
        // Mobile lists no forums: this one is reached from a mention of the
        // phone in a post, and answered in its thread.
        app.relay.deliver(
          app.relay.sign(
            kind: EventKind.forumPost,
            content: 'please weigh in',
            createdAt: ++clock,
            author: avery,
            tags: [
              ['h', forum],
              ['p', app.relay.pubkey],
            ],
          ),
        );
        await app.openTab('Activity');
        await app.tapText('All Activity');
        await app.tapText('please weigh in');
        await app.settle(const Duration(seconds: 3));
        await tester.tap(find.byTooltip('New post'));
        await app.settle(const Duration(seconds: 1));
        await tester.tap(find.text('Write your post…'));
        await app.settle(const Duration(seconds: 1));
        final composer = find.byType(TextField);
        final popover = find.byKey(
          const ValueKey('mention-suggestions-popover'),
        );
        await tester.enterText(composer, '@en');
        await app.settle(const Duration(seconds: 1));
        await tester.tap(
          find.descendant(of: popover, matching: find.text('eng')),
        );
        await app.settle(const Duration(seconds: 1));
        await tester.enterText(
          composer,
          '${tester.widget<TextField>(composer).controller!.text}new idea',
        );
        await app.settle(const Duration(seconds: 1));
        await tester.tap(find.byIcon(BuzzIcons.arrowUp));
        await app.settle();
        app.expectSees(['1 member of @eng is not in this conversation']);
        // An admin turns eng off with the prompt open, and the phone hears
        // nothing of it. The relay rejects the post for its `g` tag.
        _replaceMetadata(app.relay, engMetadata(app.relay, mentionable: false));
        app.relay.rejectNext(
          groupTagRefusal,
          match: (event) =>
              event.tags.any((tag) => tag[0] == 'g' && tag[1] == _eng),
        );
        final lists = _listRosterQueries(app.relay);
        final reads = sendTimeReads(app.relay);
        await app.tapText('Invite');
        await app.settle(const Duration(milliseconds: 500));
        expect(app.sees('g tag must name a mentionable group'), isTrue);
        await app.settle(const Duration(seconds: 1));
        expect(
          [
            for (final event in app.relay.published)
              if (event.kind == 9000) event.getTagValue('p'),
          ],
          [avery.public],
        );
        // The refusal is a failed send: the draft is back.
        expect(
          find.textContaining('new idea', findRichText: true),
          findsOneWidget,
        );
        // The refusal itself reads nothing.
        await app.settle(const Duration(seconds: 1));
        expect(sendTimeReads(app.relay), reads);
        if (refresh) {
          // A channel refresh in the middle changes nothing for the retry.
          await resume(tester);
          await app.settle(const Duration(seconds: 2));
        }
        // The next send reads the group once more, and sends it as text.
        final beforeRetry = sendTimeReads(app.relay);
        await tester.tap(find.byIcon(BuzzIcons.arrowUp));
        await app.settle(const Duration(seconds: 2));
        expect(sendTimeReads(app.relay), beforeRetry + 1);
        if (!refresh) {
          // No group read of the channel list.
          expect(_listRosterQueries(app.relay), lists);
        }
        final posts = app.sent(EventKind.forumPost);
        expect(posts, hasLength(2));
        expect(posts.last.content, '@eng new idea');
        expect(posts.last.tags.where((tag) => tag[0] == 'g'), isEmpty);
        expect(
          app.relay.published.where((event) => event.kind == 9000),
          hasLength(1),
        );
        await app.quit();
      },
    );
  }

  // A send reads the metadata of the groups it names, once, and nothing when
  // it names none.
  testWidgets('a send that names no group does no group read, and one that '
      'names a group does one', (tester) async {
    final relayKeys = nostr.Keys.generate();
    final avery = nostr.Keys.generate();
    final launchedAt = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final app = await AppJourney.start(
      tester,
      channels: {_general: 'general', _random: 'random'},
      overrides: [
        relayDocumentOverride(
          () => Future.value(
            RelayInformation(
              self: relayKeys.public,
              extensions: const {'buzz-mentionable-groups'},
            ),
          ),
        ),
      ],
      beforeLaunch: (app) {
        app.relay.seed([
          app.relay.sign(
            kind: 39000,
            author: relayKeys,
            createdAt: launchedAt - 1000,
            tags: [
              ['d', _eng],
              ['name', 'eng'],
              ['t', 'group'],
              ['t', 'mentionable'],
              ['handle', 'eng'],
              ['mentionable'],
            ],
          ),
          app.relay.sign(
            kind: 39002,
            author: relayKeys,
            tags: [
              ['d', _eng],
              ['t', 'group'],
              ['p', app.relay.pubkey],
              ['p', avery.public],
            ],
          ),
          app.relay.sign(
            kind: EventKind.streamMessage,
            content: 'morning',
            createdAt: launchedAt - 100,
            author: avery,
            tags: [
              ['h', _general],
            ],
          ),
          app.relay.sign(
            kind: EventKind.streamMessage,
            content: 'standup notes',
            createdAt: launchedAt - 90,
            author: avery,
            tags: [
              ['h', _random],
            ],
          ),
        ]);
      },
    );
    await app.openTab('Messages');
    final reads = sendTimeReads(app.relay);
    await app.tapText('random');
    await app.send('a plain note');
    await app.settle(const Duration(seconds: 2));
    expect(app.sent(EventKind.streamMessage).single.content, 'a plain note');
    expect(sendTimeReads(app.relay), reads);
    await app.back();
    await app.tapText('general');
    await tester.tap(find.text('Message'));
    await app.settle(const Duration(seconds: 1));
    final popover = find.byKey(const ValueKey('mention-suggestions-popover'));
    await tester.enterText(find.byType(TextField), '@en');
    await app.settle(const Duration(seconds: 1));
    await tester.tap(find.descendant(of: popover, matching: find.text('eng')));
    await app.settle(const Duration(seconds: 1));
    await tester.tap(find.byIcon(BuzzIcons.arrowUp));
    await app.settle(const Duration(seconds: 2));
    // Naming eng reads it once: the prompt asks about its members outside.
    expect(sendTimeReads(app.relay), reads + 1);
    app.expectSees(['1 member of @eng is not in this conversation']);
    await app.tapText('Do nothing');
    expect(sendTimeReads(app.relay), reads + 1);
    final sent = app.sent(EventKind.streamMessage).last;
    expect(sent.tags.where((tag) => tag[0] == 'g').toList(), [
      ['g', _eng],
    ]);
    await app.quit();
  });

  // A phone in eng, and a relay whose replicas can lag behind its writer.
  Future<
    ({
      AppJourney app,
      ProviderContainer container,
      nostr.Keys relayKeys,
      nostr.Keys avery,
      int clock,
    })
  >
  startInEng(WidgetTester tester) async {
    final relayKeys = nostr.Keys.generate();
    final avery = nostr.Keys.generate();
    final clock = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final app = await AppJourney.start(
      tester,
      channels: {_general: 'general'},
      overrides: [
        relayDocumentOverride(
          () => Future.value(
            RelayInformation(
              self: relayKeys.public,
              extensions: const {'buzz-mentionable-groups'},
            ),
          ),
        ),
      ],
      beforeLaunch: (app) {
        app.relay.seed([
          app.relay.sign(
            kind: 39000,
            author: relayKeys,
            createdAt: clock - 1000,
            tags: [
              ['d', _eng],
              ['name', 'eng'],
              ['t', 'group'],
              ['t', 'mentionable'],
              ['handle', 'eng'],
              ['mentionable'],
            ],
          ),
          app.relay.sign(
            kind: EventKind.streamMessage,
            content: 'morning',
            createdAt: clock - 100,
            author: avery,
            tags: [
              ['h', _general],
            ],
          ),
        ]);
        _setRoster(app.relay, relayKeys, _eng, [
          app.relay.pubkey,
          avery.public,
        ], at: clock);
      },
    );
    final container = ProviderScope.containerOf(
      tester.element(find.byType(App)),
      listen: false,
    );
    // The picker's groups are read once the phone is in a conversation.
    container.listen(mentionableGroupsProvider, (_, _) {});
    await app.settle(const Duration(seconds: 12));
    expect(container.read(mentionableGroupsProvider).value?[_eng], isNotNull);
    return (
      app: app,
      container: container,
      relayKeys: relayKeys,
      avery: avery,
      clock: clock,
    );
  }

  // Until the relay's document is read, it is not known whether it routes
  // group mentions, so a draft that names a group is not sent with its tag.
  testWidgets('a restored draft that names a group is not sent while the '
      'relay’s document is unread, and is sent once it is', (tester) async {
    final relayKeys = nostr.Keys.generate();
    final avery = nostr.Keys.generate();
    final clock = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    var document = Completer<void>()..complete();
    final app = await AppJourney.start(
      tester,
      channels: {_general: 'general'},
      overrides: [
        relayDocumentOverride(
          () => document.future.then(
            (_) => RelayInformation(
              self: relayKeys.public,
              extensions: const {'buzz-mentionable-groups'},
            ),
          ),
        ),
      ],
      beforeLaunch: (app) {
        app.relay.seed([
          app.relay.sign(
            kind: 39000,
            author: relayKeys,
            createdAt: clock - 1000,
            tags: [
              ['d', _eng],
              ['name', 'eng'],
              ['t', 'group'],
              ['t', 'mentionable'],
              ['handle', 'eng'],
              ['mentionable'],
            ],
          ),
          app.relay.sign(
            kind: EventKind.streamMessage,
            content: 'morning',
            createdAt: clock - 100,
            author: avery,
            tags: [
              ['h', _general],
            ],
          ),
        ]);
        _setRoster(app.relay, relayKeys, _eng, [
          app.relay.pubkey,
          avery.public,
        ], at: clock);
      },
    );
    await app.openTab('Messages');
    await app.tapText('general');
    await tester.tap(find.text('Message'));
    await app.settle(const Duration(seconds: 1));
    final composer = find.byType(TextField);
    final popover = find.byKey(const ValueKey('mention-suggestions-popover'));
    await tester.enterText(composer, '@en');
    await app.settle(const Duration(seconds: 1));
    await tester.tap(find.descendant(of: popover, matching: find.text('eng')));
    await app.settle(const Duration(seconds: 1));
    await tester.enterText(
      composer,
      '${tester.widget<TextField>(composer).controller!.text}hello',
    );
    await app.settle(const Duration(seconds: 2));
    // The draft is saved, and the document is slow when the app starts again.
    await app.quit();
    document = Completer<void>();
    await app.launch();
    await app.openTab('Messages');
    await app.tapText('general');
    await tester.tap(find.textContaining('hello', findRichText: true));
    await app.settle(const Duration(seconds: 1));
    await tester.tap(find.byIcon(BuzzIcons.arrowUp));
    await app.settle(const Duration(seconds: 2));
    expect(app.sees('Couldn’t check members'), isTrue);
    expect(app.relay.published.where((e) => e.kind == 9), isEmpty);
    // Read, the document lets the send through with its group.
    document.complete();
    await app.settle(const Duration(seconds: 3));
    await tester.tap(find.byIcon(BuzzIcons.arrowUp));
    await app.settle();
    app.expectSees(['1 member of @eng is not in this conversation']);
    await app.tapText('Do nothing');
    final sent = app.sent(EventKind.streamMessage).single;
    expect(sent.tags.where((tag) => tag[0] == 'g').toList(), [
      ['g', _eng],
    ]);
    await app.quit();
  });

  // A replica that still shows a group as off, when the writer has turned it
  // on, must not decide the send: the read is from the writer.
  testWidgets('a group a lagging replica still shows as off, and the writer '
      'shows as on, is sent as a group', (tester) async {
    final run = await startInEng(tester);
    final app = run.app;
    var clock = run.clock + 10;
    NostrEvent eng({required bool mentionable}) => app.relay.sign(
      kind: 39000,
      author: run.relayKeys,
      createdAt: ++clock,
      tags: [
        ['d', _eng],
        ['name', 'eng'],
        ['t', 'group'],
        if (mentionable) ['t', 'mentionable'],
        ['handle', 'eng'],
        if (mentionable) ['mentionable'],
      ],
    );
    await app.openTab('Messages');
    await app.tapText('general');
    await tester.tap(find.text('Message'));
    await app.settle(const Duration(seconds: 1));
    final composer = find.byType(TextField);
    final popover = find.byKey(const ValueKey('mention-suggestions-popover'));
    await tester.enterText(composer, '@en');
    await app.settle(const Duration(seconds: 1));
    await tester.tap(find.descendant(of: popover, matching: find.text('eng')));
    await app.settle(const Duration(seconds: 1));
    // Off, which a replica takes in, and on again, which only the writer has.
    _replaceMetadata(app.relay, eng(mentionable: false));
    app.relay.lagReplica();
    _replaceMetadata(app.relay, eng(mentionable: true));
    await tester.tap(find.byIcon(BuzzIcons.arrowUp));
    await app.settle();
    app.expectSees(['1 member of @eng is not in this conversation']);
    await app.tapText('Do nothing');
    final sent = app.sent(EventKind.streamMessage).single;
    expect(sent.tags.where((tag) => tag[0] == 'g').toList(), [
      ['g', _eng],
    ]);
    await app.quit();
  });

  // When the first read of the relay's document failed, Retry reads it again
  // at once instead of waiting for the next scheduled read (five minutes).
  // A draft edited while that read is out is not what Retry was tapped on: it
  // is not sent, and the edit stays in the editor.
  // Retry is of the draft that failed: written over after the failure, or
  // edited while the document is read, it sends nothing.
  for (final mode in ['plain', 'edited', 'replaced']) {
    final edited = mode == 'edited';
    final replaced = mode == 'replaced';
    testWidgets('Retry of a send that waits on a relay document that failed to '
        'load reads it again, '
        '${edited
            ? 'and sends nothing if the draft is edited meanwhile'
            : replaced
            ? 'and sends nothing if the draft was replaced before the tap'
            : 'and the send carries its group'}', (tester) async {
      final relayKeys = nostr.Keys.generate();
      final avery = nostr.Keys.generate();
      final clock = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      var answers = true;
      var reads = 0;
      Completer<void>? hold;
      final app = await AppJourney.start(
        tester,
        channels: {_general: 'general'},
        overrides: [
          verifiedProfileDiscoveryFetchProvider.overrideWith(
            (ref) => () async {
              reads++;
              if (!answers) throw Exception('NIP-11 status 503');
              await hold?.future;
              return {
                'self': relayKeys.public,
                'supported_extensions': ['buzz-mentionable-groups'],
              };
            },
          ),
        ],
        beforeLaunch: (app) {
          app.relay.seed([
            app.relay.sign(
              kind: 39000,
              author: relayKeys,
              createdAt: clock - 1000,
              tags: [
                ['d', _eng],
                ['name', 'eng'],
                ['t', 'group'],
                ['t', 'mentionable'],
                ['handle', 'eng'],
                ['mentionable'],
              ],
            ),
            app.relay.sign(
              kind: EventKind.streamMessage,
              content: 'morning',
              createdAt: clock - 100,
              author: avery,
              tags: [
                ['h', _general],
              ],
            ),
          ]);
          _setRoster(app.relay, relayKeys, _eng, [
            app.relay.pubkey,
            avery.public,
          ], at: clock);
        },
      );
      await app.openTab('Messages');
      await app.tapText('general');
      await tester.tap(find.text('Message'));
      await app.settle(const Duration(seconds: 1));
      final composer = find.byType(TextField);
      final popover = find.byKey(const ValueKey('mention-suggestions-popover'));
      await tester.enterText(composer, '@en');
      await app.settle(const Duration(seconds: 1));
      await tester.tap(
        find.descendant(of: popover, matching: find.text('eng')),
      );
      await app.settle(const Duration(seconds: 1));
      await tester.enterText(
        composer,
        '${tester.widget<TextField>(composer).controller!.text}hello',
      );
      await app.settle(const Duration(seconds: 2));
      // The draft is saved, and the document fails on the next start.
      await app.quit();
      answers = false;
      await app.launch();
      await app.openTab('Messages');
      await app.tapText('general');
      await tester.tap(find.textContaining('hello', findRichText: true));
      await app.settle(const Duration(seconds: 1));
      await tester.tap(find.byIcon(BuzzIcons.arrowUp));
      await app.settle(const Duration(seconds: 2));
      expect(app.sees('Couldn’t check members'), isTrue);
      expect(app.relay.published.where((e) => e.kind == 9), isEmpty);
      // The endpoint is back; Retry reads the document now, not in five minutes.
      answers = true;
      final before = reads;
      if (replaced) {
        // The draft is cleared and a plain note typed, with the error showing.
        await tester.enterText(find.byType(TextField), 'a plain note');
        await app.settle(const Duration(milliseconds: 500));
        await app.tapText('Retry');
        expect(reads, before);
        expect(app.relay.published.where((e) => e.kind == 9), isEmpty);
        expect(
          tester.widget<TextField>(find.byType(TextField)).controller!.text,
          'a plain note',
        );
        await app.quit();
        return;
      }
      if (edited) hold = Completer<void>();
      await app.tapText('Retry');
      if (edited) {
        await app.settle(const Duration(seconds: 1));
        await tester.enterText(find.byType(TextField), 'something else');
        await app.settle(const Duration(milliseconds: 500));
        hold!.complete();
        await app.settle(const Duration(seconds: 3));
        expect(reads, greaterThan(before));
        expect(app.relay.published.where((e) => e.kind == 9), isEmpty);
        expect(
          tester.widget<TextField>(find.byType(TextField)).controller!.text,
          'something else',
        );
        await app.quit();
        return;
      }
      await app.settle(const Duration(seconds: 2));
      expect(reads, greaterThan(before));
      app.expectSees(['1 member of @eng is not in this conversation']);
      await app.tapText('Do nothing');
      final sent = app.sent(EventKind.streamMessage).single;
      expect(sent.tags.where((tag) => tag[0] == 'g').toList(), [
        ['g', _eng],
      ]);
      await app.quit();
    });
  }

  // A failed send's row in the composer, as a recovered upload leaves one:
  // saved text that names eng, with a Retry of its own.
  Future<void> seedFailedRow(
    ({
      AppJourney app,
      ProviderContainer container,
      nostr.Keys relayKeys,
      nostr.Keys avery,
      int clock,
    })
    run,
  ) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      'compose_drafts_v1:https://relay.test:${run.app.relay.pubkey}',
      jsonEncode([
        {
          'key': 'upload:row-1',
          'channel_id': _general,
          'text': '@eng from a row',
          'mentions': [
            {'start': 0, 'end': 4, 'pubkey': groupMentionKey(_eng)},
          ],
          'updated_at': DateTime.now().millisecondsSinceEpoch ~/ 1000,
        },
      ]),
    );
    run.container.invalidate(composeDraftsProvider);
  }

  // A row's Retry and the composer's Send are different sends: one waiting on
  // its check of the groups does not hold up the other.
  testWidgets('a composer Send during a failed row’s check of its groups '
      'still sends', (tester) async {
    final run = await startInEng(tester);
    final app = run.app;
    await seedFailedRow(run);
    await app.openTab('Messages');
    await app.tapText('general');
    await app.settle(const Duration(seconds: 1));
    // The composer's draft is written first, so its revision is the one the
    // row's check starts under.
    await tester.tap(find.text('Message'));
    await app.settle(const Duration(seconds: 1));
    await tester.enterText(find.byType(TextField), 'a plain note');
    await app.settle(const Duration(milliseconds: 500));
    final held = app.relay.delayQuery(sendTimeRead);
    await tester.tap(find.bySemanticsLabel(RegExp('^Retry @eng')));
    await app.settle(const Duration(milliseconds: 500));
    expect(sendTimeReads(app.relay), 1);
    await tester.tap(find.byIcon(BuzzIcons.arrowUp));
    await app.settle(const Duration(seconds: 1));
    expect(
      [for (final m in app.sent(EventKind.streamMessage)) m.content],
      ['a plain note'],
    );
    held.complete();
    await app.settle(const Duration(seconds: 1));
    await app.quit();
  });

  testWidgets('a failed row’s Retry during the composer’s check of its groups '
      'still runs', (tester) async {
    final run = await startInEng(tester);
    final app = run.app;
    await seedFailedRow(run);
    await app.openTab('Messages');
    await app.tapText('general');
    await tester.tap(find.text('Message'));
    await app.settle(const Duration(seconds: 1));
    final composer = find.byType(TextField);
    final popover = find.byKey(const ValueKey('mention-suggestions-popover'));
    await tester.enterText(composer, '@en');
    await app.settle(const Duration(seconds: 1));
    await tester.tap(find.descendant(of: popover, matching: find.text('eng')));
    await app.settle(const Duration(seconds: 1));
    final held = app.relay.delayQuery(sendTimeRead);
    await tester.tap(find.byIcon(BuzzIcons.arrowUp));
    await app.settle(const Duration(milliseconds: 500));
    expect(sendTimeReads(app.relay), 1);
    await tester.tap(find.bySemanticsLabel(RegExp('^Retry @eng')));
    await app.settle(const Duration(milliseconds: 500));
    // The row's own check read the group too.
    expect(sendTimeReads(app.relay), 2);
    held.complete();
    await app.settle(const Duration(seconds: 1));
    await app.quit();
  });

  // The Retry a failed check of a row offers is the row's: typing in the
  // composer meanwhile does not take it away.
  testWidgets('typing in the composer before the Retry of a failed row’s '
      'check of its groups still sends the row', (tester) async {
    final relayKeys = nostr.Keys.generate();
    final avery = nostr.Keys.generate();
    final clock = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    var answers = false;
    final app = await AppJourney.start(
      tester,
      channels: {_general: 'general'},
      overrides: [
        verifiedProfileDiscoveryFetchProvider.overrideWith(
          (ref) => () async {
            if (!answers) throw Exception('NIP-11 status 503');
            return {
              'self': relayKeys.public,
              'supported_extensions': ['buzz-mentionable-groups'],
            };
          },
        ),
      ],
      beforeLaunch: (app) {
        app.relay.seed([
          app.relay.sign(
            kind: 39000,
            author: relayKeys,
            createdAt: clock - 1000,
            tags: [
              ['d', _eng],
              ['name', 'eng'],
              ['t', 'group'],
              ['t', 'mentionable'],
              ['handle', 'eng'],
              ['mentionable'],
            ],
          ),
          app.relay.sign(
            kind: EventKind.streamMessage,
            content: 'morning',
            createdAt: clock - 100,
            author: avery,
            tags: [
              ['h', _general],
            ],
          ),
        ]);
        _setRoster(app.relay, relayKeys, _eng, [
          app.relay.pubkey,
          avery.public,
        ], at: clock);
      },
    );
    final container = ProviderScope.containerOf(
      tester.element(find.byType(App)),
      listen: false,
    );
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      'compose_drafts_v1:https://relay.test:${app.relay.pubkey}',
      jsonEncode([
        {
          'key': 'upload:row-1',
          'channel_id': _general,
          'text': '@eng from a row',
          'mentions': [
            {'start': 0, 'end': 4, 'pubkey': groupMentionKey(_eng)},
          ],
          'updated_at': clock,
        },
      ]),
    );
    container.invalidate(composeDraftsProvider);
    await app.openTab('Messages');
    await app.tapText('general');
    await app.settle(const Duration(seconds: 1));
    // The relay's document is unread, so the check of the row's group fails.
    await tester.tap(find.bySemanticsLabel(RegExp('^Retry @eng')));
    await app.settle(const Duration(seconds: 2));
    expect(app.sees('Couldn’t check members'), isTrue);
    // Something typed in the composer, the endpoint back, and Retry on the
    // error: the row's, not the composer's.
    await tester.tap(find.text('Message'));
    await app.settle(const Duration(seconds: 1));
    await tester.enterText(find.byType(TextField), 'meanwhile');
    await app.settle(const Duration(milliseconds: 500));
    answers = true;
    await tester.tap(find.text('Retry').last);
    await app.settle(const Duration(seconds: 2));
    app.expectSees(['1 member of @eng is not in this conversation']);
    await app.tapText('Do nothing');
    final sent = app.sent(EventKind.streamMessage).single;
    expect(sent.content, '@eng from a row');
    expect(sent.tags.where((tag) => tag[0] == 'g').toList(), [
      ['g', _eng],
    ]);
    await app.quit();
  });

  // The check a send makes of its groups runs once for two taps.
  testWidgets('a second tap on Send, while the groups are being read for the '
      'first, reads nothing more', (tester) async {
    final run = await startInEng(tester);
    final app = run.app;
    await app.openTab('Messages');
    await app.tapText('general');
    await tester.tap(find.text('Message'));
    await app.settle(const Duration(seconds: 1));
    final composer = find.byType(TextField);
    final popover = find.byKey(const ValueKey('mention-suggestions-popover'));
    await tester.enterText(composer, '@en');
    await app.settle(const Duration(seconds: 1));
    await tester.tap(find.descendant(of: popover, matching: find.text('eng')));
    await app.settle(const Duration(seconds: 1));
    final reads = sendTimeReads(app.relay);
    final held = app.relay.delayQuery(sendTimeRead);
    await tester.tap(find.byIcon(BuzzIcons.arrowUp));
    await app.settle(const Duration(milliseconds: 300));
    await tester.tap(find.byIcon(BuzzIcons.arrowUp));
    await app.settle(const Duration(seconds: 1));
    expect(sendTimeReads(app.relay), reads + 1);
    held.complete();
    await app.settle();
    app.expectSees(['1 member of @eng is not in this conversation']);
    await app.tapText('Do nothing');
    expect(app.sent(EventKind.streamMessage), hasLength(1));
    await app.quit();
  });

  // A tap on a draft that has changed since is another send: the one waiting
  // on the group lookup stops, and the edited message goes out.
  testWidgets('Send tapped on an edited draft, while the groups of the first '
      'are being read, sends the edited one', (tester) async {
    final run = await startInEng(tester);
    final app = run.app;
    await app.openTab('Messages');
    await app.tapText('general');
    await tester.tap(find.text('Message'));
    await app.settle(const Duration(seconds: 1));
    final composer = find.byType(TextField);
    final popover = find.byKey(const ValueKey('mention-suggestions-popover'));
    await tester.enterText(composer, '@en');
    await app.settle(const Duration(seconds: 1));
    await tester.tap(find.descendant(of: popover, matching: find.text('eng')));
    await app.settle(const Duration(seconds: 1));
    final held = app.relay.delayQuery(sendTimeRead);
    await tester.tap(find.byIcon(BuzzIcons.arrowUp));
    await app.settle(const Duration(milliseconds: 300));
    await tester.enterText(composer, 'a plain note');
    await app.settle(const Duration(milliseconds: 300));
    await tester.tap(find.byIcon(BuzzIcons.arrowUp));
    await app.settle(const Duration(seconds: 1));
    expect(
      [for (final m in app.sent(EventKind.streamMessage)) m.content],
      ['a plain note'],
    );
    // The lookup of the first answers, too late for that draft.
    held.complete();
    await app.settle(const Duration(seconds: 2));
    // The first draft's prompt never comes up over the conversation that moved
    // on.
    expect(app.sees('1 member of @eng'), isFalse);
    expect(
      [for (final m in app.sent(EventKind.streamMessage)) m.content],
      ['a plain note'],
    );
    await app.quit();
  });

  // Whether the relay reads the mentions of the phone's groups (NIP-11
  // `live_mentions.reader_groups`) decides how the phone asks for its
  // mentions. With it, one filter returns them from every channel, joined or
  // not, live and as history, and the phone keeps no roster of its groups.
  // Without it, every read is main's: `#p` alone, no marker.
  for (final readerGroups in [true, false]) {
    testWidgets('a group-only mention ${readerGroups ? 'is' : 'is not'} a '
        'mention where the relay ${readerGroups ? 'does' : 'does not'} read '
        'the mentions of the phone’s groups', (tester) async {
      final relayKeys = nostr.Keys.generate();
      final avery = nostr.Keys.generate();
      // An open channel the phone is not in.
      const launch = 'dddddddd-dddd-4ddd-8ddd-dddddddddddd';
      var clock = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      int tick() => clock = max(
        clock + 1,
        fake.clock.now().millisecondsSinceEpoch ~/ 1000,
      );
      final app = await AppJourney.start(
        tester,
        channels: {_general: 'general', _random: 'random'},
        overrides: [
          relayDocumentOverride(
            () => Future.value(
              RelayInformation(
                self: relayKeys.public,
                extensions: {
                  'buzz-mentionable-groups',
                  if (readerGroups) 'buzz-live-mentions',
                },
                readerGroupMentions: readerGroups ? readerGroupMentions : null,
              ),
            ),
          ),
        ],
        beforeLaunch: (app) {
          app.relay.readerGroups.add(_eng);
          // The plain `#p` request is refused; the mentions filter is a
          // request of its own, and opens all the same.
          if (readerGroups) {
            app.relay.refuseReq(
              (filter) =>
                  (filter['kinds'] as List?)?.contains(43001) == true &&
                  filter['#t'] == null,
              'restricted: not now',
            );
          }
          app.relay.seed([
            app.relay.sign(
              kind: 39000,
              tags: [
                ['d', launch],
                ['name', 'launch'],
                ['t', 'stream'],
                ['public'],
              ],
            ),
            // Older, in the channel the phone is not in: one group mention
            // under a page of quiet agent messages that name the group too.
            _groupMention(
              app.relay,
              launch,
              'behind quiet',
              avery,
              clock - 3000,
            ),
            for (var i = 0; i < 50; i++)
              app.relay.sign(
                kind: EventKind.streamMessage,
                content: '@eng agents only $i',
                createdAt: clock - 2900 + i,
                author: avery,
                tags: [
                  ['h', launch],
                  ['g', _eng],
                  ['audience', 'agents'],
                ],
              ),
            // Sent before the launch, in the channel the phone is not in.
            _groupMention(
              app.relay,
              launch,
              'stored launch note',
              avery,
              tick(),
            ),
          ]);
        },
      );
      await app.openTab('Messages');
      await app.settle();

      // Live, in a channel the phone is in and in one it is not.
      app.relay.deliver(
        _groupMention(app.relay, _general, 'live general note', avery, tick()),
      );
      app.relay.deliver(
        _groupMention(app.relay, launch, 'live launch note', avery, tick()),
      );
      await app.settle();
      expect(
        app.badges['general'],
        readerGroups ? 'Needs your attention' : 'Unread',
      );
      expect(app.badges.keys.where((name) => name.contains('launch')), isEmpty);

      if (readerGroups) {
        // The relay ends the live mentions after admitting them (the switch
        // turned off and on, say): the phone opens them again after a
        // backoff, so a later mention from a channel it is not in still
        // reaches Activity without a refresh of its own.
        bool marked(Map<String, dynamic> filter) =>
            (filter['#t'] as List?)?.contains('buzz:mentions') == true;
        int liveReqs() => app.relay.reqs
            .where(
              (req) =>
                  req.skip(2).any((f) => marked(f as Map<String, dynamic>)),
            )
            .length;
        final before = liveReqs();
        app.relay.closeLive(marked, 'unsupported: live mentions are off');
        await app.settle(const Duration(seconds: 8));
        expect(liveReqs(), before + 1);
        app.relay.deliver(
          _groupMention(app.relay, launch, 'after reopening', avery, tick()),
        );
        await app.settle();

        // A live mention, then a history read from a replica that has not
        // seen it: Activity keeps the live one.
        final container = ProviderScope.containerOf(
          tester.element(find.byType(App)),
          listen: false,
        );
        List<String> shownMentions() => [
          for (final row in container.read(inboxItemsProvider))
            for (final item in row.groupItems)
              if (item.category == 'mention') item.content,
        ];
        app.relay.lagReplica();
        app.relay.deliver(
          _groupMention(app.relay, launch, 'during lag', avery, tick()),
        );
        // One more, deleted before the replica catches up: no history read
        // will ever return it.
        final deleted = _groupMention(
          app.relay,
          launch,
          'deleted later',
          avery,
          tick(),
        );
        app.relay.deliver(deleted);
        await app.settle();
        expect(
          shownMentions(),
          containsAll(['@eng during lag', '@eng deleted later']),
        );
        app.relay.stored.remove(deleted);
        app.relay.catchUpReplica();
        // A few complete reads that cover its time and leave it out, and
        // Activity lets it go; the one they return stays.
        for (var i = 0; i < 3; i++) {
          await container.read(activityProvider.notifier).refresh();
          await app.settle();
        }
        expect(shownMentions(), contains('@eng during lag'));
        expect(shownMentions(), isNot(contains('@eng deleted later')));

        // The relay drops one from live delivery without a word, and the
        // first foreground check of the mentions' history reads a replica
        // that has not seen it: the next check finds it.
        app.relay.lagReplica();
        app.relay.seed([
          _groupMention(app.relay, launch, 'dropped live', avery, tick()),
        ]);
        await app.settle(const Duration(minutes: 2, seconds: 10));
        expect(shownMentions(), isNot(contains('@eng dropped live')));
        app.relay.catchUpReplica();
        await app.settle(const Duration(minutes: 2));
      }

      // Left: the relay no longer returns the group's mentions.
      app.relay.readerGroups.remove(_eng);
      app.relay.deliver(
        _groupMention(app.relay, _random, 'after leaving', avery, tick()),
      );
      await app.settle();
      expect(app.badges['random'], 'Unread');

      // Activity lists them as mentions, worded for a group the phone is in.
      await app.openTab('Activity');
      await app.settle();
      expect(app.sees("mentioned a group you're in"), readerGroups);
      final inbox = ProviderScope.containerOf(
        tester.element(find.byType(App)),
        listen: false,
      ).read(inboxItemsProvider);
      final mentions = {
        for (final row in inbox)
          for (final item in row.groupItems)
            if (item.category == 'mention') item.content,
      };
      expect(
        mentions,
        readerGroups
            ? {
                '@eng stored launch note',
                '@eng behind quiet',
                '@eng live general note',
                '@eng live launch note',
                '@eng after reopening',
                '@eng during lag',
                '@eng dropped live',
              }
            : isEmpty,
      );
      expect([
        for (final row in inbox)
          for (final item in row.groupItems) item.content,
      ], isNot(contains('@eng after leaving')));

      final filters = [
        for (final query in app.relay.queries) ...query,
        for (final req in app.relay.reqs) ...req.skip(2).whereType<Map>(),
      ];
      bool marked(Map<dynamic, dynamic> filter) =>
          (filter['#t'] as List?)?.contains('buzz:mentions') == true;
      if (readerGroups) {
        // One history read and one live subscription, each with the pair
        // for exactly the phone, and no group named.
        final pairs = filters.where(marked).toList();
        expect(pairs, isNotEmpty);
        for (final filter in pairs) {
          // A history read always carries a window.
          if (filter['limit'] != 0 &&
              app.relay.queries.any((q) => q.contains(filter))) {
            expect(filter['since'], isNotNull, reason: '$filter');
          }
          expect(filter['#t'], readerMentionsMarkers);
          expect(filter['#p'], [app.relay.pubkey]);
          expect(filter['#g'], isNull);
        }
        expect(
          app.relay.reqs.where(
            (req) => req.skip(2).any((f) => marked(f as Map)),
          ),
          isNotEmpty,
          reason: 'live',
        );
        expect(
          app.relay.queries.where((query) => query.any(marked)),
          isNotEmpty,
          reason: 'history',
        );
      } else {
        // Main's reads: the mentions of the phone by `#p` alone.
        expect(filters.where(marked), isEmpty);
        expect(
          filters.where(
            (filter) =>
                filter['#p'] is List &&
                (filter['#p'] as List).contains(app.relay.pubkey) &&
                (filter['kinds'] as List?)?.contains(40002) == true,
          ),
          isNotEmpty,
        );
      }
      // No group is ever named, by `#g` or `#h`, nor its roster read.
      expect(filters.where((f) => f['#g'] != null), isEmpty);
      expect(filters.where((f) => _namesInH(f, {_eng})), isEmpty);

      // Joining again counts only what the relay receives from then on: the
      // mention sent while the phone was out stays out, after a fresh read
      // too. The relay decides this; the phone adds nothing back on a join.
      app.relay.readerGroups.add(_eng);
      await ProviderScope.containerOf(
        tester.element(find.byType(App)),
        listen: false,
      ).read(activityProvider.notifier).refresh();
      await app.settle();
      expect([
        for (final row in ProviderScope.containerOf(
          tester.element(find.byType(App)),
          listen: false,
        ).read(inboxItemsProvider))
          for (final item in row.groupItems)
            if (item.category == 'mention') item.content,
      ], isNot(contains('@eng after leaving')));
      await app.quit();
    });
  }

  // The relay's verdict is kept with the message: once the bounded set of
  // what it returned has moved past a group mention, the mention still
  // counts, in a channel muted after that too.
  testWidgets('a kept group mention stays a mention after the relay’s '
      'newer mentions crowd it out and its channel is muted', (tester) async {
    final relayKeys = nostr.Keys.generate();
    final avery = nostr.Keys.generate();
    const elsewhere = 'eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee';
    // A DM with Avery.
    const dm = 'ffffffff-ffff-4fff-8fff-ffffffffffff';
    var clock = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    int tick() =>
        clock = max(clock + 1, fake.clock.now().millisecondsSinceEpoch ~/ 1000);
    final app = await AppJourney.start(
      tester,
      channels: {_general: 'general', _random: 'random'},
      overrides: [
        relayDocumentOverride(
          () => Future.value(
            RelayInformation(
              self: relayKeys.public,
              extensions: const {
                'buzz-mentionable-groups',
                'buzz-live-mentions',
              },
              readerGroupMentions: readerGroupMentions,
            ),
          ),
        ),
      ],
      beforeLaunch: (app) {
        app.relay.readerGroups.add(_eng);
        app.relay.seed([
          app.relay.sign(
            kind: 39002,
            tags: [
              ['d', dm],
              ['p', app.relay.pubkey],
              ['p', avery.public],
            ],
          ),
          app.relay.sign(
            kind: 39000,
            tags: [
              ['d', dm],
              ['name', 'avery'],
              ['t', 'dm'],
              ['private'],
              ['p', app.relay.pubkey],
              ['p', avery.public],
            ],
          ),
        ]);
      },
    );
    final container = ProviderScope.containerOf(
      tester.element(find.byType(App)),
      listen: false,
    );
    await app.openTab('Messages');
    await app.settle();
    final mention = _groupMention(app.relay, _random, 'crowded', avery, tick());
    app.relay.deliver(mention);
    await app.settle();
    expect(app.badges['random'], 'Needs your attention');
    // And a DM that names only the group, left unread.
    final dmMention = _groupMention(app.relay, dm, 'in our DM', avery, tick());
    app.relay.deliver(dmMention);
    await app.settle();

    // More of the relay's mentions than the set keeps, from a channel the
    // phone is not in.
    // The relay holds them too, so Activity's newest mentions are theirs.
    final crowd = [
      for (var i = 0; i <= maxReaderMentions; i++)
        _groupMention(app.relay, elsewhere, 'elsewhere $i', avery, tick()),
    ];
    app.relay.seed(crowd);
    container.read(readerMentionsProvider.notifier).add(crowd);
    await container.read(activityProvider.notifier).refresh();
    await app.settle();
    expect(
      container.read(readerMentionsProvider).contains(mention.id),
      isFalse,
    );
    // Activity still lists it under Mentions, by the channel's kept verdict.
    final row = container
        .read(inboxItemsProvider)
        .firstWhere((row) => row.item.id == mention.id);
    expect(matchesInboxFilter(row, InboxFilter.mention), isTrue);
    // The DM too, though DM history reads it as activity.
    final dmRow = container
        .read(inboxItemsProvider)
        .firstWhere(
          (row) => row.groupItems.any((item) => item.id == dmMention.id),
        );
    expect(
      dmRow.groupItems.firstWhere((item) => item.id == dmMention.id).category,
      'mention',
    );

    // Muting judges the channel's kept messages again.
    container.read(channelMutesProvider.notifier).muteChannel(_random);
    await app.settle();
    expect(app.badges['random'], 'Needs your attention');
    // The muted channel still counts it: a mention gets through a mute.
    expect(
      container
          .read(channelsProvider.notifier)
          .observedUnreadEventsByChannel[_random]
          ?.containsKey(mention.id),
      isTrue,
    );
    // And reading it takes its own mark, as a mention does, not the
    // channel's catch-up.
    expect(
      container
          .read(channelsProvider.notifier)
          .readerMentioned(_random, mention.id),
      isTrue,
    );
    await app.quit();
  });

  // A burst of live mentions in one relay flush is kept, and published, once
  // (the live-path rule: per flush, not per event).
  testWidgets('a burst of live mentions publishes the relay’s mentions once', (
    tester,
  ) async {
    final relayKeys = nostr.Keys.generate();
    final avery = nostr.Keys.generate();
    const elsewhere = 'eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee';
    var clock = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    int tick() =>
        clock = max(clock + 1, fake.clock.now().millisecondsSinceEpoch ~/ 1000);
    final app = await AppJourney.start(
      tester,
      channels: {_general: 'general'},
      overrides: [
        relayDocumentOverride(
          () => Future.value(
            RelayInformation(
              self: relayKeys.public,
              extensions: const {
                'buzz-mentionable-groups',
                'buzz-live-mentions',
              },
              readerGroupMentions: readerGroupMentions,
            ),
          ),
        ),
      ],
      beforeLaunch: (app) => app.relay.readerGroups.add(_eng),
    );
    final container = ProviderScope.containerOf(
      tester.element(find.byType(App)),
      listen: false,
    );
    await app.openTab('Messages');
    await app.settle();
    var published = 0;
    final listening = container.listen(
      readerMentionsProvider,
      (_, _) => published++,
    );
    for (var i = 0; i < 20; i++) {
      app.relay.deliver(
        _groupMention(app.relay, elsewhere, 'burst $i', avery, tick()),
      );
    }
    await app.settle();
    expect(container.read(readerMentionsProvider).length, 20);
    expect(published, 1);
    listening.close();
    await app.quit();
  });

  // A failed read of the community's groups is said in the picker, with a
  // Retry, rather than shown as a community with no groups.
  testWidgets('the picker says the groups could not be read, and Retry reads '
      'them again', (tester) async {
    void Function()? stopRefusing;
    final relayKeys = nostr.Keys.generate();
    final app = await AppJourney.start(
      tester,
      channels: {_general: 'general'},
      overrides: [
        relayDocumentOverride(
          () => Future.value(
            RelayInformation(
              self: relayKeys.public,
              extensions: const {'buzz-mentionable-groups'},
            ),
          ),
        ),
      ],
      beforeLaunch: (app) {
        app.relay.seed([
          app.relay.sign(
            kind: 39000,
            author: relayKeys,
            tags: [
              ['d', _eng],
              ['name', 'eng'],
              ['t', 'group'],
              ['t', 'mentionable'],
              ['handle', 'eng'],
              ['mentionable'],
            ],
          ),
        ]);
        app.teammatePosts(_general, 'morning', offline: true);
        stopRefusing = app.relay.refuseReqs(
          (filter) =>
              (filter['kinds'] as List?)?.contains(39000) == true &&
              (filter['#t'] as List?)?.contains('mentionable') == true &&
              filter['#d'] == null,
          'restricted: not now',
        );
      },
    );
    await app.settle(const Duration(seconds: 12));
    await app.openTab('Messages');
    await app.tapText('general');
    await tester.tap(find.text('Message'));
    await app.settle(const Duration(seconds: 2));
    await tester.enterText(find.byType(TextField), '@en');
    await app.settle(const Duration(seconds: 1));
    final popover = find.byKey(const ValueKey('mention-suggestions-popover'));
    expect(
      find.descendant(
        of: popover,
        matching: find.text('Could not load groups.'),
      ),
      findsOneWidget,
    );
    stopRefusing!();
    await tester.tap(
      find.descendant(of: popover, matching: find.text('Retry')),
    );
    await app.settle(const Duration(seconds: 2));
    expect(
      find.descendant(of: popover, matching: find.text('eng')),
      findsOneWidget,
    );
    expect(app.sees('Could not load groups.'), isFalse);
    await app.quit();
  });

  // The mention category has two sources, the `#p` read and the relay's
  // mentions filter, and each owns its own window: one whose read loaded
  // replaces its rows, one whose read failed keeps exactly the rows it showed
  // (past where its own read got, when only a later page failed), and
  // neither is trimmed by the other's rows or a shared cap.
  const pings = ['@me ping 0', '@me ping 1', '@me ping 2'];
  final groups = [for (var i = 0; i < 46; i++) '@eng group $i'];
  for (final (name, failing, expected) in [
    (
      'both sources load',
      <String>{},
      {...groups, '@me ping new', ...pings.take(2)},
    ),
    (
      'the mentions read fails',
      {'reader'},
      {...groups, '@eng group 46', '@me ping new', ...pings},
    ),
    ('the `#p` read fails', {'direct'}, {...groups, '@me ping new', ...pings}),
    ('both fail', {'reader', 'direct'}, {...groups, '@eng group 46', ...pings}),
    (
      'only the mentions read’s page past quiet posts fails',
      {'refill'},
      {...groups, '@me ping new', ...pings.take(2)},
    ),
  ]) {
    testWidgets('each mention source keeps its own window when $name', (
      tester,
    ) async {
      final relayKeys = nostr.Keys.generate();
      final avery = nostr.Keys.generate();
      const launch = 'dddddddd-dddd-4ddd-8ddd-dddddddddddd';
      final clock = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      late NostrEvent ping2;
      late NostrEvent group46;
      NostrEvent ping(FakeRelay relay, String text, int at) => relay.sign(
        kind: EventKind.streamMessage,
        content: '@me $text',
        createdAt: at,
        author: avery,
        tags: [
          ['h', launch],
          ['p', relay.pubkey],
        ],
      );
      final app = await AppJourney.start(
        tester,
        channels: {_general: 'general'},
        overrides: [
          relayDocumentOverride(
            () => Future.value(
              RelayInformation(
                self: relayKeys.public,
                extensions: const {
                  'buzz-mentionable-groups',
                  'buzz-live-mentions',
                },
                readerGroupMentions: readerGroupMentions,
              ),
            ),
          ),
        ],
        beforeLaunch: (app) {
          app.relay.readerGroups.add(_eng);
          ping2 = ping(app.relay, 'ping 2', clock - 4998);
          group46 = _groupMention(
            app.relay,
            launch,
            'group 46',
            avery,
            clock - 4000 + 46,
          );
          app.relay.seed([
            ping(app.relay, 'ping 0', clock - 5000),
            ping(app.relay, 'ping 1', clock - 4999),
            ping2,
            for (var i = 0; i < 46; i++)
              _groupMention(
                app.relay,
                launch,
                'group $i',
                avery,
                clock - 4000 + i,
              ),
            group46,
            // The newest is quiet, so the mentions read pages past it.
            app.relay.sign(
              kind: EventKind.streamMessage,
              content: '@eng agents only',
              createdAt: clock - 100,
              author: avery,
              tags: [
                ['h', launch],
                ['g', _eng],
                ['audience', 'agents'],
              ],
            ),
          ]);
        },
      );
      final container = ProviderScope.containerOf(
        tester.element(find.byType(App)),
        listen: false,
      );
      await app.openTab('Activity');
      await app.settle();
      Set<String> mentions() => {
        for (final row in container.read(inboxItemsProvider))
          for (final item in row.groupItems)
            if (item.category == 'mention') item.content,
      };
      expect(mentions(), {...groups, '@eng group 46', ...pings});

      // Since: the newest group mention and a ping are deleted, and a new
      // ping arrives.
      app.relay.stored
        ..remove(group46)
        ..remove(ping2);
      app.relay.seed([ping(app.relay, 'ping new', clock - 50)]);
      bool marked(Map<String, dynamic> f) =>
          (f['#t'] as List?)?.contains('buzz:mentions') == true;
      final matchers = <String, bool Function(Map<String, dynamic>)>{
        'reader': (f) => marked(f) && f['before_id'] == null,
        'refill': (f) => marked(f) && f['before_id'] != null,
        'direct': (f) =>
            !marked(f) &&
            f['#p'] != null &&
            (f['kinds'] as List?)?.contains(40002) == true &&
            f['before_id'] == null,
      };
      for (final source in failing) {
        app.relay
          ..failQuery(matchers[source]!)
          ..refuseReq(matchers[source]!, 'restricted: not now');
      }
      await container.read(activityProvider.notifier).refresh();
      await app.settle();
      expect(container.read(activityProvider).value?.complete, failing.isEmpty);
      expect(mentions(), expected);
      await app.quit();
    });
  }
}

/// A message from [author] in [channel] that names only eng.
NostrEvent _groupMention(
  FakeRelay relay,
  String channel,
  String text,
  nostr.Keys author,
  int at,
) => relay.sign(
  kind: EventKind.streamMessage,
  content: '@eng $text',
  createdAt: at,
  author: author,
  tags: [
    ['h', channel],
    ['g', _eng],
  ],
);
