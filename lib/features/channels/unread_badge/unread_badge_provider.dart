import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../../../shared/auth/auth.dart';
import '../../../shared/read_state/read_state_provider.dart';
import '../../activity/activity_provider.dart';
import '../../../shared/activity/feed_item.dart';
import '../../activity/inbox_unread_provider.dart';
import '../channel.dart';
import '../channel_mutes/channel_mutes_provider.dart';
import '../channel_mutes/channel_mutes_storage.dart';
import '../channels_provider.dart';
import '../channels_page/messages_activity.dart';

/// What the app icon should show. Pending leaves the existing icon alone.
enum UnreadBadge {
  pending,
  clear,
  unread;

  /// The platform badge value, or null while the unread state is unknown.
  int? get platformCount => switch (this) {
    UnreadBadge.pending => null,
    UnreadBadge.clear => 0,
    UnreadBadge.unread => 1,
  };
}

/// Activity unread state plus explicit channel and message mark-unread flags.
final unreadBadgeProvider = Provider<UnreadBadge>((ref) {
  // Signed out clears without starting community-scoped providers.
  final auth = ref.watch(authProvider);
  final status = auth.isLoading ? null : auth.asData?.value.status;
  if (status == AuthStatus.unauthenticated) return UnreadBadge.clear;
  if (status != AuthStatus.authenticated) return UnreadBadge.pending;

  final channelsAsync = ref.watch(channelsProvider);
  final channels = channelsAsync.isLoading ? null : channelsAsync.asData?.value;
  final feed = ref.watch(activityProvider.select(_feedState));
  final inbox = ref.watch(inboxUnreadProvider);
  final readState = ref.watch(readStateProvider);
  final mutes = ref.watch(channelMutesProvider.select((m) => m.store));
  // The current community's channels and read state must be known first:
  // until then a value can still belong to the previous community.
  if (channels == null || inbox == InboxUnread.pending) {
    return UnreadBadge.pending;
  }
  // Known unread sets the icon even when an Activity source failed. Missing
  // data only holds back a clear.
  if (hasForcedUnreadChannel(
    channels,
    readState,
    mutes,
    // Only a muted channel's flag starts the Messages scan behind this.
    shownWhileMuted: (id) => ref.watch(
      messagesActivityTargetsProvider.select((t) => t.containsKey(id)),
    ),
  )) {
    return UnreadBadge.unread;
  }
  // A loading feed can still hold the previous community's rows, so only
  // the events the channel list received count until it loads.
  if (feed == _FeedState.unknown) {
    return ref.watch(observedInboxUnreadProvider) == InboxUnread.unread
        ? UnreadBadge.unread
        : UnreadBadge.pending;
  }
  if (inbox == InboxUnread.unread) return UnreadBadge.unread;
  return feed == _FeedState.complete ? UnreadBadge.clear : UnreadBadge.pending;
});

enum _FeedState { unknown, partial, complete }

/// Whether Activity has loaded, and whether every one of its sources did.
_FeedState _feedState(AsyncValue<HomeFeedResponse> feed) {
  final value = feed.isLoading ? null : feed.asData?.value;
  if (value == null) return _FeedState.unknown;
  return value.complete ? _FeedState.complete : _FeedState.partial;
}

/// Whether a member, non-archived channel has a channel or message unread
/// flag. The relay holds a muted channel's flag until it is unmuted, so a
/// muted channel's flag counts only while Messages still shows the chat
/// ([shownWhileMuted]: a mention or reply to you, such as a flagged mention).
bool hasForcedUnreadChannel(
  Iterable<Channel> channels,
  ReadStateState readState,
  ChannelMuteStore mutes, {
  required bool Function(String channelId) shownWhileMuted,
}) {
  final forced = readState.locallyForcedChannelIds;
  if (forced.isEmpty) return false;
  return channels.any(
    (channel) =>
        channel.isMember &&
        !channel.isArchived &&
        forced.contains(channel.id) &&
        (mutes.channels[channel.id]?.muted != true ||
            shownWhileMuted(channel.id)),
  );
}
