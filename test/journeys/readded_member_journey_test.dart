import 'package:buzz/shared/relay/relay.dart';
import 'package:flutter_test/flutter_test.dart';

import 'app_journey.dart';

const _secret = '33333333-3333-4333-8333-333333333333';

void main() {
  testWidgets('removed from an open private channel and added back: the '
      'channel loads again with nothing to tap', (tester) async {
    final app = await AppJourney.start(
      tester,
      channels: {_secret: 'secret'},
      private: {_secret},
    );
    final relay = app.relay;
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    var version = 0;
    // An admin changes the member list; the relay replaces the roster and
    // sends the reader a notice naming the channel. With [staleReads], that
    // many roster reads still see the old roster, as a lagging replica would.
    void membership({required bool withMe, int staleReads = 0}) {
      void replaceRoster() {
        relay.stored.removeWhere(
          (e) => e.kind == 39002 && e.getTagValue('d') == _secret,
        );
        relay.seed([
          relay.sign(
            kind: 39002,
            createdAt: now + 60 * ++version,
            tags: [
              ['d', _secret],
              if (withMe) ['p', relay.pubkey],
            ],
          ),
        ]);
      }

      var reads = 0;
      if (staleReads == 0) {
        replaceRoster();
      } else {
        // Seen before the fake answers; never fails the query.
        relay.failQuery((filter) {
          final roster =
              (filter['kinds'] as List?)?.contains(39002) == true &&
              filter.containsKey('#p');
          if (roster && ++reads == staleReads + 1) replaceRoster();
          return false;
        });
      }
      relay.deliver(
        relay.sign(
          kind: withMe
              ? EventKind.memberAddedNotification
              : EventKind.memberRemovedNotification,
          tags: [
            ['p', relay.pubkey],
            ['h', _secret],
          ],
        ),
      );
    }

    bool inSecret(Map<String, dynamic> filter) =>
        (filter['#h'] as List?)?.contains(_secret) ?? false;
    bool hasKind(Map<String, dynamic> filter, int kind) =>
        inSecret(filter) && (filter['kinds'] as List).contains(kind);
    // Typing and huddle state each keep a live REQ on the open chat.
    bool typingReq(Map<String, dynamic> f) =>
        hasKind(f, EventKind.typingIndicator);
    bool huddleReq(Map<String, dynamic> f) =>
        hasKind(f, EventKind.huddleParticipantJoined) &&
        !hasKind(f, EventKind.streamMessage);
    int reqsFor(bool Function(Map<String, dynamic>) match) => relay.reqs
        .where((req) => req.skip(2).cast<Map<String, dynamic>>().any(match))
        .length;
    bool follows(bool Function(Map<String, dynamic>) match) =>
        relay.liveFilters.any((filters) => filters.any(match));

    app.teammatePosts(_secret, 'plans for the offsite');
    await app.openTab('Messages');
    await app.tapText('secret');
    expect(app.sees('plans for the offsite'), isTrue);

    expect(follows(typingReq) && follows(huddleReq), isTrue);

    // A close that clears on its own, such as an archive that is undone,
    // resubscribes both.
    relay.closeLive(
      (f) => typingReq(f) || huddleReq(f),
      'restricted: channel access revoked',
    );
    await app.settle();
    expect(follows(typingReq) && follows(huddleReq), isTrue);

    // Removed while the chat is open: the relay ends live delivery on the
    // channel and refuses every request for it.
    final typingBefore = reqsFor(typingReq);
    final huddleBefore = reqsFor(huddleReq);
    final readmit = relay.refuseReqs(
      inSecret,
      'restricted: not a channel member',
    );
    relay.closeLive(inSecret, 'restricted: channel access revoked');
    // The first list read after the notice still lists the reader, which
    // must not revive what the relay refused.
    membership(withMe: false, staleReads: 1);
    await app.settle();
    app.expectSees(['Failed to load messages']);
    expect(app.sees('plans for the offsite'), isFalse);
    // Live delivery may close for a reason that clears, such as an archive,
    // so each asks once more; the refusal then stands until it is added
    // back. A minute later neither has asked again.
    await app.settle(const Duration(minutes: 1));
    expect(reqsFor(typingReq) - typingBefore, 1, reason: 'typing REQs');
    expect(reqsFor(huddleReq) - huddleBefore, 1, reason: 'huddle REQs');
    expect(follows(typingReq) || follows(huddleReq), isFalse);

    // Added back while still looking at the chat. The relay admits reads
    // again, and the history includes what was said meanwhile.
    app.teammatePosts(_secret, 'posted while you were out', offline: true);
    readmit();
    membership(withMe: true);
    await app.settle();
    expect(
      app.sees('Failed to load messages'),
      isFalse,
      reason: 'still refused after being added back: ${app.screen}',
    );
    app.expectSees(['plans for the offsite', 'posted while you were out']);

    // Live delivery resumed too, typing and huddle state included.
    app.teammatePosts(_secret, 'welcome back');
    await app.settle();
    app.expectSees(['welcome back']);
    expect(follows(typingReq) && follows(huddleReq), isTrue);
    relay.deliver(
      relay.sign(
        kind: EventKind.typingIndicator,
        createdAt: DateTime.now().millisecondsSinceEpoch ~/ 1000,
        tags: [
          ['h', _secret],
        ],
      ),
    );
    await app.settle(const Duration(seconds: 1));
    app.expectSees(['is typing']);

    // The huddle's replacement live REQ can be refused after its readiness
    // wait, once its history reads have started. History that returns
    // afterwards, read or failed, keeps the refusal: nothing asks again
    // until being added back revives it.
    bool huddleLive(Map<String, dynamic> f) => huddleReq(f) && f['limit'] == 0;
    bool discovery(Map<String, dynamic> f) =>
        hasKind(f, EventKind.huddleStarted) && f['limit'] == 200;
    var held = relay.holdReq();
    relay.closeLive(huddleReq, 'restricted: channel access revoked');
    await app.settle();
    relay.refuseReq(huddleLive, 'restricted: not a channel member');
    relay.refuseReq(discovery, 'error: relay busy');
    final huddleRefused = reqsFor(huddleLive);
    held.complete();
    await app.settle(const Duration(seconds: 10));
    expect(reqsFor(huddleLive), huddleRefused, reason: 'huddle after refusal');
    expect(follows(huddleReq), isFalse);
    membership(withMe: true);
    await app.settle();
    expect(follows(huddleReq), isTrue, reason: 'huddle after late history');

    // The other order: discovery fails while the live REQ still waits, and
    // the REQ is refused after. The failed read schedules no retry of its
    // own, so the refusal stands.
    held = relay.holdReq();
    relay.closeLive(huddleReq, 'restricted: channel access revoked');
    final huddleWaiting = reqsFor(huddleLive) + 1;
    while (reqsFor(huddleLive) < huddleWaiting) {
      await app.settle(const Duration(milliseconds: 100));
    }
    relay.holdReq().complete();
    final discoveries = reqsFor(discovery);
    relay.refuseReq(discovery, 'error: relay busy');
    await app.settle(const Duration(seconds: 1));
    expect(reqsFor(discovery), discoveries + 1);
    relay.refuseReq(huddleLive, 'restricted: not a channel member');
    held.complete();
    await app.settle(const Duration(seconds: 10));
    expect(
      reqsFor(huddleLive),
      huddleWaiting,
      reason: 'discovery failed first',
    );
    expect(follows(huddleReq), isFalse);
    membership(withMe: true);
    await app.settle();
    expect(follows(huddleReq), isTrue, reason: 'huddle after failed discovery');

    // Removed again, and the add notice is lost: the notice stream drops
    // for a moment and reopens with nothing replayed. Retry reads the chat
    // afresh, and that read brings typing and huddle state back too.
    bool notices(Map<String, dynamic> f) =>
        (f['kinds'] as List).contains(EventKind.memberAddedNotification);
    var readmitAgain = relay.refuseReqs(
      inSecret,
      'restricted: not a channel member',
    );
    relay.closeLive(inSecret, 'restricted: channel access revoked');
    membership(withMe: false);
    await app.settle();
    app.expectSees(['Failed to load messages']);
    expect(follows(typingReq) || follows(huddleReq), isFalse);
    relay.closeLive(notices, 'error: relay busy');
    readmitAgain();
    membership(withMe: true);
    await app.settle();
    expect(follows(notices), isTrue);
    app.expectSees(['Failed to load messages']);
    await app.tapText('Retry');
    expect(app.sees('Failed to load messages'), isFalse);
    expect(
      follows(typingReq) && follows(huddleReq),
      isTrue,
      reason: 'typing and huddle after Retry',
    );

    // Removed, the chat is left, and the reader is added back while away,
    // before typing detaches. Nothing is asked offscreen, and reopening
    // within those 30 seconds restores typing on the same connection.
    readmitAgain = relay.refuseReqs(
      inSecret,
      'restricted: not a channel member',
    );
    relay.closeLive(inSecret, 'restricted: channel access revoked');
    membership(withMe: false);
    await app.settle();
    await app.back();
    final sockets = relay.sockets.length;
    final typingAway = reqsFor(typingReq);
    readmitAgain();
    membership(withMe: true);
    await app.settle(const Duration(seconds: 10));
    expect(reqsFor(typingReq), typingAway, reason: 'typing REQs while away');
    await app.tapText('secret');
    expect(follows(typingReq) && follows(huddleReq), isTrue);
    expect(relay.sockets.length, sockets, reason: 'no reconnect');

    // Removed once more, then the chat is left. Its refused typing state
    // stays cached, and a reconnect marks it stale. Being added back while
    // the chat is closed asks for nothing until it is opened again.
    readmitAgain = relay.refuseReqs(
      inSecret,
      'restricted: not a channel member',
    );
    relay.closeLive(inSecret, 'restricted: channel access revoked');
    membership(withMe: false);
    await app.settle();
    await app.back();
    await app.settle(const Duration(seconds: 35));
    relay.drop();
    await app.settle(const Duration(seconds: 10));
    final typingIdle = reqsFor(typingReq);
    readmitAgain();
    membership(withMe: true);
    await app.settle(const Duration(seconds: 10));
    expect(reqsFor(typingReq), typingIdle, reason: 'offscreen typing REQs');
    await app.tapText('secret');
    expect(follows(typingReq) && follows(huddleReq), isTrue);

    // Removed while messages and notices are both in backoff, and added
    // back before either reopens. Messages resume with no refusal to
    // retry, and the add notice is not replayed; the list read their
    // reopening schedules shows the membership and restores the rest.
    bool backingOff(Map<String, dynamic> f) =>
        notices(f) || (hasKind(f, EventKind.streamMessage) && !typingReq(f));
    relay.closeLive(backingOff, 'error: relay busy');
    final reopen = relay.refuseReqs(backingOff, 'error: relay busy');
    await app.settle(const Duration(seconds: 1));
    reopen();
    expect(follows(backingOff), isFalse);
    final typingStaggered = reqsFor(typingReq);
    final huddleStaggered = reqsFor(huddleReq);
    readmitAgain = relay.refuseReqs(
      inSecret,
      'restricted: not a channel member',
    );
    relay.closeLive(inSecret, 'restricted: channel access revoked');
    membership(withMe: false);
    await app.settle(const Duration(milliseconds: 1500));
    expect(follows(backingOff), isFalse);
    expect(reqsFor(typingReq) - typingStaggered, 1);
    expect(reqsFor(huddleReq) - huddleStaggered, 1);
    readmitAgain();
    membership(withMe: true);
    await app.settle(const Duration(seconds: 10));
    app.teammatePosts(_secret, 'posted after the backoff');
    await app.settle();
    app.expectSees(['posted after the backoff']);
    expect(
      follows(typingReq) && follows(huddleReq),
      isTrue,
      reason: 'typing and huddle after a missed notice',
    );

    // The same with only notices in backoff: the chat's replacement read
    // waits, and succeeds once the reader is back, so it never saw a
    // refusal. The list read still restores typing and huddle state.
    relay.closeLive(notices, 'error: relay busy');
    final reopenNotices = relay.refuseReqs(notices, 'error: relay busy');
    await app.settle(const Duration(seconds: 1));
    reopenNotices();
    final typingReplaced = reqsFor(typingReq);
    final huddleReplaced = reqsFor(huddleReq);
    final messagesHeld = relay.holdReq();
    final historyHeld = relay.holdQuery();
    readmitAgain = relay.refuseReqs(
      (f) => typingReq(f) || huddleReq(f),
      'restricted: not a channel member',
    );
    relay.closeLive(inSecret, 'restricted: channel access revoked');
    membership(withMe: false);
    await app.settle(const Duration(milliseconds: 100));
    relay.holdReq().complete();
    await app.settle(const Duration(milliseconds: 1400));
    expect(reqsFor(typingReq) - typingReplaced, 1);
    expect(reqsFor(huddleReq) - huddleReplaced, 1);
    readmitAgain();
    membership(withMe: true);
    app.teammatePosts(_secret, 'in the replacement read', offline: true);
    messagesHeld.complete();
    historyHeld.complete();
    await app.settle(const Duration(seconds: 10));
    app.expectSees(['in the replacement read']);
    expect(
      follows(typingReq) && follows(huddleReq),
      isTrue,
      reason: 'typing and huddle after a replacement read',
    );
    await app.quit();
  });
}
