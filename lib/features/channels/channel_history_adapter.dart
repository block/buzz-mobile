import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../../shared/channels/channel_history_source.dart';
import 'channel_messages_provider.dart';

/// Watches [channelMessagesProvider] so the caller shares the channel's
/// existing history and live subscription. The first watcher can start the
/// channel's normal requests.
ChannelHistory watchChannelMessagesHistory(Ref ref, String channelId) {
  // The channel's messages start over when this changes.
  final owner = ref.watch(channelTimelineSnapshotProvider(channelId));
  final provider = channelMessagesProvider(channelId);
  final messages = ref.watch(provider);
  final channel = ref.read(provider.notifier);
  return (
    owner: owner,
    events: messages.value ?? const [],
    reading: messages.isLoading || channel.isCatchingUp,
    loaded: channel.hasLoadedHistory,
    failed: messages.hasError || channel.historyRefreshFailed,
    denied: channel.isAccessDenied,
    liveResumes: channel.liveResumes,
    editEvidence: channel.editEvidence,
  );
}

/// [RetryChannelHistory] over [channelMessagesProvider], as the channel
/// page's own Retry reloads it.
///
/// - [ChannelHistoryRetry.alreadyReading]: a history request is in progress,
///   so no reload is scheduled.
/// - [ChannelHistoryRetry.scheduledWhileRefused]: a reload is scheduled, and
///   the channel was refused access at the call. The caller keeps showing
///   the refusal until a read succeeds.
/// - [ChannelHistoryRetry.scheduled]: a reload is scheduled.
ChannelHistoryRetry retryChannelMessagesHistory(Ref ref, String channelId) {
  final provider = channelMessagesProvider(channelId);
  final channel = ref.read(provider.notifier);
  if (ref.read(provider).isLoading || channel.isCatchingUp) {
    return ChannelHistoryRetry.alreadyReading;
  }
  // Capture the current refusal for the caller before scheduling the reload.
  final refused = channel.isAccessDenied;
  ref.invalidate(provider);
  return refused
      ? ChannelHistoryRetry.scheduledWhileRefused
      : ChannelHistoryRetry.scheduled;
}
