import 'package:flutter/foundation.dart';

import '../../../shared/relay/relay.dart';
import '../message_content/preview_text.dart';
import '../message_media.dart';

typedef RelayClaim = ({String agent, String? source});
final _key = RegExp(r'^[0-9a-f]{64}$');

List<String>? _single(List<List<String>> tags, String name) {
  List<String>? found;
  for (final tag in tags) {
    if (tag.firstOrNull != name) continue;
    if (found != null) return null;
    found = tag;
  }
  return found;
}

/// Null means no decision, including a repeated or malformed claim.
bool? titleDecision(NostrEvent event) {
  final tag = _single(event.tags, 'thread-title');
  if (tag == null || tag.length != 2) return null;
  return switch (tag[1]) {
    '1' => true,
    '0' => false,
    _ => null,
  };
}

/// The timeline must check the agent's signed profile before using this.
RelayClaim? relayedFromClaim(NostrEvent event) {
  if (event.kind != EventKind.streamMessage) return null;
  final tag = _single(event.tags, 'relayed-from');
  if (tag == null ||
      tag.length < 2 ||
      !_key.hasMatch(tag[1]) ||
      tag[1] == event.pubkey.toLowerCase()) {
    return null;
  }
  return (
    agent: tag[1],
    source: tag.length > 2 && tag[2].isNotEmpty ? tag[2] : null,
  );
}

String? relayNotice(String original) {
  final end = original.indexOf('\n\n');
  return end > 0 ? original.substring(0, end) : null;
}

final _mention = RegExp(r'\[((?:\\.|[^\[\]\\])*)\]\(nostr:[^)\s]+\)');
String _labels(String value) => value.replaceAllMapped(
  _mention,
  (m) => m[1]!.replaceAllMapped(RegExp(r'\\(.)'), (escape) => escape[1]!),
);

String withoutRelayNotice(String content, String? notice) {
  if (notice == null || notice.isEmpty) return content;
  final end = content.indexOf('\n\n');
  final first = end < 0 ? content : content.substring(0, end);
  if (first != notice && _labels(first) != _labels(notice)) return content;
  return end < 0
      ? ''
      : content.substring(end).replaceFirst(RegExp(r'^\s*\n'), '');
}

/// Only the preview is laid out on the timeline. Keep the unabridged body
/// and attachment metadata for the sheet.
class MinimizedContent {
  MinimizedContent(this.body, this.tags, this.relay, this.original);
  // The formatter also serves Home actions and off-screen rows. Only a
  // rendered mark or sheet item needs a preview. Reuse it on rebuild.
  late final _Preview _preview = _parsePreview(body, tags);
  late final Set<String> linkedKeys = {
    for (final piece in _preview.pieces)
      if (piece is PreviewMention) piece.pubkey,
  };
  late final String title = _title(_preview, const {});
  String titleWithLabels(Map<String, String> labels) =>
      labels.isEmpty ? title : _title(_preview, labels);

  // Empty Markdown blocks (rules, fence delimiters) and malformed file
  // tags cannot supply a title. Stop at the first visible line, without
  // parsing inline content or building any preview pieces.
  late final bool hasTitle = _hasTitle(body, tags);
  final String body;
  final List<List<String>> tags;
  final RelayClaim? relay;
  // Quiet conversation rules use the signed sender, audience and relay
  // claim even when a later edit supplies the displayed text.
  final NostrEvent original;
}

MinimizedContent? minimizedContent(
  NostrEvent original, {
  required bool? editedTitle,
  required NostrEvent? edit,
  required String author,
  required NostrEvent? attachmentEdit,
}) {
  if (original.kind != EventKind.streamMessage) return null;
  var relayTag = false;
  var agents = false;
  var details = false;
  var titleTag = false;
  for (final tag in original.tags) {
    if (tag.isEmpty) continue;
    switch (tag.first) {
      case 'thread-title':
        titleTag = true;
      case 'relayed-from':
        relayTag = true;
      case 'audience':
        agents |= tag.elementAtOrNull(1) == 'agents';
        details |= tag.elementAtOrNull(1) == 'details';
      case 'buzz:forward' ||
          'buzz:sent-from-thread' ||
          'buzz:workflow' ||
          'buzz:workflow-owner' ||
          'plugin-request' ||
          'message-data':
        return null;
    }
  }
  if (!relayTag &&
      !(editedTitle ?? (titleTag && titleDecision(original) == true))) {
    return null;
  }
  if (original.threadReference.parentId != null) return null;
  final relay = relayTag ? relayedFromClaim(original) : null;
  if (relayTag &&
      (relay == null ||
          agents ||
          author.toLowerCase() != original.pubkey.toLowerCase())) {
    return null;
  }
  if (!relayTag && details) return null;
  final content = edit?.content ?? original.content;
  final body = relay == null
      ? content
      : withoutRelayNotice(content, relayNotice(original.content));
  final media = attachmentEdit ?? original;
  final tags = edit == null || identical(edit, media)
      ? media.tags
      : [
          ...edit.tags,
          for (final tag in media.tags)
            if (tag.firstOrNull == 'imeta') tag,
        ];
  if (body.trim().isEmpty && !tags.any((t) => t.firstOrNull == 'imeta')) {
    return null;
  }
  return MinimizedContent(body, tags, relay, original);
}

String _short(String value) {
  final normalized = value
      .replaceAll(RegExp(r'[\s\p{Cc}\p{Bidi_Control}]+', unicode: true), ' ')
      .trim();
  final points = normalized.runes.take(281).toList();
  return points.length > 280
      ? '${String.fromCharCodes(points.take(279))}…'
      : normalized;
}

// A leading number can be an ordered list marker.
final _startsWithText = RegExp(r'^\p{L}', unicode: true);
const _titleLines = 32;

bool _hasTitle(String body, List<List<String>> tags) {
  if (_startsWithText.hasMatch(body)) return true;
  final source = String.fromCharCodes(body.runes.take(2048));
  return hasMessagePreviewText(source, maxLines: _titleLines) ||
      tags.any(
        (t) =>
            t.firstOrNull == 'imeta' &&
            t.skip(1).any((part) => part.startsWith('url ') && part.length > 4),
      );
}

@visibleForTesting
VoidCallback? debugOnMinimizedPreview;

typedef _Preview = ({List<PreviewPiece> pieces, Map<String, ImetaEntry> media});

_Preview _parsePreview(String body, List<List<String>> tags) {
  assert(() {
    debugOnMinimizedPreview?.call();
    return true;
  }());
  final media = parseImetaTags(tags);
  // Bound inline scanning independently of the size of the signed post.
  final preview = String.fromCharCodes(
    body.runes.take(2048),
  ).replaceAll(RegExp(r'\|\|.*?(?:\|\||$)', dotAll: true), '[Spoiler]');
  return (
    pieces: messagePreviewPieces(
      preview,
      maxLines: _titleLines,
      imetaByUrl: media,
    ),
    media: media,
  );
}

String _title(_Preview preview, Map<String, String> labels) {
  final (:pieces, :media) = preview;
  final text = _short(
    pieces
        .map(
          (piece) => switch (piece) {
            PreviewText(:final text) => text,
            PreviewLink(:final label) => label,
            PreviewMention(:final pubkey, :final label) =>
              labels[pubkey] ?? label,
            PreviewChannel(:final name) => '#$name',
            PreviewEmoji(:final shortcode) => shortcode,
            PreviewMessageLink() => 'Message',
            PreviewMedia(:final kind) => media.isEmpty ? kind.name : '',
          },
        )
        .join(),
  );
  if (text.isNotEmpty) return text;
  // Inline delimiters can conceal a control-only label until rendering.
  if (media.isEmpty) return 'Message';
  String noun(ImetaEntry file) =>
      switch (classifyMediaUrl(file.url, imeta: file)) {
        MessageMediaKind.image => 'image',
        MessageMediaKind.video => 'video',
        MessageMediaKind.audio
            when file.filename?.startsWith('voice-note-') == true =>
          'voice note',
        _ => 'attachment',
      };
  final first = media.values.first;
  final kind = noun(first);
  if (media.length == 1) {
    final name = _short(first.filename ?? '');
    if (kind != 'voice note' && name.isNotEmpty) return name;
    return kind[0].toUpperCase() + kind.substring(1);
  }
  final common = media.values.every((file) => noun(file) == kind)
      ? kind
      : 'attachment';
  return '${media.length} ${common}s';
}
