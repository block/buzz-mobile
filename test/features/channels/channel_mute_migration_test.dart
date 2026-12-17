import 'package:buzz/features/channels/channel_mutes/channel_mutes_manager.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'sidebar_sync_fixture.dart';

void main() {
  test('migration waits for a readable mute head', () async {
    SharedPreferences.setMockInitialValues({});
    final relay = SidebarRelay();
    relay.stored.add(
      relay.event('channel-mutes', {'version': 99, 'channels': {}}, 10),
    );
    final m = ChannelMutesManager(
      pubkey: relay.pubkey,
      relayUrl: 'https://relay.example',
      prefs: await SharedPreferences.getInstance(),
      crypto: ChannelMutesCrypto(relay.keys.nsec, relay.pubkey),
      relaySession: relay.session,
      signedEventRelay: relay.signer,
      remoteEnabled: true,
      onChanged: () {},
    );
    addTearDown(m.dispose);
    await m.initialize();
    expect(m.relayLoaded, isFalse);
    relay.stored.add(
      relay.event('channel-mutes', {'version': 1, 'channels': {}}, 11),
    );
    m.refreshFromRelay();
    await pumpEventQueue();
    expect(m.relayLoaded, isTrue);
  });
}
