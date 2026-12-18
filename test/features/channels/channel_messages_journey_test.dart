import 'package:buzz/features/channels/channel_history_adapter.dart';
import 'package:buzz/features/channels/channel_messages_provider.dart';
import 'package:buzz/features/channels/channel_typing_provider.dart';
import 'package:buzz/features/channels/channels_provider.dart';
import 'package:buzz/features/channels/pending_local_messages_provider.dart';
import 'package:buzz/features/channels/send_message_provider.dart';
import 'package:buzz/shared/channels/channel_history_source.dart';
import 'package:buzz/shared/relay/relay.dart';
import 'package:buzz/shared/theme/theme_provider.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers/fake_relay.dart';

const _channel = '11111111-1111-4111-8111-111111111111';

/// The channel's history as another feature reads it.
final _history = Provider((ref) => watchChannelMessagesHistory(ref, _channel));

/// The forum's Retry of the channel's history.
final _forumRetry = Provider(
  (ref) =>
      () => retryChannelMessagesHistory(ref, _channel),
);

/// The channel's live subscription.
bool _channelLive(Map<String, dynamic> filter) =>
    (filter['kinds'] as List).contains(EventKind.streamMessage) &&
    ((filter['#h'] as List?)?.contains(_channel) ?? false) &&
    filter['since'] != null;

/// The channel's live requests the relay received, oldest first.
List<List<dynamic>> _liveReqs(FakeRelay relay) => [
  for (final req in relay.reqs)
    if (req.skip(2).cast<Map<String, dynamic>>().any(_channelLive)) req,
];

/// An open channel over [relay], once its history has loaded.
({ProviderContainer container, ChannelMessagesNotifier channel}) _openChannel(
  FakeAsync async,
  FakeRelay relay,
) {
  final container = ProviderContainer(overrides: relay.overrides);
  addTearDown(container.dispose);
  container.listen(_history, (_, _) {});
  async.elapse(const Duration(milliseconds: 50));
  expect(container.read(relaySessionProvider).status, SessionStatus.connected);
  expect(container.read(_history).loaded, isTrue);
  return (
    container: container,
    channel: container.read(channelMessagesProvider(_channel).notifier),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // The relay closes the channel's live subscription for a reason that may
  // pass. The session sends the same request again on the same connection,
  // and the channel does not subscribe again.
  group('a live subscription that the relay closed and the session '
      'retries on the same connection', () {
    const busy = 'error: relay busy';
    const refused = 'restricted: not a channel member';
    NostrEvent missed(FakeRelay relay) => relay.sign(
      kind: EventKind.streamMessage,
      content: 'missed',
      createdAt: _liveReqs(relay).first[2]['since'] as int,
      tags: [
        ['h', _channel],
      ],
    );

    // What the relay closes the subscription with, what it does with the
    // retries, the count of resumes once the first retry has been sent
    // and once every retry has, and how many events of the replay reach
    // the channel.
    final cases =
        <
          String,
          ({
            String closed,
            void Function(FakeRelay relay) retry,
            int afterFirstRetry,
            int afterLastRetry,
            int replayed,
          })
        >{
          'counts one resume when the end of stored events answers the '
              'retry, after an empty replay': (
            closed: busy,
            retry: (_) {},
            afterFirstRetry: 1,
            afterLastRetry: 1,
            replayed: 0,
          ),
          'counts one resume, not two, when an event and then the end of '
              'stored events answer the retry': (
            closed: busy,
            retry: (relay) => relay.seed([missed(relay)]),
            afterFirstRetry: 1,
            afterLastRetry: 1,
            replayed: 1,
          ),
          'counts one resume when an event answers the retry and the end '
              'of stored events does not come': (
            closed: busy,
            // The relay sends the first of two events, then nothing.
            retry: (relay) => relay
              ..seed([missed(relay), missed(relay)])
              ..stallReplay(_channelLive, after: 1),
            afterFirstRetry: 1,
            afterLastRetry: 1,
            replayed: 1,
          ),
          'counts one resume after a rate limit, once its retry is '
              'answered': (
            closed: 'rate-limited: slow down, retry in 3s',
            retry: (_) {},
            afterFirstRetry: 0,
            afterLastRetry: 1,
            replayed: 0,
          ),
          'counts no resume while the retry is sent and not answered': (
            closed: busy,
            // The relay holds back the one event of the replay, and its
            // end.
            retry: (relay) => relay
              ..seed([missed(relay)])
              ..stallReplay(_channelLive, after: 0),
            afterFirstRetry: 0,
            afterLastRetry: 0,
            replayed: 0,
          ),
          'counts no resume for a retry that the relay closes again, and '
              'one once the retry after it is answered': (
            closed: busy,
            retry: (relay) => relay.refuseReq(_channelLive, busy),
            afterFirstRetry: 0,
            afterLastRetry: 1,
            replayed: 0,
          ),
        };
    for (final MapEntry(key: name, value: row) in cases.entries) {
      test(name, () {
        fakeAsync((async) {
          final relay = FakeRelay();
          final (:container, :channel) = _openChannel(async, relay);
          // Both the count and what a reader of the history is shown.
          void expectResumes(int count) {
            expect(channel.liveResumes, count);
            expect(container.read(_history).liveResumes, count);
          }

          expectResumes(0);
          expect(_liveReqs(relay), hasLength(1));

          row.retry(relay);
          relay.closeLive(_channelLive, row.closed);
          // Just before the first retry: the close alone counts nothing.
          async.elapse(const Duration(milliseconds: 900));
          expectResumes(0);
          expect(_liveReqs(relay), hasLength(1));

          async.elapse(const Duration(milliseconds: 600));
          expectResumes(row.afterFirstRetry);
          async.elapse(const Duration(seconds: 10));
          expectResumes(row.afterLastRetry);
          expect(
            container
                .read(_history)
                .events
                .where((event) => event.content == 'missed'),
            hasLength(row.replayed),
          );

          // The session sent each retry itself, as the same subscription,
          // on the one connection.
          expect(relay.sockets, hasLength(1));
          expect(_liveReqs(relay).length, greaterThan(1));
          expect({for (final req in _liveReqs(relay)) req[1]}, hasLength(1));
        });
      });
    }

    // A refusal of access ends the subscription and discards what the
    // channel held. The subscription the channel makes afterwards
    // re-establishes nothing.
    final refusals = <String, void Function(FakeRelay relay)>{
      'counts no resume when the relay closes it with a refusal of access':
          (relay) => relay.closeLive(_channelLive, refused),
      'counts no resume when the relay refuses access to the retry': (relay) {
        relay.refuseReq(_channelLive, refused);
        relay.closeLive(_channelLive, busy);
      },
    };
    for (final MapEntry(key: name, value: refuse) in refusals.entries) {
      test(name, () {
        fakeAsync((async) {
          final relay = FakeRelay();
          final (:container, :channel) = _openChannel(async, relay);
          // The channel publishes the refusal. Its next read is one this
          // relay answers.
          Object? refusal;
          container.listen(channelMessagesProvider(_channel), (_, next) {
            if (channel.isAccessDenied) refusal = next.error;
          });
          refuse(relay);
          async.elapse(const Duration(seconds: 10));
          expect('$refusal', contains(refused));
          expect(channel.liveResumes, 0);
          expect(container.read(_history).liveResumes, 0);
          expect(relay.sockets, hasLength(1));
        });
      });
    }

    test('counts no resume when the relay closes the first request of a '
        'subscription before answering it, and answers its retry', () {
      fakeAsync((async) {
        final relay = FakeRelay()..refuseReq(_channelLive, busy);
        final (:container, :channel) = _openChannel(async, relay);
        async.elapse(const Duration(seconds: 10));
        expect(_liveReqs(relay), hasLength(2));
        expect(
          relay.liveFilters.any((filters) => filters.any(_channelLive)),
          isTrue,
        );
        expect(channel.liveResumes, 0);
        expect(container.read(_history).liveResumes, 0);
      });
    });

    test('is counted once: not again when the channel next subscribes, and '
        'once more for a connection lost after it', () {
      fakeAsync((async) {
        final relay = FakeRelay();
        final (:container, :channel) = _openChannel(async, relay);
        relay.closeLive(_channelLive, busy);
        async.elapse(const Duration(seconds: 2));
        expect(channel.liveResumes, 1);

        // A reload subscribes again on the same connection. Nothing was
        // interrupted since the retry was answered.
        container.invalidate(channelMessagesProvider(_channel));
        async.elapse(const Duration(seconds: 2));
        expect(_liveReqs(relay), hasLength(3));
        expect(channel.liveResumes, 1);

        relay.drop();
        async.elapse(const Duration(seconds: 5));
        expect(relay.sockets, hasLength(2));
        expect(channel.liveResumes, 2);
        expect(container.read(_history).liveResumes, 2);
      });
    });
  });

  // The connection is lost, and the channel subscribes again itself on the
  // next one. The session returns that subscription when the relay answers
  // it, and also after half a second, or when the relay closes its request
  // for a reason that may pass. Only the relay's answer counts a resume.
  group('a live subscription that the channel makes again once the '
      'connection is back', () {
    const busy = 'error: relay busy';
    NostrEvent message(FakeRelay relay, String text, {int? createdAt}) =>
        relay.sign(
          kind: EventKind.streamMessage,
          content: text,
          // By default, as old as the newest request for live events allows.
          createdAt: createdAt ?? _liveReqs(relay).last[2]['since'] as int,
          tags: [
            ['h', _channel],
          ],
        );

    // What the relay does with the subscription's request, set up before
    // the connection is lost, and what then makes the relay answer it: null
    // when it answers at once. `replayed` is whether an event reaches the
    // channel with the answer.
    final cases =
        <
          String,
          ({void Function()? Function(FakeRelay relay) arrange, bool replayed})
        >{
          'counts one resume when the end of stored events arrives before '
              'the session returns the subscription, after an empty replay': (
            arrange: (_) => null,
            replayed: false,
          ),
          'counts no resume when the session returns the subscription '
              'unanswered, and one when the end of stored events arrives '
              'after the channel has published its history, after an '
              'empty replay': (
            arrange: (relay) => relay.holdReq().complete,
            replayed: false,
          ),
          'counts no resume when the session returns the subscription '
              'unanswered, and one when an event then arrives and the end of '
              'stored events does not': (
            arrange: (relay) {
              // The relay holds back the one event of the replay, and its
              // end. The session sends the old subscription again before the
              // channel replaces it, so each of the two takes one stall.
              relay
                ..seed([message(relay, 'held back', createdAt: 1 << 40)])
                ..stallReplay(_channelLive, after: 0)
                ..stallReplay(_channelLive, after: 0);
              return () => relay.deliver(message(relay, 'answer'));
            },
            replayed: true,
          ),
          'counts one resume, not two, when an event and then the end of '
              'stored events arrive after the channel has published its '
              'history': (
            arrange: (relay) {
              final admitted = relay.holdReq();
              return () {
                relay.seed([message(relay, 'answer')]);
                admitted.complete();
              };
            },
            replayed: true,
          ),
          'counts no resume when the relay closes its first request for a '
              'reason that may pass, and one when the relay answers the '
              'session\'s retry': (
            arrange: (relay) => relay.refuseReqs(_channelLive, busy),
            replayed: false,
          ),
        };
    for (final MapEntry(key: name, value: row) in cases.entries) {
      test(name, () {
        fakeAsync((async) {
          final relay = FakeRelay();
          final (:container, :channel) = _openChannel(async, relay);
          // Both the count and what a reader of the history is shown.
          void expectResumes(int count) {
            expect(channel.liveResumes, count);
            expect(container.read(_history).liveResumes, count);
          }

          List<String> texts() => [
            for (final event in container.read(_history).events) event.content,
          ];

          // The first subscription interrupts nothing.
          expectResumes(0);

          final answer = row.arrange(relay);
          relay.seed([message(relay, 'read after the reconnect')]);
          relay.drop();
          async.elapse(const Duration(seconds: 5));
          expect(relay.sockets, hasLength(2));
          // The channel has subscribed again, and published the history it
          // read after that.
          expect(_liveReqs(relay).length, greaterThan(1));
          expect(container.read(_history).reading, isFalse);
          expect(texts(), contains('read after the reconnect'));
          expectResumes(answer == null ? 1 : 0);

          answer?.call();
          async.elapse(const Duration(seconds: 10));
          expectResumes(1);
          expect(texts().contains('answer'), row.replayed);
          expect(
            relay.liveFilters.any((filters) => filters.any(_channelLive)),
            isTrue,
          );

          // Nothing that follows the answer counts again.
          relay.deliver(message(relay, 'later'));
          async.elapse(const Duration(seconds: 10));
          expect(texts(), contains('later'));
          expectResumes(1);
          expect(relay.sockets, hasLength(2));
        });
      });
    }

    test('counts no resume when the relay refuses access to it', () {
      fakeAsync((async) {
        final relay = FakeRelay();
        final (:container, :channel) = _openChannel(async, relay);
        Object? refusal;
        container.listen(channelMessagesProvider(_channel), (_, next) {
          if (channel.isAccessDenied) refusal = next.error;
        });
        const refused = 'restricted: not a channel member';
        final admit = relay.refuseReqs(_channelLive, refused);
        relay.drop();
        async.elapse(const Duration(seconds: 5));
        expect(relay.sockets, hasLength(2));
        expect('$refusal', contains(refused));
        admit();
        async.elapse(const Duration(seconds: 10));
        expect(channel.liveResumes, 0);
        expect(container.read(_history).liveResumes, 0);
      });
    });

    test('counts nothing for the first subscription whenever the relay '
        'answers it, and counts once a connection lost twice before the '
        'relay answered what replaced it', () {
      fakeAsync((async) {
        final relay = FakeRelay();
        var admitted = relay.holdReq();
        final container = ProviderContainer(overrides: relay.overrides);
        addTearDown(container.dispose);
        container.listen(_history, (_, _) {});
        final channel = container.read(
          channelMessagesProvider(_channel).notifier,
        );
        void expectResumes(int count) {
          expect(channel.liveResumes, count);
          expect(container.read(_history).liveResumes, count);
        }

        // The session returns the first subscription unanswered, and the
        // channel publishes its history. The relay answers afterwards.
        async.elapse(const Duration(seconds: 1));
        expect(container.read(_history).loaded, isTrue);
        expectResumes(0);
        admitted.complete();
        async.elapse(const Duration(seconds: 1));
        expect(
          relay.liveFilters.any((filters) => filters.any(_channelLive)),
          isTrue,
        );
        expectResumes(0);

        // Neither of the next two subscriptions is answered before its
        // connection is lost, or after.
        admitted = relay.holdReq();
        for (final sockets in [2, 3]) {
          relay.drop();
          async.elapse(const Duration(seconds: 5));
          expect(relay.sockets, hasLength(sockets));
          expect(container.read(_history).reading, isFalse);
          expectResumes(0);
        }
        admitted.complete();
        async.elapse(const Duration(seconds: 1));
        expectResumes(1);
      });
    });
  });

  // The relay closes the channel's live subscription for a reason that may
  // pass. Before the relay answers a retry of it, the channel closes that
  // subscription and makes another on the same connection, as a Retry of
  // its history does. The interruption stays open for the subscription the
  // channel then has, and the relay's first answer to that one counts it.
  group('a live subscription that the channel replaces', () {
    const busy = 'error: relay busy';
    const refused = 'restricted: not a channel member';
    NostrEvent message(FakeRelay relay, String text) => relay.sign(
      kind: EventKind.streamMessage,
      content: text,
      // As old as the first request for live events allows.
      createdAt: _liveReqs(relay).first[2]['since'] as int,
      tags: [
        ['h', _channel],
      ],
    );
    Set<Object?> subscriptions(FakeRelay relay) => {
      for (final req in _liveReqs(relay)) req[1],
    };

    // The two controls that read a channel's history again.
    final retries =
        <String, void Function(ProviderContainer, ChannelMessagesNotifier)>{
          'the channel page\'s Retry': (_, channel) =>
              channel.retryHistoryRefresh(),
          'the forum\'s Retry': (container, _) => expect(
            container.read(_forumRetry)(),
            isNot(ChannelHistoryRetry.alreadyReading),
          ),
        };

    // Each row starts with the channel open and its history loaded. `retry`
    // uses one of the two controls. `replace` uses it while the relay
    // holds back its answer to the subscription that results: it checks
    // that the session returned that subscription unanswered, that the
    // channel read its history, and that nothing was counted, and returns
    // what makes the relay answer.
    final cases =
        <
          String,
          void Function(
            FakeAsync async,
            FakeRelay relay,
            ProviderContainer container,
            ChannelMessagesNotifier channel, {
            required void Function() retry,
            required void Function() Function() replace,
            required void Function(int count) expectResumes,
          })
        >{
          'counts one resume when the relay had closed it and the retry was '
                  'not yet sent, once the relay answers what replaced it':
              (
                async,
                relay,
                container,
                channel, {
                required retry,
                required replace,
                required expectResumes,
              }) {
                relay.closeLive(_channelLive, busy);
                async.elapse(const Duration(milliseconds: 300));
                expect(_liveReqs(relay), hasLength(1));
                expectResumes(0);

                final answer = replace();
                expect(subscriptions(relay), hasLength(2));
                answer();
                async.elapse(const Duration(seconds: 1));
                expectResumes(1);

                // Nothing that follows the answer counts again.
                relay.deliver(message(relay, 'later'));
                async.elapse(const Duration(seconds: 10));
                expectResumes(1);
              },
          'counts one resume when the relay had closed it and the retry was '
                  'sent and not answered, once the relay answers what replaced '
                  'it':
              (
                async,
                relay,
                container,
                channel, {
                required retry,
                required replace,
                required expectResumes,
              }) {
                // The relay holds back the one event of the retry's replay,
                // and its end.
                relay
                  ..seed([message(relay, 'held back')])
                  ..stallReplay(_channelLive, after: 0)
                  ..closeLive(_channelLive, busy);
                async.elapse(const Duration(seconds: 3));
                expect(_liveReqs(relay), hasLength(2));
                expect(subscriptions(relay), hasLength(1));
                expectResumes(0);

                final answer = replace();
                expect(subscriptions(relay), hasLength(2));
                answer();
                async.elapse(const Duration(seconds: 1));
                expectResumes(1);

                relay.deliver(message(relay, 'later'));
                async.elapse(const Duration(seconds: 10));
                expectResumes(1);
              },
          'counts no resume when nothing had interrupted it, whenever the '
                  'relay answers what replaced it':
              (
                async,
                relay,
                container,
                channel, {
                required retry,
                required replace,
                required expectResumes,
              }) {
                retry();
                async.elapse(const Duration(seconds: 2));
                expect(subscriptions(relay), hasLength(2));
                expectResumes(0);

                replace()();
                async.elapse(const Duration(seconds: 10));
                expect(subscriptions(relay), hasLength(3));
                expectResumes(0);
              },
          'counts one resume in all when the channel replaces it twice '
                  'before the relay answers':
              (
                async,
                relay,
                container,
                channel, {
                required retry,
                required replace,
                required expectResumes,
              }) {
                relay.closeLive(_channelLive, busy);
                async.elapse(const Duration(milliseconds: 300));

                // The relay never answers the first of the two.
                replace();
                final answer = replace();
                expect(subscriptions(relay), hasLength(3));
                answer();
                async.elapse(const Duration(seconds: 10));
                expectResumes(1);
              },
          'counts no resume when the relay then refuses access to what '
                  'replaced it, and none when the relay answers the next '
                  'subscription, until the relay closes that one':
              (
                async,
                relay,
                container,
                channel, {
                required retry,
                required replace,
                required expectResumes,
              }) {
                Object? refusal;
                container.listen(channelMessagesProvider(_channel), (_, next) {
                  refusal = channel.isAccessDenied ? next.error : null;
                });
                relay.closeLive(_channelLive, busy);
                async.elapse(const Duration(milliseconds: 300));

                final answer = replace();
                relay.refuseReq(_channelLive, refused);
                answer();
                async.elapse(const Duration(seconds: 10));
                expect('$refusal', contains(refused));
                expectResumes(0);

                // The reader is let in again. The refusal discarded the
                // interruption, so the relay's late answer counts nothing.
                replace()();
                async.elapse(const Duration(seconds: 10));
                expect(refusal, isNull);
                expectResumes(0);

                relay.closeLive(_channelLive, busy);
                async.elapse(const Duration(seconds: 2));
                expectResumes(1);
              },
        };
    for (final MapEntry(key: control, value: use) in retries.entries) {
      for (final MapEntry(key: name, value: row) in cases.entries) {
        test('$name ($control)', () {
          fakeAsync((async) {
            final relay = FakeRelay();
            final (:container, :channel) = _openChannel(async, relay);
            // Both the count and what a reader of the history is shown.
            void expectResumes(int count) {
              expect(channel.liveResumes, count);
              expect(container.read(_history).liveResumes, count);
            }

            void retry() => use(container, channel);
            void Function() replace() {
              final admitted = relay.holdReq();
              retry();
              async.elapse(const Duration(seconds: 2));
              expect(container.read(_history).reading, isFalse);
              expect(container.read(_history).loaded, isTrue);
              expectResumes(0);
              return admitted.complete;
            }

            expectResumes(0);
            row(
              async,
              relay,
              container,
              channel,
              retry: retry,
              replace: replace,
              expectResumes: expectResumes,
            );
            expect(relay.sockets, hasLength(1));
          });
        });
      }
    }

    test('counts no resume for the subscription of another owner, made '
        'while the relay had closed the one before it', () {
      fakeAsync((async) {
        final relay = FakeRelay();
        final (:container, :channel) = _openChannel(async, relay);
        final owner = container.read(_history).owner;
        relay.closeLive(_channelLive, busy);
        async.elapse(const Duration(milliseconds: 300));

        // The history starts over for another owner, on the same
        // connection.
        final admitted = relay.holdReq();
        container.invalidate(channelTimelineSnapshotProvider(_channel));
        async.elapse(const Duration(seconds: 2));
        expect(container.read(_history).owner, isNot(same(owner)));
        expect(container.read(_history).loaded, isTrue);
        expect(subscriptions(relay), hasLength(2));
        admitted.complete();
        async.elapse(const Duration(seconds: 10));
        expect(channel.liveResumes, 0);
        expect(container.read(_history).liveResumes, 0);
        expect(relay.sockets, hasLength(1));
      });
    });
  });

  test(
    'a channel loads, follows, settles sends, recovers and detaches once left',
    () {
      fakeAsync((async) {
        final relay = FakeRelay();
        final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
        NostrEvent message(String text, int createdAt) => relay.sign(
          kind: EventKind.streamMessage,
          content: text,
          createdAt: createdAt,
          tags: [
            ['h', _channel],
          ],
        );
        relay.seed([message('first', now - 20), message('second', now - 10)]);

        // The relay admits the live REQ only after its access checks.
        final admitted = relay.holdReq();
        final container = ProviderContainer(overrides: relay.overrides);
        addTearDown(container.dispose);
        var messages = container.listen(
          channelMessagesProvider(_channel),
          (_, _) {},
        );
        List<String> timeline() => [
          for (final event in messages.read().requireValue) event.content,
        ];
        Set<String> pending() =>
            container.read(pendingLocalMessagesProvider(_channel)).keys.toSet();
        void settle() => async.elapse(const Duration(milliseconds: 50));
        // The live subscription starts at the second it opens, so live
        // messages are dated from the filter it actually installed.
        int liveSince() =>
            relay.reqs
                    .expand((req) => req.skip(2).cast<Map<String, dynamic>>())
                    .lastWhere(
                      (filter) =>
                          (filter['kinds'] as List).contains(
                            EventKind.streamMessage,
                          ) &&
                          ((filter['#h'] as List?)?.contains(_channel) ??
                              false) &&
                          filter['since'] != null,
                    )['since']
                as int;

        settle();
        expect(
          container.read(relaySessionProvider).status,
          SessionStatus.connected,
        );
        // History waits for the live EOSE, so a message committed before the
        // relay admits the REQ is read, however long ago it was signed.
        expect(relay.queries, isEmpty);
        relay.seed([message('committed as it opened', now - 60)]);
        admitted.complete();
        settle();
        expect(timeline(), ['committed as it opened', 'first', 'second']);
        expect(
          relay.queries,
          hasLength(2),
          reason: 'read the channel window, then its system notices',
        );
        expect(
          relay.reqs.where((req) => (req[1] as String).startsWith('h-')),
          isEmpty,
          reason: 'no fallback to websocket history',
        );

        final since = liveSince();
        relay.deliver(message('from a teammate', since));
        relay.deliver(message('from before the subscription', since - 1));
        settle();
        expect(timeline(), contains('from a teammate'));
        expect(timeline(), isNot(contains('from before the subscription')));

        // Pending until OK, settled by OK alone, one row after the echo.
        final ok = relay.holdOk();
        final echo = relay.holdEcho();
        var sent = false;
        container
            .read(sendMessageProvider)(channelId: _channel, content: 'hello')
            .then((_) => sent = true);
        settle();
        final sentEvent = relay.published.single;
        expect(sentEvent.kind, EventKind.streamMessage);
        expect(sentEvent.pubkey, relay.pubkey);
        expect(sentEvent.getTagValue('h'), _channel);
        expect(pending(), {sentEvent.id});
        expect(timeline(), contains('hello'));

        ok.complete();
        settle();
        expect(sent, isTrue);
        expect(pending(), isEmpty);
        expect(timeline().where((text) => text == 'hello'), hasLength(1));

        echo.complete();
        settle();
        expect(timeline().where((text) => text == 'hello'), hasLength(1));

        // A rejected send leaves no row and is not stored by the relay.
        relay.rejectNext('blocked: not allowed');
        Object? failure;
        container
            .read(sendMessageProvider)(channelId: _channel, content: 'nope')
            .catchError((Object error) => failure = error);
        settle();
        expect(failure, isNotNull);
        expect(pending(), isEmpty);
        expect(timeline(), isNot(contains('nope')));
        expect(relay.stored.map((e) => e.content), isNot(contains('nope')));

        // After a network drop the session reconnects, recovers what it missed
        // and follows the channel again, without duplicating known rows.
        relay.drop();
        relay.seed([message('while offline', since)]);
        async.elapse(const Duration(seconds: 2));
        expect(relay.sockets, hasLength(2));
        expect(timeline(), contains('while offline'));
        relay.deliver(message('after reconnect', liveSince()));
        settle();
        expect(timeline(), contains('after reconnect'));
        expect(timeline().where((text) => text == 'hello'), hasLength(1));

        // A chat left for a while stops following live, typing included;
        // returning shows the cached rows at once and catches up on what
        // arrived meanwhile.
        bool follows({required bool typing}) => relay.liveFilters.any(
          (filters) => filters.any(
            (filter) =>
                ((filter['#h'] as List?)?.contains(_channel) ?? false) &&
                (filter['kinds'] as List).contains(EventKind.typingIndicator) ==
                    typing,
          ),
        );
        bool followsChannel() =>
            follows(typing: false) && follows(typing: true);
        bool followsNothing() =>
            !follows(typing: false) && !follows(typing: true);
        var typing = container.listen(
          channelTypingProvider(_channel),
          (_, _) {},
        );
        settle();
        expect(followsChannel(), isTrue);
        messages.close();
        typing.close();
        async.elapse(const Duration(seconds: 29));
        expect(followsChannel(), isTrue, reason: 'a brief cover keeps it');
        async.elapse(const Duration(seconds: 2));
        expect(followsNothing(), isTrue);
        // A reconnect while it's hidden must not strand it detached.
        relay.drop();
        async.elapse(const Duration(seconds: 2));
        expect(followsNothing(), isTrue);
        relay.deliver(message('while away', liveSince() + 1));
        messages = container.listen(
          channelMessagesProvider(_channel),
          (_, _) {},
        );
        typing = container.listen(channelTypingProvider(_channel), (_, _) {});
        expect(timeline(), contains('after reconnect'));
        settle();
        expect(followsChannel(), isTrue);
        expect(timeline(), contains('while away'));
        expect(timeline().where((text) => text == 'hello'), hasLength(1));
      });
    },
  );

  test('a member removed from an open private channel sees it again once '
      're-added, and a refusal still in force stays', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    fakeAsync((async) {
      final relay = FakeRelay();
      final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      var version = 0;
      NostrEvent roster({required bool withMe}) => relay.sign(
        kind: 39002,
        createdAt: 1700000000 + ++version,
        tags: [
          ['d', _channel],
          if (withMe) ['p', relay.pubkey],
        ],
      );
      NostrEvent message(String text, int createdAt) => relay.sign(
        kind: EventKind.streamMessage,
        content: text,
        createdAt: createdAt,
        tags: [
          ['h', _channel],
        ],
      );
      NostrEvent notice(int kind) => relay.sign(
        kind: kind,
        tags: [
          ['p', relay.pubkey],
          ['h', _channel],
        ],
      );
      bool channelRead(Map<String, dynamic> filter) =>
          (filter['kinds'] as List).contains(EventKind.streamMessage) &&
          ((filter['#h'] as List?)?.contains(_channel) ?? false) &&
          filter['since'] != null;
      void settle() => async.elapse(const Duration(milliseconds: 50));
      void remove() {
        relay.seed([roster(withMe: false)]);
        // The relay ends live delivery, then refuses the fresh read.
        relay.refuseReq(channelRead, 'restricted: not a channel member');
        relay.closeLive(channelRead, 'restricted: channel access revoked');
        relay.deliver(notice(EventKind.memberRemovedNotification));
        settle();
      }

      relay.seed([
        roster(withMe: true),
        relay.sign(
          kind: 39000,
          createdAt: 1700000000,
          tags: [
            ['d', _channel],
            ['name', 'secret'],
            ['t', 'stream'],
            ['private'],
          ],
        ),
        message('before', now - 20),
      ]);
      final container = ProviderContainer(
        overrides: [
          ...relay.overrides,
          savedPrefsProvider.overrideWithValue(prefs),
        ],
      );
      addTearDown(container.dispose);
      container.listen(channelsProvider, (_, _) {});
      final messages = container.listen(
        channelMessagesProvider(_channel),
        (_, _) {},
      );
      bool refused() {
        final error = messages.read().error;
        return error != null && isRelayChannelAccessDenied(error);
      }

      List<String> timeline() => [
        for (final event in messages.read().requireValue) event.content,
      ];
      settle();
      expect(timeline(), ['before']);
      // The chat page is on screen for the rest of the journey.
      addTearDown(relay.session.registerVisibleChannel(_channel));

      remove();
      expect(refused(), isTrue);
      expect(messages.read().value, isNull);

      // Being added back reads the channel again, with nothing to tap.
      relay.seed([roster(withMe: true), message('while away', now - 10)]);
      relay.deliver(notice(EventKind.memberAddedNotification));
      settle();
      expect(timeline(), ['before', 'while away']);

      // Removed again, and the relay still refuses when a re-add notice
      // arrives: the refusal stays, with no history behind it.
      remove();
      expect(refused(), isTrue);
      relay.refuseReq(channelRead, 'restricted: not a channel member');
      relay.deliver(notice(EventKind.memberAddedNotification));
      settle();
      expect(refused(), isTrue);
      expect(messages.read().value, isNull);

      // That notice spent the refusal, so the next re-add loads again.
      relay.seed([roster(withMe: true)]);
      relay.deliver(notice(EventKind.memberAddedNotification));
      settle();
      expect(timeline(), ['before', 'while away']);
    });
  });

  for (final reconnect in [true, false]) {
    test('a member-added notice for a chat the reader left reads nothing '
        '(${reconnect ? 'after a reconnect' : 'second notice'})', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      fakeAsync((async) {
        final relay = FakeRelay();
        final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
        NostrEvent notice() => relay.sign(
          kind: EventKind.memberAddedNotification,
          tags: [
            ['p', relay.pubkey],
            ['h', _channel],
          ],
        );
        bool forChannel(Map<String, dynamic> filter) =>
            (filter['#h'] as List?)?.contains(_channel) ?? false;
        relay.seed([
          relay.sign(
            kind: 39002,
            createdAt: 1700000001,
            tags: [
              ['d', _channel],
              ['p', relay.pubkey],
            ],
          ),
          relay.sign(
            kind: 39000,
            createdAt: 1700000000,
            tags: [
              ['d', _channel],
              ['name', 'secret'],
              ['t', 'stream'],
              ['private'],
            ],
          ),
          relay.sign(
            kind: EventKind.streamMessage,
            content: 'before',
            createdAt: now - 20,
            tags: [
              ['h', _channel],
            ],
          ),
        ]);
        final container = ProviderContainer(
          overrides: [
            ...relay.overrides,
            savedPrefsProvider.overrideWithValue(prefs),
          ],
        );
        addTearDown(container.dispose);
        container.listen(channelsProvider, (_, _) {});
        final messages = container.listen(
          channelMessagesProvider(_channel),
          (_, _) {},
        );
        async.elapse(const Duration(milliseconds: 50));
        expect(messages.read().requireValue, hasLength(1));
        final release = relay.session.registerVisibleChannel(_channel);
        expect(relay.session.showsChannel(_channel), isTrue);

        // The reader leaves the chat; its live subscription detaches.
        messages.close();
        release();
        async.elapse(const Duration(seconds: 31));
        if (reconnect) {
          relay.drop();
          async.elapse(const Duration(seconds: 2));
        }
        int reqs() => relay.reqs
            .where(
              (r) => r
                  .skip(2)
                  .cast<Map<String, dynamic>>()
                  .any(
                    (f) =>
                        forChannel(f) &&
                        (f['kinds'] as List).contains(EventKind.streamMessage),
                  ),
            )
            .length;
        int queries() =>
            relay.queries.where((filters) => filters.any(forChannel)).length;
        final reqsBefore = reqs();
        final queriesBefore = queries();
        for (var i = 0; i < 2; i++) {
          relay.deliver(notice());
          async.elapse(const Duration(seconds: 1));
        }
        expect((reqs() - reqsBefore, queries() - queriesBefore), (0, 0));
      });
    });
  }
}
