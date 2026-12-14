import 'dart:async';
import 'dart:convert';

import 'package:buzz/app.dart';
import 'package:buzz/features/home/catch_up_page.dart';
import 'package:buzz/shared/community/community.dart';
import 'package:buzz/shared/community/community_provider.dart';
import 'package:buzz/shared/shortcuts/keyboard_shortcuts.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../helpers/fake_relay.dart';
import 'app_journey.dart';

const _channel = '11111111-1111-4111-8111-111111111111';
const _otherChannel = '22222222-2222-4222-8222-222222222222';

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
        channels: {_channel: 'general', if (!hidden) _otherChannel: 'projects'},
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

      Future<void> switchWithKeyboard(
        LogicalKeyboardKey digit, {
        bool settle = true,
      }) async {
        final mod = commandIsShortcutModifier
            ? LogicalKeyboardKey.metaLeft
            : LogicalKeyboardKey.controlLeft;
        await tester.sendKeyDownEvent(mod);
        await tester.sendKeyEvent(digit);
        await tester.sendKeyUpEvent(mod);
        if (settle) await app.settle();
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

      final container = ProviderScope.containerOf(
        tester.element(find.byType(App)),
        listen: false,
      );
      final oldIds = {_channel};
      if (hidden) {
        await app.openTab('Home');
        final mention = app.teammatePosts(
          _channel,
          'Can you review this?',
          mentionsMe: true,
        );
        await app.settle();
        app.expectSees(['Can you review this?']);
        oldIds.add(mention.id);
        await pick('second');
      } else {
        // The old list is still interactive while a huddle finishes leaving.
        // Tap again before the new community takes over.
        final gate = Completer<void>();
        final remove = container
            .read(communityTransitionProvider)
            .register(() => gate.future);
        await switchWithKeyboard(LogicalKeyboardKey.digit2);
        await app.tapText('general');
        gate.complete();
        remove();
      }
      // Include delayed resubscriptions, even when the new relay accepts
      // every request. Check all tags and HTTP history as well as live REQs.
      await app.settle(const Duration(seconds: 9));
      expect(other.reqs, isNotEmpty);
      void expectIsolated() {
        final requests = [...other.reqs, ...other.queries, ...other.published];
        for (final id in oldIds) {
          expect(requests.where((r) => jsonEncode(r).contains(id)), isEmpty);
        }
      }

      expectIsolated();

      if (hidden) {
        await pick('first');
      } else {
        await switchWithKeyboard(LogicalKeyboardKey.digit1);

        // Activity has a chat, but Messages is empty. Release a tap in
        // Messages after storage changes, before Flutter draws a frame.
        app.teammatePosts(_otherChannel, 'A different conversation');
        final mention = app.teammatePosts(
          _channel,
          'Review the plan',
          mentionsMe: true,
        );
        await app.settle();
        await app.openTab('Activity');
        app.expectSees(['Review the plan']);
        await tester.tap(
          find
              .textContaining('Review the plan', findRichText: true)
              .hitTestable()
              .first,
        );
        await app.settle();
        app.expectSees(['Only in the first community']);
        await app.openTab('Messages');
        expect(app.sees('Only in the first community'), isFalse);
        app.expectSees(['projects']);
        final tap = await tester.startGesture(
          tester.getCenter(find.text('projects').first),
        );
        await switchWithKeyboard(LogicalKeyboardKey.digit2, settle: false);
        await tester.idle();
        expect(container.read(activeCommunityProvider).isLoading, isTrue);
        final before = other.reqs.length;
        await tap.up();
        await app.settle(const Duration(seconds: 9));
        expect(other.reqs.length, greaterThan(before));
        oldIds.addAll([_otherChannel, mention.id]);
        expectIsolated();
        await switchWithKeyboard(LogicalKeyboardKey.digit1);
      }
      await app.openTab('Messages');
      await app.tapText('general');
      app.expectSees(['Only in the first community']);
      await app.quit();
    });
  }

  for (final midWait in [false, true]) {
    testWidgets('a switch finishes when the app is backgrounded '
        '${midWait ? 'during' : 'before'} the handoff frame', (tester) async {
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
      await app.openTab('Messages');
      await app.settle();
      final container = ProviderScope.containerOf(
        tester.element(find.byType(App)),
        listen: false,
      );
      void background() {
        for (final state in [
          AppLifecycleState.inactive,
          AppLifecycleState.hidden,
          AppLifecycleState.paused,
        ]) {
          tester.binding.handleAppLifecycleStateChanged(state);
        }
      }

      final switched = container
          .read(communityListProvider.notifier)
          .switchCommunity(second.id);
      if (midWait) {
        // Storage has switched and Home is waiting for its frame.
        await tester.binding.delayed(const Duration(milliseconds: 50));
        expect(container.read(activeCommunityProvider).isLoading, isTrue);
      }
      background();
      // No frame is drawn in the background.
      await tester.binding.delayed(const Duration(seconds: 2));
      await switched;
      final active = container.read(activeCommunityProvider);
      expect(active.isLoading, isFalse);
      expect(active.value?.id, second.id);

      for (final state in [
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]) {
        tester.binding.handleAppLifecycleStateChanged(state);
      }
      await app.quit();
    });
  }

  testWidgets('a switch between communities with the same key sends nothing '
      'more to the one left behind', (tester) async {
    Community? first;
    Community? second;
    final app = await AppJourney.start(
      tester,
      channels: const {_channel: 'general'},
      useSavedCommunities: true,
      beforeLaunch: (app) {
        Community community(String name) => Community.create(
          name: name,
          relayUrl: 'https://$name.test',
          nsec: app.relay.keys.nsec,
          pubkey: app.relay.pubkey,
        );
        first = community('first');
        second = community('second');
        app.relay.otherHosts['second.test'] = FakeRelay(keys: app.relay.keys);
        FlutterSecureStorage.setMockInitialValues({
          'buzz_communities': jsonEncode([first, second]),
          'buzz_active_community_id': first!.id,
        });
      },
    );
    final container = ProviderScope.containerOf(
      tester.element(find.byType(App)),
      listen: false,
    );
    await app.openTab('Messages');
    expect(container.read(activeCommunityProvider).value?.id, first!.id);

    final firstRelay = app.relay;
    final requests = firstRelay.reqs.length;
    final queries = firstRelay.queries.length;
    await container
        .read(communityListProvider.notifier)
        .switchCommunity(second!.id);
    await tester.idle();
    await app.settle();
    expect(container.read(activeCommunityProvider).value?.id, second!.id);

    expect(firstRelay.reqs.skip(requests), isEmpty);
    expect(firstRelay.queries.skip(queries), isEmpty);
    await app.quit();
  });
}
