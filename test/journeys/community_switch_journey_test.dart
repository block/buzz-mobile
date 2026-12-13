import 'dart:async';
import 'dart:convert';

import 'package:buzz/app.dart';
import 'package:buzz/features/home/catch_up_page.dart';
import 'package:buzz/shared/community/community.dart';
import 'package:buzz/shared/community/community_provider.dart';
import 'package:buzz/shared/shortcuts/keyboard_shortcuts.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../helpers/fake_relay.dart';
import 'app_journey.dart';

const _channel = '11111111-1111-4111-8111-111111111111';

void main() {
  for (final hidden in [true, false]) {
    testWidgets('a chat stays on its own relay when switching with the '
        '${hidden ? 'phone picker' : 'tablet shortcut'}', (tester) async {
      final other = FakeRelay();
      Community community(String name, FakeRelay relay) => Community.create(
        name: name,
        relayUrl: 'https://$name.test',
        nsec: relay.keys.nsec,
        pubkey: relay.pubkey,
      );
      final second = community('second', other);
      final app = await AppJourney.start(
        tester,
        channels: {_channel: 'general'},
        useSavedCommunities: true,
        beforeLaunch: (app) {
          app.relay.otherHosts['second.test'] = other;
          final first = community('first', app.relay);
          FlutterSecureStorage.setMockInitialValues({
            'buzz_communities': jsonEncode([first, second]),
            'buzz_active_community_id': first.id,
          });
        },
      );
      if (!hidden) {
        tester.view.physicalSize = const Size(1024, 768);
        await app.settle();
      }
      app.teammatePosts(_channel, 'Only in the first community');
      await app.openTab('Messages');
      await app.tapText('general');
      app.expectSees(['Only in the first community']);

      Future<void> switchWithKeyboard(LogicalKeyboardKey digit) async {
        final mod = commandIsShortcutModifier
            ? LogicalKeyboardKey.metaLeft
            : LogicalKeyboardKey.controlLeft;
        await tester.sendKeyDownEvent(mod);
        await tester.sendKeyEvent(digit);
        await tester.sendKeyUpEvent(mod);
        await app.settle();
      }

      Future<void> pick(String name) async {
        tester
            .widget<CatchUpPage>(find.byType(CatchUpPage))
            .communityActions
            .firstWhere((action) => action.label == 'Switch community')
            .onPressed();
        await app.settle();
        await app.tapText(name);
      }

      if (hidden) {
        await app.openTab('Home');
        await pick('second');
      } else {
        // The old list is still interactive while a huddle finishes leaving.
        // Tap again before the new community takes over.
        final gate = Completer<void>();
        final remove = ProviderScope.containerOf(
          tester.element(find.byType(App)),
          listen: false,
        ).read(communityTransitionProvider).register(() => gate.future);
        await switchWithKeyboard(LogicalKeyboardKey.digit2);
        await app.tapText('general');
        gate.complete();
        remove();
      }
      // Include delayed resubscriptions, even when the new relay accepts
      // every request. Check all tags and HTTP history as well as live REQs.
      await app.settle(const Duration(seconds: 9));
      expect(other.reqs, isNotEmpty);
      final requests = [...other.reqs, ...other.queries, ...other.published];
      expect(requests.where((r) => jsonEncode(r).contains(_channel)), isEmpty);

      if (hidden) {
        await pick('first');
      } else {
        await switchWithKeyboard(LogicalKeyboardKey.digit1);
      }
      await app.openTab('Messages');
      await app.tapText('general');
      app.expectSees(['Only in the first community']);
      await app.quit();
    });
  }
}
