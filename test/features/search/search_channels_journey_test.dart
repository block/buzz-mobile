import 'dart:async';
import 'dart:convert';
import 'dart:io' show gzip;

import 'package:buzz/features/channels/channel.dart';
import 'package:buzz/features/channels/membership_authority_store.dart';
import 'package:buzz/features/channels/channel_management_provider.dart';
import 'package:buzz/features/channels/channels_provider.dart';
import 'package:buzz/features/profile/profile_provider.dart';
import 'package:buzz/features/search/recent_searches_provider.dart';
import 'package:buzz/features/search/search_page.dart';
import 'package:buzz/features/search/search_provider.dart';
import 'package:buzz/shared/channels/open_channel_directory_storage.dart';
import 'package:buzz/shared/crypto/nip_oa.dart';
import 'package:buzz/shared/hosted/builderlab_account.dart';
import 'package:buzz/shared/hosted/hosted_relay_auth.dart';
import 'package:buzz/shared/identity_archives/identity_archives.dart';
import 'package:buzz/shared/profile/profile_event_parser.dart';
import 'package:buzz/shared/profile/profile_snapshot.dart';
import 'package:buzz/shared/profile/user_cache_provider.dart';
import 'package:buzz/shared/profile/user_profile.dart';
import 'package:buzz/shared/profile/verified_profile_owner.dart';
import 'package:buzz/shared/relay/relay.dart';
import 'package:buzz/shared/relay/relay_author_provider.dart';
import 'package:buzz/shared/relay/relay_query_response.dart';
import 'package:buzz/shared/widgets/buzz_loading_indicator.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:nostr/nostr.dart' as nostr;
import 'package:pointycastle/digests/sha256.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers/signed_event.dart';
import '../../helpers/widget_helpers.dart';

// Channel search must find open channels the user has not joined, rank names
// like desktop, and stop its spinner once every lookup is done, whichever
// lookup finishes last.
void main() {
  testWidgets('search finds unjoined open channels and settles its spinner', (
    tester,
  ) async {
    final session = _HeldSession();
    final actions = _HeldUserSearch();
    final channels = _DirectoryChannels();
    final signIn = _HeldSignIn();
    Future<String?> Function() relayKey = () async =>
        throw http.ClientException('refused');
    var keyReads = 0;
    Future<List<String?>> checkOwners(List<NostrEvent> batch) async =>
        batch.map(verifiedProfileOaOwnerPubkey).toList();
    OwnerEvidenceVerifier ownerCheck = checkOwners;

    // The last session saved these agents' profiles. Since then, one's owner
    // has changed and the relay has lost the other's profile.
    final viewer = nostr.Keys.generate();
    final owner = nostr.Keys.generate();
    final sold = nostr.Keys.generate();
    final retired = nostr.Keys.generate();
    SharedPreferences.setMockInitialValues({});
    final profiles = ProfileSnapshotStorage(
      await SharedPreferences.getInstance(),
    );
    await profiles.write(
      profiles.capture(viewer.public, 'http://community.test'),
      [
        for (final keys in [sold, retired])
          parseProfileEvent(
            _profileOf(keys, 'Helper', [_authTag(owner, keys.public)]),
          ),
      ],
    );

    await tester.pumpWidget(
      WidgetHelpers.testable(
        overrides: [
          relayConfigProvider.overrideWith(() => _Community.signedIn(viewer)),
          profileSnapshotStorageProvider.overrideWithValue(profiles),
          relaySessionProvider.overrideWith(() => session),
          channelActionsProvider.overrideWith((ref) => actions),
          channelsProvider.overrideWith(() => channels),
          relayAuthorProvider('http://community.test').overrideWith((ref) {
            keyReads++;
            return relayKey();
          }),
          hostedRelayAuthProvider.overrideWithValue(signIn),
          // Fake async can't run the isolates that check profiles.
          ownerEvidenceVerifierProvider.overrideWithValue(
            (batch) => ownerCheck(batch),
          ),
          profileEventBatchParserProvider.overrideWithValue(
            (events) async => events.map(parseProfileEvent).toList(),
          ),
          recentSearchesProvider.overrideWith(_NoRecentSearches.new),
          profileProvider.overrideWith(_Profile.new),
        ],
        child: const SearchPage(),
      ),
    );
    await tester.pumpAndSettle();
    // The people a row or conversation looks up over the socket.
    final lookups = <String>[];
    var profilesOf = (List<String> authors) => const <NostrEvent>[];
    Future<void>? holdLookups;
    session.lookUp = (authors) async {
      lookups.addAll(authors);
      await holdLookups;
      return profilesOf(authors);
    };

    final spinner = find.byType(BuzzLoadingIndicator);
    final unjoined = find.byKey(
      const ValueKey('search-channel-row-4things-id'),
    );

    // The open channel is not in the member list, so it needs the directory.
    await tester.enterText(find.byType(TextField), '4things');
    await tester.pump(const Duration(milliseconds: 300));
    expect(channels.directoryRequests, 1);
    expect(spinner, findsOneWidget);
    expect(unjoined, findsNothing);

    final joined = find.byKey(
      const ValueKey('search-channel-row-team-4things-id'),
    );
    expect(joined, findsOneWidget);

    channels.finishDirectory();
    await tester.pump();
    expect(unjoined, findsOneWidget);
    // Match rank comes before membership: the exact name leads.
    expect(
      tester.getTopLeft(unjoined).dy,
      lessThan(tester.getTopLeft(joined).dy),
    );
    expect(
      find.descendant(of: unjoined, matching: find.text('Open')),
      findsOneWidget,
    );
    // Messages and people are still searching.
    expect(spinner, findsOneWidget);

    session.searches.removeAt(0).complete(const []);
    await tester.pump();
    expect(spinner, findsOneWidget);
    // People finish last with nothing. The spinner must still stop.
    actions.searches.removeAt(0).complete(const []);
    await tester.pump();
    expect(spinner, findsNothing);
    expect(unjoined, findsOneWidget);

    // Letters in order still find the member channel, like desktop.
    await tester.enterText(find.byType(TextField), 'genral');
    await tester.pump(const Duration(milliseconds: 300));
    // The directory is already loaded for this community.
    expect(channels.directoryRequests, 1);
    expect(
      find.byKey(const ValueKey('search-channel-row-general-id')),
      findsOneWidget,
    );
    session.searches.removeAt(0).complete(const []);
    actions.searches.removeAt(0).complete(const []);
    await tester.pump();
    expect(spinner, findsNothing);

    // Nothing matches anywhere and people finish last: no endless spinner.
    await tester.enterText(find.byType(TextField), 'zzzz');
    await tester.pump(const Duration(milliseconds: 300));
    session.searches.removeAt(0).complete(const []);
    await tester.pump();
    actions.searches.removeAt(0).complete(const []);
    await tester.pump();
    expect(spinner, findsNothing);
    expect(find.text("No results for 'zzzz'"), findsOneWidget);

    // Clearing and retyping the same text starts new lookups. Late replies to
    // the first ones must not settle the second search's spinner.
    await tester.enterText(find.byType(TextField), 'again');
    await tester.pump(const Duration(milliseconds: 300));
    await tester.enterText(find.byType(TextField), '');
    await tester.pump();
    await tester.enterText(find.byType(TextField), 'again');
    await tester.pump(const Duration(milliseconds: 300));
    expect(session.searches, hasLength(2));
    expect(actions.searches, hasLength(2));
    session.searches.removeAt(0).complete(const []);
    actions.searches.removeAt(0).complete(const []);
    await tester.pump();
    expect(spinner, findsOneWidget);
    session.searches.removeAt(0).complete(const []);
    actions.searches.removeAt(0).complete(const []);
    await tester.pump();
    expect(spinner, findsNothing);

    // The Channels tab says it has no results even when People has some.
    await tester.enterText(find.byType(TextField), 'ada');
    await tester.pump(const Duration(milliseconds: 300));
    session.searches.removeAt(0).complete(const []);
    actions.searches.removeAt(0).complete(const [
      DirectoryUser(pubkey: 'ada', displayName: 'Ada'),
    ]);
    await tester.pump();
    expect(find.text("No results for 'ada'"), findsNothing);
    await tester.tap(find.text('Channels'));
    await tester.pump();
    expect(find.text("No results for 'ada'"), findsOneWidget);
    await tester.tap(find.text('All'));
    await tester.pump();

    // A failed message search must not read as "No results".
    final failed = find.byKey(const Key('search-messages-failed'));
    final retry = find.widgetWithText(TextButton, 'Retry messages');
    final noResults = find.text("No results for 'qqqq'");
    await tester.enterText(find.byType(TextField), 'qqqq');
    await tester.pump(const Duration(milliseconds: 300));
    session.searches.removeAt(0).completeError(TimeoutException('relay'));
    await tester.pump();
    expect(spinner, findsOneWidget);
    actions.searches.removeAt(0).complete(const []);
    await tester.pump();
    expect(spinner, findsNothing);
    expect(failed, findsOneWidget);
    expect(noResults, findsNothing);
    // Screen readers announce the notice when it appears.
    expect(
      find.descendant(
        of: failed,
        matching: find.byWidgetPredicate(
          (widget) =>
              widget is Semantics && widget.properties.liveRegion == true,
        ),
      ),
      findsOneWidget,
    );
    // The People tab's own search finished, so it has no notice.
    await tester.tap(find.text('People'));
    await tester.pump();
    expect(failed, findsNothing);
    expect(noResults, findsOneWidget);
    await tester.tap(find.text('All'));
    await tester.pump();

    // A retry that cannot send stays actionable without entering the queue.
    session.canSendHistoryNow = false;
    await tester.tap(retry);
    await tester.pump();
    expect(
      find.text('Try again in a moment or after reconnecting.'),
      findsOneWidget,
    );
    expect(retry, findsOneWidget);
    expect(spinner, findsNothing);
    expect(session.searches, isEmpty);
    session.canSendHistoryNow = true;

    // Retry can fail again, and searches only messages.
    await tester.tap(retry);
    await tester.pump();
    expect(spinner, findsOneWidget);
    expect(failed, findsNothing);
    expect(actions.searches, isEmpty);
    session.searches.removeAt(0).completeError(TimeoutException('relay'));
    await tester.pump();
    expect(failed, findsOneWidget);

    // A late reply to a retry must not settle the next query's search, which
    // starts without the notice.
    await tester.tap(retry);
    await tester.pump();
    await tester.enterText(find.byType(TextField), 'general');
    await tester.pump(const Duration(milliseconds: 300));
    session.searches.removeAt(0).completeError(TimeoutException('relay'));
    await tester.pump();
    expect(spinner, findsOneWidget);
    expect(failed, findsNothing);

    // The channel match stays beside the notice, and Retry adds the message.
    actions.searches.removeAt(0).complete(const []);
    session.searches.removeAt(0).completeError(TimeoutException('relay'));
    await tester.pump();
    final general = find.byKey(const ValueKey('search-channel-row-general-id'));
    expect(general, findsOneWidget);
    expect(failed, findsOneWidget);
    NostrEvent message(
      String id,
      String content, {
      String? by,
      int kind = EventKind.streamMessage,
      int createdAt = 1,
      List<List<String>> tags = const [],
    }) => NostrEvent(
      id: id.padLeft(64, '0'),
      pubkey: by ?? 'b' * 64,
      createdAt: createdAt,
      kind: kind,
      tags: [
        const ['h', 'general-id'],
        ...tags,
      ],
      content: content,
      sig: '',
    );
    Finder rowOf(NostrEvent hit) =>
        find.byKey(ValueKey('search-message-row-${hit.id}'));
    Finder shows(NostrEvent hit, String text) => find.descendant(
      of: rowOf(hit),
      matching: find.textContaining(text, findRichText: true),
    );

    // Without its edits, a message could show text that an edit removed, so it
    // waits for them. A forum post has none to wait for, and the other filters
    // are done.
    final hit = message('a', 'general notes');
    final post = message('8', 'general post', kind: EventKind.forumPost);
    final held = Completer<http.Response>();
    session.answer = (_) => held.future;
    await tester.tap(retry);
    session.searches.removeLast().complete([hit, post]);
    await tester.pump();
    expect(rowOf(post), findsOneWidget);
    expect(rowOf(hit), findsNothing);
    expect(spinner, findsOneWidget);
    for (final (filter, loads) in [
      ('People', false),
      ('Channels', false),
      ('Messages', true),
    ]) {
      await tester.tap(find.text(filter));
      await tester.pump();
      expect(spinner, loads ? findsOneWidget : findsNothing, reason: filter);
    }
    held.completeError(TimeoutException('relay'));
    await tester.pump();
    expect(failed, findsOneWidget);
    expect(rowOf(post), findsOneWidget);
    expect(rowOf(hit), findsNothing);

    // Each message shows its latest edit by someone who may edit it, however
    // many edits another one has. The owner of an agent may edit its messages,
    // which only the agent's signed profile proves, and the author the relay
    // names may edit a message the relay signed for them.
    final agent = nostr.Keys.generate();
    final person = nostr.Keys.generate();
    final garbled = nostr.Keys.generate();
    final planner = nostr.Keys.generate();
    final scribe = nostr.Keys.generate();
    final clerk = nostr.Keys.generate();
    final guide = nostr.Keys.generate();
    final porter = nostr.Keys.generate();
    final warden = nostr.Keys.generate();
    final other = message('9', 'general venue');
    final report = message('7', 'general report', by: agent.public);
    final followUp = message('7a', 'general follow-up', by: agent.public);
    final rota = message('7c', 'general rota', by: planner.public);
    final memo = message('7e', 'general memo', by: scribe.public);
    final ledger = message('8a', 'general ledger', by: clerk.public);
    final guidebook = message('8c', 'general guidebook', by: guide.public);
    final parcels = message('9a', 'general parcels', by: porter.public);
    final keyring = message('9c', 'general keyring', by: warden.public);
    final mention = message(
      '4a',
      'general review',
      by: agent.public,
      tags: [
        ['p', 'e' * 64],
      ],
    );
    final relayed = message(
      '3',
      'general minutes',
      by: 'd' * 64,
      tags: [
        ['actor', 'b' * 64],
      ],
    );
    final crowded = message('6', 'general secret');
    final tied = message('1', 'general secret');
    final plain = message('2a', 'general lunch', by: person.public);
    final budget = message('5a', 'general budget', by: garbled.public);
    final handover = message('6a', 'general handover', by: sold.public);
    final farewell = message('6c', 'general farewell', by: retired.public);
    NostrEvent edit(
      String id,
      String content,
      int at, {
      String? by,
      String of = 'a',
      List<List<String>> before = const [],
    }) => message(
      id,
      content,
      by: by,
      kind: EventKind.streamMessageEdit,
      createdAt: at,
      tags: [
        ...before,
        ['e', of.padLeft(64, '0')],
      ],
    );
    final newestFirst = [
      edit('e', 'general stranger', 5, by: 'c' * 64),
      edit('d', 'general plan', 4),
      for (var i = 0; i < 1000; i++) edit('c$i', 'general draft', 3),
      edit(
        'f',
        'general office',
        2,
        of: '9',
        before: [
          ['e', 'draft'],
        ],
      ),
      edit('5', 'general summary', 2, by: owner.public, of: '7'),
      edit('0b', 'general recap', 1, by: agent.public, of: '7'),
      edit('4c', 'general stranger', 3, by: 'c' * 64, of: '4a'),
      edit('4b', 'general summary', 2, by: owner.public, of: '4a'),
      edit('2', 'general agenda', 2, of: '3'),
      edit('0c', 'general outline', 1, by: 'd' * 64, of: '3'),
      for (var i = 0; i < 1000; i++)
        edit('b$i', 'general stranger', 3, by: 'c' * 64, of: '6'),
      edit('4', 'general public', 2, of: '6'),
      for (var i = 0; i < 6; i++) edit('d$i', 'general draft', 3, of: '1'),
      edit('2b', 'general stranger', 2, by: 'c' * 64, of: '2a'),
      edit('5b', 'general forecast', 2, by: owner.public, of: '5a'),
      edit('6b', 'general takeover', 2, by: owner.public, of: '6a'),
      edit('6d', 'general takeover', 2, by: owner.public, of: '6c'),
      edit('7d', 'general shifts', 2, by: owner.public, of: '7c'),
      edit('7f', 'general stranger', 2, by: 'c' * 64, of: '7e'),
      edit('8b', 'general stranger', 2, by: 'c' * 64, of: '8a'),
      edit('8d', 'general stranger', 2, by: 'c' * 64, of: '8c'),
      edit('9b', 'general stranger', 2, by: 'c' * 64, of: '9a'),
      edit('9d', 'general stranger', 2, by: 'c' * 64, of: '9c'),
    ];
    // The messages each read of edits asks for, and the people each read of
    // profiles does.
    final editReads = <List<String>>[];
    final profileReads = <List<String>>[];
    var editsRead = 0;
    final firstProfiles = Completer<void>();
    Future<void>? holdProfiles = firstProfiles.future;
    profilesOf = (authors) => [
      for (final (keys, name, tags) in [
        (agent, 'Helper', [_authTag(owner, agent.public)]),
        (person, 'Helper', const <List<String>>[]),
        (garbled, 7, [_authTag(owner, garbled.public)]),
        (sold, 'Helper', const <List<String>>[]),
        (planner, 'Helper', [_authTag(owner, planner.public)]),
        for (final keys in [scribe, clerk, guide, porter, warden])
          (keys, 'Helper', const <List<String>>[]),
      ])
        if (authors.contains(keys.public))
          _profileOf(keys, name, tags, createdAt: 2),
    ];
    Future<http.Response> answer(List<Map<String, dynamic>> filters) async {
      if (filters.first['authors'] case final List<dynamic> authors) {
        profileReads.add([...authors]);
        await holdProfiles;
        return _events(profilesOf([...authors]));
      }
      final ids = [for (final filter in filters) filter['#e'][0] as String];
      editReads.add(ids);
      final found = [
        for (final (index, id) in ids.indexed)
          ...newestFirst
              .where((edit) => edit.tags.any((t) => t[0] == 'e' && t[1] == id))
              .take(filters[index]['limit'] as int),
      ];
      editsRead += found.length;
      return _events(found);
    }

    Future<void> type(String query) async {
      await tester.enterText(find.byType(TextField), query);
      await tester.pump(const Duration(milliseconds: 300));
    }

    Future<void> searchFinds(String query, List<NostrEvent> hits) async {
      await type(query);
      actions.searches.removeLast().complete(const []);
      session.searches.removeLast().complete(hits);
      await tester.pump();
    }

    // Waits for a search whose work leaves fake async, such as an isolate.
    Future<void> settles() async {
      for (var i = 0; i < 500 && spinner.evaluate().isNotEmpty; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
      }
    }

    // Retry reads only what is missing, over HTTP, so it needs no socket. The
    // rows already shown stay. A saved profile settles nothing until the relay
    // gives the current one.
    session.answer = answer;
    await searchFinds('general report', [
      other,
      report,
      followUp,
      plain,
      handover,
    ]);
    // The read of the agent's profile is under way, so its other message waits
    // for that name, and asks for it only once the read fails.
    await tester.pump(const Duration(milliseconds: 100));
    expect(shows(followUp, 'general follow-up'), findsOneWidget);
    expect(profileReads.single, contains(agent.public));
    expect(lookups, isNot(contains(agent.public)));
    firstProfiles.completeError(TimeoutException('relay'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(lookups.where((key) => key == agent.public), hasLength(1));
    expect(failed, findsOneWidget);
    expect(shows(other, 'general office'), findsOneWidget);
    expect(rowOf(report), findsNothing);
    expect(rowOf(plain), findsNothing);
    expect(rowOf(handover), findsNothing);
    holdProfiles = null;
    editReads.clear();
    profileReads.clear();
    session.canSendHistoryNow = false;
    await tester.tap(retry);
    await tester.idle();
    expect(session.searches, isEmpty);
    await tester.pump();
    session.canSendHistoryNow = true;
    expect(editReads, [
      [report.id, plain.id, handover.id],
    ]);
    expect(profileReads, [
      unorderedEquals([person.public, sold.public]),
    ]);
    expect(failed, findsNothing);
    expect(shows(other, 'general office'), findsOneWidget);
    expect(shows(report, 'general summary'), findsOneWidget);
    expect(shows(plain, 'general lunch'), findsOneWidget);
    expect(shows(handover, 'general handover'), findsOneWidget);

    // A profile that can't be read may still name the owner who made the edit.
    // One the relay no longer has can't confirm the owner saved with it.
    await searchFinds('general budget', [budget, farewell, other]);
    await settles();
    expect(failed, findsOneWidget);
    expect(rowOf(budget), findsNothing);
    expect(rowOf(farewell), findsNothing);
    expect(shows(other, 'general office'), findsOneWidget);

    // Without the relay's key, only the message that needs it is left out,
    // since its newest edit may count. A key lookup that keeps failing ends.
    for (final (query, lookup) in [
      ('general minutes', relayKey),
      ('general minute', () async => null),
    ]) {
      relayKey = lookup;
      await searchFinds(query, [hit, relayed]);
      await tester.pump(const Duration(seconds: 8));
      expect(spinner, findsNothing);
      expect(failed, findsOneWidget);
      expect(shows(hit, 'general plan'), findsOneWidget);
      expect(rowOf(relayed), findsNothing);
    }

    // A search the user clears stops asking for the key. One they leave goes on
    // when they come back.
    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    Future<void> leave() async {
      unawaited(
        navigator.push(
          PageRouteBuilder<void>(pageBuilder: (_, _, _) => const SizedBox()),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
    }

    Future<void> comeBack() async {
      navigator.pop();
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
    }

    Future<void> expectNoKeyReads() async {
      keyReads = 0;
      await tester.pump(const Duration(seconds: 20));
      expect(keyReads, 0);
    }

    relayKey = () async => throw http.ClientException('refused');
    keyReads = 0;
    await searchFinds('general minutes', [hit, relayed]);
    await tester.pump(const Duration(seconds: 1));
    expect(keyReads, greaterThan(1));
    await tester.enterText(find.byType(TextField), '');
    await expectNoKeyReads();
    await searchFinds('general minutes', [hit, relayed]);
    await leave();
    await expectNoKeyReads();
    relayKey = () async => 'd' * 64;
    await comeBack();
    expect(keyReads, 1);
    expect(spinner, findsNothing);
    expect(failed, findsNothing);
    expect(shows(hit, 'general plan'), findsOneWidget);
    expect(shows(relayed, 'general agenda'), findsOneWidget);

    // A conversation opened over Search during sign-in doesn't wait for the
    // profile Search was about to ask for. Back on screen, Search waits for the
    // conversation's lookup, and its own read is never sent.
    final cache = ProviderScope.containerOf(
      tester.element(find.byType(SearchPage)),
    ).read(userCacheProvider.notifier);
    var signedIn = Completer<void>();
    session.answer = (filters) {
      signIn.hold = signedIn.future;
      return answer(filters);
    };
    profileReads.clear();
    await searchFinds('general rota', [rota]);
    await leave();
    final lookedUp = Completer<void>();
    holdLookups = lookedUp.future;
    unawaited(cache.preload([planner.public]));
    await tester.pump(const Duration(milliseconds: 100));
    expect(lookups, contains(planner.public));
    // A check of its owner that is under way or failed settles nothing.
    final checked = Completer<List<String?>>();
    ownerCheck = (_) => checked.future;
    await comeBack();
    signedIn.complete();
    signIn.hold = null;
    session.answer = answer;
    await tester.pump();
    expect(spinner, findsOneWidget);
    expect(profileReads, isEmpty);
    lookedUp.complete();
    await tester.pump();
    await searchFinds('general rotas', [rota]);
    expect(spinner, findsOneWidget);
    expect(rowOf(rota), findsNothing);
    checked.completeError(StateError('isolate'));
    ownerCheck = (_) async => throw StateError('isolate');
    await tester.pump();
    expect(failed, findsOneWidget);
    expect(rowOf(rota), findsNothing);
    ownerCheck = checkOwners;
    await tester.tap(retry);
    await tester.pump();
    expect(shows(rota, 'general shifts'), findsOneWidget);
    expect(failed, findsNothing);
    expect(profileReads, isEmpty);

    // A profile read already sent goes on, and the conversation shares it.
    final sent = Completer<void>();
    holdProfiles = sent.future;
    await searchFinds('general memo', [memo]);
    await leave();
    unawaited(cache.preload([scribe.public]));
    await tester.pump(const Duration(milliseconds: 100));
    sent.complete();
    holdProfiles = null;
    await comeBack();
    expect(profileReads, [
      [scribe.public],
    ]);
    expect(lookups, isNot(contains(scribe.public)));
    expect(shows(memo, 'general memo'), findsOneWidget);
    profileReads.clear();

    // Only the author's owner may edit, so a person the message mentions is not
    // looked up. Nor is a profile already read, with an owner or without, or an
    // author who has none.
    await searchFinds('general review', [mention, plain, hit]);
    expect(shows(mention, 'general summary'), findsOneWidget);
    expect(shows(hit, 'general plan'), findsOneWidget);
    expect(shows(plain, 'general lunch'), findsOneWidget);
    expect(profileReads, isEmpty);

    // Edits by people who may not edit fill one message's read, and edits made
    // in the same second fill another's. The latest text of both is unknown, so
    // the search says it is incomplete.
    editsRead = 0;
    await searchFinds('general secret', [crowded, tied, other]);
    expect(rowOf(crowded), findsNothing);
    expect(rowOf(tied), findsNothing);
    expect(shows(other, 'general office'), findsOneWidget);
    expect(failed, findsOneWidget);
    expect(editsRead, lessThan(20));

    // Edits too large to read leave their message out too, sent plain or
    // compressed. Unread, they must not pass for a message without edits. The
    // messages and profiles asked for with them are read in smaller parts.
    final large = utf8.encode('[${' ' * (4 * 1024 * 1024)}]');
    for (final (query, body) in [
      ('general size', large),
      ('general sizes', gzip.encode(large)),
    ]) {
      session.answer = (filters) async {
        final asked = [
          for (final filter in filters) ...?(filter['#e'] ?? filter['authors']),
        ];
        return asked.length > 1 || asked.contains(hit.id)
            ? http.Response.bytes(body, 200)
            : answer(filters);
      };
      await searchFinds(query, [parcels, hit, keyring, other, post]);
      await settles();
      expect(failed, findsOneWidget);
      expect(rowOf(hit), findsNothing);
      expect(shows(parcels, 'general parcels'), findsOneWidget);
      expect(shows(keyring, 'general keyring'), findsOneWidget);
      expect(shows(other, 'general office'), findsOneWidget);
      expect(rowOf(post), findsOneWidget);
    }
    expect(profileReads, [
      for (final keys in [porter, warden]) [keys.public],
    ]);
    profileReads.clear();

    // When the relay limits these reads, search waits as long as it asks, also
    // for the next query and on return. Conversations can still send.
    session.answer = (_) async => http.Response(
      '{"error":"rate-limited: quota exceeded; retry in 30s"}',
      429,
    );
    await searchFinds('general limit', [hit]);
    expect(failed, findsOneWidget);
    expect(session.sendLimit.isActive, isFalse);
    session.answer = answer;
    editReads.clear();
    await tester.tap(retry);
    await tester.pump();
    expect(
      find.text('Try again in a moment or after reconnecting.'),
      findsOneWidget,
    );
    await type('general limits');
    await leave();
    actions.searches.removeLast().complete(const []);
    session.searches.removeLast().complete([hit]);
    await comeBack();
    expect(spinner, findsOneWidget);
    expect(editReads, isEmpty);
    await tester.pump(const Duration(seconds: 30));
    expect(editReads, hasLength(1));
    expect(shows(hit, 'general plan'), findsOneWidget);
    expect(failed, findsNothing);

    // An earlier search can meet a limit while the next one signs in. The next
    // one then waits too, and still goes on if the limit ends while it waits
    // for a profile a conversation is loading.
    final limited = Completer<http.Response>();
    session.answer = (_) => limited.future;
    await searchFinds('general quota', [hit]);
    signedIn = Completer<void>();
    session.answer = (filters) {
      signIn.hold = signedIn.future;
      return answer(filters);
    };
    final clerkLoaded = Completer<void>();
    holdLookups = clerkLoaded.future;
    unawaited(cache.preload([clerk.public]));
    await searchFinds('general quotas', [ledger, guidebook]);
    limited.complete(
      http.Response(
        '{"error":"rate-limited: quota exceeded; retry in 2s"}',
        429,
      ),
    );
    await tester.pump();
    signedIn.complete();
    signIn.hold = null;
    session.answer = answer;
    await tester.pump(const Duration(seconds: 3));
    expect(profileReads, isEmpty);
    expect(spinner, findsOneWidget);
    expect(failed, findsNothing);
    expect(session.sendLimit.isActive, isFalse);
    clerkLoaded.complete();
    await tester.pump();
    expect(profileReads, [
      [guide.public],
    ]);
    expect(shows(ledger, 'general ledger'), findsOneWidget);
    expect(shows(guidebook, 'general guidebook'), findsOneWidget);
    expect(failed, findsNothing);

    // Forum posts alone need no edits.
    editReads.clear();
    await searchFinds('general post', [post]);
    expect(rowOf(post), findsOneWidget);
    expect(editReads, isEmpty);

    // A late reply to a search the user cleared starts nothing more.
    signIn.started = 0;
    await type('general notes');
    await tester.enterText(find.byType(TextField), '');
    await tester.pump();
    session.searches.removeLast().complete([hit]);
    await tester.pump();
    expect(signIn.started, 0);

    // A search the user leaves reads no edits until they come back, whether
    // they left before the read or while it waited for a sign-in.
    await type('general notes');
    await leave();
    actions.searches.removeLast().complete(const []);
    session.searches.removeLast().complete([hit]);
    await tester.pump();
    expect(signIn.started, 0);
    signedIn = Completer<void>();
    signIn.hold = signedIn.future;
    await comeBack();
    expect(signIn.started, 1);
    await leave();
    signedIn.complete();
    await tester.pump();
    expect(editReads, isEmpty);
    await comeBack();
    expect(editReads, hasLength(1));
    expect(find.widgetWithText(TextField, 'general notes'), findsOneWidget);
    expect(shows(hit, 'general plan'), findsOneWidget);
    expect(failed, findsNothing);
    // The row's channel role lookup arms a relay subscription timeout.
    await tester.pump(const Duration(milliseconds: 500));
  });

  testWidgets('live channel events never reorder shown results', (
    tester,
  ) async {
    final session = _HeldSession();
    final actions = _HeldUserSearch();
    final channels = _DirectoryChannels();

    await tester.pumpWidget(
      WidgetHelpers.testable(
        overrides: [
          relayConfigProvider.overrideWith(_Community.new),
          relaySessionProvider.overrideWith(() => session),
          channelActionsProvider.overrideWith((ref) => actions),
          channelsProvider.overrideWith(() => channels),
          recentSearchesProvider.overrideWith(_NoRecentSearches.new),
          profileProvider.overrideWith(_Profile.new),
        ],
        child: const SearchPage(),
      ),
    );
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField), 'team');
    await tester.pump(const Duration(milliseconds: 300));
    final shown = find.byKey(
      const ValueKey('search-channel-row-team-4things-id'),
    );
    final joined = find.byKey(
      const ValueKey('search-channel-row-team-chat-id'),
    );
    expect(shown, findsOneWidget);

    // A new channel changes the set, so it is ranked in: joined ties
    // keep the list's order.
    channels.state = AsyncData([
      ...channels.state.requireValue,
      _channel('team-chat', isMember: true),
    ]);
    await tester.pump();
    expect(joined, findsOneWidget);
    expect(tester.getTopLeft(shown).dy, lessThan(tester.getTopLeft(joined).dy));

    // Activity moves the joined channel to the top of the list. Rows stay put
    // under the finger.
    void bump(String name) {
      final list = channels.state.requireValue;
      channels.state = AsyncData([
        ...list.where((c) => c.name == name),
        ...list.where((c) => c.name != name),
      ]);
    }

    bump('team-chat');
    await tester.pump();
    expect(tester.getTopLeft(shown).dy, lessThan(tester.getTopLeft(joined).dy));

    // Another caller's directory load: its status turns loaded, a live event
    // lands, then it installs the open channels, which this search shows.
    final container = ProviderScope.containerOf(
      tester.element(find.byType(SearchPage)),
    );
    final status = container.read(channelDirectoryLoadStatusProvider.notifier);
    final scope = channelDirectoryScope(
      'http://community.test',
      container.read(myPubkeyProvider),
    );
    status.markLoaded(scope);
    await tester.pump();
    bump('general');
    await tester.pump();
    channels.state = AsyncData([
      ...channels.state.requireValue,
      _channel('team-open', isMember: false),
    ]);
    await tester.pump();
    final open = find.byKey(const ValueKey('search-channel-row-team-open-id'));
    expect(open, findsOneWidget);
    expect(
      find.descendant(of: open, matching: find.text('Open')),
      findsOneWidget,
    );

    // Joining a shown open channel updates its row in place: the badge goes,
    // and no row moves.
    final openTop = tester.getTopLeft(open).dy;
    channels.state = AsyncData([
      for (final channel in channels.state.requireValue)
        channel.name == 'team-open'
            ? channel.copyWith(isMember: true)
            : channel,
    ]);
    await tester.pump();
    expect(
      find.descendant(of: open, matching: find.text('Open')),
      findsNothing,
    );
    expect(tester.getTopLeft(open).dy, openTop);

    // The next query ranks the current list.
    await tester.enterText(find.byType(TextField), 'team ');
    await tester.pump(const Duration(milliseconds: 300));
    expect(tester.getTopLeft(joined).dy, lessThan(tester.getTopLeft(shown).dy));
  });

  testWidgets('a failed directory offers a retry instead of no results', (
    tester,
  ) async {
    final session = _HeldSession();
    final actions = _HeldUserSearch();
    final channels = _DirectoryChannels();

    await tester.pumpWidget(
      WidgetHelpers.testable(
        overrides: [
          relayConfigProvider.overrideWith(
            () => _Community.signedIn(nostr.Keys.generate()),
          ),
          relaySessionProvider.overrideWith(() => session),
          channelActionsProvider.overrideWith((ref) => actions),
          channelsProvider.overrideWith(() => channels),
          recentSearchesProvider.overrideWith(_NoRecentSearches.new),
          profileProvider.overrideWith(_Profile.new),
        ],
        child: const SearchPage(),
      ),
    );
    await tester.pumpAndSettle();

    final spinner = find.byType(BuzzLoadingIndicator);
    final failed = find.byKey(const Key('search-channels-failed'));
    final retry = find.widgetWithText(TextButton, 'Retry channels');
    final unjoined = find.byKey(
      const ValueKey('search-channel-row-4things-id'),
    );

    final container = ProviderScope.containerOf(
      tester.element(find.byType(SearchPage)),
    );
    final directoryStatus = container.read(
      channelDirectoryLoadStatusProvider.notifier,
    );

    // The directory finishing last must still stop the spinner.
    await tester.enterText(find.byType(TextField), 'gen');
    // Before search first loads the directory, an unloaded directory is not
    // a failure, even when its status changes during the debounce.
    directoryStatus.markIdle('http://elsewhere.test:');
    await tester.pump(const Duration(milliseconds: 100));
    expect(failed, findsNothing);
    await tester.pump(const Duration(milliseconds: 200));
    session.searches.removeAt(0).complete(const []);
    actions.searches.removeAt(0).complete(const []);
    await tester.pump();
    expect(spinner, findsOneWidget);
    channels.failDirectory();
    await tester.pump();
    expect(spinner, findsNothing);
    expect(
      find.byKey(const ValueKey('search-channel-row-general-id')),
      findsOneWidget,
    );
    expect(failed, findsOneWidget);
    // Screen readers announce the notice when it appears.
    expect(
      find.descendant(
        of: failed,
        matching: find.byWidgetPredicate(
          (widget) =>
              widget is Semantics && widget.properties.liveRegion == true,
        ),
      ),
      findsOneWidget,
    );

    // A bare "#" lists joined channels without the directory, like desktop:
    // no load, no spinner for it, and no notice, even after a failure or
    // while another caller loads the directory.
    final communityScope = channelDirectoryScope(
      'http://community.test',
      container.read(myPubkeyProvider),
    );
    directoryStatus.markLoading(communityScope);
    await tester.enterText(find.byType(TextField), '#');
    await tester.pump(const Duration(milliseconds: 300));
    expect(channels.directoryRequests, 1);
    session.searches.removeAt(0).complete(const []);
    actions.searches.removeAt(0).complete(const []);
    await tester.pump();
    expect(spinner, findsNothing);
    directoryStatus.markError(communityScope);
    await tester.pump();
    expect(failed, findsNothing);
    expect(
      find.byKey(const ValueKey('search-channel-row-general-id')),
      findsOneWidget,
    );
    expect(unjoined, findsNothing);

    // Each query tries the directory again. A failure must not read as
    // "No results".
    await tester.enterText(find.byType(TextField), 'zzzz');
    await tester.pump(const Duration(milliseconds: 300));
    expect(channels.directoryRequests, 2);
    session.searches.removeAt(0).complete(const []);
    actions.searches.removeAt(0).complete(const []);
    channels.failDirectory();
    await tester.pump();
    expect(spinner, findsNothing);
    expect(failed, findsOneWidget);
    expect(find.text("No results for 'zzzz'"), findsNothing);

    // A membership refresh that retires the load is not a failure: search
    // loads it again once, whether the load was retired before it started
    // loading or after. A second displacement offers Retry, not a loop.
    await tester.enterText(find.byType(TextField), 'zzz');
    await tester.pump(const Duration(milliseconds: 300));
    expect(channels.directoryRequests, 3);
    session.searches.removeAt(0).complete(const []);
    actions.searches.removeAt(0).complete(const []);
    final scope = channelDirectoryScope(
      'http://community.test',
      container.read(myPubkeyProvider),
    );
    // The search starts from the earlier same-scope failure.
    expect(
      container.read(channelDirectoryLoadStatusProvider).status,
      ChannelDirectoryLoadStatus.idle,
    );
    channels.retireDirectory();
    await tester.pump();
    expect(channels.directoryRequests, 4);
    expect(spinner, findsOneWidget);
    expect(failed, findsNothing);
    channels.displaceDirectory();
    await tester.pump();
    expect(channels.directoryRequests, 4);
    expect(spinner, findsNothing);
    expect(failed, findsOneWidget);
    expect(find.text("No results for 'zzz'"), findsNothing);
    // Another caller loading the directory clears the notice.
    directoryStatus.markLoaded(scope);
    await tester.pump();
    expect(failed, findsNothing);
    directoryStatus.markError(scope);
    await tester.pump();
    expect(failed, findsOneWidget);

    // When it fails again, the member match stays beside the notice.
    await tester.enterText(find.byType(TextField), '4things');
    await tester.pump(const Duration(milliseconds: 300));
    expect(channels.directoryRequests, 5);
    session.searches.removeAt(0).complete(const []);
    actions.searches.removeAt(0).complete(const []);
    channels.failDirectory();
    await tester.pump();
    expect(spinner, findsNothing);
    expect(
      find.byKey(const ValueKey('search-channel-row-team-4things-id')),
      findsOneWidget,
    );
    expect(unjoined, findsNothing);
    expect(failed, findsOneWidget);

    // Retry loads the directory and finds the open channel, even when a
    // membership refresh displaces the first load.
    await tester.tap(retry);
    await tester.pump();
    expect(channels.directoryRequests, 6);
    expect(spinner, findsOneWidget);
    expect(failed, findsNothing);
    channels.displaceDirectory();
    await tester.pump();
    expect(channels.directoryRequests, 7);
    expect(spinner, findsOneWidget);
    channels.finishDirectory();
    await tester.pump();
    expect(spinner, findsNothing);
    expect(failed, findsNothing);
    expect(unjoined, findsOneWidget);

    // A community switch retires a directory load still in flight. When it
    // finishes, it must not settle the new community's search.
    final community =
        ProviderScope.containerOf(
              tester.element(find.byType(SearchPage)),
            ).read(relayConfigProvider.notifier)
            as _Community;
    // While the switch reloads the channel list, the old community's
    // channels must not match.
    final reload = channels.holdBuild = Completer<void>();
    final general = find.byKey(const ValueKey('search-channel-row-general-id'));
    community.switchTo('http://other.test');
    await tester.pump();
    await tester.enterText(find.byType(TextField), 'general');
    await tester.pump(const Duration(milliseconds: 300));
    expect(channels.directoryRequests, 8);
    expect(general, findsNothing);
    // A message hit must not take its channel name from that old list.
    Future<void> answerMessage() async {
      session.searches.removeLast().complete([
        NostrEvent(
          id: 'a' * 64,
          pubkey: 'b' * 64,
          createdAt: 1,
          kind: 9,
          tags: const [
            ['h', 'general-id'],
          ],
          content: 'general notes',
          sig: '',
        ),
      ]);
      actions.searches.removeLast().complete(const []);
      await tester.pump();
      expect(
        find.byKey(ValueKey('search-message-row-${'a' * 64}')),
        findsOneWidget,
      );
      expect(
        find.byKey(ValueKey('search-message-channel-${'a' * 64}')),
        findsNothing,
      );
    }

    await answerMessage();
    // The row's channel role lookup arms a relay subscription timeout.
    await tester.pump(const Duration(milliseconds: 500));
    reload.complete();
    await tester.pump();
    expect(general, findsOneWidget);
    community.switchTo('http://third.test');
    await tester.pump();
    await tester.enterText(find.byType(TextField), 'dev');
    await tester.pump(const Duration(milliseconds: 300));
    expect(channels.directoryRequests, 9);
    session.searches.removeLast().complete(const []);
    actions.searches.removeLast().complete(const []);
    channels.finishDirectory();
    await tester.pump();
    expect(spinner, findsOneWidget);
    channels.finishDirectory();
    await tester.pump();
    expect(spinner, findsNothing);
    final pending = channels.holdBuild = Completer<void>();
    community.switchTo('http://fourth.test');
    await tester.pump();
    await tester.enterText(find.byType(TextField), 'general');
    await tester.pump(const Duration(milliseconds: 300));
    await answerMessage();
    // The hit belongs to the new relay. Its channel id is also present in
    // the previous list, which Riverpod retains through the reload.
    final store = container.read(membershipAuthorityStoreProvider);
    expect(container.read(channelsProvider).asData, isNull);
    expect(
      container.read(channelsProvider).value!.first.membershipAuthority,
      'a' * 64,
    );
    await tester.tap(find.byKey(ValueKey('search-message-row-${'a' * 64}')));
    await tester.idle();
    expect(store.tracks('general-id'), isFalse);
    await tester.pump();
    expect(find.bySemanticsLabel('Opening conversation'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    pending.complete();
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('the production directory refresh holds the spinner', (
    tester,
  ) async {
    final session = _MembershipHeldSession();
    final actions = _HeldUserSearch();

    await tester.pumpWidget(
      WidgetHelpers.testable(
        overrides: [
          relayConfigProvider.overrideWith(_Community.new),
          myPubkeyProvider.overrideWith((ref) => 'test'),
          relaySessionProvider.overrideWith(() => session),
          channelActionsProvider.overrideWith((ref) => actions),
          channelsProvider.overrideWith(_NoMemberChannels.new),
          recentSearchesProvider.overrideWith(_NoRecentSearches.new),
          profileProvider.overrideWith(_Profile.new),
        ],
        child: const SearchPage(),
      ),
    );
    await tester.pumpAndSettle();

    final spinner = find.byType(BuzzLoadingIndicator);

    // The real refresh reads memberships before it marks the directory
    // loading. Messages and people finishing first must not stop the spinner.
    await tester.enterText(find.byType(TextField), '4things');
    await tester.pump(const Duration(milliseconds: 300));
    session.searches.removeAt(0).complete(const []);
    actions.searches.removeAt(0).complete(const []);
    await tester.pump();
    expect(session.memberships, hasLength(1));
    expect(spinner, findsOneWidget);
    expect(find.text("No results for '4things'"), findsNothing);

    // The refresh fails; search says so and offers a retry.
    session.memberships.single.completeError(StateError('relay down'));
    await tester.pump();
    expect(spinner, findsNothing);
    expect(find.byKey(const Key('search-channels-failed')), findsOneWidget);

    // Another caller's directory load keeps the spinner on until it ends,
    // though this search's own request returns at once.
    final container = ProviderScope.containerOf(
      tester.element(find.byType(SearchPage)),
    );
    final status = container.read(channelDirectoryLoadStatusProvider.notifier);
    final scope = channelDirectoryScope('http://community.test', 'test');
    status.markLoading(scope);
    await tester.enterText(find.byType(TextField), 'ops');
    await tester.pump(const Duration(milliseconds: 300));
    session.searches.removeAt(0).complete(const []);
    actions.searches.removeAt(0).complete(const []);
    await tester.pump();
    expect(session.memberships, hasLength(1));
    expect(spinner, findsOneWidget);
    status.markError(scope);
    await tester.pump();
    expect(spinner, findsNothing);

    // A membership refresh that starts before the load marks the directory
    // loading retires the load and writes no status. Search loads it again
    // once, through the real refresh.
    // It starts from the earlier same-scope failure, as after a reconnect.
    expect(
      container.read(channelDirectoryLoadStatusProvider).status,
      ChannelDirectoryLoadStatus.error,
    );
    await tester.enterText(find.byType(TextField), 'dev');
    await tester.pump(const Duration(milliseconds: 300));
    session.searches.removeAt(0).complete(const []);
    actions.searches.removeAt(0).complete(const []);
    await tester.pump();
    expect(session.memberships, hasLength(2));
    unawaited(container.read(channelsProvider.notifier).refresh());
    await tester.pump();
    expect(session.memberships, hasLength(3));
    session.memberships[1].complete(const []);
    await tester.pump();
    expect(session.memberships, hasLength(4));
    expect(spinner, findsOneWidget);
    expect(find.byKey(const Key('search-channels-failed')), findsNothing);
  });

  testWidgets(
    'a reconnect reloads the directory a disconnected search missed',
    (tester) async {
      final session = _ReconnectingSession();
      final actions = _HeldUserSearch();

      await tester.pumpWidget(
        WidgetHelpers.testable(
          overrides: [
            relayConfigProvider.overrideWith(_Community.new),
            myPubkeyProvider.overrideWith((ref) => 'test'),
            relaySessionProvider.overrideWith(() => session),
            channelActionsProvider.overrideWith((ref) => actions),
            channelsProvider.overrideWith(_NoMemberChannels.new),
            recentSearchesProvider.overrideWith(_NoRecentSearches.new),
            profileProvider.overrideWith(_Profile.new),
          ],
          child: const SearchPage(),
        ),
      );
      await tester.pumpAndSettle();

      // Offline, the directory cannot load, and search says so.
      await tester.enterText(find.byType(TextField), 'ops');
      await tester.pump(const Duration(milliseconds: 300));
      session.searches.removeAt(0).complete(const []);
      actions.searches.removeAt(0).complete(const []);
      await tester.pump();
      expect(find.byKey(const Key('search-channels-failed')), findsOneWidget);

      // Reconnecting loads it for the same query, with no typing.
      session.connect();
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('search-channels-failed')), findsNothing);
      expect(find.text('ops-room'), findsOneWidget);
    },
  );

  testWidgets('a background directory update ranks a renamed channel in', (
    tester,
  ) async {
    final session = _RenamingSession();
    final actions = _HeldUserSearch();
    var now = DateTime.utc(2026, 1, 1);
    final saved = _SavedDirectory(
      SavedOpenChannelDirectory(
        metas: [_openMeta('meta-alpha', 'alpha', createdAt: 1)],
        fullAt: now.millisecondsSinceEpoch ~/ 1000,
        readAt: now.millisecondsSinceEpoch ~/ 1000,
      ),
    );

    await tester.pumpWidget(
      WidgetHelpers.testable(
        overrides: [
          relayConfigProvider.overrideWith(_Community.new),
          myPubkeyProvider.overrideWith((ref) => 'test'),
          relaySessionProvider.overrideWith(() => session),
          channelActionsProvider.overrideWith((ref) => actions),
          channelsProvider.overrideWith(_NoMemberChannels.new),
          openChannelDirectoryStorageProvider.overrideWithValue(saved),
          channelDirectoryClockProvider.overrideWithValue(() => now),
          recentSearchesProvider.overrideWith(_NoRecentSearches.new),
          profileProvider.overrideWith(_Profile.new),
        ],
        child: const SearchPage(),
      ),
    );
    await tester.pumpAndSettle();

    Future<void> search(String query) async {
      await tester.enterText(find.byType(TextField), query);
      await tester.pump(const Duration(milliseconds: 300));
      session.searches.removeAt(0).complete(const []);
      actions.searches.removeAt(0).complete(const []);
      await tester.pumpAndSettle();
    }

    // The saved copy shows at once.
    await search('#alpha');
    expect(find.text('alpha'), findsOneWidget);

    // The channel is renamed on the relay. A minute later, searching its new
    // name checks the relay in the background, and the renamed channel is
    // ranked in once the change is installed, with no further typing.
    session.metas = [_openMeta('meta-beta', 'beta', createdAt: 2)];
    now = now.add(const Duration(minutes: 1));
    await search('#beta');
    expect(find.text('beta'), findsOneWidget);
    expect(find.text('alpha'), findsNothing);
  });

  testWidgets('archived people do not crowd live people out of People', (
    tester,
  ) async {
    // Tall enough that every row is built.
    tester.view.physicalSize = const Size(800, 4000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final session = _HeldSession();
    final actions = _HeldUserSearch();
    // The relay ranks more archived matches first than the page shows.
    final archived = [
      for (var i = 0; i <= searchPeopleShown; i++) i.toRadixString(16) * 64,
    ];
    final live = [for (var i = 0; i < searchPeopleShown; i++) 'f$i' * 32];

    await tester.pumpWidget(
      WidgetHelpers.testable(
        overrides: [
          relayConfigProvider.overrideWith(_Community.new),
          relaySessionProvider.overrideWith(() => session),
          channelActionsProvider.overrideWith((ref) => actions),
          channelsProvider.overrideWith(_NoMemberChannels.new),
          recentSearchesProvider.overrideWith(_NoRecentSearches.new),
          profileProvider.overrideWith(_Profile.new),
          identityArchivesProvider.overrideWith((ref) async => {...archived}),
        ],
        child: const SearchPage(),
      ),
    );
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField), 'scout');
    await tester.pump(const Duration(milliseconds: 300));
    for (final search in session.searches) {
      search.complete(const []);
    }
    actions.searches.removeAt(0).complete([
      for (final key in [...archived, ...live])
        DirectoryUser(pubkey: key, displayName: 'Scout ${key.substring(0, 2)}'),
    ]);
    await tester.pumpAndSettle();

    for (final key in archived) {
      expect(find.byKey(ValueKey('search-person-row-$key')), findsNothing);
    }
    for (final key in live) {
      expect(find.byKey(ValueKey('search-person-row-$key')), findsOneWidget);
    }
  });
}

Channel _channel(String name, {required bool isMember}) => Channel(
  id: '$name-id',
  membershipAuthority: 'a' * 64,
  metadataRevision: (createdAt: 300, id: 'a' * 64),
  name: name,
  channelType: 'stream',
  visibility: 'open',
  description: '',
  memberCount: 3,
  createdBy: 'test',
  createdAt: DateTime(2025),
  isMember: isMember,
);

/// The tag in [agentPubkey]'s profile that proves [owner] owns it.
List<String> _authTag(nostr.Keys owner, String agentPubkey) {
  final digest = SHA256Digest().process(
    utf8.encode('nostr:agent-auth:${agentPubkey.toLowerCase()}:'),
  );
  final message = [
    for (final byte in digest) byte.toRadixString(16).padLeft(2, '0'),
  ].join();
  return [
    'auth',
    owner.public,
    '',
    nostr.Schnorr.sign(secretKey: owner.secret, message: message),
  ];
}

/// [keys]'s signed profile.
NostrEvent _profileOf(
  nostr.Keys keys,
  Object name,
  List<List<String>> tags, {
  int createdAt = 1,
}) => signedBy(
  keys,
  NostrEvent(
    id: '',
    pubkey: keys.public,
    createdAt: createdAt,
    kind: 0,
    tags: tags,
    content: jsonEncode({'name': name}),
    sig: '',
  ),
);

class _Community extends RelayConfigNotifier {
  _Community() : _nsec = null;

  /// Signed in as [viewer], whose key signs HTTP reads.
  _Community.signedIn(nostr.Keys viewer)
    : _nsec = nostr.Nip19.encode(
        prefix: nostr.Nip19Prefix.nsec,
        data: viewer.secret,
      );

  final String? _nsec;

  @override
  RelayConfig build() =>
      RelayConfig(baseUrl: 'http://community.test', nsec: _nsec);

  void switchTo(String baseUrl) =>
      state = RelayConfig(baseUrl: baseUrl, nsec: _nsec);
}

http.Response _events(List<NostrEvent> events) =>
    http.Response(jsonEncode(events), 200);

/// Answers the HTTP reads that settle the text of the messages a search found.
class _EditRelay {
  Future<http.Response> Function(List<Map<String, dynamic>> filters) answer =
      (_) async => _events(const []);

  late final client = MockClient(
    (request) => answer([...jsonDecode(request.body) as List<dynamic>]),
  );
}

/// Holds every message search open until the test answers it.
class _HeldSession extends RelaySessionNotifier {
  _HeldSession() : this._(_EditRelay(), RelayRateLimitGate());

  _HeldSession._(this._edits, this.sendLimit)
    : super(
        httpClient: _edits.client,
        rateLimitGate: sendLimit,
        // Fake async can't run the isolate that decodes replies.
        queryDecoder: (response, {maxInflatedBytes}) async =>
            parseRelayQueryEvents(
              response.bodyBytes,
              response.headers['content-type'],
              maxInflatedBytes: maxInflatedBytes,
            ),
      );

  final _EditRelay _edits;

  /// Holds back what the session sends, such as a message.
  final RelayRateLimitGate sendLimit;

  set answer(
    Future<http.Response> Function(List<Map<String, dynamic>> filters) answer,
  ) => _edits.answer = answer;

  @override
  bool canSendHistoryNow = true;

  final searches = <Completer<List<NostrEvent>>>[];

  /// Answers the profiles a row looks up. Without it they go unanswered, as
  /// does what a row reads about its channel.
  Future<List<NostrEvent>> Function(List<String> authors)? lookUp;

  @override
  SessionState build() => const SessionState(status: SessionStatus.connected);

  @override
  Future<List<NostrEvent>> fetchHistory(
    NostrFilter filter, {
    Duration timeout = const Duration(seconds: 8),
  }) {
    final authors = filter.authors;
    if (lookUp case final lookUp? when authors != null) {
      if (filter.kinds case [0]) return lookUp(authors);
    }
    final search = Completer<List<NostrEvent>>();
    if (filter.search != null) searches.add(search);
    return search.future;
  }
}

/// A hosted relay whose sign-ins the test counts and can [hold] open.
class _HeldSignIn extends HostedRelayAuth {
  _HeldSignIn() : super(BuilderlabAccountClient()) {
    addTearDown(() {
      dispose();
      account.dispose();
    });
  }

  var started = 0;
  Future<void>? hold;

  @override
  bool protects(RelayConfig config) => true;

  @override
  Future<Map<String, String>> headers(
    RelayConfig config, {
    bool Function()? isCurrentSocket,
    bool background = false,
    bool fresh = false,
  }) async {
    started++;
    await hold;
    return const {'Nostr-Federated-Identity': 'assertion'};
  }
}

/// Holds every people search open until the test answers it.
class _HeldUserSearch implements ChannelActions {
  final searches = <Completer<List<DirectoryUser>>>[];

  /// Answers with at most [limit] people, as the relay does.
  @override
  Future<List<DirectoryUser>> searchUsers(String query, {int limit = 8}) {
    final search = Completer<List<DirectoryUser>>();
    searches.add(search);
    return search.future.then((users) => users.take(limit).toList());
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Lists member channels, and adds the open directory when it is loaded.
class _DirectoryChannels extends ChannelsNotifier {
  final _directories = <Completer<_DirectoryOutcome>>[];
  var directoryRequests = 0;

  void finishDirectory() =>
      _directories.removeAt(0).complete(_DirectoryOutcome.loaded);

  void failDirectory() =>
      _directories.removeAt(0).complete(_DirectoryOutcome.failed);

  /// A membership refresh retires the load after it started loading, so
  /// production marks it idle.
  void displaceDirectory() =>
      _directories.removeAt(0).complete(_DirectoryOutcome.displaced);

  /// A membership refresh retires the load before it started loading, so
  /// production writes no status at all.
  void retireDirectory() =>
      _directories.removeAt(0).complete(_DirectoryOutcome.retired);

  /// Holds the next list load, like a community switch waiting on the relay.
  Completer<void>? holdBuild;

  @override
  Future<List<Channel>> build() async {
    // Like production, a community switch reloads the list.
    ref.watch(relayConfigProvider);
    final hold = holdBuild;
    holdBuild = null;
    if (hold != null) await hold.future;
    return [
      _channel('general', isMember: true),
      _channel('team-4things', isMember: true),
    ];
  }

  @override
  Future<void> ensureDirectoryLoaded() async {
    final status = ref.read(channelDirectoryLoadStatusProvider.notifier);
    final scope = channelDirectoryScope(
      ref.read(relayConfigProvider).baseUrl,
      ref.read(myPubkeyProvider),
    );
    final directory = ref.read(channelDirectoryLoadStatusProvider);
    if (directory.scope == scope &&
        directory.status == ChannelDirectoryLoadStatus.loaded) {
      return;
    }
    directoryRequests++;
    // Like production, a new attempt replaces this scope's last failure, and
    // the status turns loading only after memberships arrive.
    if (directory.scope == scope &&
        directory.status == ChannelDirectoryLoadStatus.error) {
      status.markIdle(scope);
    }
    final load = Completer<_DirectoryOutcome>();
    _directories.add(load);
    switch (await load.future) {
      case _DirectoryOutcome.failed:
        // Like production retryDirectory: record the error, do not throw.
        status.markError(scope);
        return;
      case _DirectoryOutcome.displaced:
        status.markIdle(scope);
        return;
      case _DirectoryOutcome.retired:
        return;
      case _DirectoryOutcome.loaded:
        break;
    }
    // Production marks the directory loaded before it installs the list.
    status.markLoaded(scope);
    state = AsyncData([...?state.value, _channel('4things', isMember: false)]);
  }
}

enum _DirectoryOutcome { loaded, failed, displaced, retired }

class _NoRecentSearches extends RecentSearchesNotifier {
  @override
  void record(String query) {}
  @override
  List<String> build() => const [];
}

class _Profile extends ProfileNotifier {
  @override
  Future<UserProfile?> build() async =>
      const UserProfile(pubkey: 'test', displayName: 'Test');
}

/// Real channel loading, starting with no memberships.
class _NoMemberChannels extends ChannelsNotifier {
  @override
  Future<List<Channel>> build() async => [];
}

/// Holds the membership query that starts a real directory refresh.
class _MembershipHeldSession extends _HeldSession {
  final memberships = <Completer<List<NostrEvent>>>[];

  @override
  Future<List<NostrEvent>> queryRelay(
    List<NostrFilter> filters, {
    Duration timeout = const Duration(seconds: 8),
  }) {
    final membership = Completer<List<NostrEvent>>();
    memberships.add(membership);
    return membership.future;
  }
}

/// Starts offline and answers channel-list reads once [connect]ed, listing
/// one open channel, "ops-room".
class _ReconnectingSession extends _HeldSession {
  @override
  SessionState build() =>
      const SessionState(status: SessionStatus.disconnected);

  @override
  Future<void Function()> subscribeWithStatus(
    NostrFilter filter,
    void Function(NostrEvent) onEvent, {
    void Function(String message)? onClosed,
    required void Function(RelaySubscriptionStatus status) onStatusChanged,
    bool resumeSince = true,
  }) async {
    onStatusChanged(RelaySubscriptionStatus.ready);
    return () {};
  }

  void connect() => state = const SessionState(status: SessionStatus.connected);

  @override
  Future<List<NostrEvent>> fetchHistory(
    NostrFilter filter, {
    Duration timeout = const Duration(seconds: 8),
  }) => filter.search == null
      ? Future.value(const [])
      : super.fetchHistory(filter, timeout: timeout);

  @override
  Future<List<NostrEvent>> queryRelay(
    List<NostrFilter> filters, {
    Duration timeout = const Duration(seconds: 8),
  }) async => [
    if (filters.single.kinds.contains(39000) && filters.single.until == null)
      const NostrEvent(
        id: 'meta-ops',
        pubkey: 'relay',
        createdAt: 2,
        kind: 39000,
        tags: [
          ['d', 'ops-id'],
          ['name', 'ops-room'],
          ['t', 'stream'],
          ['public'],
        ],
        content: '',
        sig: 'sig',
      ),
  ];
}

/// Serves the directory [metas] as one open channel's history, honoring a
/// catch-up's `since`.
class _RenamingSession extends _HeldSession {
  var metas = [_openMeta('meta-alpha', 'alpha', createdAt: 1)];

  @override
  Future<void Function()> subscribeWithStatus(
    NostrFilter filter,
    void Function(NostrEvent) onEvent, {
    void Function(String message)? onClosed,
    required void Function(RelaySubscriptionStatus status) onStatusChanged,
    bool resumeSince = true,
  }) async {
    onStatusChanged(RelaySubscriptionStatus.ready);
    return () {};
  }

  @override
  Future<List<NostrEvent>> fetchHistory(
    NostrFilter filter, {
    Duration timeout = const Duration(seconds: 8),
  }) => filter.search == null
      ? Future.value(const [])
      : super.fetchHistory(filter, timeout: timeout);

  @override
  Future<List<NostrEvent>> queryRelay(
    List<NostrFilter> filters, {
    Duration timeout = const Duration(seconds: 8),
  }) async {
    final filter = filters.single;
    if (!filter.kinds.contains(39000) || filter.until != null) return const [];
    return [
      for (final meta in metas)
        if (filter.since == null || meta.createdAt >= filter.since!) meta,
    ];
  }
}

/// Holds a saved directory in memory.
class _SavedDirectory extends OpenChannelDirectoryStorage {
  _SavedDirectory(this.directory) : super(Future.value(null));

  SavedOpenChannelDirectory? directory;

  @override
  Future<SavedOpenChannelDirectory?> read() async => directory;

  @override
  Future<bool> write(SavedOpenChannelDirectory directory) async {
    this.directory = directory;
    return true;
  }
}

NostrEvent _openMeta(String id, String name, {required int createdAt}) =>
    NostrEvent(
      id: id,
      pubkey: 'relay',
      createdAt: createdAt,
      kind: 39000,
      tags: [
        const ['d', 'renamed-id'],
        ['name', name],
        const ['t', 'stream'],
        const ['public'],
      ],
      content: '',
      sig: 'sig',
    );
