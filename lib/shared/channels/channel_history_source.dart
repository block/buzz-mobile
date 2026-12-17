import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../relay/nostr_models.dart';

/// The events and read state for one channel, for features that render
/// channel content outside its timeline.
///
/// - `owner` identifies the current history for this channel. Discard
///   retained events when its identity changes, such as after an account,
///   community or relay change.
/// - `events` contains the events the channel has available, including live
///   updates and events such as edits and deletions.
/// - `reading` means a history request is in progress.
/// - `loaded` means the channel has loaded history for this owner.
/// - `failed` means the channel reports a history error and may still have
///   events available.
/// - `denied` means the relay has refused access to the channel.
typedef ChannelHistory = ({
  Object owner,
  List<NostrEvent> events,
  bool reading,
  bool loaded,
  bool failed,
  bool denied,
});

/// Watches the [ChannelHistory] of [channelId] through [ref], so the
/// provider is built again when the history changes. The caller shares the
/// channel's existing history and live subscription. The first watcher can
/// start the channel's normal requests.
typedef WatchChannelHistory =
    ChannelHistory Function(Ref ref, String channelId);

/// What a [RetryChannelHistory] call did.
enum ChannelHistoryRetry {
  /// A history request was already in progress. No reload was scheduled.
  alreadyReading,

  /// A reload was scheduled while the relay's refusal of access stood. The
  /// caller keeps showing the refusal until a read succeeds.
  startedWhileRefused,

  /// A reload was scheduled, with no refusal standing.
  started,
}

/// Asks for the history of [channelId] to be loaded again and returns what
/// that did: see [ChannelHistoryRetry]. The refusal reported is the
/// channel's state at the call, before the reload clears it.
typedef RetryChannelHistory =
    ChannelHistoryRetry Function(Ref ref, String channelId);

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
