import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:video_player/video_player.dart';

import '../animated_avatar.dart';
import 'avatar_image.dart';
import 'avatar_shape.dart';
import 'android_transparent_avatar.dart';
import 'preset_clip_cache.dart';

/// Plays the transparent video paired with a bundled character poster.
class PresetAgentAvatar extends HookConsumerWidget {
  const PresetAgentAvatar({
    super.key,
    required this.imageUrl,
    required this.size,
    required this.fallback,
    this.posterPlaceholder,
    this.artworkScale = animatedAvatarArtworkScale,
  });

  final String imageUrl;
  final double size;
  final double artworkScale;
  final Widget fallback;

  /// A preloaded poster for spatial transitions in the character picker.
  final Widget? posterPlaceholder;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final poster = parseAnimatedAvatarUrl(imageUrl)?.posterUrl ?? imageUrl;
    final uri = Uri.tryParse(poster);
    final canPlay =
        RegExp(
          r'^/avatars/[A-Za-z0-9_-]+/poster/[A-Za-z0-9_-]+/[A-Za-z0-9_-]+\.png$',
        ).hasMatch(uri?.path ?? '') &&
        uri?.host == 'dwwgwmfqqjotj.cloudfront.net' &&
        !MediaQuery.disableAnimationsOf(context);
    // A hidden tab pauses video as TickerMode does.
    final animationsOn =
        TickerMode.valuesOf(context).enabled && Visibility.of(context);
    final isIos = defaultTargetPlatform == TargetPlatform.iOS;
    final isAndroid = defaultTargetPlatform == TargetPlatform.android;
    final route = ModalRoute.of(context);
    useListenable(isIos ? route?.animation : null);
    useListenable(isIos ? route?.secondaryAnimation : null);
    // UIKit video layers cannot reliably follow Flutter's Hero clipping and
    // route opacity. Keep them out of the composition until navigation settles.
    final routeSettled =
        (route?.animation == null ||
            route!.animation!.status == AnimationStatus.completed) &&
        (route?.secondaryAnimation == null ||
            route!.secondaryAnimation!.status == AnimationStatus.dismissed);
    final showNativeVideo =
        !isIos || (routeSettled && route?.isCurrent != false && animationsOn);
    final videoUrl = canPlay
        ? uri!.replace(
            path: uri.path
                .replaceFirst('/poster/', isIos ? '/hevc/' : '/webm/')
                .replaceFirst(RegExp(r'\.png$'), isIos ? '.mp4' : '.webm'),
          )
        : null;
    // A clip saved by an earlier play is read from disk. Otherwise it streams
    // while a background download saves it; only the index lookup is waited
    // for, never the download.
    final clips = ref.watch(presetClipCacheProvider);
    final lookup = useMemoized(
      () =>
          videoUrl == null || clips == null ? null : clips.fileOrFill(videoUrl),
      [videoUrl, clips],
    );
    final cached = useFuture(lookup, preserveState: false);
    final sourceKnown =
        lookup == null || cached.connectionState == ConnectionState.done;
    final clipFile = sourceKnown ? cached.data : null;
    final controller = useMemoized(() {
      if (videoUrl == null || isAndroid || !sourceKnown) return null;
      // Let AVPlayerLayer composite HEVC alpha directly on iOS.
      final viewType = isIos
          ? VideoViewType.platformView
          : VideoViewType.textureView;
      final options = VideoPlayerOptions(mixWithOthers: true);
      return clipFile != null
          ? VideoPlayerController.file(
              clipFile,
              viewType: viewType,
              videoPlayerOptions: options,
            )
          : VideoPlayerController.networkUrl(
              videoUrl,
              viewType: viewType,
              videoPlayerOptions: options,
            );
    }, [videoUrl, isAndroid, sourceKnown, clipFile?.path]);
    final ready = useState<VideoPlayerController?>(null);
    // A player error is terminal, and can arrive after the video is showing.
    // Rebuild only when it does, not on every position poll.
    final failed = useListenableSelector(
      controller,
      () => controller?.value.hasError ?? false,
    );
    final videoShown =
        showNativeVideo &&
        controller != null &&
        ready.value == controller &&
        !failed;
    // A fresh AVPlayerLayer draws nothing until its first frame arrives, so
    // keep the poster under it until playback advances in this showing.
    final shownFrom = useState<(Duration, Duration)?>(null);
    final presented = useState(false);
    useListenable(isIos && videoShown && !presented.value ? controller : null);
    useEffect(() {
      if (!videoShown) {
        presented.value = false;
      } else if (shownFrom.value case (final fresh, final polled)
          when controller.value.position != fresh &&
              controller.value.position != polled) {
        presented.value = true;
      }
      return null;
    }, [videoShown, controller, shownFrom.value, controller?.value.position]);
    final lifecycle = useAppLifecycleState();
    final playing =
        showNativeVideo &&
        animationsOn &&
        (lifecycle == null || lifecycle == AppLifecycleState.resumed);
    useEffect(() {
      if (controller == null) return null;
      var active = true;
      Future<void> initialize() async {
        try {
          await controller.initialize();
          if (!active) return;
          await controller.setVolume(0);
          await controller.setLooping(true);
          if (!active) return;
          ready.value = controller;
        } catch (_) {
          // Keep the poster if the video is unavailable or unsupported. A
          // saved clip that won't open is dropped, so the next open streams.
          if (clipFile != null && videoUrl != null) {
            unawaited(clips?.remove(videoUrl));
          }
        }
      }

      unawaited(initialize());
      return () {
        active = false;
        unawaited(controller.dispose().catchError((Object _) {}));
      };
    }, [controller]);
    final playback = useRef<Future<void>>(Future.value());
    useEffect(() {
      if (controller != null && ready.value == controller) {
        playback.value = (playing ? controller.play() : controller.pause())
            .catchError((Object _) {
              if (context.mounted && ready.value == controller) {
                ready.value = null;
              }
            });
      }
      return null;
    }, [controller, ready.value, playing]);
    // The baseline is read from the player once the play command lands,
    // since play() seeks a finished loop back to zero. The controller's last
    // polled position is kept beside it: while paused that value lags the
    // player, so it differs from the baseline until a poll in this showing.
    useEffect(() {
      shownFrom.value = null;
      // While paused (an inactive app), wait for the play() that resumes it.
      if (!isIos || !videoShown || !playing || presented.value) return null;
      var active = true;
      unawaited(
        playback.value
            .then((_) => controller.position)
            .then((position) {
              if (active) {
                shownFrom.value = (
                  position ?? Duration.zero,
                  controller.value.position,
                );
              }
            })
            .catchError((Object _) {}),
      );
      return () => active = false;
    }, [videoShown, playing, controller]);

    // Keyed on readiness, not failure: a player failing after it is ready
    // keeps the same unclipped poster, so it isn't remounted (and reloaded).
    final nativeVideoVisible =
        isIos &&
        showNativeVideo &&
        controller != null &&
        ready.value == controller;
    // HEVC artwork carries its own alpha silhouette. A Flutter path clip around
    // its platform view can also clip selection overlays above other native views.
    Widget clipArtwork(Widget child) =>
        nativeVideoVisible ? child : AvatarClip(isAgent: true, child: child);

    // Keyed by URL so a new character never shows the previous one's poster
    // while its own loads.
    final posterImage = KeyedSubtree(
      key: ValueKey(poster),
      child:
          posterPlaceholder ??
          AvatarImageContent(
            imageUrl: poster,
            preferThumbnail: true,
            fallback: fallback,
          ),
    );
    return SizedBox.square(
      dimension: size,
      child: clipArtwork(
        Transform.scale(
          scale: artworkScale,
          child: isAndroid && videoUrl != null
              ? sourceKnown
                    ? AndroidTransparentAvatar(
                        key: ValueKey(videoUrl),
                        url: videoUrl,
                        file: clipFile,
                        playing: playing,
                        fallback: posterImage,
                      )
                    : posterImage
              : !isIos
              ? videoShown
                    ? VideoPlayer(controller)
                    : posterImage
              : Stack(
                  fit: StackFit.expand,
                  children: [
                    // The poster stays below the native layer, in Flutter's
                    // base layer: an overlay above it costs a blank frame.
                    // It stays mounted under the video so the next showing
                    // covers at once instead of reloading it.
                    IgnorePointer(
                      key: const ValueKey('preset-poster'),
                      child: AnimatedOpacity(
                        opacity: videoShown && presented.value ? 0 : 1,
                        // Cover a hidden player at once; fade only onto
                        // video.
                        duration: videoShown && presented.value
                            ? const Duration(milliseconds: 160)
                            : Duration.zero,
                        child: posterImage,
                      ),
                    ),
                    if (videoShown)
                      Opacity(
                        key: const ValueKey('preset-video'),
                        opacity: presented.value ? 1 : 0,
                        child: VideoPlayer(controller),
                      ),
                  ],
                ),
        ),
      ),
    );
  }
}
