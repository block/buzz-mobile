import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../../shared/channels/channel_history_source.dart';
import 'channel_messages_provider.dart';

/// [WatchChannelHistory] over [channelMessagesProvider], whose notifier
/// keeps the subscription, the reconnects, the channel window and its
/// fallback. This reports what that notifier holds and adds no request.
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
  );
}

/// [RetryChannelHistory] over [channelMessagesProvider]: builds it again,
/// as the channel page's own Retry does, unless a request for its history
/// is running.
bool retryChannelMessagesHistory(Ref ref, String channelId) {
  final provider = channelMessagesProvider(channelId);
  final channel = ref.read(provider.notifier);
  if (ref.read(provider).isLoading || channel.isCatchingUp) return false;
  ref.invalidate(provider);
  return true;
}
