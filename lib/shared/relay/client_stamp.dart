import 'package:uuid/uuid.dart';

/// The time and tags for a message the user wrote in this app.
///
/// Matching Buzz desktop's outbox, a message carries a fresh `client-id` UUID
/// and the `ms` offset that orders same-second messages
/// (see `channelEventMilliseconds`). Pass [createdAt] as the event's
/// `created_at` so the two agree.
class ClientStamp {
  ClientStamp._(this.createdAt, this.tags);

  factory ClientStamp.now([DateTime? at]) {
    final ms = (at ?? DateTime.now()).millisecondsSinceEpoch;
    return ClientStamp._(ms ~/ 1000, [
      ['client-id', const Uuid().v4()],
      ['ms', '${ms % 1000}'],
    ]);
  }

  /// [tags] with each stamp tag they don't already carry appended, so a
  /// caller's own `client-id` (such as an outbox row id) is kept.
  List<List<String>> fill(List<List<String>> tags) => [
    ...tags,
    for (final tag in this.tags)
      if (!tags.any((existing) => existing.isNotEmpty && existing[0] == tag[0]))
        tag,
  ];

  /// Whether [tag] is one of the tags a stamp adds.
  static bool isStampTag(List<String> tag) =>
      tag.isNotEmpty && (tag[0] == 'client-id' || tag[0] == 'ms');

  /// Unix seconds.
  final int createdAt;

  final List<List<String>> tags;
}
