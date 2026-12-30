import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:uuid/uuid.dart';

import 'draft_attachments.dart';
import '../mentions/bound_mentions.dart';
import '../mentions/mention_bindings.dart';
import '../relay/relay.dart';
import '../theme/theme_provider.dart';
import '../utils/string_utils.dart';

const _draftsPrefsKey = 'compose_drafts_v1';
const _maxDrafts = 50;

/// A picked mention saved with its draft: the exact key bound to the literal
/// `@Label` at `[start, end)` of the text. Position, not label, identifies
/// it, so two namesakes that both read `@Sam` keep their own recipients.
/// Display only in the chooser and chip; it grants no authority.
@immutable
class ComposeDraftMention {
  final int start;
  final int end;
  final String pubkey;

  /// Set on a binding migrated from a label-keyed record, until the channel
  /// roster has been read: the old send let a longer member name claim the
  /// occurrence (`@Sam Smith` over a picked `@Sam`), and the roster is not
  /// known where drafts are read.
  final bool legacy;

  /// Picked with `@.`: the message names this key without notifying it.
  final bool quiet;

  const ComposeDraftMention({
    required this.start,
    required this.end,
    required this.pubkey,
    this.legacy = false,
    this.quiet = false,
  });

  Map<String, dynamic> toJson() => {
    'start': start,
    'end': end,
    'pubkey': pubkey,
    if (legacy) 'legacy': true,
    if (quiet) 'quiet': true,
  };

  /// The mention [raw] describes inside [text], or null when it is not a
  /// well-formed, bound `@Label` ending at a name boundary.
  static ComposeDraftMention? fromJson(
    Object? raw,
    String text, {
    bool quiet = false,
  }) {
    if (raw is! Map<String, dynamic>) return null;
    final start = raw['start'];
    final end = raw['end'];
    final pubkey = raw['pubkey'];
    if (start is! int ||
        end is! int ||
        pubkey is! String ||
        !isHexPubkey(pubkey) ||
        start < 0 ||
        end <= start + 1 ||
        end > text.length ||
        text.codeUnitAt(start) != 0x40 /* @ */ ||
        !mentionEndsAtBoundary(text, end)) {
      return null;
    }
    return ComposeDraftMention(
      start: start,
      end: end,
      pubkey: pubkey.toLowerCase(),
      legacy: raw['legacy'] == true,
      quiet: quiet || raw['quiet'] == true,
    );
  }

  /// This binding with both ends mapped through [to].
  ComposeDraftMention _moved(int Function(int) to) => ComposeDraftMention(
    start: to(start),
    end: to(end),
    pubkey: pubkey,
    legacy: legacy,
    quiet: quiet,
  );

  @override
  bool operator ==(Object other) =>
      other is ComposeDraftMention &&
      other.start == start &&
      other.end == end &&
      other.pubkey == pubkey &&
      other.legacy == legacy &&
      other.quiet == quiet;

  @override
  int get hashCode => Object.hash(start, end, pubkey, legacy, quiet);

  @override
  String toString() =>
      'ComposeDraftMention($start, $end, $pubkey'
      '${legacy ? ', legacy' : ''}${quiet ? ', quiet' : ''})';
}

/// A locally persisted, unsent composer draft.
///
/// Mobile has no durable relay-backed draft store (desktop keeps drafts
/// locally too), so drafts are device-local by design: the inbox Drafts
/// filter reflects what this device's composer has in flight.
@immutable
class ComposeDraft {
  /// `<channelId>` for channel composers, `<channelId>:<threadHeadId>` for
  /// thread composers.
  final String key;
  String get editorKey =>
      composeDraftKey(channelId, threadHeadId: threadHeadId);
  // Stable across the move between the editor and a failed upload. Solo
  // journals this digest with its signed message to identify a later Retry.
  String get fingerprint => sha256
      .convert(
        utf8.encode(
          jsonEncode({
            ...toJson()..remove('solo_destination'),
            'key': editorKey,
            if (attachments.isNotEmpty)
              'attachments': [
                for (final item in attachments)
                  if (item.id != null) {'id': item.id} else item.toJson(),
              ],
          }),
        ),
      )
      .toString();
  bool get recovered => key.startsWith('upload:') && key != editorKey;

  ComposeDraft _at(
    String destination, {
    List<DraftAttachment>? media,
    String? solo,
  }) => ComposeDraft(
    key: destination,
    channelId: channelId,
    threadHeadId: threadHeadId,
    text: text,
    attachments: media ?? attachments,
    soloDestination: destination == editorKey ? null : solo ?? soloDestination,
    mentions: mentions,
    mentionsInvalid: mentionsInvalid,
    quietKeys: quietKeys,
    transcriptionId: transcriptionId,
    updatedAt: updatedAt,
    outboxId: outboxId,
  );
  final String channelId;
  final String? threadHeadId;
  final String text;
  final List<DraftAttachment> attachments;
  // A failed Solo send must not silently follow a changed agent or workspace.
  final String? soloDestination;

  /// Picked mentions bound to exact keys at their place in [text], in text
  /// order and never overlapping. Never authorization metadata.
  final List<ComposeDraftMention> mentions;

  /// Set when the saved bindings could not be read. Send must refuse while
  /// the text still holds an `@`, since nothing says who it was for.
  final bool mentionsInvalid;

  /// Everyone the draft has named quietly, by lowercase key, including those
  /// whose chip an edit has since broken: a typed name for one of them stays
  /// text, as on desktop, rather than notifying them.
  final List<QuietKey> quietKeys;

  /// Recording whose transcript is included in this same persisted snapshot.
  final String? transcriptionId;

  /// A stable send ID claimed before handing this draft to the outbox.
  final String? outboxId;

  final int updatedAt; // unix seconds

  const ComposeDraft({
    required this.key,
    required this.channelId,
    required this.threadHeadId,
    required this.text,
    required this.updatedAt,
    this.attachments = const [],
    this.soloDestination,
    this.mentions = const [],
    this.mentionsInvalid = false,
    this.quietKeys = const [],
    this.transcriptionId,
    this.outboxId,
  });

  /// The saved text spells each quiet name as it was picked, `@.Name`, so a
  /// build that predates quiet names reads it as text that notifies nobody.
  /// Every saved offset moves past the dots before it.
  Map<String, dynamic> toJson() {
    final saved = mentionsInvalid
        ? savedDraftMentions(text, const [], const [])
        : savedDraftMentions(text, mentions, quietKeys);
    return {
      'key': key,
      'channel_id': channelId,
      if (soloDestination != null) 'solo_destination': soloDestination,
      if (threadHeadId != null) 'thread_head_id': threadHeadId,
      'text': saved.text,
      if (attachments.isNotEmpty)
        'attachments': [for (final item in attachments) item.toJson()],
      // A null list is the unreadable-record tombstone.
      'mentions': mentionsInvalid ? null : saved.mentions,
      if (saved.quiet.isNotEmpty) 'quiet_mentions': saved.quiet,
      // Only those no quiet binding names; reading adds the bound ones back.
      if (_unbound(quietKeys, mentions) case final keys when keys.isNotEmpty)
        'quiet_keys': quietKeysToJson(keys),
      if (transcriptionId != null) 'transcription_id': transcriptionId,
      'updated_at': updatedAt,
      if (outboxId != null) 'outbox_id': outboxId,
    };
  }

  static ComposeDraft? fromJson(Object? raw) {
    if (raw is! Map<String, dynamic>) return null;
    final key = raw['key'];
    final channelId = raw['channel_id'];
    final text = raw['text'];
    final updatedAt = raw['updated_at'];
    if (key is! String || channelId is! String || text is! String) return null;
    final attachments = <DraftAttachment>[
      if (raw['attachments'] case final List items)
        for (final item in items)
          DraftAttachment.fromJson(item) ?? DraftAttachment.unreadable(item)
      else if (raw.containsKey('attachments'))
        DraftAttachment.unreadable(raw['attachments']),
    ];
    if (text.trim().isEmpty && attachments.isEmpty) return null;
    final saved = readQuietKeys(raw['quiet_keys']);
    final (mentions, invalid, editorText) = _readMentions(raw, text, saved);
    return ComposeDraft(
      key: key,
      channelId: channelId,
      threadHeadId: raw['thread_head_id'] is String
          ? raw['thread_head_id'] as String
          : null,
      attachments: attachments,
      soloDestination: raw['solo_destination'] is String
          ? raw['solo_destination'] as String
          : null,
      mentions: mentions,
      mentionsInvalid: invalid,
      quietKeys: _withBound(saved, mentions, editorText),
      text: editorText,
      transcriptionId: raw['transcription_id'] is String
          ? raw['transcription_id'] as String
          : null,
      updatedAt: updatedAt is int ? updatedAt : 0,
      outboxId: raw['outbox_id'] is String ? raw['outbox_id'] as String : null,
    );
  }

  /// The saved bindings, or the invalid flag when they cannot be read. A
  /// record from before positions were saved holds `mention_keys`, labels
  /// bound to keys. Those resolve as the old send resolved them: one
  /// longest-match pass over every saved label, so `@Scout @Scout Marie`
  /// binds Scout once and Scout Marie once. Backticks read as spaces here,
  /// as the old saver read them when it kept a label's key: `` `@Scout` ``
  /// keeps Scout's binding. The old send opened no mention after a backtick,
  /// and the composer holds to that when it takes the draft: a binding
  /// inside the code it draws is dormant, notifying nobody until the code
  /// goes, and one after a backtick that closes no code is dropped. Member
  /// names competed in the old pass too; each migrated binding is marked
  /// [ComposeDraftMention.legacy] until the composer has checked it against
  /// the roster. Names picked with `@.` are saved apart, in `quiet_mentions`,
  /// with their dot kept in the saved text; the editor text drops each kept
  /// quiet name's dot, and a quiet binding without one leaves the record
  /// unreadable. A typed name of anyone named quietly, [quietKeys] or a
  /// quiet binding, was saved dotted as well (see [savedDraftMentions]) and
  /// reads back without its dots.
  static (List<ComposeDraftMention>, bool, String) _readMentions(
    Map<String, dynamic> raw,
    String text,
    List<QuietKey> quietKeys,
  ) {
    final found = <ComposeDraftMention>[];
    bool read(String field, {bool quiet = false}) {
      final list = raw[field];
      if (list is! List) return false;
      for (final item in list) {
        final mention = ComposeDraftMention.fromJson(item, text, quiet: quiet);
        if (mention == null || mention.quiet && !_dotted(text, mention)) {
          return false;
        }
        found.add(mention);
      }
      return true;
    }

    if (raw.containsKey('quiet_mentions') &&
        !read('quiet_mentions', quiet: true)) {
      return (const [], true, text);
    }
    if (raw.containsKey('mentions')) {
      if (!read('mentions')) return (const [], true, text);
    } else if (raw.containsKey('mention_keys')) {
      final bindings = raw['mention_keys'];
      if (bindings is! Map<String, dynamic>) return (const [], true, text);
      final keys = <String, String>{};
      for (final entry in bindings.entries) {
        final value = entry.value;
        final label = entry.key.toLowerCase();
        // Two labels differing only by case never said which key was meant.
        if (label.isEmpty ||
            value is! String ||
            !isHexPubkey(value) ||
            keys.containsKey(label)) {
          return (const [], true, text);
        }
        keys[label] = value.toLowerCase();
      }
      for (final range in mentionOccurrences(
        text.replaceAll('`', ' '),
        keys.keys,
      )) {
        found.add(
          ComposeDraftMention(
            start: range.start,
            end: range.end,
            pubkey: keys[range.label]!,
            legacy: true,
          ),
        );
      }
    }
    found.sort((a, b) => a.start.compareTo(b.start));
    final mentions = <ComposeDraftMention>[];
    for (final mention in found) {
      if (mentions.isEmpty || mention.start >= mentions.last.end) {
        mentions.add(mention);
      }
    }
    final typed = _typedNames(text, mentions, {
      for (final quiet in _unbound(quietKeys, mentions))
        if (quiet.name.isNotEmpty) '.${quiet.name.replaceAll('@', '@.')}',
      for (final mention in mentions)
        if (mention.quiet) text.substring(mention.start + 1, mention.end),
    });
    final dots = [
      for (final range in [..._quietRanges(mentions), ...typed])
        ..._savedQuietDots(text, range.start, range.end),
    ]..sort();
    int editor(int offset) => offset - _dotsBefore(dots, offset);
    return (
      List.unmodifiable([
        for (final mention in mentions) mention._moved(editor),
      ]),
      false,
      _withoutDots(text, dots),
    );
  }
}

/// [text] and its [mentions] as a draft saves them: each quiet name spelled
/// as it was picked, `@.Name` (see [quietNameDots]), and its binding kept
/// apart in [quiet], so a build that predates quiet names never binds it and
/// reads text that notifies nobody. Every saved offset moves past the dots
/// before it. Queued Solo follow-ups and the edit open on one save the same
/// way.
///
/// A typed name of anyone the draft names quietly is saved dotted too: see
/// [quietTextRanges].
({
  String text,
  List<Map<String, dynamic>> mentions,
  List<Map<String, dynamic>> quiet,
})
savedDraftMentions(
  String text,
  List<ComposeDraftMention> mentions,
  List<QuietKey> quietKeys,
) {
  final dots = [
    for (final range in quietTextRanges(text, mentions, quietKeys))
      ...quietNameDots(text, range.start, range.end),
  ]..sort();
  int saved(int offset) => offset + _dotsBefore(dots, offset);
  return (
    text: _withDots(text, dots),
    mentions: [
      for (final mention in mentions)
        if (!mention.quiet) mention._moved(saved).toJson(),
    ],
    quiet: [
      for (final mention in mentions)
        if (mention.quiet) mention._moved(saved).toJson(),
    ],
  );
}

/// The editor text and bindings [savedDraftMentions] saved as [text],
/// [mentions], [quiet] and [quietKeys], or null when they can't be read.
({String text, List<ComposeDraftMention> mentions})? readSavedDraftMentions(
  String text,
  Object? mentions,
  Object? quiet,
  List<QuietKey> quietKeys,
) {
  final (found, invalid, editorText) = ComposeDraft._readMentions(
    {'mentions': mentions ?? const [], 'quiet_mentions': ?quiet},
    text,
    quietKeys,
  );
  return invalid ? null : (text: editorText, mentions: found);
}

/// Someone a draft has named quietly: their lowercase [key], and the [name]
/// their chip read, which is how a typed mention of them is spelled.
typedef QuietKey = ({String key, String name});

/// [keys] as drafts and queued follow-ups save them.
List<Map<String, String>> quietKeysToJson(Iterable<QuietKey> keys) => [
  for (final quiet in keys) {'key': quiet.key, 'name': quiet.name},
];

/// The quiet keys [quietKeysToJson] saved as [raw]. An entry that isn't one
/// is skipped: at worst a typed name notifies.
List<QuietKey> readQuietKeys(Object? raw) => [
  if (raw is List)
    for (final item in raw)
      if (item case {
        'key': final String key,
        'name': final String name,
      } when _hexKey.hasMatch(key))
        (key: key, name: name),
];

/// The entries of [quiet] whose key no quiet binding in [mentions] names.
List<QuietKey> _unbound(
  List<QuietKey> quiet,
  List<ComposeDraftMention> mentions,
) {
  final bound = {
    for (final mention in mentions)
      if (mention.quiet) mention.pubkey.toLowerCase(),
  };
  return [
    for (final entry in quiet)
      if (!bound.contains(entry.key)) entry,
  ];
}

/// The saved [quiet] keys and the quiet bindings' keys, named as their chip
/// in the editor [text] reads, sorted by key.
List<QuietKey> _withBound(
  List<QuietKey> quiet,
  List<ComposeDraftMention> mentions,
  String text,
) => {
  for (final entry in quiet) entry.key: entry,
  for (final mention in mentions)
    if (mention.quiet)
      mention.pubkey.toLowerCase(): (
        key: mention.pubkey.toLowerCase(),
        name: text.substring(mention.start + 1, mention.end),
      ),
}.values.toList()..sort((a, b) => a.key.compareTo(b.key));

/// Where [text] names someone quietly: each quiet binding in [mentions],
/// and each typed name of anyone in [quietKeys] or a quiet binding. A typed
/// name of theirs notifies nobody here, even once their chip broke, but an
/// older build, or a draft it is pasted into, would bind it to the member
/// of that name. So every plain-text copy of a draft, saved or on the
/// clipboard, dots all of these ([quietNameDots]).
List<MentionRange> quietTextRanges(
  String text,
  List<ComposeDraftMention> mentions,
  List<QuietKey> quietKeys,
) => [
  ..._quietRanges(mentions),
  ..._typedNames(text, mentions, {
    for (final quiet in quietKeys)
      if (quiet.name.isNotEmpty) quiet.name,
    for (final mention in mentions)
      if (mention.quiet) text.substring(mention.start + 1, mention.end),
  }),
];

/// Where the quiet bindings among [mentions] are.
Iterable<MentionRange> _quietRanges(List<ComposeDraftMention> mentions) => [
  for (final mention in mentions)
    if (mention.quiet) (start: mention.start, end: mention.end),
];

/// The typed names in [text] that read as one of [names] and end where a
/// typed mention does, outside every binding in [mentions]. One scan of
/// [text] and one walk through the sorted [mentions].
List<MentionRange> _typedNames(
  String text,
  List<ComposeDraftMention> unsorted,
  Set<String> names,
) {
  if (names.isEmpty) return const [];
  final mentions = unsorted.toList()
    ..sort((a, b) => a.start.compareTo(b.start));
  final found = <MentionRange>[];
  var chip = 0;
  for (final range in mentionOccurrences(text, names)) {
    while (chip < mentions.length && mentions[chip].end <= range.start) {
      chip++;
    }
    if (chip < mentions.length && mentions[chip].start < range.end) continue;
    if (!typedMentionNotifies(text, range.start, range.end)) continue;
    found.add((start: range.start, end: range.end));
  }
  return found;
}

final _hexKey = RegExp(r'^[0-9a-f]{64}$');

/// How many of the ascending [dots] come before [offset]. No binding starts
/// or ends on a dot, so this maps offsets both ways. A binary search, so a
/// save of many quiet names stays near-linear in them.
int _dotsBefore(List<int> dots, int offset) {
  var low = 0;
  var high = dots.length;
  while (low < high) {
    final mid = (low + high) >> 1;
    final dot = dots[mid];
    if (dot < offset) {
      low = mid + 1;
    } else {
      high = mid;
    }
  }
  return low;
}

/// Where the quiet name bound at `[start, end)` of [text] takes a dot
/// whenever it is written out as plain text, in a saved draft, a queued
/// follow-up or the clipboard: after every `@` in it that a character of
/// the name follows. A name such as `Sam @Bob` then reads `@.Sam @.Bob`, so
/// no reader finds a typed `@Bob` in it to notify.
Iterable<int> quietNameDots(String text, int start, int end) sync* {
  for (var at = start; at < end - 1; at++) {
    if (text.codeUnitAt(at) == 0x40 /* @ */ ) yield at + 1;
  }
}

/// The dots [quietNameDots] put in the saved quiet name at `[start, end)`
/// of the saved [text]. A name saved before every `@` was dotted has only
/// its first dot, which [_dotted] checks.
Iterable<int> _savedQuietDots(String text, int start, int end) sync* {
  for (var at = start; at < end - 1; at++) {
    if (text.codeUnitAt(at) == 0x40 /* @ */ &&
        text.codeUnitAt(at + 1) == 0x2E /* . */ ) {
      yield at + 1;
    }
  }
}

/// Whether the saved quiet [mention] reads `@.` and a name.
bool _dotted(String text, ComposeDraftMention mention) =>
    mention.end > mention.start + 2 &&
    text.codeUnitAt(mention.start + 1) == 0x2E /* . */;

/// [text] with a dot inserted at each of the ascending [dots].
String _withDots(String text, List<int> dots) {
  final out = StringBuffer();
  var from = 0;
  for (final dot in dots) {
    out
      ..write(text.substring(from, dot))
      ..write('.');
    from = dot;
  }
  return (out..write(text.substring(from))).toString();
}

/// [text] without the dots at the ascending [dots].
String _withoutDots(String text, List<int> dots) {
  final out = StringBuffer();
  var from = 0;
  for (final dot in dots) {
    out.write(text.substring(from, dot));
    from = dot + 1;
  }
  return (out..write(text.substring(from))).toString();
}

String composeDraftKey(String channelId, {String? threadHeadId}) =>
    threadHeadId == null ? channelId : '$channelId:$threadHeadId';

/// SharedPreferences-backed store of unsent composer drafts, newest first.
///
/// Drafts are plaintext, so persistence is namespaced by community (relay)
/// and account pubkey: switching community or account rebuilds this provider
/// against that identity's own store and can never surface another
/// identity's draft text.
class ComposeDraftsNotifier extends Notifier<List<ComposeDraft>> {
  late String _prefsKey;
  // Never put a picker path in preferences. Keep the source reachable
  // across scope changes until persistence succeeds or the item is removed.
  final _sources = <(String, String), DraftAttachment>{};
  final _lastWrite = <String, Object>{};
  final _uploading = <String>{};
  bool isUploading(ComposeDraft draft) => _uploading.contains(draft.key);
  String get scope => _prefsKey;
  Future<bool> get pendingWrite => _pendingWrite;
  Future<bool> _pendingWrite = Future.value(true);

  @override
  List<ComposeDraft> build() {
    // Rebuild (and re-read the identity-scoped store) whenever the active
    // community or the derived account pubkey changes.
    final config = ref.watch(relayConfigProvider);
    final pubkey = ref.watch(myPubkeyProvider) ?? 'anon';
    _prefsKey = _storeKey(config.baseUrl, pubkey);
    _pendingWrite = Future.value(true);
    return _readStore(config, pubkey, reconcile: true);
  }

  static String _storeKey(String origin, String pubkey) =>
      '$_draftsPrefsKey:$origin:$pubkey';

  List<ComposeDraft> _readStore(
    RelayConfig config,
    String pubkey, {
    bool reconcile = false,
  }) {
    final prefs = ref.read(savedPrefsProvider);
    final raw = readMigratedPref<String>(
      prefs,
      canonicalKey: _storeKey(config.baseUrl, pubkey),
      legacyKey: _storeKey(config.storedOrigin, pubkey),
      read: prefs.getString,
      write: prefs.setString,
    );
    try {
      final decoded = jsonDecode(raw ?? '[]');
      if (decoded is! List) return const [];
      final drafts = decoded
          .map(ComposeDraft.fromJson)
          .whereType<ComposeDraft>()
          .toList();
      // Unreadable metadata is not proof that its files were discarded.
      if (reconcile &&
          drafts.length == decoded.length &&
          !drafts.any((d) => d.attachments.any((item) => item.unreadable))) {
        ref.read(draftFilesProvider).reconcile(_prefsKey, _leaves(drafts));
      }
      drafts.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
      final scope = _storeKey(config.baseUrl, pubkey);
      return [
        for (final draft in drafts)
          if (draft.attachments.any((a) => _sources.containsKey((scope, a.id))))
            draft._at(
              draft.key,
              media: [
                for (final item in draft.attachments)
                  if (_sources[(scope, item.id)] case final source?
                      when source.reservedLeaf == item.leaf)
                    source
                  else
                    item,
              ],
            )
          else
            draft,
      ];
    } catch (_) {
      return const [];
    }
  }

  // Reserve space while a shutter is available, including during the native
  // popover. A simultaneous pick must not consume the last slot.
  final _cameras = <Object, ({String key, bool Function() active})>{};

  void reserveCamera(Object owner, String key, bool Function() active) {
    _cameras[owner] = (key: key, active: active);
  }

  void releaseCamera(Object owner) => _cameras.remove(owner);

  bool cameraOpen(String key) =>
      _cameras.values.any((c) => c.key == key && c.active());

  bool get hasAttachmentSlot {
    final used = state.where((d) => d.attachments.isNotEmpty);
    final emptyCameras = {
      for (final c in _cameras.values)
        if (c.active() && !used.any((d) => d.key == c.key)) c.key,
    };
    return used.length + emptyCameras.length < _maxDrafts;
  }

  static List<ComposeDraft> _keepDrafts(List<ComposeDraft> next) {
    if (next.length <= _maxDrafts) return next;
    var texts = 0;
    return [
      for (final draft in next)
        if (draft.attachments.isNotEmpty || ++texts <= _maxDrafts) draft,
    ];
  }

  /// Adds [text] after any draft at [key] in the store of the community at
  /// [config], which need not be the selected one. Another community's
  /// store is written without being loaded here, so its text never appears
  /// in this community. Completes once it's saved.
  Future<void> append({
    required RelayConfig config,
    required String key,
    required String channelId,
    String? threadHeadId,
    required String text,
  }) {
    final pubkey = pubkeyFromNsec(config.nsec) ?? 'anon';
    final selected = _storeKey(config.baseUrl, pubkey) == _prefsKey;
    final drafts = selected ? state : _readStore(config, pubkey);
    final existing = drafts.where((d) => d.key == key).firstOrNull;
    final existingText = existing?.text.trimRight() ?? '';
    final draft = ComposeDraft(
      key: key,
      channelId: channelId,
      threadHeadId: threadHeadId,
      text: existingText.isEmpty ? text : '$existingText\n\n$text',
      attachments: existing?.attachments ?? const [],
      mentions: existing?.mentions ?? const [],
      mentionsInvalid: existing?.mentionsInvalid ?? false,
      quietKeys: existing?.quietKeys ?? const [],
      transcriptionId: existing?.transcriptionId,
      updatedAt: DateTime.now().millisecondsSinceEpoch ~/ 1000,
    );
    final next = [draft, ...drafts.where((d) => d.key != key)];
    final kept = _keepDrafts(next);
    if (selected) _persist(kept);
    final write = selected
        ? _pendingWrite
        : _write(_storeKey(config.baseUrl, pubkey), kept, drafts);
    return write.then((saved) {
      if (!saved) throw StateError('Could not save draft');
    });
  }

  /// Persist [text] for the composer identified by [key]. An empty composer removes it.
  void save({
    required String key,
    required String channelId,
    String? threadHeadId,
    required String text,
    List<DraftAttachment>? attachments,
    List<ComposeDraftMention> mentions = const [],
    bool mentionsInvalid = false,
    List<QuietKey>? quietKeys,
    String? transcriptionId,
  }) {
    final existing = draftFor(key);
    // A save that doesn't say keeps who the draft named quietly.
    final quiet = quietKeys ?? existing?.quietKeys ?? const <QuietKey>[];
    final media =
        attachments ?? existing?.attachments ?? const <DraftAttachment>[];
    if (text.trim().isEmpty && media.isEmpty) {
      remove(key);
      return;
    }
    final insertion = transcriptionId ?? existing?.transcriptionId;
    if (existing?.text == text &&
        listEquals(existing?.attachments, media) &&
        existing?.mentionsInvalid == mentionsInvalid &&
        existing?.transcriptionId == insertion &&
        listEquals(existing?.mentions, mentions) &&
        listEquals(existing?.quietKeys, quiet)) {
      return;
    }
    final draft = ComposeDraft(
      key: key,
      channelId: channelId,
      threadHeadId: threadHeadId,
      text: text,
      attachments: media,
      mentions: List.unmodifiable(mentions),
      mentionsInvalid: mentionsInvalid,
      quietKeys: List.unmodifiable(quiet),
      transcriptionId: insertion,
      updatedAt: DateTime.now().millisecondsSinceEpoch ~/ 1000,
    );
    final next = [draft, ...state.where((d) => d.key != key)];
    _persist(
      _keepDrafts(next),
      mediaChanged: !identical(existing?.attachments, media),
    );
  }

  void remove(String key) {
    if (!state.any((d) => d.key == key)) return;
    _persist([...state.where((d) => d.key != key)]);
  }

  /// The pending item is already in the draft. Complete just that item,
  /// wherever it is now, without restoring a discarded or replaced draft.
  Future<bool> retain(DraftAttachment item) async {
    final scope = _prefsKey;
    final config = ref.read(relayConfigProvider);
    final pubkey = ref.read(myPubkeyProvider) ?? 'anon';
    final files = ref.read(draftFilesProvider);
    _sources[(scope, item.id!)] = item;
    try {
      final copy = await files.copy(
        scope,
        item.temporary!,
        reservedLeaf: item.reservedLeaf,
      );
      if (copy == null || !ref.mounted) return true;
      final leaf = p.basename(copy.path);
      final selected = scope == _prefsKey;
      final drafts = selected ? state : _readStore(config, pubkey);
      final owner = drafts
          .where((d) => d.attachments.contains(item))
          .firstOrNull;
      if (owner == null) {
        await files.remove(scope, [leaf]);
        return true;
      }
      final next = [
        for (final draft in drafts)
          if (draft == owner)
            draft._at(
              draft.key,
              media: [
                for (final entry in draft.attachments)
                  if (entry == item) item.copied(leaf, copy) else entry,
              ],
            )
          else
            draft,
      ];
      if (item.reservedLeaf == leaf) {
        // The on-disk snapshot already names this file. Only live readers
        // need the handoff from the picker source to the private copy.
        _sources.remove((scope, item.id!));
        if (selected) state = List.unmodifiable(next);
        return true;
      }
      if (!selected) return await _write(scope, next, drafts);
      _persist(next);
      return await _pendingWrite;
    } catch (_) {
      return false;
    }
  }

  // Only an explicit Edit may return a failed send to an empty composer.
  bool editFailed(ComposeDraft row) {
    if (!row.recovered ||
        isUploading(row) ||
        draftFor(row.key) != row ||
        draftFor(row.editorKey) != null) {
      return false;
    }
    _persist([
      for (final d in state) d == row ? d._at(row.editorKey) : d,
    ], mediaChanged: false);
    return true;
  }

  /// A failed send stays under its own key until explicit retry or discard.
  /// It never takes the editor, even after process death.
  Future<bool> Function(bool sent)? beginUpload(
    String key, {
    String? soloDestination,
  }) {
    final submitted = draftFor(key);
    if (submitted == null ||
        submitted.attachments.isEmpty ||
        isUploading(submitted)) {
      return null;
    }
    final scope = _prefsKey;
    final config = ref.read(relayConfigProvider);
    final pubkey = ref.read(myPubkeyProvider) ?? 'anon';
    final id = 'upload:${const Uuid().v4()}';
    _uploading.add(id);
    _persist([
      for (final d in state)
        d == submitted ? d._at(id, solo: soloDestination) : d,
    ], mediaChanged: false);
    return (sent) async {
      if (!ref.mounted || !_uploading.remove(id)) return true;
      final selected = scope == _prefsKey;
      final drafts = selected ? state : _readStore(config, pubkey);
      final next = [
        for (final d in drafts)
          if (!sent || d.key != id) d,
      ];
      if (selected) {
        _persist(next);
        return _pendingWrite;
      }
      return _write(scope, next, drafts);
    };
  }

  Future<bool> retireSoloDraft(String fingerprint) {
    final match = state
        .where(
          (d) =>
              !isUploading(d) &&
              d.attachments.isNotEmpty &&
              d.fingerprint == fingerprint,
        )
        .firstOrNull;
    if (match == null) return Future.value(true);
    remove(match.key);
    return _pendingWrite;
  }

  /// Bind late delivery to the submitted store and complete draft snapshot.
  VoidCallback cleanupAfterSend(String key) {
    final scope = _prefsKey;
    final config = ref.read(relayConfigProvider);
    final pubkey = ref.read(myPubkeyProvider) ?? 'anon';
    final submitted = draftFor(key);
    return () {
      if (submitted == null || !ref.mounted) return;
      final selected = scope == _prefsKey;
      final drafts = selected ? state : _readStore(config, pubkey);
      final current = drafts.where((draft) => draft.key == key).firstOrNull;
      if (current == null ||
          jsonEncode(current.toJson()) != jsonEncode(submitted.toJson())) {
        return;
      }
      if (selected) {
        remove(key);
      } else {
        unawaited(
          _write(scope, drafts.where((d) => d.key != key).toList(), drafts),
        );
      }
    };
  }

  /// Read text and selected identities from the same persisted snapshot.
  ComposeDraft? draftFor(String key) =>
      state.where((d) => d.key == key).firstOrNull;

  String? textFor(String key) => draftFor(key)?.text;

  /// Gives the current draft a durable send ID that survives a restart.
  Future<String?> claimOutboxSend(String key, String text) async {
    final draft = draftFor(key);
    if (draft == null || draft.text != text || draft.attachments.isNotEmpty) {
      return null;
    }
    final id = draft.outboxId ?? const Uuid().v4();
    if (draft.outboxId == null) {
      _persist([
        for (final item in state)
          if (item.key == key)
            ComposeDraft(
              key: item.key,
              channelId: item.channelId,
              threadHeadId: item.threadHeadId,
              text: item.text,
              mentions: item.mentions,
              mentionsInvalid: item.mentionsInvalid,
              quietKeys: item.quietKeys,
              transcriptionId: item.transcriptionId,
              updatedAt: item.updatedAt,
              outboxId: id,
            )
          else
            item,
      ]);
    }
    return await ensurePersisted() && draftFor(key)?.outboxId == id ? id : null;
  }

  /// Clears a draft only if the outbox already holds that exact snapshot.
  Future<bool> releaseOutboxDraft(String key, String id) async {
    final scope = _prefsKey;
    if (draftFor(key)?.outboxId == id) remove(key);
    final saved = await _pendingWrite;
    if (_prefsKey != scope) return false;
    // A previous composer clear may have failed at the platform boundary.
    return saved || await ensurePersisted();
  }

  /// Confirms the draft snapshot reached storage before dropping its source.
  Future<bool> ensurePersisted() async {
    final scope = _prefsKey;
    await _pendingWrite;
    if (_prefsKey != scope) return false;
    // A rebuilt provider may have read a cache entry from a failed platform
    // write. Confirm the current snapshot durably before releasing its audio.
    return _pendingWrite = _writeDrafts(state);
  }

  static Set<String> _leaves(List<ComposeDraft> drafts) => {
    for (final draft in drafts)
      for (final item in draft.attachments) ?item.leaf,
  };

  void _persist(List<ComposeDraft> drafts, {bool mediaChanged = true}) {
    final previous = state;
    state = List.unmodifiable(drafts);
    _pendingWrite = _writeDrafts(drafts, mediaChanged ? previous : null);
  }

  Future<bool> _writeDrafts(
    List<ComposeDraft> drafts, [
    List<ComposeDraft>? previous,
  ]) async {
    try {
      return await _write(_prefsKey, drafts, previous);
    } catch (_) {
      return false;
    }
  }

  // Delete only after the snapshot that no longer references a copy is on
  // disk. A failed write or interrupted cleanup leaves it for reconciliation.
  Future<bool> _write(
    String key,
    List<ComposeDraft> drafts,
    List<ComposeDraft>? previous,
  ) async {
    final prefs = ref.read(savedPrefsProvider);
    final files = ref.read(draftFilesProvider);
    Future<bool> commit() async {
      try {
        return await prefs.setString(key, jsonEncode(drafts));
      } catch (_) {
        return false;
      }
    }

    // A failed platform write can still update the preferences cache.
    // Retry media changes once, always using this scope's newest snapshot.
    final attempt = Object();
    _lastWrite[key] = attempt;
    var saved = await commit();
    if (!saved &&
        previous != null &&
        ref.mounted &&
        (previous.any((d) => d.attachments.isNotEmpty) ||
            drafts.any((d) => d.attachments.isNotEmpty))) {
      if (key == _prefsKey) {
        drafts = state;
      } else if (_lastWrite[key] != attempt) {
        return false;
      }
      saved = await commit();
    }
    if (_lastWrite[key] == attempt) _lastWrite.remove(key);
    if (saved && previous != null) {
      final removed = _leaves(previous)..removeAll(_leaves(drafts));
      if (removed.isNotEmpty) unawaited(files.remove(key, removed));
      // A live upload may still be reading the temporary source when
      // its private copy lands. Release it only after that reader finishes.
      if (_sources.isNotEmpty) {
        final held = {
          for (final d in drafts)
            for (final item in d.attachments)
              if (item.leaf == null || isUploading(d)) item.id,
        };
        for (final d in previous) {
          for (final item in d.attachments) {
            if (item.id == null || held.contains(item.id)) continue;
            final source = _sources.remove((key, item.id!));
            if (source != null) unawaited(files.release(source));
          }
        }
      }
    }
    return saved;
  }
}

final composeDraftsProvider =
    NotifierProvider<ComposeDraftsNotifier, List<ComposeDraft>>(
      ComposeDraftsNotifier.new,
    );
