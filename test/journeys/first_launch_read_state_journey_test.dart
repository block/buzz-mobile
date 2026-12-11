import 'dart:convert';

import 'package:buzz/shared/read_state/read_state_format.dart';
import 'package:buzz/shared/read_state/read_state_manager.dart';
import 'package:buzz/shared/relay/relay.dart';
import 'package:flutter_test/flutter_test.dart';

import 'app_journey.dart';

const _general = '11111111-1111-4111-8111-111111111111';
const _launch = '22222222-2222-4222-8222-222222222222';
const _random = '33333333-3333-4333-8333-333333333333';
const _notSyncing = 'Unread status isn’t syncing';

bool _snapshot(Map<String, dynamic> filter) =>
    filter['read_state_snapshot'] == 1;

void main() {
  testWidgets('a new phone whose first read-state load fails keeps what is '
      'really unread unread, across a restart and after the retry', (
    tester,
  ) async {
    final app = await AppJourney.start(
      tester,
      channels: {_general: 'general', _launch: 'launch', _random: 'random'},
      beforeLaunch: (app) {
        app.teammatePosts(_general, 'morning all', offline: true);
        app.teammatePosts(_random, 'lunch?', offline: true);
        final seen = app.teammatePosts(_launch, 'plan v1', offline: true);
        // The person's laptop read launch up to "plan v1", then v2 landed.
        final keys = app.relay.keys;
        final crypto = ReadStateCrypto.tryCreate(
          nsec: keys.nsec,
          pubkey: keys.public,
        )!;
        app.relay.seed([
          app.relay.sign(
            kind: EventKind.readState,
            author: keys,
            createdAt: seen.createdAt,
            tags: [
              ['d', '${readStateDTagPrefix}laptop'],
              ['t', 'read-state'],
            ],
            content: crypto.encrypt(
              jsonEncode(
                ReadStateBlob(
                  clientId: 'laptop',
                  contexts: {_launch: seen.createdAt},
                ).toJson(),
              ),
            ),
          ),
        ]);
        app.teammatePosts(_launch, 'plan v2 is up', offline: true);
        // The read-state snapshot fails on first launch and on its retry.
        app.relay
          ..failQuery(_snapshot)
          ..failQuery(_snapshot);
      },
    );

    // The first channel list lands while read state cannot load.
    await app.openTab('Messages');
    expect(app.sees(_notSyncing), isTrue);
    expect(app.badges['launch'], 'Unread');

    // A teammate posts during the outage.
    app.teammatePosts(_general, 'standup moved to 10');
    await app.settle();
    expect(app.badges['general'], 'Unread');
    expect(app.badges['launch'], 'Unread');

    // Restart while the snapshot still fails.
    await app.quit();
    app.relay
      ..failQuery(_snapshot)
      ..failQuery(_snapshot);
    await app.launch();
    await app.openTab('Messages');
    expect(app.sees(_notSyncing), isTrue);
    expect(app.badges['launch'], 'Unread');

    // The relay recovers and the person taps the banner to retry: what was
    // really unread stays unread, history from before landing reads as read.
    await tester.tap(find.bySemanticsLabel(RegExp(_notSyncing)));
    await app.settle();
    expect(app.sees(_notSyncing), isFalse);
    expect(app.badges, {'general': 'Unread', 'launch': 'Unread'});
    await app.quit();
  });
}
