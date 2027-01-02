import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:buzz/app.dart';
import 'package:buzz/features/channels/send_message_provider.dart';
import 'package:buzz/features/channels/text_outbox_provider.dart';
import 'package:buzz/shared/community/community.dart';
import 'package:buzz/shared/community/community_provider.dart';
import 'package:buzz/shared/deeplink/deep_link.dart';
import 'package:buzz/shared/deeplink/pending_deep_link_provider.dart';
import 'package:buzz/shared/outbox/text_outbox_store.dart';
import 'package:buzz/shared/push/push_bridge.dart';
import 'package:buzz/shared/relay/relay.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import '../helpers/fake_relay.dart';
import 'app_journey.dart';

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

  testWidgets('Back from a notification keeps the previous chat paused', (
    tester,
  ) async {
    final phone = await _Phone.start(tester, _Open.channel);
    final app = phone.app;
    await phone.type(_typed);
    pendingPushNotificationLink.value = MessageDeepLink(
      communityId: phone.second.id,
      channelId: _otherChannel,
      messageId: phone.elsewhere.id,
    );
    await app.settle();
    app.expectSees(['Hello from the second community']);
    await app.back();
    phone.expectPaused();
    await phone.expectIsolated();
    await phone.switchTo(phone.first);
    await phone.checkDraft();
    await app.quit();
  });

  for (final queue in [false, true]) {
    testWidgets(
      'the ${queue ? 'queue' : 'sender'} rejects a stale opening even with a fresh provider',
      (tester) async {
        final phone = await _Phone.start(tester, _Open.channel, sameKey: true);
        final container = phone.container;
        final opening = container.read(relayConfigProvider);
        await phone.type(_typed);
        await phone.switchTo(phone.second);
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
        Object? rejection;
        var complete = false;
        unawaited(
          attempt.then(
            (_) => complete = true,
            onError: (Object error) {
              rejection = error;
              complete = true;
            },
          ),
        );
        await phone.waitForDisk(() => complete);
        expect(rejection, isA<ActiveCommunityChangedError>());
        await phone.expectIsolated();
        await phone.switchTo(phone.first);
        await phone.checkDraft();
        await phone.app.quit();
      },
    );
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

  testWidgets('switching while the relay answer is pending recovers the text', (
    tester,
  ) async {
    final phone = await _Phone.start(tester, _Open.channel);
    final refused = Completer<void>();
    phone.app.relay.rejectNext(
      'restricted: refused',
      after: refused.future,
      match: (event) => event.kind == EventKind.streamMessage,
    );
    await phone.type(_typed);
    await phone.app.send(_typed);
    await tester.pump();
    expect(phone.messagesTo(phone.app.relay).single.content, _typed);
    expect(phone.draft, isNot(_typed));
    await phone.switchTo(phone.second);
    refused.complete();
    await phone.app.settle();
    phone.expectPaused();
    await phone.expectIsolated();
    await phone.switchTo(phone.first);
    await phone.checkDraft();
    await phone.app.quit();
  });

  for (final single in [false, true]) {
    testWidgets(
      'old outbox text ${single ? 'sends with one membership' : 'waits for Retry with several memberships'}',
      (tester) async {
        final phone = await _Phone.start(tester, _Open.channel, single: single);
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
            () => find.text('Not sent').evaluate().length == 2,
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
    bool single = false,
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
        // As on iOS and Android; off by default on the test machine.
        textOutboxSupportedProvider.overrideWithValue(true),
        textOutboxDirectoryProvider.overrideWith((_) async => directory),
        mediaHttpClientProvider.overrideWithValue(
          MockClient((_) async => http.Response('', 404)),
        ),
      ],
      beforeLaunch: (app) {
        final relay = app.relay;
        final other = FakeRelay(keys: sameKey ? relay.keys : null);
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
          relayUrl: 'https://$name.test',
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

  Future<void> checkDraft() async {
    if (draft == null) {
      await tester.tap(find.byKey(const ValueKey('collapsed-composer-input')));
      await app.settle();
    }
    expect(draft, _typed);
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

  Future<void> waitForDisk(bool Function() done) async {
    for (var i = 0; !done(); i++) {
      if (i > 6000) fail('Timed out reading the outbox');
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      await tester.pump();
    }
  }
}
