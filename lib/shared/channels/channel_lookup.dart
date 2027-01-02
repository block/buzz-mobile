import 'package:flutter/widgets.dart';

/// A channel lookup owns the root navigator through its destination push.
/// Recovery sheets must not cover the barrier or race that push.
abstract final class ChannelLookup {
  static final _active = Expando<Future<void>>();

  static Future<void>? active(NavigatorState navigator) => _active[navigator];

  static void track(NavigatorState navigator, Future<void> resolved) {
    // The dispatcher pushes in the continuation of resolveChannelToOpen,
    // after the lookup has removed its barrier and completed [resolved].
    _active[navigator] = resolved
        .then((_) => WidgetsBinding.instance.endOfFrame)
        .whenComplete(() {
          _active[navigator] = null;
        });
  }

  static Future<void> waitForNavigation(NavigatorState navigator) async {
    while (navigator.mounted) {
      final pending = active(navigator);
      if (pending == null) return;
      await pending;
    }
  }
}
