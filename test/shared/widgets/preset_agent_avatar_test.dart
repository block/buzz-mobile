import 'dart:io';

import 'package:buzz/shared/widgets/dm_header_portrait.dart';
import 'package:buzz/shared/widgets/preset_clip_cache.dart';
import 'package:buzz/shared/widgets/preset_agent_avatar.dart';
import 'package:buzz/shared/widgets/avatar_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

class _SavedClips implements PresetClipCache {
  File? saved;
  @override
  Future<File?> fileOrFill(Uri url, {bool save = true}) async => saved;
  @override
  Future<void> fill(Uri url) async {}
  @override
  Future<void> remove(Uri url) async => saved = null;
}

void main() {
  testWidgets('iOS agent portrait keeps one silent player while hidden', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final messenger = tester.binding.defaultBinaryMessenger;
    final channels = <MethodChannel>[];
    final playback = <bool>[];
    var creates = 0;
    var initialState = 'loading';
    messenger.setMockMethodCallHandler(SystemChannels.platform_views, (
      call,
    ) async {
      if (call.method == 'create') {
        creates++;
        final args = call.arguments as Map;
        expect(args['viewType'], 'buzz/avatar-video');
        final params =
            const StandardMessageCodec().decodeMessage(
                  ByteData.sublistView(args['params'] as Uint8List),
                )
                as Map;
        expect(params['url'], endsWith('/hevc/gloopies/gloopies-13.mp4'));
        final channel = MethodChannel('buzz/avatar-video/${args['id']}');
        channels.add(channel);
        messenger.setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'setPlaying') {
            playback.add(call.arguments as bool);
            return null;
          }
          return initialState;
        });
      }
      return null;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(SystemChannels.platform_views, null);
      for (final channel in channels) {
        messenger.setMockMethodCallHandler(channel, null);
      }
    });
    Widget surface({
      bool visible = true,
      bool reduced = false,
    }) => ProviderScope(
      child: MaterialApp(
        home: MediaQuery(
          data: MediaQueryData(disableAnimations: reduced),
          child: TickerMode(
            enabled: visible,
            child: const DmHeaderPortrait(
              imageUrl:
                  'https://dwwgwmfqqjotj.cloudfront.net/avatars/20260925T154625166Z/poster/gloopies/gloopies-13.png',
              isAgent: true,
              initial: 'A',
              size: 64,
            ),
          ),
        ),
      ),
    );
    Future<void> report(String state) async {
      await messenger.handlePlatformMessage(
        channels.last.name,
        const StandardMethodCodec().encodeMethodCall(
          MethodCall('state', state),
        ),
        (_) {},
      );
      await tester.pumpAndSettle();
    }

    double posterOpacity() =>
        tester.widget<AnimatedOpacity>(find.byType(AnimatedOpacity)).opacity;
    await tester.pumpWidget(surface());
    await tester.pumpAndSettle();
    expect(find.byType(UiKitView), findsOneWidget);
    expect(posterOpacity(), 1);
    await report('ready');
    expect(creates, 1);
    expect(playback, [true]);
    expect(posterOpacity(), 0);

    // Covering the route hides and pauses the same player.
    final nav = tester.state<NavigatorState>(find.byType(Navigator));
    nav.push<void>(MaterialPageRoute(builder: (_) => const SizedBox()));
    await tester.pumpAndSettle();
    nav.pop();
    await tester.pumpAndSettle();
    expect(creates, 1);
    expect(playback, [true, false, true]);
    expect(posterOpacity(), 0);

    // An inactive app freezes on the current frame.
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pumpAndSettle();
    expect(find.byType(UiKitView), findsOneWidget);
    expect(playback.last, false);
    expect(posterOpacity(), 0);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(creates, 1);
    expect(playback.last, true);

    // A hidden tab keeps the player behind its poster.
    await tester.pumpWidget(surface(visible: false));
    await tester.pumpAndSettle();
    expect(find.byType(UiKitView), findsOneWidget);
    expect(playback.last, false);
    expect(posterOpacity(), 1);
    await tester.pumpWidget(surface());
    await tester.pumpAndSettle();
    expect(creates, 1);
    expect(posterOpacity(), 0);

    // A failure after reveal restores the same poster.
    final posterElement = tester.element(find.byType(AvatarImageContent));
    await report('failed');
    expect(find.byType(UiKitView), findsNothing);
    expect(tester.element(find.byType(AvatarImageContent)), posterElement);
    expect(posterOpacity(), 1);

    await tester.pumpWidget(surface(reduced: true));
    await tester.pumpAndSettle();
    expect(find.byType(UiKitView), findsNothing);
    initialState = 'ready';
    await tester.pumpWidget(surface());
    await tester.pumpAndSettle();
    expect(creates, 2);
    expect(posterOpacity(), 0);
    await tester.pumpWidget(const SizedBox.shrink());
    expect(playback.last, false);
    debugDefaultTargetPlatformOverride = null;
  });
  testWidgets('Android uses transparent renderer and pauses offscreen', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final messenger = tester.binding.defaultBinaryMessenger;
    final playback = <bool>[];
    var rejectPlayback = false;
    var frameReady = false;
    var frameFailed = false;
    var readinessCalls = 0;
    final channels = <MethodChannel>[];
    messenger.setMockMethodCallHandler(SystemChannels.platform_views, (
      call,
    ) async {
      if (call.method == 'create') {
        final args = call.arguments as Map;
        expect(args['viewType'], 'buzz/transparent-avatar');
        final channel = MethodChannel('buzz/transparent-avatar/${args['id']}');
        channels.add(channel);
        messenger.setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'isReady') {
            readinessCalls++;
            return frameFailed
                ? 'failed'
                : frameReady
                ? 'ready'
                : 'loading';
          }
          if (call.method == 'setPlaying') {
            if (rejectPlayback) throw PlatformException(code: 'unavailable');
            playback.add(call.arguments as bool);
          }
          return null;
        });
        return 1;
      }
      if (call.method == 'resize') {
        final args = call.arguments as Map;
        return {'width': args['width'], 'height': args['height']};
      }
      return null;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(SystemChannels.platform_views, null);
      for (final channel in channels) {
        messenger.setMockMethodCallHandler(channel, null);
      }
    });
    Widget surface({
      bool visible = true,
      bool reduced = false,
    }) => ProviderScope(
      child: MaterialApp(
        home: MediaQuery(
          data: MediaQueryData(disableAnimations: reduced),
          child: TickerMode(
            enabled: visible,
            child: const PresetAgentAvatar(
              imageUrl:
                  'https://dwwgwmfqqjotj.cloudfront.net/avatars/20260925T154625166Z/poster/gloopies/gloopies-13.png',
              size: 50.4,
              fallback: Text('Swiss'),
            ),
          ),
        ),
      ),
    );
    await tester.pumpWidget(surface());
    await tester.pumpAndSettle();
    expect(find.byType(AndroidView), findsOneWidget);
    // The poster stays until Chromium has actually presented a video frame.
    expect(find.byType(AvatarImageContent), findsOneWidget);
    // A slow download must still become visible after the old ten-second cap.
    for (var i = 0; i < 220; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    frameReady = true;
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pump();
    expect(
      tester.widget<AnimatedOpacity>(find.byType(AnimatedOpacity)).opacity,
      0,
    );
    expect(playback.last, true);
    await tester.pumpWidget(surface(visible: false));
    await tester.pumpAndSettle();
    expect(playback.last, false);
    await tester.pumpWidget(surface());
    await tester.pumpAndSettle();
    expect(playback.last, true);
    await tester.pumpWidget(surface(reduced: true));
    await tester.pumpAndSettle();
    expect(find.byType(AndroidView), findsNothing);
    frameReady = false;
    frameFailed = true;
    await tester.pumpWidget(surface());
    await tester.pumpAndSettle();
    expect(find.byType(AndroidView), findsNothing);
    expect(find.byType(AvatarImageContent), findsOneWidget);
    final stoppedAt = readinessCalls;
    await tester.pump(const Duration(seconds: 15));
    await tester.pumpWidget(surface(visible: false));
    await tester.pumpWidget(surface());
    await tester.pump(const Duration(seconds: 15));
    expect(readinessCalls, stoppedAt);
    await tester.pumpWidget(surface(reduced: true));
    await tester.pumpAndSettle();
    frameFailed = false;
    rejectPlayback = true;
    await tester.pumpWidget(surface());
    await tester.pumpAndSettle();
    expect(find.byType(AndroidView), findsNothing);
    expect(find.byType(AvatarImageContent), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    debugDefaultTargetPlatformOverride = null;
  });
  testWidgets('iOS plays a saved clip from its file', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final messenger = tester.binding.defaultBinaryMessenger;
    final channels = <MethodChannel>[];
    final urls = <String>[];
    var state = 'ready';
    messenger.setMockMethodCallHandler(SystemChannels.platform_views, (
      call,
    ) async {
      if (call.method == 'create') {
        final args = call.arguments as Map;
        final params =
            const StandardMessageCodec().decodeMessage(
                  ByteData.sublistView(args['params'] as Uint8List),
                )
                as Map;
        urls.add(params['url'] as String);
        final channel = MethodChannel('buzz/avatar-video/${args['id']}');
        channels.add(channel);
        messenger.setMockMethodCallHandler(channel, (call) async => state);
      }
      return null;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(SystemChannels.platform_views, null);
      for (final channel in channels) {
        messenger.setMockMethodCallHandler(channel, null);
      }
    });
    final clips = _SavedClips();
    Future<void> open() async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [presetClipCacheProvider.overrideWithValue(clips)],
          child: const MaterialApp(
            home: PresetAgentAvatar(
              imageUrl:
                  'https://dwwgwmfqqjotj.cloudfront.net/avatars/20260925T154625166Z/poster/gloopies/gloopies-13.png',
              size: 64,
              fallback: Text('A'),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox.shrink());
    }

    // A miss streams the clip.
    await open();
    clips.saved = File('/cache/gloopies-13.mp4');
    await open();
    // A saved file the player can't open is dropped, so the next open
    // streams again.
    state = 'failed';
    await open();
    expect(clips.saved, isNull);
    state = 'ready';
    await open();
    expect(urls, [
      endsWith('/hevc/gloopies/gloopies-13.mp4'),
      'file:///cache/gloopies-13.mp4',
      'file:///cache/gloopies-13.mp4',
      startsWith('https://'),
    ]);
    debugDefaultTargetPlatformOverride = null;
  });
}
