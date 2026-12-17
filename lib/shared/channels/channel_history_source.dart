import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../relay/nostr_models.dart';

/// A channel's messages as its own read of its history holds them now, for
/// a feature that shows them outside the channel's timeline.
///
/// - `owner` is one object per account and community. A new one means the
///   history started over: nothing read under the old one belongs to it.
/// - `events` are the channel's messages, empty until some are loaded.
/// - `reading` says a read is running: the first, or one that catches up
///   after a reconnect.
/// - `loaded` says a read has given the channel's history.
/// - `failed` says the last read to finish failed.
/// - `denied` says the relay refused access to the channel.
typedef ChannelHistory = ({
  Object owner,
  List<NostrEvent> events,
  bool reading,
  bool loaded,
  bool failed,
  bool denied,
});

/// Watches the [ChannelHistory] of [channelId] through [ref], so the
/// provider is built again when the history changes. Watching can start the
/// channel's history request and its live subscription, which every watcher
/// of the channel shares.
typedef WatchChannelHistory =
    ChannelHistory Function(Ref ref, String channelId);

/// Requests the history of [channelId] again. Returns whether a read
/// started: none does while one is already running.
typedef RetryChannelHistory = bool Function(Ref ref, String channelId);

/// The app binds the channels feature's history at the composition root.
final watchChannelHistoryProvider = Provider<WatchChannelHistory>(
  (ref) =>
      (_, _) => throw StateError('No channel history source is bound.'),
);

/// The app binds the channels feature's retry at the composition root.
final retryChannelHistoryProvider = Provider<RetryChannelHistory>(
  (ref) =>
      (_, _) => throw StateError('No channel history source is bound.'),
);
