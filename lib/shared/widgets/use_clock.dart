import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_hooks/flutter_hooks.dart';

/// The current time, rebuilding the widget at the start of each minute, for
/// labels that change with the time and nothing else.
DateTime useMinuteClock() =>
    _useClockUntil((now) => now.add(_untilNextMinute(now)));

/// Today's local date, rebuilding the widget at local midnight, for Today and
/// Yesterday labels.
DateTime useToday() => DateUtils.dateOnly(
  _useClockUntil((now) => DateTime(now.year, now.month, now.day + 1)),
);

DateTime _useClockUntil(DateTime Function(DateTime now) next) {
  final now = clock.now();
  final at = next(now);
  final ticks = useState(0);
  useEffect(() {
    final timer = Timer(clockDelay(now, at), () => ticks.value++);
    // Timers stop while the device sleeps, so check the boundary again on
    // resume, and rebuild only when it has moved.
    final lifecycle = AppLifecycleListener(
      onResume: () {
        if (next(clock.now()) != at) ticks.value++;
      },
    );
    return () {
      timer.cancel();
      lifecycle.dispose();
    };
  }, [at, ticks.value]);
  return now;
}

/// How long to wait from [now] until [at]. A local time that a daylight
/// saving change skips or repeats can resolve to the past; that waits for the
/// next minute instead of firing at once, again and again.
@visibleForTesting
Duration clockDelay(DateTime now, DateTime at) {
  final delay = at.difference(now);
  return delay > Duration.zero ? delay : _untilNextMinute(now);
}

Duration _untilNextMinute(DateTime now) => Duration(
  microseconds:
      Duration.microsecondsPerMinute -
      now.microsecondsSinceEpoch % Duration.microsecondsPerMinute,
);
