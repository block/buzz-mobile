import '../../../shared/mentions/mention_tags.dart';

/// Whether [tags] alone earn attention: the message mentions the viewer.
/// [returnedAsMention] says the relay returned it through its mentions
/// filter, which also returns a message that names only a group the viewer
/// is in. A reply also sent to the channel earns attention only in one of
/// the viewer's threads, which tags cannot tell (see [isInViewerThread]).
bool isHighPriorityEvent(
  List<List<String>> tags,
  String currentPubkey, {
  bool returnedAsMention = false,
}) => returnedAsMention || tagsAddress(tags, currentPubkey);
