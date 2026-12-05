import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_hooks/flutter_hooks.dart';

/// The current time, rebuilding the widget at the start of each local minute,
/// for labels that change with the time and nothing else.
DateTime useMinuteClock() => _useClockUntil(
  (now) => DateTime(now.year, now.month, now.day, now.hour, now.minute + 1),
);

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
    final timer = Timer(at.difference(now), () => ticks.value++);
    return timer.cancel;
  }, [at, ticks.value]);
  return now;
}
