part of 'forum_widgets_test.dart';

/// The relay's effective-edit lookup under a forum: one HTTP query for one
/// post, which the forum sends only when it cannot tell which text applies.
mixin _EffectiveEditLookups on RelaySessionNotifier {
  /// What a lookup answers: the JSON the relay would send, or the error the
  /// request fails with. Null leaves the request in [lookupReads] for the
  /// test to answer.
  Object? lookup;

  /// The filter of every lookup, oldest first.
  final lookupRequests = <Map<String, Object?>>[];
  final lookupReads = <Completer<RelayQueryBody>>[];

  /// The most lookups a journey may send. One more fails the test.
  var lookupLimit = 8;

  @override
  Future<RelayQueryBody> queryRelayBody(
    List<Map<String, Object?>> filters, {
    required int maxBytes,
    Duration timeout = const Duration(seconds: 8),
  }) {
    lookupRequests.add(filters.single);
    // A forum that asks again for every answer fails its test here, where
    // it would otherwise never settle.
    if (lookupRequests.length > lookupLimit) {
      throw StateError('lookup asked more than $lookupLimit times');
    }
    final read = Completer<RelayQueryBody>();
    lookupReads.add(read);
    switch (lookup) {
      case null:
        break;
      case final Exception error:
        read.completeError(error);
      case final answer:
        read.complete(_lookupBody(answer));
    }
    return read.future;
  }
}

/// The body of the relay's answer to a lookup that holds [answer] as JSON.
RelayQueryBody _lookupBody(Object answer) =>
    (bytes: utf8.encode(jsonEncode(answer)), contentType: 'application/json');

/// The author of the post these journeys edit, and someone who has no
/// right to edit it.
final _poster = nostr.Keys.generate();
final _stranger = nostr.Keys.generate();

/// A signed event of [_channelId], which names event [names] if given.
NostrEvent _signedEvent(
  int kind,
  String content, {
  required int createdAt,
  String? names,
  nostr.Keys? by,
}) => NostrEvent.fromJson(
  signNostrEvent(
    secretKey: (by ?? _poster).secret,
    kind: kind,
    content: content,
    createdAt: createdAt,
    tags: [
      ['h', _channelId],
      if (names != null) ['e', names],
    ],
  ).toMap(),
);

final _lostPost = _signedEvent(
  EventKind.streamMessage,
  'Original text',
  createdAt: 300,
);
final _earlierEdit = _signedEvent(
  EventKind.streamMessageEdit,
  'Earlier edit',
  createdAt: 310,
  names: _lostPost.id,
);
final _laterEdit = _signedEvent(
  EventKind.streamMessageEdit,
  'Later edit',
  createdAt: 320,
  names: _lostPost.id,
);

/// The relay's version-1 answer to a lookup of [_lostPost].
Map<String, Object?> _effectiveEdit(NostrEvent? edit) => {
  'effective_edit': 1,
  'original': _lostPost.toJson(),
  'edit': edit?.toJson(),
};

const _unavailable = 'Text unavailable';

Finder _lostCard() => find.descendant(
  of: find.byKey(ValueKey(_lostPost.id)),
  matching: find.byType(ForumPostCard),
);

/// Whether the card of [_lostPost] shows [text].
Finder _lostCardText(String text) =>
    find.descendant(of: _lostCard(), matching: find.text(text));

/// Opens a forum on a phone that has only ever seen the later of a post's
/// two edits, and then deletes that edit. The earlier edit left the
/// channel's data before the phone read it, so one edit seen does not mean
/// one edit exists.
///
/// The lookup answers [lookup], or waits for the test when that is null.
Future<_ForumRelay> _deleteOnlyEditSeen(
  WidgetTester tester, {
  Object? lookup,
}) async {
  final relay = _ForumRelay()
    ..window = [_lostPost, _laterEdit, _windowEnd()]
    ..lookup = lookup;
  await tester.pumpWidget(_buildForumList(relay));
  await _settle(tester);
  expect(_lostCardText('Later edit'), findsOneWidget);
  expect(relay.lookupRequests, isEmpty);

  relay.emit(_deletionOf(_laterEdit, createdAt: 330));
  await _elapse(tester, seconds: 1);
  return relay;
}

/// Opens a forum whose post has two edits, lets the channel read a window
/// that returns none of the three, and then deletes the later edit. The
/// forum kept the later edit alone, so it cannot tell which text applies.
///
/// The lookup answers [lookup], or waits for the test when that is null.
/// The relay delivers [before], if given, just before the deletion.
Future<_ForumRelay> _deleteLaterEdit(
  WidgetTester tester, {
  Object? lookup,
  NostrEvent? before,
}) async {
  final relay = _ForumRelay()
    ..window = [_lostPost, _windowEnd()]
    ..lookup = lookup;
  await tester.pumpWidget(_buildForumList(relay));
  await _settle(tester);
  relay.emit(_earlierEdit);
  relay.emit(_laterEdit);
  await _elapse(tester, seconds: 1);
  await _rereadWindow(tester, relay, const []);
  expect(_lostCardText('Later edit'), findsOneWidget);
  expect(relay.lookupRequests, isEmpty);

  if (before != null) {
    relay.emit(before);
    await _elapse(tester, seconds: 1);
    expect(relay.lookupRequests, isEmpty);
  }
  relay.emit(_deletionOf(_laterEdit, createdAt: 330));
  await _elapse(tester, seconds: 1);
  return relay;
}

/// A deletion that names an event the forum has never held.
NostrEvent _deletionOfUnknown(int n) => _signedEvent(
  EventKind.deletion,
  '',
  createdAt: 500 + n,
  names: _id(7000 + n),
);

/// A later publish of the channel, four turns of the forum's timer and a
/// pull to refresh.
Future<void> _publishPollAndRefresh(
  WidgetTester tester,
  _ForumRelay relay,
) async {
  relay.emit(_desktopPost(9001, 'Another live post', createdAt: 9001));
  await _elapse(tester, seconds: 60);
  await tester.fling(
    find.byType(ForumPostCard).first,
    const Offset(0, 300),
    1000,
  );
  await tester.pumpAndSettle();
}

/// A kept post whose stored edit a deletion took: what its card shows, and
/// the one lookup that can restore its text.
void _forumUnavailableTextJourneys() {
  group('forum list text a deletion left unknown', () {
    testWidgets('on a phone that saw only the deleted edit, the card says '
        'its text is unavailable in its place, asks the relay once, and '
        'shows the earlier edit the relay names', (tester) async {
      final relay = await _deleteOnlyEditSeen(tester);
      final card = tester.element(_lostCard());
      final place = tester.getTopLeft(_lostCard());

      // The rest of the card is as it was, and its text is not offered.
      expect(_lostCardText(_unavailable), findsOneWidget);
      expect(_lostCardText('Later edit'), findsNothing);
      expect(_lostCardText('Original text'), findsNothing);
      expect(_shownPosts(tester), ['']);
      await tester.longPress(_lostCard());
      await tester.pumpAndSettle();
      expect(find.text('Copy text'), findsNothing);
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();

      expect(relay.lookupRequests.single, {
        'kinds': [9, 40002, 40008, 45001, 45003],
        'ids': [_lostPost.id],
        '#h': [_channelId],
        'effective_edit': 1,
        'consistency': 'strong',
      });

      relay.lookupReads.single.complete(
        _lookupBody(_effectiveEdit(_earlierEdit)),
      );
      await _settle(tester);
      expect(_lostCardText('Earlier edit'), findsOneWidget);
      expect(tester.element(_lostCard()), same(card));
      expect(tester.getTopLeft(_lostCard()), place);

      await _publishPollAndRefresh(tester, relay);
      expect(_lostCardText('Earlier edit'), findsOneWidget);
      expect(relay.lookupRequests, hasLength(1));
      await _unmount(tester);
    });

    testWidgets('shows the post\'s own text only once the relay says no '
        'edit applies', (tester) async {
      final relay = await _deleteOnlyEditSeen(tester);
      expect(_lostCardText(_unavailable), findsOneWidget);
      expect(_lostCardText('Original text'), findsNothing);

      relay.lookupReads.single.complete(_lookupBody(_effectiveEdit(null)));
      await _settle(tester);
      expect(_lostCardText('Original text'), findsOneWidget);
      expect(relay.lookupRequests, hasLength(1));
      await _unmount(tester);
    });

    final unanswered = <String, Object>{
      'a relay without the lookup answers with an event array': [
        _lostPost.toJson(),
      ],
      'the relay answers 404': RelayQueryException(
        404,
        '{"error":"message not found"}',
      ),
      'the request fails': const SocketException('offline'),
      'the edit the relay names is signed by someone who may not edit':
          _effectiveEdit(
            _signedEvent(
              EventKind.streamMessageEdit,
              'Stranger edit',
              createdAt: 315,
              names: _lostPost.id,
              by: _stranger,
            ),
          ),
      'the edit the relay names is the one the deletion took': _effectiveEdit(
        _laterEdit,
      ),
    };
    for (final MapEntry(key: name, value: lookup) in unanswered.entries) {
      testWidgets('keeps the card, with its text unavailable, when $name, '
          'and does not ask again', (tester) async {
        final relay = await _deleteOnlyEditSeen(tester, lookup: lookup);
        final card = tester.element(_lostCard());
        expect(_lostCardText(_unavailable), findsOneWidget);
        expect(relay.lookupRequests, hasLength(1));

        await _publishPollAndRefresh(tester, relay);
        // Neither a deletion of an event the forum does not hold nor a
        // second deletion of the same edit asks again.
        relay.emit(_deletionOfUnknown(1));
        relay.emit(_deletionOf(_laterEdit, createdAt: 331));
        await _elapse(tester, seconds: 1);
        expect(_lostCardText(_unavailable), findsOneWidget);
        expect(tester.element(_lostCard()), same(card));
        expect(relay.lookupRequests, hasLength(1));
        await _unmount(tester);
      });
    }

    testWidgets('an edit that arrives shows without a request, and an '
        'answer that comes after it changes nothing', (tester) async {
      final relay = await _deleteLaterEdit(tester);
      final card = tester.element(_lostCard());
      final place = tester.getTopLeft(_lostCard());
      expect(_lostCardText(_unavailable), findsOneWidget);

      relay.emit(_lostPostEdit('Newest edit', createdAt: 340));
      await _elapse(tester, seconds: 1);
      expect(_lostCardText('Newest edit'), findsOneWidget);
      expect(tester.element(_lostCard()), same(card));
      expect(tester.getTopLeft(_lostCard()), place);

      // The channel lets the newest edit go, and the answer arrives late.
      await _rereadWindow(tester, relay, const []);
      relay.lookupReads.single.complete(
        _lookupBody(_effectiveEdit(_earlierEdit)),
      );
      await _settle(tester);
      expect(_lostCardText('Newest edit'), findsOneWidget);
      expect(relay.lookupRequests, hasLength(1));
      await _unmount(tester);
    });

    testWidgets('a deleted edit that the relay named, signed by someone who '
        'may not edit and dated ahead, keeps no later edit by the author '
        'from showing, and its deletion sends no second request', (
      tester,
    ) async {
      final ahead = _signedEvent(
        EventKind.streamMessageEdit,
        'Stranger edit',
        createdAt: 400,
        names: _lostPost.id,
        by: _stranger,
      );
      final relay = await _deleteOnlyEditSeen(
        tester,
        lookup: _effectiveEdit(ahead),
      );
      expect(_lostCardText(_unavailable), findsOneWidget);

      // The card never showed the edit the relay named, so its deletion
      // changes nothing the card shows, and nothing is asked again.
      expect(relay.lookupRequests, hasLength(1));
      relay.emit(_deletionOf(ahead, createdAt: 410));
      await _elapse(tester, seconds: 1);
      expect(_lostCardText(_unavailable), findsOneWidget);
      expect(relay.lookupRequests, hasLength(1));

      relay.emit(_lostPostEdit('Newest edit', createdAt: 340));
      await _elapse(tester, seconds: 1);
      expect(_lostCardText('Newest edit'), findsOneWidget);
      expect(relay.lookupRequests, hasLength(1));
      await _unmount(tester);
    });

    for (final duringLookup in [true, false]) {
      final when = duringLookup
          ? 'arrived during the lookup, and left the channel\'s data'
          : 'the channel holds from before the lookup';
      testWidgets('an answer that names an edit whose deletion $when '
          'changes nothing, and nothing asks again', (tester) async {
        // The deletion names an edit the phone does not hold.
        final deletionOfEarlier = _deletionOf(_earlierEdit, createdAt: 325);
        final relay = await _deleteLaterEdit(
          tester,
          before: duringLookup ? null : deletionOfEarlier,
        );
        expect(_lostCardText(_unavailable), findsOneWidget);
        if (duringLookup) {
          // The relay chose the earlier edit before that edit was deleted.
          relay.emit(deletionOfEarlier);
          await _elapse(tester, seconds: 1);
          await _rereadWindow(tester, relay, const []);
        }
        expect(relay.lookupRequests, hasLength(1));
        relay.lookupReads.single.complete(
          _lookupBody(_effectiveEdit(_earlierEdit)),
        );
        await _settle(tester);
        expect(_lostCardText(_unavailable), findsOneWidget);
        expect(_lostCardText('Earlier edit'), findsNothing);

        await _publishPollAndRefresh(tester, relay);
        expect(_lostCardText(_unavailable), findsOneWidget);
        expect(relay.lookupRequests, hasLength(1));
        await _unmount(tester);
      });
    }

    testWidgets('deletions of events the forum does not hold, and a second '
        'deletion of the same edit, send no request and leave a later '
        'answer in use', (tester) async {
      final relay = await _deleteLaterEdit(tester);

      relay.emit(_deletionOfUnknown(1));
      relay.emit(_deletionOf(_laterEdit, createdAt: 331));
      await _elapse(tester, seconds: 1);
      expect(_lostCardText(_unavailable), findsOneWidget);
      expect(relay.lookupRequests, hasLength(1));

      relay.lookupReads.single.complete(
        _lookupBody(_effectiveEdit(_earlierEdit)),
      );
      await _settle(tester);
      expect(_lostCardText('Earlier edit'), findsOneWidget);

      relay.emit(_deletionOfUnknown(2));
      relay.emit(_deletionOf(_laterEdit, createdAt: 332));
      await _elapse(tester, seconds: 1);
      expect(_lostCardText('Earlier edit'), findsOneWidget);
      expect(relay.lookupRequests, hasLength(1));
      await _unmount(tester);
    });

    testWidgets('the text stays unavailable once more deletions arrive '
        'during the lookup than it records', (tester) async {
      final relay = await _deleteLaterEdit(tester);

      for (var n = 0; n < 16; n++) {
        relay.emit(_deletionOfUnknown(n));
      }
      await _elapse(tester, seconds: 1);
      relay.lookupReads.single.complete(
        _lookupBody(_effectiveEdit(_earlierEdit)),
      );
      await _settle(tester);
      expect(_lostCardText(_unavailable), findsOneWidget);
      expect(_lostCardText('Earlier edit'), findsNothing);
      expect(relay.lookupRequests, hasLength(1));
      await _unmount(tester);
    });

    testWidgets('removals of as many reactions the channel holds as the '
        'lookup records ids take no room in it, and the answer that comes '
        'after them shows', (tester) async {
      final relay = await _deleteLaterEdit(tester);
      expect(_lostCardText(_unavailable), findsOneWidget);
      expect(relay.lookupRequests, hasLength(1));
      final reactions = [
        for (var n = 0; n < 16; n++) _reactionTo(_lostPost.id, n),
      ];
      final reactionIds = {for (final reaction in reactions) reaction.id};
      reactions.forEach(relay.emit);
      await _elapse(tester, seconds: 1);
      expect(_channelEventIds(tester).intersection(reactionIds), reactionIds);

      for (final reaction in reactions) {
        relay.emit(_deletionOf(reaction, createdAt: 450));
      }
      await _elapse(tester, seconds: 1);
      expect(deletionTargets(_channelEvents(tester)), containsAll(reactionIds));
      expect(_editEvidence(tester).deletedIds, [_laterEdit.id]);
      expect(_lostCardText(_unavailable), findsOneWidget);

      relay.lookupReads.single.complete(
        _lookupBody(_effectiveEdit(_earlierEdit)),
      );
      await _settle(tester);
      expect(_lostCardText('Earlier edit'), findsOneWidget);
      expect(relay.lookupRequests, hasLength(1));
      await _unmount(tester);
    });

    testWidgets('an answer that comes after newer posts took the post\'s '
        'place among the fifty kept changes nothing', (tester) async {
      final relay = await _deleteOnlyEditSeen(tester);
      List<String> listed() => [
        for (final post in ProviderScope.containerOf(
          tester.element(find.byType(ForumPostsView)),
        ).read(forumPostListProvider(_channelId)))
          post.textUnavailable ? _unavailable : post.content,
      ];
      expect(listed(), [_unavailable]);

      for (var n = 0; n < 50; n++) {
        relay.emit(_desktopPost(100 + n, 'Post $n', createdAt: 1000 + n));
      }
      await _elapse(tester, seconds: 1);
      expect(listed(), hasLength(50));
      expect(listed(), isNot(contains(_unavailable)));
      relay.lookupReads.single.complete(
        _lookupBody(_effectiveEdit(_earlierEdit)),
      );
      await _settle(tester);

      // The answer is not kept for later. The channel still holds the
      // post, so it shows again once there is room for it, judged anew
      // from what the channel holds: the post, and its one deleted edit.
      relay.emit(_deletion(700, names: 100, createdAt: 2000));
      await _elapse(tester, seconds: 1);
      expect(listed(), hasLength(50));
      expect(listed().last, 'Original text');
      expect(listed(), isNot(contains('Earlier edit')));
      expect(relay.lookupRequests, hasLength(1));
      await _unmount(tester);
    });

    testWidgets('an answer that comes after another account signs in '
        'changes nothing', (tester) async {
      final relay = await _deleteLaterEdit(tester);
      expect(_lostCardText(_unavailable), findsOneWidget);

      // The other account's channel holds the post, with no edit.
      relay.window = [_lostPost, _windowEnd()];
      _switchAccount(tester);
      await _settle(tester);
      expect(_lostCardText('Original text'), findsOneWidget);

      relay.lookupReads.single.complete(
        _lookupBody(_effectiveEdit(_earlierEdit)),
      );
      await _settle(tester);
      expect(_lostCardText('Original text'), findsOneWidget);
      expect(relay.lookupRequests, hasLength(1));
      await _unmount(tester);
    });
  });
}
