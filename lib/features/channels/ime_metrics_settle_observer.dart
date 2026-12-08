import 'dart:async';
import 'dart:ui' show FlutterView;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

/// How long Android viewport metrics must stay quiet before layout correction.
const androidImeMetricsSettleDelay = Duration(milliseconds: 120);

/// Coalesces Android's frame-by-frame IME metrics into one settled callback.
///
/// iOS continues to receive callbacks immediately. Android sends viewport
/// metrics throughout the keyboard animation; doing list realignment for each
/// delivery competes with the IME transition and can drop frames.
class ImeMetricsSettleObserver with WidgetsBindingObserver {
  /// Runs after Android metrics remain quiet for [androidSettleDelay] and a
  /// frame has applied them, so the inherited [MediaQuery] agrees with the
  /// view, or immediately for each metrics change on other platforms.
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

  /// Creates an observer that coalesces Android IME metric updates.
  ImeMetricsSettleObserver({
    required this.onMetricsSettled,
    this.onAndroidImeDropping,
    this.view,
    this.androidSettleDelay = androidImeMetricsSettleDelay,
  }) : _lastInset = view?.viewInsets.bottom;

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
    _unapplied = true;
    WidgetsBinding.instance.addPostFrameCallback((_) => _unapplied = false);
    _androidTimer?.cancel();
    _androidTimer = Timer(androidSettleDelay, () {
      _dropping = false;
      if (!_unapplied) return onMetricsSettled();
      WidgetsBinding.instance.endOfFrame.then((_) {
        if (!_disposed) onMetricsSettled();
      });
    });
  }

  /// Cancels any pending Android metrics-settlement callback.
  void dispose() {
    _disposed = true;
    _androidTimer?.cancel();
    _androidTimer = null;
  }
}
