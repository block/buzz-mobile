part of '../timeline_message.dart';

/// Only top-level titles and relays need summaries in a flat Solo chat.
/// Walk down from those roots instead of walking up from every reply. Each
/// message has one parent, so the trees are disjoint even with late parents.
/// Removing each child list when visited also bounds work on malformed input.
Map<String, _DescendantStats> _soloDescendantStats(
  List<TimelineMessage> messages,
) {
  if (!messages.any((message) => message.minimized != null)) return const {};
  final children = <String, List<int>>{};
  for (final (index, message) in messages.indexed) {
    if (message.parentId case final parent?) {
      (children[parent] ??= []).add(index);
    }
  }

  const maxParticipants = 3;
  final result = <String, _DescendantStats>{};
  for (final root in messages) {
    if (root.minimized == null) continue;
    final pending = children.remove(root.id);
    if (pending == null) continue;
    final stats = result[root.id] = _DescendantStats();
    final recent = <({String author, int time, int index})>[];
    while (pending.isNotEmpty) {
      final index = pending.removeLast();
      final reply = messages[index];
      if (children.remove(reply.id) case final nested?) pending.addAll(nested);
      stats.descendantCount++;

      // Keep only the three newest distinct authors. Match the timestamp
      // and input-order tie break of _buildDescendantStats without a sort.
      final author = reply.pubkey.toLowerCase();
      final time = reply.createdAt;
      final previous = recent.indexWhere((item) => item.author == author);
      var position = recent.indexWhere(
        (item) => time > item.time || (time == item.time && index > item.index),
      );
      if (position < 0) position = recent.length;
      if (position == maxParticipants ||
          (previous >= 0 && previous < position)) {
        continue;
      }
      if (previous >= 0) recent.removeAt(previous);
      recent.insert(position, (author: author, time: time, index: index));
      if (recent.length > maxParticipants) recent.removeLast();
    }
    stats.lastReplyAt = recent.first.time;
    stats.recentParticipantsNewestFirst.addAll(
      recent.map((item) => item.author),
    );
  }
  return result;
}
