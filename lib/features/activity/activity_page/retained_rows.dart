part of '../activity_page.dart';

enum _ReadAction { swipe, menu }

/// A selection is held until the next tap. Explicit reads leave immediately.
typedef _HeldActivity = ({InboxItem item, _ReadAction? action});

Map<InboxItem, _HeldActivity> _retainActivityRows(
  Map<String, _HeldActivity> opened,
  List<InboxItem> visibleItems,
  Map<String, Channel> channelById,
  ChannelsNotifier directory,
) {
  if (opened.isEmpty) return const {};
  // Never retain the preview of a message known to have been deleted.
  opened.removeWhere(
    (_, held) => held.item.groupItems.any(
      (event) =>
          directory.isUnreadDeleted(event.id, channelId: event.channelId),
    ),
  );
  // Prefer current content when an unread group merges into history.
  final live = {
    for (final row in visibleItems)
      for (final event in row.groupItems) event.id: row,
  };
  final retained = <InboxItem, _HeldActivity>{};
  for (final entry in opened.entries) {
    final original = entry.value.item;
    if (!channelById.containsKey(original.item.channelId)) continue;
    final row = live[entry.key] ?? live[original.id] ?? original;
    if (retained.containsKey(row)) continue;
    retained[row] = entry.value;
    if (!live.containsKey(row.id)) visibleItems.add(row);
  }
  if (retained.isNotEmpty) {
    int timestamp(InboxItem row) =>
        (retained[row]?.item ?? row).latestActivityAt;
    visibleItems.sort((a, b) => timestamp(b).compareTo(timestamp(a)));
  }
  return retained;
}
