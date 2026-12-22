import 'dart:async';
import 'dart:convert';
import 'package:buzz/features/channels/channel_mutes/channel_mutes_storage.dart';
import 'package:buzz/shared/relay/buzz_v1/activity_switch.dart';
import 'package:buzz/shared/relay/relay.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:buzz/features/channels/channel_mutes/channel_mutes_manager.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'sidebar_sync_fixture.dart';

void main() {
  for (final path in [
    'refresh',
    'writer',
    'legacy',
    'empty',
    'older',
    'queued',
    'restart',
  ]) {
    test('migration waits for a readable mute head ($path)', () async {
      BuzzV1ActivitySwitch.debugEnabledOverride = true;
      addTearDown(() => BuzzV1ActivitySwitch.debugEnabledOverride = null);
      SharedPreferences.setMockInitialValues({});
      final relay = SidebarRelay();
      final container = ProviderContainer(
        overrides: [
          relayConfigProvider.overrideWith(() => _Config(relay.keys.nsec)),
          relaySessionProvider.overrideWith(() => relay.session),
        ],
      );
      addTearDown(container.dispose);
      container.read(relaySessionProvider);
      relay.stored.add(
        relay.event('channel-mutes', {'version': 99, 'channels': {}}, 10),
      );
      final prefs = await SharedPreferences.getInstance();
      final snapshot = {
        'version': 1,
        'channels': {
          'cached': {'muted': true, 'updatedAt': 1},
        },
      };
      if (path == 'legacy') {
        await prefs.setString(
          channelMutesKey(relay.pubkey, 'https://relay.example'),
          jsonEncode(snapshot),
        );
      }
      ChannelMutesManager open() => ChannelMutesManager(
        pubkey: relay.pubkey,
        relayUrl: 'https://relay.example',
        prefs: prefs,
        crypto: ChannelMutesCrypto(relay.keys.nsec, relay.pubkey),
        relaySession: relay.session,
        signedEventRelay: relay.signer,
        remoteEnabled: true,
        onChanged: () {},
      );
      var m = open();
      addTearDown(m.dispose);
      await m.initialize();
      expect(m.relayLoaded, isFalse);
      if (path == 'legacy') {
        fakeAsync((clock) {
          relay.emit(
            relay.event('channel-mutes', {'version': 99, 'channels': {}}, 11),
          );
          clock.elapse(const Duration(milliseconds: 50));
          relay.stored.add(relay.event('channel-mutes', snapshot, 12));
          m.refreshFromRelay();
          clock.flushMicrotasks();
          expect(m.relayLoaded, isTrue);
          expect(relay.published, isEmpty);
        });
        return;
      }
      if (path == 'restart') {
        m.dispose();
        relay.stored.clear();
        m = open();
        addTearDown(m.dispose);
        await m.initialize();
        expect(m.relayLoaded, isFalse);
      }
      if (['empty', 'older', 'queued', 'restart'].contains(path)) {
        fakeAsync((clock) {
          relay.stored.clear();
          if (path != 'empty') {
            relay.stored.add(
              relay.event('channel-mutes', snapshot, path == 'queued' ? 11 : 9),
            );
          }
          final hold = path == 'queued' ? Completer<void>() : null;
          relay.holdWriterResponse = hold;
          m.muteChannel('general');
          clock.elapse(const Duration(seconds: 5));
          expect(relay.writerQueries, isNotEmpty);
          if (hold != null) {
            relay.rateLimitGate.activate(3);
            relay.holdWriterResponse = null;
            hold.complete();
            clock.flushMicrotasks();
            relay.emit(
              relay.event('channel-mutes', {'version': 99, 'channels': {}}, 12),
            );
            clock.elapse(const Duration(seconds: 3));
          }
          expect(relay.published, isEmpty);
          expect(m.relayLoaded, isFalse);
          final cache = jsonDecode(
            prefs.getString(
              channelMutesKey(relay.pubkey, 'https://relay.example'),
            )!,
          );
          expect(cache['pending']['general']['muted'], isTrue);
          relay.stored.add(relay.event('channel-mutes', snapshot, 13));
          clock.elapse(const Duration(seconds: 5));
          expect(relay.published, hasLength(1));
          expect(
            m.confirmedMutes.channelIds,
            containsAll(['general', 'cached']),
          );
          expect(m.relayLoaded, isTrue);
        });
        return;
      }
      // A lagging replica can still return a readable, older head.
      relay.stored.clear();
      relay.stored.add(
        relay.event('channel-mutes', {'version': 1, 'channels': {}}, 9),
      );
      m.refreshFromRelay();
      await pumpEventQueue();
      expect(m.relayLoaded, isFalse);
      relay.stored.add(
        relay.event('channel-mutes', {'version': 1, 'channels': {}}, 11),
      );
      if (path == 'writer') {
        fakeAsync((clock) {
          m.muteChannel('general');
          clock.elapse(const Duration(seconds: 6));
          expect(m.confirmedMutes.channelIds, contains('general'));
          expect(m.relayLoaded, isTrue);
        });
        relay.emit(relay.stored.last);
      }
      m.refreshFromRelay();
      await pumpEventQueue();
      expect(m.relayLoaded, isTrue);
    });
  }
}

class _Config extends RelayConfigNotifier {
  _Config(this.nsec);
  final String nsec;
  @override
  RelayConfig build() =>
      RelayConfig(baseUrl: 'https://relay.example', nsec: nsec);
}
