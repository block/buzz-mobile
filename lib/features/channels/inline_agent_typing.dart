import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../../shared/mentions/agent_identity_provider.dart';
import '../../shared/profile/user_cache_provider.dart';
import '../../shared/theme/theme.dart';
import '../../shared/widgets/avatar_image.dart';
import 'agent_typing_bubble.dart';
import 'channel_identity_names_provider.dart';
import 'channel_typing_provider.dart';
import 'date_formatters.dart';
import 'message_author_visibility.dart';
import 'timeline_message.dart';
import 'typing_avatar_cluster.dart';

/// How long a typing event keeps its [TypingEntry] alive, as
/// `ChannelTypingNotifier` sets it. An entry's expiry less this is when its
/// author last typed.
const _typingTtlMs = 8000;

/// Whether the typing row under [above] belongs to that message's group.
///
/// True when one author is typing, they wrote [above], and a message sent
/// when they last typed would group with it under the lists' rule: no
/// attachment, the same local day and at most 300 seconds later.
bool typingJoinsMessageGroup(TimelineMessage above, List<TypingEntry> entries) {
  if (entries.isEmpty || above.isSystem || above.hasAttachments) return false;
  final author = above.pubkey.toLowerCase();
  var lastTypedAt = 0;
  for (final entry in entries) {
    if (entry.pubkey.toLowerCase() != author) return false;
    final typedAt = (entry.expiresAtMs - _typingTtlMs) ~/ 1000;
    if (typedAt > lastTypedAt) lastTypedAt = typedAt;
  }
  return isSameDay(above.createdAt, lastTypedAt) &&
      lastTypedAt - above.createdAt <= 300;
}

/// One pending reply, shared by everyone currently typing.
class InlineAgentTyping extends ConsumerWidget {
  const InlineAgentTyping({
    super.key,
    required this.channelId,
    required this.entries,
    this.previewAvatars = const {},
    this.knownAgents = const {},
    this.joined = false,
    this.viewerPubkey,
  });
  final String channelId;
  final List<TypingEntry> entries;
  final Map<String, Widget> previewAvatars;

  /// Draws the row as the last row of the message group above it, as
  /// [typingJoinsMessageGroup] decides: no name line, no gap above, and the
  /// group's avatar. The message above gives its own avatar up.
  final bool joined;

  /// The viewer. A joined row hides its avatar where the viewer's messages
  /// from this author do; see [showMessageAuthorName].
  final String? viewerPubkey;

  /// Lowercase pubkeys known to be agents, such as the user's own.
  final Set<String> knownAgents;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final keys = entries.map((entry) => entry.pubkey.toLowerCase()).toSet();
    if (keys.isEmpty) return const SizedBox.shrink();
    // Bound profile resolution and avatar construction independently of fanout.
    final visibleKeys = keys.take(keys.length > 4 ? 3 : 4).toList();
    final profiles = ref.watch(userCacheProvider);
    final bots = ref.watch(agentMentionPubkeysProvider(channelId));
    final labels = watchChannelIdentityLabels(
      ref,
      channelId,
      visibleKeys.where((key) => !previewAvatars.containsKey(key)),
    );
    final name = previewAvatars.containsKey(visibleKeys.first)
        ? 'Demo agent'
        : labels[visibleKeys.first] ?? 'Someone';
    final title = keys.length == 1
        ? name
        : '$name and ${keys.length - 1} ${keys.length == 2 ? 'other' : 'others'}';
    final showAvatars =
        !joined ||
        showMessageAuthorName(ref, channelId, visibleKeys.first, viewerPubkey);
    return Semantics(
      liveRegion: true,
      label: '$title ${keys.length == 1 ? 'is' : 'are'} typing',
      child: ExcludeSemantics(
        child: Padding(
          padding: EdgeInsets.only(top: joined ? 0 : Grid.xs, bottom: Grid.xxs),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              if (showAvatars) ...[
                TypingAvatarCluster(
                  count: keys.length,
                  avatars: {
                    for (final key in visibleKeys)
                      key:
                          previewAvatars[key] ??
                          AvatarImage(
                            key: ValueKey('inline-agent-typing-$key'),
                            imageUrl:
                                (profiles[key] ??
                                        ref
                                            .read(userCacheProvider.notifier)
                                            .get(key))
                                    ?.avatarUrl,
                            radius: messageAvatarSize / 2,
                            isAgent:
                                knownAgents.contains(key) ||
                                bots.contains(key) ||
                                (profiles[key]?.isAgent ?? false),
                            backgroundColor: context.controlSurface,
                            fallback: Text(
                              profiles[key]?.initial ??
                                  key.substring(0, 1).toUpperCase(),
                              // The group's avatar, drawn as its rows draw it.
                              style: joined
                                  ? context.textTheme.labelMedium?.copyWith(
                                      color: context.colors.onPrimaryContainer,
                                      fontWeight: FontWeight.w600,
                                    )
                                  : null,
                            ),
                          ),
                  },
                ),
                const SizedBox(width: messageAvatarContentGap),
              ],
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (!joined) ...[
                      Padding(
                        padding: const EdgeInsets.only(left: Grid.xs),
                        child: Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: messageUsernameTextStyle.copyWith(
                            color: context.colors.onSurface,
                            fontSize: 13.1,
                            height: 17 / 13.1,
                          ),
                        ),
                      ),
                      const SizedBox(height: Grid.xxs),
                    ],
                    const AgentTypingBubble(),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
