import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:buzz/app.dart';
import 'package:buzz/features/channels/send_message_provider.dart';
import 'package:buzz/features/channels/text_outbox_provider.dart';
import 'package:buzz/shared/community/community.dart';
import 'package:buzz/shared/community/community_provider.dart';
import 'package:buzz/shared/community/community_storage.dart';
import 'package:buzz/shared/deeplink/deep_link.dart';
import 'package:buzz/shared/deeplink/pending_deep_link_provider.dart';
import 'package:buzz/shared/drafts/compose_drafts_provider.dart';
import 'package:buzz/shared/outbox/text_outbox_store.dart';
import 'package:buzz/shared/push/push_bridge.dart';
import 'package:buzz/shared/relay/relay.dart';
import 'package:buzz/shared/share/pending_share.dart';
import 'package:buzz/shared/theme/buzz_icons.dart';
import 'package:buzz/shared/widgets/adaptive_conversation_pane.dart';
import 'package:buzz/shared/widgets/ios_navigation_bar.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import '../helpers/fake_relay.dart';
import 'app_journey.dart';

part 'cross_community_send/paused_editors.dart';

const _channel = '11111111-1111-4111-8111-111111111111';
const _otherChannel = '22222222-2222-4222-8222-222222222222';
const _image = 'https://example.org/media/plan.png';
const _typed = 'Meant for the first community';

const _notice = 'Switch back to first to continue this conversation.';
const _reply = ValueKey('message-media-image-viewer-reply-thread');

enum _Open {
  channel,
  thread,
  channelPhoto,
  threadPhoto,
  threadReplyPhoto;

  bool get inThread => this != channel && this != channelPhoto;
  bool get viewer => this != channel && this != thread;
}

void main() {
  _pausedEditorJourneys();
  for (final open in _Open.values) {
    for (final offline in [false, true]) {
      for (final sameKey in [false, true]) {
        testWidgets('${open.name} pauses in another community, '
            '${offline ? 'offline' : 'online'}, '
            '${sameKey ? 'same key' : 'different keys'}', (tester) async {
          final phone = await _Phone.start(tester, open, sameKey: sameKey);
          final _Phone(:app, :other) = phone;
          if (open.viewer) {
            expect(find.byKey(_reply), findsOneWidget);
          } else {
            await phone.type(_typed);
          }

          final connect = offline ? other.holdAuth() : null;
          await phone.switchTo(phone.second);
          phone.expectPaused();
          expect(find.text('Switch to first'), findsNothing);
          await phone.expectIsolated();
          if (connect != null) {
            connect.complete();
            await app.settle();
            await phone.expectIsolated();
          }

          await phone.switchTo(phone.first);
          expect(find.text(_notice), findsNothing);
          if (open.viewer) {
            expect(find.byKey(_reply), findsNothing);
            expect(
              find.byKey(const ValueKey('message-media-image-preview:$_image')),
              findsOneWidget,
            );
          } else {
            await phone.checkDraft();
            await app.send(_typed);
            await app.settle();
            expect(phone.messagesTo(app.relay), [
              (
                pubkey: app.relay.pubkey,
                content: _typed,
                tags: jsonEncode(phone.expectedMessage(open).tags),
              ),
            ]);
          }
          expect(phone.messagesTo(other), isEmpty);
          await app.quit();
        });
      }
    }
  }

  for (final duplicate in [false, true]) {
    testWidgets(
      'Back from a notification keeps the previous chat paused (duplicate: $duplicate)',
      (tester) async {
        final phone = await _Phone.start(
          tester,
          _Open.channel,
          sameKey: duplicate,
          sameRelay: duplicate,
        );
        final app = phone.app;
        await phone.type(_typed);
        if (duplicate) {
          // A tap for the current membership still uses the same composer.
          final field = find.byType(TextField);
          final composer = tester.element(field);
          pendingPushNotificationLink.value = MessageDeepLink(
            communityId: phone.first.id,
            channelId: _channel,
            messageId: phone.root.id,
          );
          await app.settle();
          expect(tester.element(field), same(composer));
          expect(phone.draft, _typed);

          // Finish activation after the frame that dispatch waits for. The
          // original page is still registered when the tap is handled.
          phone.container
              .read(communityTransitionProvider)
              .beforeActivation(() => tester.binding.endOfFrame);
        }
        final message = duplicate ? phone.root : phone.elsewhere;
        pendingPushNotificationLink.value = MessageDeepLink(
          communityId: phone.second.id,
          channelId: duplicate ? _channel : _otherChannel,
          messageId: message.id,
        );
        await app.settle();
        expect(
          phone.container.read(activeCommunityProvider).value?.id,
          phone.second.id,
        );
        app.expectSees([message.content]);
        expect(find.text(_notice), findsNothing);
        await app.back();
        phone.expectPaused();
        await phone.expectIsolated();
        await phone.switchTo(phone.first);
        await phone.checkDraft();
        await app.quit();
      },
    );
  }

  testWidgets(
    'a covered channel keeps its share when another account shares to the same channel',
    (tester) async {
      final phone = await _Phone.start(tester, _Open.channel, sameRelay: true);
      final app = phone.app;
      final container = phone.container;
      final dir = Directory.systemTemp.createTempSync('pending-shares-');
      addTearDown(() => dir.deleteSync(recursive: true));
      const bridge = MethodChannel('buzz/app_group');
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(bridge, (_) async => dir.path);
      addTearDown(() => messenger.setMockMethodCallHandler(bridge, null));

      Future<Directory> share(String id, Community? target, String text) async {
        final folder = Directory('${dir.path}/$id')..createSync();
        File('${folder.path}/share.json').writeAsStringSync(
          jsonEncode({
            'version': 1,
            if (target != null)
              'target': shareConversationIdentifier(
                communityId: target.id,
                channelId: _channel,
              ),
            'text': [text],
            'files': <String>[],
          }),
        );
        container
            .read(pendingDeepLinkProvider.notifier)
            .open(Uri.parse('buzz://share?id=$id'));
        await phone.waitForDisk(
          () => container.read(pendingDeepLinkProvider) == null,
        );
        await app.settle();
        return folder;
      }

      Route<dynamic> channelRoute() => ModalRoute.of(
        tester.element(find.text('The plan', findRichText: true).first),
      )!;
      final first = channelRoute();
      expect(routeHoldsWork(first), isFalse);
      await tester.longPress(find.text('The plan', findRichText: true).first);
      await app.settle();
      await app.tapText('Reply');
      expect(first.isCurrent, isFalse);
      final a = await share(
        '55555555-5555-4555-8555-555555555555',
        phone.first,
        'For A',
      );
      expect(a.existsSync(), isTrue);
      expect(routeHoldsWork(first), isTrue);

      final b = await share(
        '66666666-6666-4666-8666-666666666666',
        phone.second,
        'For B',
      );
      expect(
        container.read(activeCommunityProvider).value?.id,
        phone.second.id,
      );
      expect(a.existsSync(), isTrue);
      app.expectSees(['The plan']);
      await phone.checkDraft('For B');
      await phone.waitForDisk(() => !b.existsSync());
      expect(routeHoldsWork(channelRoute()), isFalse);
      await app.back();
      phone.expectPaused();
      await app.back();
      phone.expectPaused();
      await phone.switchTo(phone.first);
      await phone.checkDraft('For A');
      await phone.waitForDisk(() => !a.existsSync());

      // The plain app icon has no target and opens a fresh Solo composer.
      final solo = await share(
        '77777777-7777-4777-8777-777777777777',
        null,
        'For Solo',
      );
      await phone.checkDraft('For Solo');
      await phone.waitForDisk(() => !solo.existsSync());
      await app.back();
      await phone.checkDraft('For A');
      await app.quit();
    },
  );

  for (final sameRelay in [false, true]) {
    for (final queue in [false, true]) {
      testWidgets(
        'the ${queue ? 'queue' : 'sender'} rejects a stale opening with a fresh provider (${sameRelay ? 'different key' : 'different relay'})',
        (tester) async {
          final phone = await _Phone.start(
            tester,
            _Open.channel,
            sameKey: !sameRelay,
            sameRelay: sameRelay,
          );
          final container = phone.container;
          final opening = container.read(relayConfigProvider);
          await phone.type(_typed);
          await phone.switchTo(phone.second);
          final active = container.read(relayConfigProvider);
          expect(active.baseUrl == opening.baseUrl, sameRelay);
          expect(active.nsec == opening.nsec, !sameRelay);
          final current = container.read(textOutboxScopeProvider)!;
          expect(current.communityId, phone.second.id);
          final attempt = queue
              ? container.read(queueConversationTextProvider)(
                  expectedCommunity: opening,
                  scope: current,
                  id: 'wrong',
                  channelId: _channel,
                  channel: null,
                  text: _typed,
                  content: _typed,
                  recipients: const [],
                  tags: const [],
                )
              : container.read(sendMessageProvider)(
                  expectedCommunity: opening,
                  channelId: _channel,
                  content: _typed,
                  mentionPubkeys: const [],
                );
          await phone.expectRejected(
            attempt,
            isA<ActiveCommunityChangedError>(),
          );
          expect(phone.messagesTo(phone.app.relay), isEmpty);
          await phone.expectIsolated();
          await phone.switchTo(phone.first);
          await phone.checkDraft();
          await phone.app.quit();
        },
      );
    }
  }

  testWidgets('a message action sheet cannot edit or delete after a switch', (
    tester,
  ) async {
    final phone = await _Phone.start(tester, _Open.channel);
    await tester.longPress(find.text('The plan', findRichText: true).first);
    await phone.app.settle();
    expect(
      find.text('Delete message'),
      findsOneWidget,
      reason: phone.app.screen.toString(),
    );
    await phone.switchTo(phone.second);
    phone.expectPaused();
    expect(find.text('Delete message'), findsNothing);
    expect(find.text('Edit message'), findsNothing);
    await phone.switchTo(phone.first);
    await tester.longPress(find.text('The plan', findRichText: true).first);
    await phone.app.settle();
    await tester.ensureVisible(find.text('Edit message'));
    await phone.app.tapText('Edit message');
    await tester.enterText(find.byType(TextField), 'Unfinished edit');
    await phone.switchTo(phone.second);
    phone.expectPaused();
    await phone.switchTo(phone.first);
    expect(phone.draft, 'Unfinished edit');
    expect(
      phone.other.published.where(
        (event) => jsonEncode(event.tags).contains(_channel),
      ),
      isEmpty,
    );
    await phone.app.quit();
  });

  for (final (open, leave) in [
    (_Open.thread, false),
    (_Open.thread, true),
    (_Open.channel, false),
  ]) {
    testWidgets(
      'lost reply OK keeps the exact event across a switch (${open.name}, leave: $leave)',
      (tester) async {
        final phone = await _Phone.start(tester, open);
        final app = phone.app;
        final relay = app.relay;
        await phone.type(_typed);
        final held = relay.holdOk();
        final echo = relay.holdEcho();
        await app.send(_typed);
        final event = relay.published.singleWhere(
          (e) => e.kind == EventKind.streamMessage,
        );
        if (leave) await app.back();
        await phone.switchTo(phone.second);
        held.complete();
        echo.complete();
        await app.settle();
        expect(phone.messagesTo(phone.other), isEmpty);
        expect(await phone.outbox(phone.second), isEmpty);
        final pending = (await phone.outbox(phone.first)).single;
        expect(pending.signedEvent?.id, event.id);
        expect(pending.originRelay, phone.first.relayUrl);
        expect(pending.draft.parentId, open.inThread ? phone.root.id : null);
        await phone.switchTo(phone.first);
        await phone.waitForDisk(() => phone.messagesTo(relay).length > 1);
        expect(
          relay.published
              .where((e) => e.kind == EventKind.streamMessage)
              .map((e) => e.id),
          [event.id, event.id],
        );
        expect(
          phone.container
              .read(composeDraftsProvider)
              .where((draft) => draft.text == _typed),
          isEmpty,
        );
        expect((await phone.outbox(phone.first)), isEmpty);
        await app.quit();
      },
    );
  }

  Future<void> loseAckDuringRefresh(
    WidgetTester tester, {
    required _Open open,
    required bool duplicate,
    required bool failRead,
  }) async {
    final storage = _LeaseStorage();
    final phone = await _Phone.start(
      tester,
      open,
      storage: storage,
      sameKey: true,
      sameRelay: duplicate,
    );
    final app = phone.app;
    final relay = app.relay;
    final container = phone.container;
    final scope = container.read(textOutboxScopeProvider)!;
    await phone.type(_typed);
    storage.refresh = Completer<void>();
    await container
        .read(communityListProvider.notifier)
        .reservePushLeaseGeneration(phone.first.id);
    await tester.pump();
    expect(container.read(textOutboxScopeProvider), isNull);
    final ok = relay.holdOk();
    final echo = relay.holdEcho();
    await app.send(_typed);
    final sent = relay.published.singleWhere(
      (e) => e.kind == EventKind.streamMessage,
    );
    storage.refresh!.complete();
    await tester.pump();
    expect(container.read(textOutboxScopeProvider), scope);

    storage.failRead = failRead;
    final reconnect = relay.holdAuth();
    relay.drop();
    await app.settle();
    ok.complete();
    echo.complete();
    final pending = await phone.outbox(phone.first);
    expect(pending, hasLength(1));
    expect(pending.single.signedEvent?.id, sent.id);
    expect(pending.single.originRelay, phone.first.relayUrl);
    expect(await phone.outbox(phone.second), isEmpty);
    expect(phone.draft, isNot(_typed));
    storage.failRead = false;
    reconnect.complete();
    await app.settle();
    await phone.waitForDisk(() => phone.messagesTo(relay).length > 1);
    expect(
      relay.published
          .where((e) => e.kind == EventKind.streamMessage)
          .map((e) => e.id),
      [sent.id, sent.id],
    );
    expect(await phone.outbox(phone.first), isEmpty);
    await app.quit();
  }

  for (final (open, duplicate, failRead) in [
    (_Open.channel, false, false),
    (_Open.channel, false, true),
    (_Open.channel, true, false),
    (_Open.thread, true, true),
  ]) {
    testWidgets(
      'lost OK during a push lease refresh keeps the signed event '
      '(${open.name}, duplicate: $duplicate, storage failure: $failRead)',
      (tester) => loseAckDuringRefresh(
        tester,
        open: open,
        duplicate: duplicate,
        failRead: failRead,
      ),
    );
  }

  testWidgets(
    'only the opening ID disambiguates duplicate memberships after a switch',
    (tester) async {
      final phone = await _Phone.start(
        tester,
        _Open.channel,
        sameKey: true,
        sameRelay: true,
      );
      final container = phone.container;
      final opening = container.read(relayConfigProvider);
      await phone.switchTo(phone.second);
      final active = container.read(textOutboxScopeProvider)!;
      expect(active.communityId, phone.second.id);
      phone.expectPaused();
      Future<void> queue(
        String? openingId,
        NostrEvent? event, {
        TextOutboxScope? scope,
      }) => container.read(queueConversationTextProvider)(
        expectedCommunity: opening,
        openingCommunityId: openingId,
        scope: scope,
        id: 'interrupted',
        channelId: _channel,
        channel: null,
        text: phone.root.content,
        content: phone.root.content,
        recipients: const [],
        tags: const [],
        possiblySent: event,
      );
      await phone.expectRejected(queue(null, phone.root), isA<StateError>());
      await phone.expectRejected(
        queue(phone.first.id, phone.root, scope: active),
        isA<StateError>(),
      );
      await phone.expectRejected(
        queue(phone.second.id, null),
        isA<ActiveCommunityChangedError>(),
      );
      await phone.expectIsolated();
      var saved = false;
      unawaited(queue(phone.first.id, phone.root).then((_) => saved = true));
      await phone.waitForDisk(() => saved);
      expect(
        (await phone.outbox(phone.first)).single.signedEvent?.id,
        phone.root.id,
      );
      expect(await phone.outbox(phone.second), isEmpty);
      expect(phone.messagesTo(phone.app.relay), isEmpty);
      await phone.app.quit();
    },
  );

  testWidgets('a saved membership must still match a signed fallback', (
    tester,
  ) async {
    final phone = await _Phone.start(tester, _Open.channel, sameKey: true);
    final container = phone.container;
    final opening = container.read(relayConfigProvider);
    await phone.switchTo(phone.second);
    // Even with the right key, a scope saved for another relay cannot
    // receive the original relay's signed event.
    final attempt = container.read(queueConversationTextProvider)(
      expectedCommunity: opening,
      scope: container.read(textOutboxScopeProvider),
      id: 'wrong-relay',
      channelId: _channel,
      channel: null,
      text: phone.root.content,
      content: phone.root.content,
      recipients: const [],
      tags: const [],
      possiblySent: phone.root,
    );
    await phone.expectRejected(attempt, isA<StateError>());
    await phone.expectIsolated();
    await phone.app.quit();
  });

  testWidgets(
    'rate limited reply restores the picked mention after a newer draft',
    (tester) async {
      final phone = await _Phone.start(tester, _Open.channel, picked: true);
      final app = phone.app;
      final relay = app.relay;
      if (phone.draft == null) {
        await tester.tap(
          find.byKey(const ValueKey('collapsed-composer-input')),
        );
        await app.settle();
      }
      expect(phone.draft, '@Bob-bot');
      final probe = relay.sign(
        author: relay.keys,
        kind: 1,
        tags: const [],
        content: 'probe',
      );
      relay.rejectNext(
        'rate-limited: retry in 60s',
        match: (e) => e.id == probe.id,
      );
      await expectLater(
        phone.container.read(relaySessionProvider.notifier).publish(probe),
        throwsA(isA<RelayEventRejectedException>()),
      );
      await tester.tap(find.byIcon(BuzzIcons.arrowUp));
      await tester.pump();
      expect(phone.draft, isNot('@Bob-bot'));
      expect(phone.messagesTo(relay), isEmpty);
      const newer = 'Newer 🐈';
      await phone.type(newer);
      await phone.switchTo(phone.second);
      await phone.expectIsolated();
      await phone.switchTo(phone.first);
      final draft = phone.container.read(composeDraftsProvider).single;
      expect(draft.text, '$newer\n\n@Bob-bot');
      expect(draft.mentions, [
        ComposeDraftMention(
          start: newer.length + 2,
          end: newer.length + 6,
          pubkey: phone.other.pubkey,
        ),
      ]);
      if (phone.draft == null) {
        await tester.tap(
          find.byKey(const ValueKey('collapsed-composer-input')),
        );
        await app.settle();
      }
      await tester.tap(find.byIcon(BuzzIcons.arrowUp));
      await app.settle();
      final sent = relay.published.singleWhere(
        (e) => e.kind == EventKind.streamMessage,
      );
      expect(sent.tags.where((tag) => tag.first == 'p').map((tag) => tag[1]), [
        phone.other.pubkey,
      ]);
      await app.quit();
    },
  );

  for (final navigate in [false, true]) {
    testWidgets(
      'notification lookup survives automatic photo dismissal (navigate: $navigate)',
      (tester) async {
        final phone = await _Phone.start(
          tester,
          _Open.channelPhoto,
          unlisted: true,
        );
        final app = phone.app;
        expect(find.byKey(_reply), findsOneWidget);
        final navigator = Navigator.of(
          tester.element(find.byKey(_reply)),
          rootNavigator: true,
        );
        final query = phone.other.holdQuery(
          matching: (f) => f['#d']?.contains(_otherChannel) == true,
        );
        pendingPushNotificationLink.value = MessageDeepLink(
          communityId: phone.second.id,
          channelId: _otherChannel,
          messageId: phone.elsewhere.id,
        );
        await app.settle();
        expect(
          phone.other.queries
              .expand((q) => q)
              .where((f) => f['#d']?.contains(_otherChannel) == true),
          isNotEmpty,
        );
        if (navigate) {
          unawaited(
            navigator.push(
              MaterialPageRoute<void>(
                builder: (_) => const Scaffold(body: Text('Another page')),
              ),
            ),
          );
          await app.settle(const Duration(milliseconds: 400));
        }
        query.complete();
        await app.settle();
        if (navigate) {
          app.expectSees(['Another page']);
          navigator.pop();
          await app.settle();
        } else {
          app.expectSees(['Hello from the second community']);
          await app.back();
        }
        phone.expectPaused();
        await app.quit();
      },
    );
  }

  for (final mode in ['single', 'multiple', 'hidden']) {
    final single = mode == 'single';
    testWidgets(
      'old outbox text ($mode) ${single ? 'sends with one membership' : 'waits for Retry with several memberships'}',
      (tester) async {
        final phone = await _Phone.start(
          tester,
          _Open.channel,
          single: single,
          hidden: mode == 'hidden',
        );
        final app = phone.app;
        final scope = phone.container.read(textOutboxScopeProvider)!;
        final store = phone.container.read(textOutboxStoreProvider);
        TextOutboxDraft row(String text) => (
          channelId: _channel,
          parentId: null,
          rootId: null,
          text: text,
          content: text,
          recipients: const [],
          tags: const [],
          implicitSoloAgent: null,
          personal: false,
          dmPartners: null,
          mentions: null,
        );
        unawaited(store.enqueue(scope, 'legacy', row('old text')));
        if (!single) {
          unawaited(
            store.enqueue(
              scope,
              'wrong',
              row('wrong relay'),
              originRelay: phone.second.relayUrl,
            ),
          );
          await phone.waitForDisk(
            () =>
                find.text('Not sent').evaluate().length == 2 ||
                phone.messagesTo(app.relay).isNotEmpty,
          );
          expect(phone.messagesTo(app.relay), isEmpty);
          expect(find.text('Retry'), findsOneWidget);
          await app.tapText('Retry');
        }
        await phone.waitForDisk(() => phone.messagesTo(app.relay).isNotEmpty);
        expect(phone.messagesTo(app.relay).single.content, 'old text');
        expect(phone.messagesTo(phone.other), isEmpty);
        await phone.waitForDisk(() => find.text('Pending').evaluate().isEmpty);
        await app.quit();
      },
    );
  }

  testWidgets('one community types and sends as usual', (tester) async {
    final phone = await _Phone.start(tester, _Open.channel, single: true);
    final app = phone.app;
    expect(find.text(_notice), findsNothing);
    await app.send(_typed);
    await app.settle();
    expect(
      app.relay.published.where((e) => e.kind == EventKind.typingIndicator),
      isNotEmpty,
    );
    expect(phone.messagesTo(app.relay).single.content, _typed);
    await app.quit();
  });
}

typedef _Sent = ({String pubkey, String content, String tags});

class _LeaseStorage extends CommunityStorage {
  Completer<void>? refresh;
  bool failRead = false;

  @override
  Future<List<Community>> loadPersistedMemberships() async {
    if (failRead) throw StateError('Storage unavailable');
    return super.loadPersistedMemberships();
  }

  @override
  Future<String?> loadActiveId() async {
    await refresh?.future;
    return super.loadActiveId();
  }
}

/// A phone with two saved communities, looking at a conversation in [first]
/// that a link opened.
class _Phone {
  _Phone._(this.tester);

  final WidgetTester tester;
  late final AppJourney app;
  late final FakeRelay other;
  late final Community first, second;
  late final NostrEvent root, elsewhere;

  ProviderContainer get container => ProviderScope.containerOf(
    tester.element(find.byType(App)),
    listen: false,
  );

  static Future<_Phone> start(
    WidgetTester tester,
    _Open open, {
    bool sameKey = false,
    bool sameRelay = false,
    bool single = false,
    bool hidden = false,
    bool unlisted = false,
    bool picked = false,
    bool owner = false,
    bool solo = false,
    Size? listSize,
    CommunityStorage? storage,
  }) async {
    final phone = _Phone._(tester);
    final directory = Directory.systemTemp.createTempSync('cross_community');
    addTearDown(() => directory.deleteSync(recursive: true));
    // Waiting for the outbox's disk work lets real platform calls answer.
    for (final name in [
      'app_badge_plus',
      'com.llfbandit.app_links/events',
      'dev.fluttercommunity.plus/connectivity_status',
    ]) {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        MethodChannel(name),
        (_) async => null,
      );
    }
    late final NostrEvent reply;
    phone.app = await AppJourney.start(
      tester,
      channels: {_channel: 'general'},
      useSavedCommunities: true,
      overrides: [
        if (storage != null)
          communityStorageProvider.overrideWithValue(storage),
        if (hidden)
          communityStorageProvider.overrideWithValue(
            CommunityStorage(visible: (community) => community.name == 'first'),
          ),
        // As on iOS and Android; off by default on the test machine.
        textOutboxSupportedProvider.overrideWithValue(true),
        textOutboxDirectoryProvider.overrideWith((_) async => directory),
        mediaHttpClientProvider.overrideWithValue(
          MockClient((_) async => http.Response('', 404)),
        ),
      ],
      beforeLaunch: (app) {
        if (listSize != null) tester.view.physicalSize = listSize;
        final relay = app.relay;
        final other = FakeRelay(keys: sameKey ? relay.keys : null);
        if (solo) {
          final details = relay.stored.singleWhere((e) => e.kind == 39000);
          relay.stored.remove(details);
          relay.seed([
            relay.sign(
              kind: 39000,
              tags: [
                ...details.tags,
                ['t', 'buzz.solo'],
              ],
            ),
          ]);
        }
        if (owner) {
          relay.stored.removeWhere((event) => event.kind == 39002);
          relay.seed([
            relay.sign(
              kind: 39002,
              tags: [
                ['d', _channel],
                ['p', relay.pubkey, '', 'owner'],
              ],
            ),
          ]);
        }
        if (picked || (sameRelay && !sameKey)) {
          // Both accounts must belong to the channel to have a composer.
          final teammate = FakeRelay().keys;
          relay.stored.removeWhere((e) => e.kind == 39002);
          relay.seed([
            relay.sign(
              kind: 39002,
              tags: [
                ['d', _channel],
                ['p', relay.pubkey],
                ['p', other.pubkey],
                ['p', teammate.public],
              ],
            ),
            relay.sign(
              author: other.keys,
              kind: 0,
              tags: const [],
              content: '{"name":"Bob"}',
            ),
            relay.sign(
              author: teammate,
              tags: const [],
              kind: 0,
              content: '{"name":"Bob-bot"}',
            ),
          ]);
        }
        if (sameRelay) relay.snapshotAccounts.add(other.pubkey);
        relay.otherHosts['second.test'] = other;
        final past = DateTime.now().millisecondsSinceEpoch ~/ 1000 - 3600;
        NostrEvent post(
          FakeRelay relay,
          String channel,
          String text, {
          String? replyTo,
        }) => relay.sign(
          author: relay.keys,
          kind: EventKind.streamMessage,
          content: text,
          createdAt: replyTo == null ? past : past + 1,
          tags: [
            ['h', channel],
            if (replyTo != null) ['e', replyTo, '', 'reply'],
          ],
        );
        const photo = '![Plan]($_image)';
        phone.root = post(
          relay,
          _channel,
          open == _Open.channelPhoto || open == _Open.threadPhoto
              ? photo
              : 'The plan',
        );
        reply = post(
          relay,
          _channel,
          open == _Open.threadReplyPhoto ? photo : 'A reply',
          replyTo: phone.root.id,
        );
        relay.seed([phone.root, if (open.inThread) reply]);
        phone.elsewhere = post(
          other,
          _otherChannel,
          'Hello from the second community',
        );
        other.seed([
          if (!unlisted)
            other.sign(
              kind: 39002,
              tags: [
                ['d', _otherChannel],
                ['p', other.pubkey],
              ],
            ),
          other.sign(
            kind: 39000,
            tags: [
              ['d', _otherChannel],
              ['name', 'lobby'],
              ['t', 'stream'],
              ['public'],
            ],
          ),
          phone.elsewhere,
        ]);
        Community community(String name, FakeRelay relay) => Community.create(
          name: name,
          relayUrl: sameRelay ? 'https://first.test' : 'https://$name.test',
          nsec: relay.keys.nsec,
          pubkey: relay.pubkey,
        );
        phone.other = other;
        phone.first = community('first', relay);
        phone.second = community('second', other);
        FlutterSecureStorage.setMockInitialValues({
          'buzz_communities': jsonEncode([
            phone.first,
            if (!single) phone.second,
          ]),
          'buzz_active_community_id': phone.first.id,
        });
      },
    );
    if (phone.app.screen.contains('Starting Buzz')) {
      await phone.waitForDisk(
        () => !phone.app.screen.contains('Starting Buzz'),
      );
      await phone.app.settle();
    }
    if (listSize != null) {
      await phone.app.openTab('Messages');
      await phone.app.tapText('general');
      return phone;
    }
    if (picked) {
      phone.container
          .read(composeDraftsProvider.notifier)
          .save(
            key: composeDraftKey(_channel),
            channelId: _channel,
            text: '@Bob-bot',
            mentions: [
              ComposeDraftMention(start: 0, end: 4, pubkey: phone.other.pubkey),
            ],
          );
    }
    phone.container
        .read(pendingDeepLinkProvider.notifier)
        .open(
          Uri.parse(
            open.inThread
                ? 'buzz://message?channel=$_channel&id=${reply.id}'
                      '&thread=${phone.root.id}'
                : 'buzz://channel/$_channel',
          ),
        );
    await phone.app.settle();
    if (open.viewer) {
      await tester.tap(
        find.byKey(const ValueKey('message-media-image-preview:$_image')),
      );
      await phone.app.settle();
    }
    return phone;
  }

  Future<void> switchTo(Community community) async {
    await container
        .read(communityListProvider.notifier)
        .switchCommunity(community.id);
    await app.settle();
  }

  /// What sending [_typed] from [open] addresses: the first community's
  /// channel, and its thread when one is open.
  ({List<List<String>> tags}) expectedMessage(_Open open) => (
    tags: [
      ['h', _channel],
      if (open.inThread) ['e', root.id, '', 'reply'],
    ],
  );

  Future<void> type(String text) async {
    if (find.byType(TextField).evaluate().isEmpty) {
      await tester.tap(find.byKey(const ValueKey('collapsed-composer-input')));
      await app.settle();
    }
    await tester.enterText(find.byType(TextField), text);
    await app.settle();
  }

  Future<void> checkDraft([String expected = _typed]) async {
    if (draft == null) {
      await tester.tap(find.byKey(const ValueKey('collapsed-composer-input')));
      await app.settle();
    }
    expect(draft, expected);
  }

  /// The composer's text, or null while it is collapsed and empty.
  String? get draft => find.byType(TextField).evaluate().isEmpty
      ? null
      : tester.widget<TextField>(find.byType(TextField)).controller!.text;

  /// Chat messages that reached [relay], without the tags that only identify
  /// the send (`client-id`) and its time (`ms`).
  List<_Sent> messagesTo(FakeRelay relay) => [
    for (final event in relay.published)
      if (event.kind == EventKind.streamMessage)
        (
          pubkey: event.pubkey,
          content: event.content,
          tags: jsonEncode([
            for (final tag in event.tags)
              if (tag.first != 'client-id' && tag.first != 'ms') tag,
          ]),
        ),
  ];

  void expectPaused() {
    app.expectSees([_notice]);
    expect(find.byKey(_reply), findsNothing);
    expect(find.byType(TextField), findsNothing);
    expect(
      find.byKey(const ValueKey('collapsed-composer-input')),
      findsNothing,
    );
    expect(find.text('The plan', findRichText: true), findsNothing);
  }

  Future<void> expectIsolated() async {
    expect(await outbox(second), isEmpty);
    expect(await outbox(first), isEmpty);
    expect(messagesTo(other), isEmpty);
    expect(
      other.published.where((e) => e.kind == EventKind.typingIndicator),
      isEmpty,
    );
  }

  Future<List<TextOutboxMessage>> outbox(Community community) async {
    List<TextOutboxMessage>? rows;
    unawaited(
      container
          .read(textOutboxStoreProvider)
          .list((communityId: community.id, pubkey: community.pubkey!))
          .then((read) => rows = read),
    );
    await waitForDisk(() => rows != null);
    return rows!;
  }

  Future<void> expectRejected(Future<void> attempt, Matcher matcher) async {
    var complete = false;
    Object? rejection;
    unawaited(
      attempt.then<void>(
        (_) => complete = true,
        onError: (Object error) {
          rejection = error;
          complete = true;
        },
      ),
    );
    await waitForDisk(() => complete);
    expect(rejection, matcher);
  }

  Future<void> waitForDisk(bool Function() done) async {
    for (var i = 0; !done(); i++) {
      if (i > 6000) fail('Timed out waiting for disk work');
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      await tester.pump();
    }
  }
}
