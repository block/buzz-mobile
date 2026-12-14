import 'dart:async';
import 'dart:ui' show FrameTiming;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../theme/utility_surface_theme.dart';

const _channel = MethodChannel('buzz/profile_sheet');
int _nextId = 0;
final _sessions =
    <
      int,
      ({
        void Function({bool interactive}) dismiss,
        Future<void> closed,
        ValueNotifier<bool> expanded,
        ValueNotifier<double> compactVisibility,
        ValueNotifier<double> offset,
      })
    >{};

/// External navigation must land on the full-screen app after UIKit restores it.
Future<void>? dismissNativeProfilesForNavigation() {
  if (_sessions.isEmpty) return null;
  final sessions = _sessions.values.toList();
  for (final session in sessions.reversed) {
    session.dismiss();
  }
  return Future.wait(sessions.map((s) => s.closed));
}

/// Space reserved below the navigator by the persistent call controls.
class ProfileSheetBottomInset extends InheritedWidget {
  const ProfileSheetBottomInset({
    required this.height,
    required super.child,
    super.key,
  });
  final double height;
  static double of(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<ProfileSheetBottomInset>()
          ?.height ??
      0;
  @override
  bool updateShouldNotify(ProfileSheetBottomInset oldWidget) =>
      height != oldWidget.height;
}

class NativeProfileSheet extends InheritedWidget {
  const NativeProfileSheet({
    required this.id,
    required this.expanded,
    required this.offset,
    this.rosterKey,
    this.compactVisibility,
    this.focused = true,
    this.bottomInset = 0,
    required super.child,
    super.key,
  });

  final ValueNotifier<double>? compactVisibility;
  final bool focused;
  final double bottomInset;
  final int id;
  final GlobalKey? rosterKey;
  final bool expanded;
  final ValueNotifier<double> offset;

  static NativeProfileSheet? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<NativeProfileSheet>();

  Future<void> setPhotoOpen(bool open) =>
      _channel.invokeMethod('photo', {'id': id, 'open': open});

  Future<void> showCompactProfile() =>
      _channel.invokeMethod('showCompactProfile', {'id': id});

  Future<void> resetScroll() =>
      _channel.invokeMethod('resetScroll', {'id': id});

  Future<void> expand() => _channel.invokeMethod('expand', {'id': id});

  Future<void> setDimensions(
    double height,
    double document,
    bool active, {
    required bool showGrabber,
    Rect? roster,
  }) => _channel.invokeMethod('height', {
    'id': id,
    'height': height + bottomInset,
    'fitsVisibleSheet': bottomInset > 0,
    'document': document,
    'active': active,
    'roster': roster == null
        ? null
        : [roster.left, roster.top, roster.width, roster.height],
    'showGrabber': showGrabber,
  });

  @override
  bool updateShouldNotify(NativeProfileSheet oldWidget) =>
      oldWidget.focused != focused ||
      oldWidget.bottomInset != bottomInset ||
      oldWidget.expanded != expanded ||
      oldWidget.id != id;
}

Future<T?> showNativeProfileSheet<T>({
  required BuildContext context,
  bool initiallyExpanded = false,
  required WidgetBuilder builder,
  required Future<T?> Function() fallback,
}) async {
  final navigator = Navigator.of(context, rootNavigator: true);
  final id = ++_nextId;
  final rosterKey = GlobalKey();
  final offset = ValueNotifier(0.0);
  final expanded = ValueNotifier(initiallyExpanded);
  final compactVisibility = ValueNotifier(initiallyExpanded ? 0.0 : 1.0);
  final route = PageRouteBuilder<T>(
    transitionDuration: Duration.zero,
    reverseTransitionDuration: Duration.zero,
    pageBuilder: (_, _, _) => ValueListenableBuilder<bool>(
      valueListenable: expanded,
      builder: (routeContext, large, child) => NativeProfileSheet(
        id: id,
        bottomInset: ProfileSheetBottomInset.of(routeContext),
        expanded: large,
        compactVisibility: compactVisibility,
        offset: offset,
        rosterKey: rosterKey,
        child: Material(
          color: utilitySurfaceThemeData(
            Theme.of(routeContext),
          ).scaffoldBackgroundColor,
          child: child,
        ),
      ),
      child: Builder(builder: builder),
    ),
  );
  _channel.setMethodCallHandler((call) async {
    final args = call.arguments as Map;
    final session = _sessions[args['id']];
    if (call.method == 'dismissed') session?.dismiss(interactive: true);
    if (call.method == 'compactVisibility') {
      session?.compactVisibility.value = (args['value'] as num).toDouble();
    }
    if (call.method == 'scroll') {
      session?.offset.value = (args['offset'] as num).toDouble();
    }
    if (call.method == 'expanded') {
      session?.expanded.value = args['expanded'] == true;
    }
  });
  var cancelled = false;
  var interactiveDismissal = false;
  final restored = Completer<void>();
  _sessions[id] = (
    closed: restored.future,
    dismiss: ({bool interactive = false}) {
      interactiveDismissal |= interactive;
      cancelled = true;
      if (route.isActive) navigator.removeRoute(route);
    },
    expanded: expanded,
    compactVisibility: compactVisibility,
    offset: offset,
  );
  var presented = false;
  try {
    try {
      presented =
          await _channel.invokeMethod<bool>('prepare', {
            'id': id,
            'expanded': initiallyExpanded,
          }) ??
          false;
    } on MissingPluginException {
      presented = false;
    }
    if (cancelled || !context.mounted || !navigator.mounted) return null;
    if (presented) {
      final closed = navigator.push(route);
      if (!route.isActive) return await closed;
      var shown = false;
      try {
        shown =
            await _channel.invokeMethod<bool>('present', {'id': id}) ?? false;
      } on PlatformException {
        // UIKit can reject presentation while another controller is transitioning.
      }
      if (shown || !route.isActive) return await closed;
    }
  } finally {
    if (route.isActive) navigator.removeRoute(route);
    try {
      if (presented) {
        final needsFrame = await _channel.invokeMethod<bool>('dismiss', {
          'id': id,
        });
        if (needsFrame == true) {
          if (interactiveDismissal) {
            await _nextRasterizedFrame();
          } else {
            await WidgetsBinding.instance.endOfFrame;
          }
          await _channel.invokeMethod<void>('reveal', {'id': id});
        }
      }
    } finally {
      _sessions.remove(id);
      restored.complete();
    }
    compactVisibility.dispose();
    expanded.dispose();
    offset.dispose();
  }
  return !cancelled && context.mounted ? await fallback() : null;
}

// endOfFrame only guarantees submission. On interactive dismissal the raster
// thread can still be displaying the sheet's last frame at full-window size.
Future<void> _nextRasterizedFrame() async {
  final binding = WidgetsBinding.instance;
  final rasterized = Completer<void>();
  int? target;
  void onTimings(List<FrameTiming> frames) {
    if (target != null &&
        !rasterized.isCompleted &&
        frames.any((frame) => frame.frameNumber >= target!)) {
      rasterized.complete();
    }
  }

  binding.addTimingsCallback(onTimings);
  try {
    binding.scheduleFrameCallback((_) {
      target = binding.platformDispatcher.frameData.frameNumber;
    });
    await rasterized.future;
  } finally {
    binding.removeTimingsCallback(onTimings);
  }
}
