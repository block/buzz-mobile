/// The phone's activity frontier reads ordinary posts only. A relay
/// timeline mark also reads older mentions, even on separate cards.
bool recapCoversTimeline(
  Map<String, int> displayed,
  int through,
  Iterable<MapEntry<String, int>> unread,
) => unread.every((e) => e.value > through || displayed.containsKey(e.key));
