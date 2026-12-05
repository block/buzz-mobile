import '../relay/nostr_models.dart';
import '../relay/channel_event_order.dart';

/// Merges events by ID in thread order. The second input wins at duplicate IDs.
List<NostrEvent> mergeThreadEvents(
  Iterable<NostrEvent> first,
  Iterable<NostrEvent> second,
) {
  final byId = <String, NostrEvent>{};
  for (final event in [...first, ...second]) {
    byId[event.id] = event;
  }
  return byId.values.toList()..sort(compareThreadRepliesChronologically);
}
