import 'dart:async';
import 'dart:ui' show FlutterView;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_hooks/flutter_hooks.dart';

/// How long Android viewport metrics must stay quiet before layout correction.
const androidImeMetricsSettleDelay = Duration(milliseconds: 120);

/// Coalesces Android's frame-by-frame IME metrics into one settled callback.
///
/// iOS continues to receive callbacks immediately. Android sends viewport
/// metrics throughout the keyboard animation; doing list realignment for each
/// delivery competes with the IME transition and can drop frames.
class ImeMetricsSettleObserver with WidgetsBindingObserver {
  /// Runs after Android metrics and focus remain quiet for
  /// [androidSettleDelay] and a frame has applied them, so the inherited
  /// [MediaQuery] agrees with the view, or immediately for each metrics change
  /// on other platforms. A focus change can release a keyboard inset held for
  /// a covered route with no metrics event, so it settles too.
  final VoidCallback onMetricsSettled;

  /// Runs once as soon as the Android IME in [view] starts to drop, before
  /// it settles. Laying out at the closed height then lets a follower lift
  /// the rows with the falling keyboard, so nothing uncovers above them.
  final VoidCallback? onAndroidImeDropping;

  /// The view whose IME inset [onAndroidImeDropping] watches.
  final FlutterView? view;

  /// The quiet period used to coalesce Android IME animation metrics.
  final Duration androidSettleDelay;
  Timer? _androidTimer;
  double? _lastInset;
  bool _dropping = false;
  bool _unapplied = false;
  bool _disposed = false;
  int _generation = 0;

  /// Creates an observer that coalesces Android IME metric updates.
  ImeMetricsSettleObserver({
    required this.onMetricsSettled,
    this.onAndroidImeDropping,
    this.view,
    this.androidSettleDelay = androidImeMetricsSettleDelay,
  }) : _lastInset = view?.viewInsets.bottom {
    if (defaultTargetPlatform == TargetPlatform.android) {
      FocusManager.instance.addListener(_restartSettle);
    }
  }

  @override
  void didChangeMetrics() {
    if (defaultTargetPlatform != TargetPlatform.android) {
      onMetricsSettled();
      return;
    }
    final inset = view?.viewInsets.bottom;
    if (inset != null) {
      final last = _lastInset;
      _lastInset = inset;
      if (!_dropping && last != null && inset < last) {
        _dropping = true;
        onAndroidImeDropping?.call();
      }
    }
    _restartSettle();
  }

  void _restartSettle() {
    final generation = ++_generation;
    _unapplied = true;
    WidgetsBinding.instance.addPostFrameCallback((_) => _unapplied = false);
    _androidTimer?.cancel();
    _androidTimer = Timer(androidSettleDelay, () {
      _dropping = false;
      if (!_unapplied) return onMetricsSettled();
      WidgetsBinding.instance.endOfFrame.then((_) {
        if (!_disposed && generation == _generation) onMetricsSettled();
      });
    });
  }

  /// Cancels any pending Android settlement callback.
  void dispose() {
    _disposed = true;
    FocusManager.instance.removeListener(_restartSettle);
    _androidTimer?.cancel();
    _androidTimer = null;
  }
}

/// Observes [view]'s settling keyboard metrics while [keys] hold, with the
/// callbacks from the build that started observing.
void useImeMetricsSettle({
  required FlutterView view,
  required VoidCallback onMetricsSettled,
  VoidCallback? onAndroidImeDropping,
  required List<Object?> keys,
}) => useEffect(() {
  final observer = ImeMetricsSettleObserver(
    view: view,
    onAndroidImeDropping: onAndroidImeDropping,
    onMetricsSettled: onMetricsSettled,
  );
  WidgetsBinding.instance.addObserver(observer);
  return () {
    WidgetsBinding.instance.removeObserver(observer);
    observer.dispose();
  };
}, keys);
