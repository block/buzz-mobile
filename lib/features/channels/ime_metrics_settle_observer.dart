import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

/// How long Android viewport metrics must stay quiet before layout correction.
const androidImeMetricsSettleDelay = Duration(milliseconds: 120);

/// Coalesces Android's frame-by-frame IME metrics into one settled callback.
///
/// iOS continues to receive callbacks immediately. Android sends viewport
/// metrics throughout the keyboard animation; doing list realignment for each
/// delivery competes with the IME transition and can drop frames.
///
/// Android observers share one quiet timer, so the page and its composer
/// settle in the same turn and can land their layout change together.
class ImeMetricsSettleObserver with WidgetsBindingObserver {
  /// Runs after Android metrics remain quiet for
  /// [androidImeMetricsSettleDelay], or immediately for each metrics change on
  /// other platforms.
  final VoidCallback onMetricsSettled;

  /// Creates an observer that coalesces Android IME metric updates. One made
  /// while metrics are settling joins that settle.
  ImeMetricsSettleObserver({required this.onMetricsSettled}) {
    if (isSettling) _pending.add(this);
  }

  static final _pending = <ImeMetricsSettleObserver>{};
  static Timer? _timer;

  /// Whether Android viewport metrics are still changing.
  static bool get isSettling => _timer?.isActive ?? false;

  @override
  void didChangeMetrics() {
    if (defaultTargetPlatform != TargetPlatform.android) {
      onMetricsSettled();
      return;
    }
    _pending.add(this);
    _timer?.cancel();
    _timer = Timer(androidImeMetricsSettleDelay, () {
      final settled = _pending.toList();
      _pending.clear();
      for (final observer in settled) {
        observer.onMetricsSettled();
      }
    });
  }

  /// Cancels any pending Android metrics-settlement callback.
  void dispose() {
    _pending.remove(this);
    if (_pending.isEmpty) _timer?.cancel();
  }
}
