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

@visibleForTesting
VoidCallback? debugOnRelayNotice;

// A longer first paragraph may be real message text. Keep it intact.
// Allow two extra UTF-16 code units for the paragraph separator.
const _noticeLimit = 2048;
String _prefix(String text) =>
    text.length > _noticeLimit + 2 ? text.substring(0, _noticeLimit + 2) : text;

String? relayNotice(String original) {
  assert(() {
    debugOnRelayNotice?.call();
    return true;
  }());
  final end = _prefix(original).indexOf('\n\n');
  return end > 0 ? original.substring(0, end) : null;
}

// Consume escaped brackets even outside links. A failed match then never
// restarts at a bracket inside the label, or scans past another link.
final _mention = RegExp(r'\\.|\[((?:\\.|[^\[\]\\])*)\]\(nostr:[^)\s\[]+\)');
String _labels(String value) => value.replaceAllMapped(
  _mention,
  (m) =>
      m[1]?.replaceAllMapped(RegExp(r'\\(.)'), (escape) => escape[1]!) ?? m[0]!,
);

int _relayBodyStart(String content, String original) {
  final notice = relayNotice(original);
  if (notice == null) return 0;
  final prefix = _prefix(content);
  final end = prefix.indexOf('\n\n');
  if (end < 0 && content.length > _noticeLimit) return 0;
  final first = end < 0 ? prefix : prefix.substring(0, end);
  if (first != notice && _labels(first) != _labels(notice)) return 0;
  if (end < 0) return content.length;
  // Skip extra blank lines within the same budget, preserving indentation.
  return end + RegExp(r'^\s*\n').firstMatch(prefix.substring(end))!.end;
}

/// Only the preview is laid out on the timeline. Keep the unabridged body
/// and attachment metadata for the sheet.
class MinimizedContent {
  MinimizedContent(this._content, this.tags, this.relay, this.original);
  // The formatter also serves Home actions and off-screen rows. Only a
  // rendered mark or sheet item needs a preview. Reuse it on rebuild.
  late final _Preview _preview = _parsePreview(_sample, tags);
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
  late final bool hasTitle = _hasTitle(_sample, tags);
  final String _content;
  // The fold checks ownership before reading hasTitle. Don't copy an
  // arbitrarily long suffix until the reader expands this message.
  late final int _start = relay == null
      ? 0
      : _relayBodyStart(_content, original.content);
  // Each of the 2,048 preview code points uses at most two code units.
  late final String _sample = _start == 0
      ? _content
      : _content.substring(
          _start,
          (_start + 4096).clamp(_start, _content.length),
        );
  late final String body = _content.substring(_start);
  late final String bodyWithFiles = _bodyWithFiles(body, tags);
  final List<List<String>> tags;
  final RelayClaim? relay;
  // Quiet conversation rules use the signed sender, audience and relay
  // claim even when a later edit supplies the displayed text.
  final NostrEvent original;
}

MinimizedContent? minimizedContent(
  NostrEvent original, {
  required bool? editedTitle,
  required String content,
  required List<List<String>> tags,
  required String author,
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
  if (content.isEmpty && !tags.any((t) => t.firstOrNull == 'imeta')) {
    return null;
  }
  return MinimizedContent(content, tags, relay, original);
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

/// A file-only message or an edit can leave the attachment solely in imeta.
/// Feed it to the same renderer as an inline file.
String _bodyWithFiles(String body, List<List<String>> tags) {
  return [
    if (body.isNotEmpty) body,
    for (final file in parseImetaTags(tags).values)
      if (!body.contains(file.url) && _safeFileLink(file.url))
        '[${(file.filename ?? "Attachment").replaceAll(RegExp(r'[\[\]\\\r\n]'), ' ')}](${file.url})',
  ].join('\n\n');
}

bool _safeFileLink(String url) {
  if (RegExp(r'[\s()<>\[\]\\]').hasMatch(url)) return false;
  final uri = Uri.tryParse(url);
  return uri != null && uri.isScheme('https') && uri.host.isNotEmpty;
}
