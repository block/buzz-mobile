import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:buzz/shared/theme/buzz_icons.dart';

import '../../shared/relay/app_lifecycle_provider.dart';
import '../../shared/theme/theme.dart';
import '../../shared/widgets/adaptive_conversation_pane.dart';
import '../../shared/widgets/buzz_toast.dart';
import 'voice_note_recording.dart';
import 'ios_composer_send.dart';
import 'live_dictation.dart';
import 'voice_note_waveform.dart';

const dictationEntryDuration = Duration(milliseconds: 340);
const dictationEntryCurve = Cubic(0.32, 0.12, 0.58, 1);

class _VoiceNoteRouteAware extends RouteAware {
  _VoiceNoteRouteAware(this.onCovered);

  final VoidCallback onCovered;

  @override
  void didPushNext() => onCovered();
}

/// Composer control that records, previews levels, and finalizes a voice note.
class VoiceNoteComposerRecorder extends HookConsumerWidget {
  const VoiceNoteComposerRecorder({
    super.key,
    required this.onCancel,
    required this.onRecorded,
    this.isDictation = false,
    this.transcriptStyle,
    this.reduceMotion = false,
    this.cancelTurns,
    this.onSendRecording,
    this.sendEnabled = true,
    this.onStopping,
    this.onStopFailed,
  });

  final Animation<double>? cancelTurns;
  final bool isDictation;
  final bool sendEnabled;
  final TextStyle? transcriptStyle;
  final bool reduceMotion;
  final ValueChanged<VoiceNoteRecording>? onSendRecording;
  final VoidCallback? onStopping;
  final VoidCallback? onStopFailed;
  final VoidCallback onCancel;
  final ValueChanged<VoiceNoteRecording> onRecorded;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final expanded = useState(false);
    final preview = useState('');
    final recorder = useMemoized(() {
      final factory = ref.read(voiceNoteRecorderFactoryProvider);
      if (isDictation &&
          Platform.isIOS &&
          factory == DeviceVoiceNoteRecorder.new) {
        return DeviceVoiceNoteRecorder(
          backend: LiveDictationBackend((text) {
            if (context.mounted) preview.value = text;
          }),
        );
      }
      return factory();
    });
    final samples = useState<List<double>>(const []);
    final sampleSequence = useState(0);
    final elapsed = useState(Duration.zero);
    final error = useState<String?>(null);
    final isStarted = useState(false);
    final isStopping = useState(false);
    final sending = useState(false);
    final startedAt = useRef<DateTime?>(null);
    // The parent removes this recorder on its next build. Fence off late
    // interruptions immediately, without taking ownership from Stop or Send.
    final cancelled = useRef(false);
    void cancel() {
      if (!context.mounted || cancelled.value || isStopping.value) return;
      cancelled.value = true;
      onCancel();
    }

    final routeAware = useMemoized(() => _VoiceNoteRouteAware(cancel), [
      onCancel,
    ]);

    useEffect(() {
      final subscription = ref.listenManual(appLifecycleProvider, (
        previous,
        next,
      ) {
        if (next != AppLifecycleState.paused &&
            next != AppLifecycleState.detached) {
          return;
        }
        if (isStopping.value) return;
        cancel();
        unawaited(recorder.cancel());
      });
      return subscription.close;
    }, [recorder, onCancel]);

    // A root presentation covers nested composers without pushing on their
    // local navigator. Observe every enclosing route so either path cancels.
    final routes = <ModalRoute<dynamic>>[];
    BuildContext? routeContext = context;
    while (routeContext != null) {
      final route = ModalRoute.of(routeContext);
      if (route != null) routes.add(route);
      routeContext = routeContext
          .findAncestorStateOfType<NavigatorState>()
          ?.context;
    }
    useEffect(() {
      for (final route in routes) {
        voiceNoteRouteObserver.subscribe(routeAware, route);
      }
      return () => voiceNoteRouteObserver.unsubscribe(routeAware);
    }, [routeAware, ...routes]);
    // A chat hidden behind another tab stops recording, as a covered one does.
    final paneActive = ConversationPaneScope.isActiveOf(context);
    useEffect(() {
      if (paneActive || isStopping.value || cancelled.value) return null;
      cancelled.value = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (context.mounted) onCancel();
      });
      return null;
    }, [paneActive]);

    Future<void> finish({bool send = false}) async {
      if (cancelled.value ||
          !isStarted.value ||
          isStopping.value ||
          error.value != null) {
        return;
      }
      isStopping.value = true;
      sending.value = send;
      onStopping?.call();
      unawaited(HapticFeedback.mediumImpact());
      try {
        final recording = await recorder.stop();
        if (context.mounted && recording.finalTranscript != null) {
          preview.value = recording.finalTranscript!;
        }
        if (context.mounted || isDictation) {
          // Dictation completion owns recovery independently of this recorder.
          (send ? onSendRecording! : onRecorded)(recording);
        } else {
          await deleteDroppedVoiceNoteRecording(recording.file.path);
        }
      } catch (_) {
        onStopFailed?.call();
        if (context.mounted) {
          error.value = 'Buzz could not finish the voice note.';
          isStopping.value = false;
          sending.value = false;
        }
      }
    }

    useEffect(() {
      var active = true;
      final levelSubscription = recorder.levels.listen((level) {
        if (!active) return;
        final nextSamples = [...samples.value, level];
        samples.value = nextSamples.length <= 120
            ? nextSamples
            : nextSamples.sublist(nextSamples.length - 120);
        sampleSequence.value += 1;
      });
      final timer = Timer.periodic(const Duration(milliseconds: 200), (_) {
        final started = startedAt.value;
        if (!active || started == null) return;
        elapsed.value = clock.now().difference(started);
        if (!isDictation && elapsed.value >= voiceNoteMaxDuration) {
          unawaited(finish());
        }
      });
      unawaited(() async {
        try {
          await recorder.start();
          if (active) {
            startedAt.value = clock.now();
            isStarted.value = true;
            if (recorder case InterruptibleDictation(
              :final interrupted,
            ) when isDictation) {
              unawaited(
                interrupted?.then((_) async {
                  if (!active ||
                      !context.mounted ||
                      cancelled.value ||
                      isStopping.value) {
                    return;
                  }
                  showBuzzToast(
                    context,
                    'Dictation interrupted. Recording stopped.',
                  );
                  await finish();
                }),
              );
            }
          }
        } on StateError catch (recordingError) {
          if (active) error.value = recordingError.message;
        } catch (_) {
          if (active) {
            error.value =
                'Buzz could not start recording. Check microphone access.';
          }
        }
      }());
      return () {
        active = false;
        timer.cancel();
        unawaited(levelSubscription.cancel());
        unawaited(() async {
          await recorder.cancel();
          await recorder.dispose();
        }());
      };
    }, [recorder]);

    final reducedMotion =
        reduceMotion || MediaQuery.disableAnimationsOf(context);
    final inlineDictation =
        isDictation && defaultTargetPlatform == TargetPlatform.iOS;
    if (sending.value) {
      // Leave the input empty while the recording is finalized and sent.
      // The hidden draft is still persisted for recovery before delivery.
      return context
              .dependOnInheritedWidgetOfExactType<ComposerSendScope>()
              ?.emptyComposer(context) ??
          const SizedBox(height: 32);
    }
    void toggle() => expanded.value = !expanded.value;
    final stop = _RecorderButton(
      key: const ValueKey('voice-note-recorder-stop'),
      dimension: inlineDictation ? 32 : 36,
      tooltip: 'Stop recording',
      outlined: !inlineDictation,
      starting: inlineDictation && !isStarted.value && error.value == null,
      iconSize: inlineDictation ? 24 : 18,
      icon: inlineDictation ? Icons.stop_rounded : BuzzIcons.square,
      foreground: inlineDictation
          ? context.colors.onSurface
          : isDictation
          ? context.colors.onPrimary
          : Colors.white,
      background: inlineDictation
          ? context.buzz.affordanceSelected
          : isDictation
          ? context.colors.primary
          : context.colors.error,
      onPressed: error.value == null && isStarted.value && !isStopping.value
          ? finish
          : null,
    );
    // UIKit dims a disabled filled button. Keep Send visually enabled while
    // the mic starts and block interaction outside the native view instead.
    final startingDictation =
        inlineDictation && error.value == null && !isStarted.value;
    final sendButton = inlineDictation && onSendRecording != null
        ? iosComposerSend(
            context,
            onSend: sendEnabled && error.value == null && !isStopping.value
                ? () => finish(send: true)
                : null,
          )
        : null;
    final row = Row(
      key: const ValueKey('voice-note-recorder'),
      children: [
        if (inlineDictation)
          SizedBox.square(
            key: const ValueKey('voice-note-recorder-close'),
            dimension: 32,
            child: IconButton(
              tooltip: 'Discard voice note',
              padding: EdgeInsets.zero,
              style: IconButton.styleFrom(
                backgroundColor: context.buzz.affordanceSelected.withValues(
                  alpha: 0.5,
                ),
                foregroundColor: context.colors.onSurface,
                shape: const CircleBorder(),
              ),
              onPressed: isStopping.value ? null : cancel,
              icon: RotationTransition(
                turns: cancelTurns ?? const AlwaysStoppedAnimation(-0.125),
                child: const Icon(BuzzIcons.plus, size: 22),
              ),
            ),
          )
        else if (defaultTargetPlatform == TargetPlatform.android)
          SizedBox.square(
            dimension: 32,
            key: const ValueKey('voice-note-recorder-close'),
            child: IconButton(
              tooltip: 'Discard voice note',
              padding: EdgeInsets.zero,
              style: IconButton.styleFrom(
                backgroundColor: Colors.transparent,
                overlayColor: Colors.transparent,
              ),
              onPressed: isStopping.value ? null : cancel,
              icon: TweenAnimationBuilder<double>(
                tween: Tween(begin: 0, end: -0.125),
                duration: reducedMotion
                    ? Duration.zero
                    : const Duration(milliseconds: 160),
                curve: Curves.easeOutCubic,
                builder: (context, turns, child) =>
                    Transform.rotate(angle: turns * 2 * math.pi, child: child),
                child: const Icon(BuzzIcons.plus, size: 24),
              ),
            ),
          )
        else
          _RecorderButton(
            key: const ValueKey('voice-note-recorder-close'),
            dimension: 36,
            tooltip: 'Discard voice note',
            icon: BuzzIcons.x,
            foreground: context.colors.onSurfaceVariant,
            background: context.colors.surface,
            onPressed: isStopping.value ? null : cancel,
          ),
        SizedBox(width: inlineDictation ? Grid.xxs : Grid.half),
        if (error.value case final message?)
          Expanded(
            child: Text(
              message,
              key: const ValueKey('voice-note-recorder-error'),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: context.textTheme.bodySmall?.copyWith(
                color: context.colors.error,
              ),
            ),
          )
        else ...[
          if (!isDictation) ...[
            Text(
              '${formatVoiceNoteDuration(elapsed.value)} / '
              '${formatVoiceNoteDuration(voiceNoteMaxDuration)}',
              key: const ValueKey('voice-note-recorder-duration'),
              style: context.textTheme.labelSmall?.copyWith(
                color: context.colors.onSurfaceVariant,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
            const SizedBox(width: Grid.half),
          ],
          Expanded(
            child: TweenAnimationBuilder<double>(
              tween: Tween(
                begin: inlineDictation && !reducedMotion ? 0 : 1,
                end: 1,
              ),
              duration: dictationEntryDuration,
              curve: dictationEntryCurve,
              builder: (context, t, child) => Stack(
                alignment: Alignment.centerLeft,
                children: [
                  if (t < 1)
                    ExcludeSemantics(
                      child: IgnorePointer(
                        child: Padding(
                          padding: const EdgeInsets.only(left: Grid.xxs),
                          child: Opacity(
                            opacity: 1 - t,
                            child: Transform.scale(
                              scale: 1 - 0.6 * t,
                              child: const Icon(BuzzIcons.smile, size: 24),
                            ),
                          ),
                        ),
                      ),
                    ),
                  Opacity(opacity: t, child: child),
                ],
              ),
              child: Semantics(
                button: inlineDictation,
                label: inlineDictation
                    ? (expanded.value
                          ? 'Hide live transcript'
                          : 'Show live transcript')
                    : null,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: inlineDictation ? toggle : null,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(minHeight: 32),
                    child: LayoutBuilder(
                      builder: (context, constraints) {
                        final barCount = ((constraints.maxWidth + 2) / 5)
                            .floor()
                            .clamp(1, 1024);
                        final recentSamples = samples.value.length <= barCount
                            ? samples.value
                            : samples.value.sublist(
                                samples.value.length - barCount,
                              );
                        final waveform = [
                          ...List<double>.filled(
                            barCount - recentSamples.length,
                            0,
                          ),
                          ...recentSamples,
                        ];
                        final bars = TweenAnimationBuilder<double>(
                          key: ValueKey(sampleSequence.value),
                          tween: Tween(begin: reducedMotion ? 0 : 5, end: 0),
                          duration: reducedMotion
                              ? Duration.zero
                              : const Duration(milliseconds: 90),
                          curve: Curves.linear,
                          builder: (context, offset, child) =>
                              Transform.translate(
                                offset: Offset(offset, 0),
                                child: child,
                              ),
                          child: VoiceNoteWaveform(
                            samples: waveform,
                            progress: 1,
                            fadeEdges: !inlineDictation,
                            height: 24,
                            minimumBarHeight: 3,
                            maximumBarHeight: 20,
                            colorOpacity: 0.75,
                          ),
                        );
                        return ClipRect(
                          child: inlineDictation
                              ? fadeWaveformEdges(bars)
                              : bars,
                        );
                      },
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
        SizedBox(width: inlineDictation ? Grid.xxs : Grid.half),
        if (inlineDictation && sendButton != null)
          iosComposerActions(
            context,
            reducedMotion: reducedMotion,
            microphone: null,
            stop: stop,
            send: sendButton,
            blockSend: startingDictation,
          )
        else
          stop,
      ],
    );
    if (!inlineDictation) return row;
    final duration = reducedMotion
        ? Duration.zero
        : const Duration(milliseconds: 220);
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      excludeFromSemantics: true,
      onTap: toggle,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          AnimatedSize(
            duration: duration,
            curve: Curves.easeOutCubic,
            alignment: Alignment.bottomCenter,
            child: AnimatedSwitcher(
              duration: duration,
              switchInCurve: Curves.easeOutCubic,
              switchOutCurve: Curves.easeInCubic,
              transitionBuilder: (child, animation) => SizeTransition(
                sizeFactor: animation,
                child: FadeTransition(opacity: animation, child: child),
              ),
              child: expanded.value
                  ? Padding(
                      padding: const EdgeInsets.all(Grid.half),
                      child: ConstrainedBox(
                        constraints: BoxConstraints(
                          maxHeight: MediaQuery.sizeOf(context).height * .2,
                        ),
                        child: SingleChildScrollView(
                          reverse: true,
                          child: Text(
                            preview.value.isEmpty
                                ? 'Listening…'
                                : preview.value,
                            style: transcriptStyle ?? chatBodyTextStyle,
                          ),
                        ),
                      ),
                    )
                  : null,
            ),
          ),
          row,
        ],
      ),
    );
  }
}

/// Best-effort deletion for a finalized recording the composer cannot retain.
Future<void> deleteDroppedVoiceNoteRecording(String path) async {
  try {
    final file = File(path);
    if (await file.exists()) await file.delete();
  } catch (_) {
    // Best-effort cleanup must not escape an already unmounted recorder.
  }
}

class _RecorderButton extends StatelessWidget {
  const _RecorderButton({
    super.key,
    required this.dimension,
    this.iconSize = 18,
    this.starting = false,
    this.outlined = true,
    required this.tooltip,
    required this.icon,
    required this.foreground,
    required this.background,
    required this.onPressed,
  });

  final double dimension;
  final double iconSize;
  final bool starting;
  final bool outlined;
  final String tooltip;
  final IconData icon;
  final Color foreground;
  final Color background;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => SizedBox.square(
    dimension: dimension,
    child: IconButton(
      tooltip: tooltip,
      onPressed: onPressed == null
          ? null
          : () {
              unawaited(HapticFeedback.selectionClick());
              onPressed!();
            },
      style: IconButton.styleFrom(
        foregroundColor: foreground,
        backgroundColor: background,
        disabledForegroundColor: starting ? foreground : null,
        disabledBackgroundColor: starting
            ? background
            : background.withValues(alpha: 0.5),
        shape: const CircleBorder(),
        side: outlined
            ? BorderSide(color: Colors.black.withValues(alpha: 0.04), width: 1)
            : BorderSide.none,
      ),
      padding: EdgeInsets.zero,
      visualDensity: VisualDensity.compact,
      icon: Icon(icon, size: iconSize),
    ),
  );
}
