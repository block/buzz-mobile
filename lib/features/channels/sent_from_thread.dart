import 'package:flutter/material.dart';

import '../../shared/theme/theme.dart';
import 'timeline_message.dart';

final _eventIdPattern = RegExp(r'^[0-9a-fA-F]{64}$');

/// The `buzz:sent-from-thread` marker on a top-level copy of a thread reply
/// ("Send to channel" on desktop).
@immutable
class SentFromThread {
  const SentFromThread({required this.rootId, this.label});

  /// Event ID of the thread the reply was copied from, lowercased.
  final String rootId;

  /// Optional excerpt of the original reply.
  final String? label;
}

/// Reads `["buzz:sent-from-thread", <root id>, <optional label>]` from [tags].
///
/// Returns null unless the root is a 64-character hex event ID, like desktop's
/// parser in `relay/fold.ts`.
SentFromThread? parseSentFromThread(List<List<String>> tags) {
  for (final tag in tags) {
    if (tag.length < 2 || tag.first != 'buzz:sent-from-thread') continue;
    final rootId = tag[1].trim();
    if (!_eventIdPattern.hasMatch(rootId)) return null;
    final label = tag.length > 2 ? tag[2].trim() : '';
    return SentFromThread(
      rootId: rootId.toLowerCase(),
      label: label.isEmpty ? null : label,
    );
  }
  return null;
}

/// The original thread head a copy of a thread reply should redirect to, or
/// null when [message] should keep its own thread.
///
/// Mirrors desktop's `MessageRow`: only a top-level copy that has no replies of
/// its own redirects, so replies stay in the original conversation. Once the
/// copy has replies, or the original root is not among [allMessages], the copy
/// opens its own thread.
TimelineMessage? sentFromThreadOriginal(
  TimelineMessage message,
  List<TimelineMessage> allMessages, {
  required bool hasReplies,
}) {
  if (hasReplies || message.isSystem) return null;
  if (message.parentId != null || message.rootId != null) return null;
  final sentFrom = parseSentFromThread(message.tags);
  if (sentFrom == null || sentFrom.rootId == message.id.toLowerCase()) {
    return null;
  }
  for (final candidate in allMessages) {
    if (candidate.id.toLowerCase() != sentFrom.rootId) continue;
    // A thread head is always a top-level message.
    if (candidate.isSystem ||
        candidate.parentId != null ||
        candidate.rootId != null) {
      return null;
    }
    return candidate;
  }
  return null;
}

/// The head to open when replying to [message]: the original thread for a
/// reply-less copy, otherwise [message] itself. See [sentFromThreadOriginal].
TimelineMessage replyThreadHead(
  TimelineMessage message,
  List<TimelineMessage> allMessages, {
  required bool hasReplies,
}) =>
    sentFromThreadOriginal(message, allMessages, hasReplies: hasReplies) ??
    message;

/// Small "Sent from thread" link under a copy; tapping opens the original.
class SentFromThreadLink extends StatelessWidget {
  const SentFromThreadLink({
    super.key,
    required this.label,
    required this.onTap,
  });

  final String? label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final excerpt = label;
    final text = excerpt == null
        ? 'Sent from thread'
        : 'Sent from thread: $excerpt';
    return Semantics(
      button: true,
      label: text,
      excludeSemantics: true,
      onTap: onTap,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(Radii.container),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 32),
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: Grid.xxs,
              vertical: Grid.half,
            ),
            child: Text(
              text,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12,
                color: context.tertiaryTextColor,
                decoration: TextDecoration.underline,
                decorationColor: context.tertiaryTextColor,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
